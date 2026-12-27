# /// script
# requires-python = ">=3.10"
# dependencies = ["raindrop-ai==2.0.11"]
# ///
"""Fetches the runs that Encore on the iPhone keeps and shows them in Raindrop Workshop on this Mac.

uv run Tools/runs.py            fetches what is new
uv run Tools/runs.py --quiet    the same, and says nothing unless something new came

Turn on Settings › Keep runs on the iPhone first. Everything stays on the iPhone and this Mac: Raindrop's own servers get nothing.
"""
import contextlib
import datetime
import io
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import urllib.request

WORKSHOP = "http://127.0.0.1:5899"
IOS = pathlib.Path(__file__).resolve().parent.parent
SENT = pathlib.Path.home() / "Library/Application Support/Encore/raindrop-sent.json"
SWIFT_EPOCH = datetime.datetime(2001, 1, 1, tzinfo=datetime.timezone.utc)
# Worth a line of their own. The other timings are only added up.
SHOWN = {"connected": "connect", "AI first line": "AI answer", "held still": "held still for the owner", "owner began to speak": "owner began to speak",
         "interrupted": "interrupted", "heard, not meant": "heard, not meant", "speech ended": "waited for the end of speech"}


def convert(run):
    """One kept run as what Raindrop's `begin`, `track_tool` and `finish` take."""
    began = SWIFT_EPOCH + datetime.timedelta(seconds=run["began"])
    parts, steps, spent = run["parts"], [], {}
    for part in parts:
        kind, what, took = part["kind"], part["what"], part["took"]
        if kind == "time":
            group = what.split(",")[0].split(" ")[0] if what.startswith(("look", "settle", "touch", "plain")) else what
            spent[group] = spent.get(group, 0) + took
            if what not in SHOWN:
                continue
        start = began + datetime.timedelta(milliseconds=part["at"])
        call = {"name": SHOWN.get(what, what), "start_time": start, "end_time": start + datetime.timedelta(milliseconds=took),
                "properties": {"kind": kind, "at_ms": part["at"]}}
        if part.get("on"):
            call["input"] = part["on"]
        if part.get("failed"):
            call["error"] = part.get("result") or "Failed"
        elif part.get("result"):
            call["output"] = part["result"]
        steps.append(call)
    count = lambda test: sum(1 for part in parts if test(part))
    ending = run["ending"]
    properties = {
        "device": "iphone", "spoken": run["spoken"], "outcome": ending.split(":")[0].lower(), "seconds": round(run["took"] / 1000, 1),
        "ai_answers": count(lambda p: p["what"] == "AI first line"), "steps": count(lambda p: p["kind"] == "step"), "failed_steps": count(lambda p: p.get("failed")),
        "corrections": count(lambda p: p["what"] == "owner said"), "asked_to_allow": count(lambda p: p["what"] == "asked to allow"),
        "safety_checks": count(lambda p: p["kind"] == "check"), "ai_ms": spent.get("AI first line", 0), "look_ms": spent.get("look", 0),
        "settle_ms": spent.get("settle", 0), "held_ms": spent.get("held still", 0), "connect_ms": spent.get("connected", 0),
    }
    if run.get("trouble"):
        properties["trouble"] = run["trouble"]
    scripted = run["model"] == "script"
    return {"event_id": "encore-" + run["id"].lower(), "event": "encore.iphone.test" if scripted else "encore.iphone", "input": run["request"], "model": run["model"],
            "convo_id": "encore-" + run["thread"].lower(), "timestamp": began, "properties": properties}, steps, ending


def fresh(runs, sent):
    return [run for run in runs if run["id"] not in sent]


def bundle():
    text = "".join(path.read_text() for name in ("Config", "Local") if (path := IOS / f"{name}.xcconfig").is_file())
    return re.findall(r"^\s*ENCORE_BUNDLE_ID\s*=\s*(\S+)", text, re.M)[-1]


def devicectl(*arguments, wait=40):
    return subprocess.run(["xcrun", "devicectl", *arguments], capture_output=True, text=True, timeout=wait)


def fetch():
    """The runs on the first paired iPhone that has Encore."""
    with tempfile.TemporaryDirectory() as folder:
        listing, copy = pathlib.Path(folder, "devices.json"), pathlib.Path(folder, "runs.json")
        devicectl("list", "devices", "--json-output", str(listing))
        found = json.loads(listing.read_text())["result"]["devices"] if listing.is_file() else []
        phones = [d for d in found if d.get("hardwareProperties", {}).get("reality") == "physical" and d["hardwareProperties"].get("platform") == "iOS"]
        if not phones:
            sys.exit("No paired iPhone was found. Unlock it and put it on the same Wi-Fi, or connect the cable.")
        answer = ""
        for phone in phones:
            try:
                done = devicectl("device", "copy", "from", "--device", phone["hardwareProperties"]["udid"], "--domain-type", "appDataContainer",
                                 "--domain-identifier", bundle(), "--source", "Library/Application Support/Encore/runs.json", "--destination", str(copy))
            except subprocess.TimeoutExpired:
                answer = "The iPhone didn't answer. Unlock it and try again."
                continue
            if copy.is_file():
                return json.loads(copy.read_text())
            answer = done.stderr.strip().splitlines()[0] if done.stderr.strip() else "Nothing came."
        sys.exit(f"No runs came from the iPhone. Turn on Settings › Keep runs in Encore and do a task.\n{answer}")


def send(runs, sent, save):
    # The SDK adds Raindrop's servers only when it has a real key. Here this Mac is the only address, and settings from the shell don't count.
    for name in [name for name in os.environ if name.startswith("RAINDROP_")]:
        del os.environ[name]
    with contextlib.redirect_stdout(io.StringIO()):
        import raindrop.analytics as raindrop
        raindrop.init("local", endpoint=WORKSHOP + "/v1/", local_workshop_url=None, tracing_enabled=True, auto_instrument=False,
                      bypass_otel_for_tools=True, app_git=False)
    count = 0
    for run in runs:
        event, steps, ending = convert(run)
        one = raindrop.begin("owner", **event)
        for step in steps:
            one.track_tool(**step)
        one.finish(output=ending)
        # Sending a run twice would show its steps twice, so each is noted as soon as it has arrived.
        if not raindrop.flush():
            sys.exit(f"Workshop didn't take every run. {count} arrived; the rest come next time.")
        sent.append(run["id"])
        save(sent)
        count += 1
    return count


def main():
    quiet = "--quiet" in sys.argv
    try:
        with urllib.request.urlopen(WORKSHOP + "/health", timeout=5) as answer:
            assert json.load(answer).get("service") == "workshop"
    except (OSError, AssertionError, ValueError):
        sys.exit("Raindrop Workshop isn't running on this Mac. Start it with: ~/.raindrop/bin/raindrop workshop")
    sent = json.loads(SENT.read_text()) if SENT.is_file() else []

    def save(ids):
        SENT.parent.mkdir(parents=True, exist_ok=True)
        part = SENT.with_suffix(".part")
        part.write_text(json.dumps(ids[-1000:]))
        part.replace(SENT)

    new = fresh(fetch(), set(sent))
    count = send(new, sent, save) if new else 0
    if count or not quiet:
        print(f"{count} new {'run' if count == 1 else 'runs'} in Workshop: http://localhost:5899" if count else "Nothing new.")


if __name__ == "__main__":
    main()
