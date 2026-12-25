"""Can Encore run on someone's ChatGPT plan, and is it quick enough?

    uv run tests/chatgpt_signin.py    sign in, then time the quickest models

Add --list to see the models this account can use, or --forget to sign out.

Uses the same sign-in as the app, and the person's plan allowance. The screens are drawn here:
no real screenshot is sent. Follows https://developers.openai.com/siwc/token-sharing-open-source
"""
import argparse
import asyncio
import base64
import io
import random
import re
import statistics
import sys
import threading
import time
import webbrowser
from pathlib import Path

import httpx
from PIL import Image, ImageDraw, ImageFont

sys.path.insert(0, str(Path(__file__).parents[1] / "src"))
from encore import chatgpt  # noqa: E402
from skydive_agent.agent.prompts import SHARED_SYSTEM_PROMPT  # noqa: E402

W, H = 1280, 800
NAMES = ["Archive", "Reply", "Settings", "Downloads", "Play", "Search", "New note", "Share", "Calendar", "Export"]


def screen(rng: random.Random) -> tuple[str, str, tuple[int, int, int, int]]:
    """A drawn window with ten buttons. Returns the picture, the one to click and where it is."""
    img = Image.new("RGB", (W, H), "#d8dce2")
    d = ImageDraw.Draw(img)
    font = ImageFont.load_default(size=17)
    d.rectangle((60, 50, W - 60, H - 50), fill="white", outline="#999999")
    cells = rng.sample([(c, r) for c in range(5) for r in range(6)], len(NAMES))
    boxes = {}
    for name, (c, r) in zip(NAMES, cells):
        x, y = 100 + c * 220 + rng.randint(0, 40), 90 + r * 105 + rng.randint(0, 40)
        boxes[name] = (x, y, x + 120, y + 34)
        d.rounded_rectangle(boxes[name], 7, fill="#eef1f5", outline="#7a828c")
        d.text((x + 60, y + 17), name, fill="#111111", font=font, anchor="mm")
    out = io.BytesIO()
    img.save(out, "JPEG", quality=80)
    target = rng.choice(NAMES)
    return "data:image/jpeg;base64," + base64.b64encode(out.getvalue()).decode(), target, boxes[target]


def hit(text: str, box: tuple[int, int, int, int]) -> bool:
    m = re.search(r"^\s*click\s+(\d+)[\s,]+(\d+)", text, re.M)
    return bool(m) and box[0] <= int(m[1]) <= box[2] and box[1] <= int(m[2]) <= box[3]


async def trial(http: httpx.AsyncClient, model: str, steps: int) -> list[dict]:
    """The same shape as a real task: Encore's own instructions, and a history that grows each step."""
    rng, rows = random.Random(7), []
    talk = [{"role": "system", "content": SHARED_SYSTEM_PROMPT}]
    for _ in range(steps):
        picture, target, box = screen(rng)
        ask = f"[MODE: FAST_ACTION]\nScreenshot {W}×{H}. User goal: click the {target} button. Output one click command."
        talk.append({"role": "user", "content": [{"type": "text", "text": ask},
                                                 {"type": "image_url", "image_url": {"url": picture}}]})
        start, first, text, usage = time.perf_counter(), None, "", {}
        async for kind, value in chatgpt.answer(http, model, talk):
            if kind == "text":
                first = first or time.perf_counter() - start
                text += value
            else:
                usage = value
        total = time.perf_counter() - start
        rows.append({"first": first or total, "total": total, "hit": hit(text, box), "in": usage["prompt_tokens"],
                     "out": usage["completion_tokens"], "cached": usage["prompt_tokens_details"].get("cached_tokens", 0)})
        talk.append({"role": "assistant", "content": text or "noop"})
    return rows


def report(model: str, rows: list[dict]) -> str:
    def mid(k):
        return statistics.median(r[k] for r in rows)

    later = rows[1:] or rows
    cached = sum(r["cached"] for r in later) / max(1, sum(r["in"] for r in later))
    return (f"{model:22} first word {mid('first'):4.1f}s  whole answer {mid('total'):4.1f}s  "
            f"slowest {max(r['total'] for r in rows):4.1f}s  right button {sum(r['hit'] for r in rows)}/{len(rows)}  "
            f"reused {cached:4.0%}  tokens {sum(r['in'] + r['out'] for r in rows):,}")


async def run(models: list[str], steps: int) -> None:
    async with httpx.AsyncClient(timeout=httpx.Timeout(90, connect=10)) as http:
        for model in models:
            try:
                print(report(model, await trial(http, model, steps)), flush=True)
            except chatgpt.Problem as e:
                print(f"{model:22} stopped: {e}", flush=True)


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--list", action="store_true", help="show the models and stop")
    p.add_argument("--forget", action="store_true", help="sign out")
    p.add_argument("--model", action="append", help="time this model (can be repeated)")
    p.add_argument("--steps", type=int, default=6, help="calls per model")
    a = p.parse_args()
    account = chatgpt.SignIn()
    if a.forget:
        account.forget()
        print("Signed out on this Mac. Check ChatGPT's settings to be sure Encore is disconnected there too.")
        return 0
    try:
        if account.status()["state"] != "ready":
            print("Opening your browser. Allow Encore to use your ChatGPT plan.", flush=True)
            chatgpt.sign_in(webbrowser.open, threading.Event())
        models = [m["id"] for m in account.status()["models"]]
        print("Models: " + ", ".join(models), flush=True)
        if not a.list:
            asyncio.run(run(a.model or models[:2], a.steps))
            print(f"See how much of your plan this used: {chatgpt.USAGE_PAGE}")
    except chatgpt.Problem as e:
        print(e)
        return 1
    except httpx.HTTPError as e:
        print(f"Could not reach OpenAI ({type(e).__name__}).")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
