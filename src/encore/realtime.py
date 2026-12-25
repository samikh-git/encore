"""What a realtime connection needs from Encore: the same request, rules and notes the standard one has."""
from __future__ import annotations

import asyncio
import json
from typing import Any, Callable

from .words import STANDING, plain

ANSWER_WAIT_S = 30.0


def set_request(runtime: Any, text: str | None) -> None:
    """Tells the safety checks what the user asked for. None: nothing was heard, so Encore may only speak."""
    if not hasattr(runtime, "_standing"):
        return
    runtime._watching = text is None
    runtime._standing = text if text and STANDING.search(plain(text)) and not getattr(runtime, "picked", False) else ""
    runtime._current_goal = text
    if (reviewer := getattr(runtime.executor, "reviewer", None)) is not None:
        reviewer.forget()


def extra_instructions(runtime: Any) -> str:
    from .runtime import SCREEN_IS_DATA

    notes = getattr(runtime, "notes", None)
    return SCREEN_IS_DATA + (notes.for_prompt() if notes is not None and runtime.cfg.learning.enabled else "")


def _part(p: dict[str, Any]) -> dict[str, Any]:
    if p.get("type") == "image_url":
        return {"type": "input_image", "image_url": p["image_url"]["url"]}
    return {"type": "input_text", "text": str(p.get("text", ""))}


async def ask_once(messages: list[dict[str, Any]], connect: Callable[[], Any]) -> str:
    """One question on a connection of its own, so nothing said before can influence the answer."""
    system = "\n\n".join(m["content"] for m in messages if m["role"] == "system")
    parts = [_part(p) for m in messages if m["role"] != "system"
             for p in (m["content"] if isinstance(m["content"], list) else [{"type": "text", "text": m["content"]}])]
    out: list[str] = []
    async with asyncio.timeout(ANSWER_WAIT_S), connect() as ws:
        for event in (
            {"type": "session.update", "session": {"type": "realtime", "output_modalities": ["text"], "instructions": system}},
            {"type": "conversation.item.create", "item": {"type": "message", "role": "user", "content": parts}},
            {"type": "response.create"},
        ):
            await ws.send(json.dumps(event, ensure_ascii=False))
        async for raw in ws:
            e = json.loads(raw)
            if e.get("type") == "response.output_text.delta":
                out.append(str(e.get("delta") or ""))
            elif e.get("type") == "response.done":
                if (e.get("response") or {}).get("status") != "completed":
                    raise RuntimeError("the model didn't finish its answer")
                return "".join(out)
            elif e.get("type") == "error":
                raise RuntimeError(str((e.get("error") or {}).get("message") or "realtime error")[:200])
    raise RuntimeError("the connection closed before the answer")
