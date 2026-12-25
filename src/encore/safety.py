"""Decides which actions need the user's OK, and blocks the ones that get none.

This check runs in code, on every action, live or replayed. It does not depend
on the model following instructions. No answer always means no.
"""
from __future__ import annotations

import asyncio
import re
import sys
from dataclasses import dataclass
from typing import Any, Awaitable, Callable, Literal, Sequence

from .elements import Scene

Risk = Literal["allow", "ask", "deny"]


@dataclass(frozen=True)
class Verdict:
    risk: Risk
    reason: str = ""


Approver = Callable[[str], Awaitable[bool]]

_RISKY = re.compile(
    r"\b(send|submit|post|publish|share|reply|forward|delete|remove|erase|trash|discard|reset|empty|"
    r"unsubscribe|pay|buy|purchase|order|checkout|check out|subscribe|rent|donate|transfer|"
    r"sign out|log out|shut down|restart|uninstall|install|allow|authorize|confirm|agree)\b",
    re.IGNORECASE,
)
_RISKY_KEYS = {
    frozenset({"cmd", "delete"}), frozenset({"cmd", "backspace"}),
    frozenset({"cmd", "shift", "delete"}), frozenset({"cmd", "shift", "backspace"}),
    frozenset({"cmd", "enter"}), frozenset({"cmd", "return"}),
    frozenset({"cmd", "shift", "d"}), frozenset({"cmd", "q"}), frozenset({"cmd", "w"}),
}
_MESSAGING = re.compile(r"messages|whatsapp|mail|outlook|slack|telegram|signal|discord|teams|wechat|messenger", re.I)
_BROWSER = re.compile(r"safari|chrome|firefox|arc|edge|brave|opera|browser", re.I)
_TALKING = re.compile(r"\b(message|email|e-mail|mail|text|tell|write to|comment|chat|dm)\b", re.I)
_SUBMIT_KEYS = {"enter", "return"}
_TERMINAL = re.compile(r"terminal|iterm|warp|ghostty|kitty|alacritty|console", re.I)
POINTER_VERBS = frozenset({"click", "double_click", "right_click", "mouse_down", "mouse_up", "drag", "stroke",
                           "circle", "ellipse"})
_ALIAS = {"command": "cmd", "meta": "cmd", "super": "cmd", "control": "ctrl", "option": "alt", "opt": "alt"}


def _keys(args: dict[str, Any]) -> set[str]:
    raw = args.get("keys") or args.get("key") or args.get("text") or []
    parts = raw if isinstance(raw, (list, tuple)) else re.split(r"[+\s]+", str(raw))
    return {_ALIAS.get(str(p).strip().lower(), str(p).strip().lower()) for p in parts if str(p).strip()}


def is_risky(label: str) -> bool:
    return bool(_RISKY.search(label))


def _risky_goal(goal: str) -> bool:
    # An unknown goal counts as risky: other programs can drive the agent too.
    return not goal or bool(_RISKY.search(goal) or _TALKING.search(goal))


def _may_send(scene: Scene, goal: str) -> bool:
    return bool(_MESSAGING.search(scene.app)) or (bool(_BROWSER.search(scene.app)) and _risky_goal(goal))


def assess(verb: str, args: dict[str, Any], *, scene: Scene | None, targets: Sequence[str | None] = (),
           goal: str = "") -> Verdict:
    """`targets` are the names of the controls being touched; None for one without a name."""
    if verb in ("open_app", "scroll"):
        return Verdict("allow")
    if verb == "open_url":
        url = str(args.get("text", "")).strip()
        if re.match(r"^https?://", url, re.I) or not re.match(r"^[a-z][a-z0-9+.-]*:", url, re.I):
            return Verdict("allow")
        return Verdict("ask", f"open the link {url[:80]}")
    risky = next((t for t in targets if t and _RISKY.search(t)), None)
    if risky:
        return Verdict("ask", f'{verb.replace("_", " ")} "{risky[:80]}"')
    if scene is None:
        return Verdict("ask", f"{verb.replace('_', ' ')} without being able to read the screen "
                              "(check the Accessibility permission)")
    if verb == "type":
        if scene.focused_secure_field():
            return Verdict("deny", "typing into a password field")
        if _TERMINAL.search(scene.app):
            return Verdict("ask", f"type a command in {scene.app}")
        # A line break in a chat app sends the message.
        if "\n" in str(args.get("text", "")) and _may_send(scene, goal):
            return Verdict("ask", "type text that includes Return, which may send it")
        return Verdict("allow")
    if verb in ("press", "hotkey"):
        keys = _keys(args)
        if frozenset(keys) in _RISKY_KEYS:
            return Verdict("ask", f"press {'+'.join(sorted(keys))} in {scene.app}")
        if keys & _SUBMIT_KEYS and (_TERMINAL.search(scene.app) or _may_send(scene, goal)):
            return Verdict("ask", f"press Return in {scene.app}, which may send or run something")
        return Verdict("allow")
    if verb in POINTER_VERBS:
        if (not targets or None in targets) and _risky_goal(goal):
            return Verdict("ask", f"{verb.replace('_', ' ')} something I can't identify in {scene.app}")
        return Verdict("allow")
    return Verdict("ask", f"do something I don't recognise ({verb[:40]})")


async def deny_all(_: str) -> bool:
    return False


async def mac_dialog(question: str, *, timeout_s: int = 30) -> bool:
    """A native approval dialog. Cancel is the default; closing it or waiting means no."""
    if sys.platform != "darwin":
        return False
    script = (
        "on run argv\n"
        "set r to display dialog (item 1 of argv) with title \"Encore needs your OK\" "
        "buttons {\"Cancel\", \"Allow once\"} default button \"Cancel\" cancel button \"Cancel\" "
        f"with icon caution giving up after {int(timeout_s)}\n"
        "if gave up of r then return \"no\"\n"
        "return button returned of r\n"
        "end run"
    )
    # The question is passed as an argument, so its text can never run as script.
    proc = await asyncio.create_subprocess_exec(
        "osascript", "-e", script, question[:300],
        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
    )
    try:
        out, _ = await asyncio.wait_for(proc.communicate(), timeout_s + 5)
    except (asyncio.TimeoutError, asyncio.CancelledError) as exc:
        if proc.returncode is None:
            proc.kill()
        if isinstance(exc, asyncio.CancelledError):
            raise
        return False
    return proc.returncode == 0 and out.decode().strip() == "Allow once"
