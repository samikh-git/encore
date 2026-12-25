"""Decides what each action may do: go ahead, get a second look, be announced, need the user's OK, or never happen.

The user's request is the permission. Encore only interrupts for something serious that wasn't asked for, and for
paying, deleting for good and changing security settings. These rules run in code, on every action, live or replayed.
They do not depend on the model following instructions. No answer always means no.
"""
from __future__ import annotations

import asyncio
import re
import sys
from dataclasses import dataclass
from typing import Any, Awaitable, Callable, Literal, Sequence
from urllib.parse import unquote_plus, urlsplit

from . import words
from .elements import TOGGLE_ROLES, Scene, UIElement
from .words import plain  # noqa: F401

# allow:  just do it
# review: unsure, so a second AI check in a fresh context looks at it
# send:   it reaches other people; announced first when it was asked for, otherwise the user decides
# ask:    the user decides
# block:  not this way; the agent may look for another
# deny:   never, and the task ends: this step is the user's
Risk = Literal["allow", "review", "send", "ask", "block", "deny"]


@dataclass(frozen=True)
class Verdict:
    risk: Risk
    reason: str = ""


Approver = Callable[[str], Awaitable[bool]]
ALLOW = Verdict("allow")
DIALOG, ALLOW_BUTTON = "Encore needs your OK", "Allow once"

_KEY_RULES: dict[frozenset[str], tuple[Risk, str]] = {
    frozenset(k.split("+")): v for k, v in {
        "cmd+shift+delete": ("ask", "empty the Trash or clear saved data"),
        "cmd+alt+shift+delete": ("ask", "empty the Trash"),
        "cmd+alt+delete": ("ask", "delete something for good"),
        "cmd+shift+q": ("ask", "log out of the Mac"),
        "cmd+alt+shift+q": ("ask", "log out of the Mac"),
        "cmd+delete": ("review", "delete what is selected"),
    }.items()
}
_MESSAGING = re.compile(r"messages|whatsapp|mail|outlook|slack|telegram|signal|discord|teams|wechat|messenger|linkedin|"
                        r"instagram|facebook|threads|reddit|twitter|bluesky|mastodon|skype|zoom|^x$", re.I)
_BROWSER = re.compile(r"safari|chrome|chromium|firefox|\barc\b|edge|brave|opera|vivaldi|browser", re.I)
_COMMANDS = re.compile(r"terminal|iterm|warp|ghostty|kitty|alacritty|wezterm|\bconsole\b|script editor|automator", re.I)
_TERMINAL_FIELD = re.compile(r"\bterminal\b|\bconsole\b|\bshell\b|\brepl\b", re.I)
_LOOKUP = re.compile(r"search|address|url|location|find|filter|cherch|rech|adresse|busca|direcci|such|cerca|indirizz|pesquis|endere|zoek", re.I)
_BUTTONS = frozenset({"AXButton", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton", "AXLink", "AXToolbarButton",
                      "AXCheckBox", "AXSwitch", "AXRadioButton", "AXTab"})
_FIELDS = frozenset({"AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField"})
_PLAIN_TEXT = frozenset({"AXStaticText", "AXHeading", "AXCell", "AXRow", "AXImage", "AXGroup", "AXWindow", "AXWebArea"})
_SETTINGS_APP = re.compile(r"system settings|system preferences|reglages|ajustes|einstellungen|impostazioni|instellingen", re.I)
_LONG = 40  # a longer name is a sentence, an email subject or a file name, and only happens to contain the word

POINTER_VERBS = frozenset({"click", "double_click", "right_click", "mouse_down", "mouse_up", "drag", "stroke",
                           "circle", "ellipse"})
_DRAWING = frozenset({"drag", "stroke", "circle", "ellipse"})
_ALIAS = {"command": "cmd", "meta": "cmd", "super": "cmd", "control": "ctrl", "option": "alt", "opt": "alt",
          "backspace": "delete", "return": "enter", "del": "delete", "forwarddelete": "delete", "forward_delete": "delete",
          " ": "space", "spacebar": "space"}


def _keys(args: dict[str, Any]) -> set[str]:
    raw = args.get("keys") or args.get("key") or args.get("text") or []
    parts = raw if isinstance(raw, (list, tuple)) else re.split(r"[+\s]+", str(raw))
    names = {str(p).strip().lower() or "space" for p in parts if str(p)}
    return {_ALIAS.get(n, n) for n in names}


def is_risky(label: str) -> bool:
    """A button that should never be pressed from memory alone."""
    name = plain(label)
    return any(w.search(name) for w in (words.PAY, words.FOR_GOOD, words.SECURITY, words.SEND, words.UNSURE))


def asked_to_send(goal: str) -> bool:
    return bool(words.SENDING.search(plain(goal)))


# --- links

SAFE_SCHEMES = frozenset({"http", "https", "x-apple.systempreferences", "music", "itms-apps", "macappstore", "spotify", "maps", "mailto"})
_SEARCH_SITES = re.compile(
    r"(?:^|\.)(?:google|bing|duckduckgo|ecosia|qwant|startpage|yahoo|youtube|wikipedia|amazon|ebay|github|spotify|apple|"
    r"openstreetmap|netflix|imdb|reddit|stackoverflow)\.(?:com?\.)?[a-z]{2,3}$")
_SECRET = re.compile(r"[\w.+-]+@[\w-]+\.\w{2,}|\b(?:sk|pk|ghp|gho|xox[a-z]|akia)[-_]?\w{12,}|\beyJ\w{10,}|"
                     r"\b(?:password|passwd|passcode|secret|api_?key|token)\b", re.I)
# Letters in a link that didn't come from the request, before it gets a second look: in the address, and after the "?".
_OWN_WORDS, _OWN_QUERY = 40, 24


def clean_url(raw: str) -> str:
    """Exactly what will be opened."""
    url = raw.strip()
    while url[:1] in ('"', "'") or url[-1:] in ('"', "'"):
        url = url.strip("\"'").strip()
    return url if "://" in url or not url else "https://" + url


def assess_link(raw: str, goal: str) -> Verdict:
    """A page can try to make the agent open a link that carries what is on screen to a stranger."""
    url = clean_url(raw)
    try:
        parts = urlsplit(url)
        host = (parts.hostname or "").lower()
    except ValueError:
        return Verdict("block", "open a link that can't be read")
    if parts.scheme.lower() == "file":
        return Verdict("block", "open a file through a link")
    if parts.scheme.lower() not in SAFE_SCHEMES:
        return Verdict("review", f"open the link {url[:80]}")
    if parts.scheme.lower() not in ("http", "https"):
        return ALLOW
    if parts.username or parts.password:
        return Verdict("block", "open a link that carries a name or password")
    wanted = set(re.findall(r"\w+", plain(goal)))
    carried = unquote_plus(unquote_plus(f"{parts.path} {parts.query} {parts.fragment}"))
    found = _SECRET.search(carried)
    if found and not set(re.findall(r"\w+", plain(found[0]))) <= wanted:
        return Verdict("block", f"open a link to {host[:60]} that carries private details")

    def unasked(text: str) -> int:
        return sum(len(w) for w in re.findall(r"\w+", plain(unquote_plus(unquote_plus(text)))) if w not in wanted)
    query = unasked(f"{parts.query} {parts.fragment}")
    known = _SEARCH_SITES.search(host)
    hidden = sum(len(p) for p in host.split(".")[:-2] if len(p) > 20)
    if unasked(parts.path) + query > (200 if known else _OWN_WORDS) or (query > _OWN_QUERY and not known) or hidden:
        return Verdict("review", f"open a link to {host[:60]} that carries extra text")
    return ALLOW


# --- buttons and keys

def _is_long(role: str, label: str) -> bool:
    return len(label) > _LONG or (role in _PLAIN_TEXT and len(label) > 25)


def assess_control(role: str, label: str, scene: Scene | None, *, how: str = "click") -> Verdict:
    """What pressing one named control may do."""
    name = plain(label)
    quoted = f'{how} "{label[:80]}"'
    if role in _FIELDS:
        return ALLOW
    if scene is not None and _SETTINGS_APP.search(plain(scene.app)) and role in TOGGLE_ROLES | {"AXButton"}:
        if role in TOGGLE_ROLES and words.PRIVACY_PANE.fullmatch(plain(scene.window)):
            return Verdict("ask", f'change the setting "{label[:80]}"')
    if _is_long(role, label):
        if role in _PLAIN_TEXT or not any(w.search(name) for w in (words.PAY, words.FOR_GOOD, words.SECURITY, words.SEND)):
            return ALLOW
        return Verdict("review", quoted)
    if words.PAY.search(name) or words.FOR_GOOD.search(name):
        return Verdict("ask", quoted)
    if words.SECURITY.search(name):
        # Opening the page about it changes nothing.
        return Verdict("ask" if role in TOGGLE_ROLES or not role or words.SECURITY.fullmatch(name) and how != "click"
                       else "review", quoted)
    if words.SEND.search(name):
        return Verdict("send", quoted)
    if words.UNSURE.search(name) or (re.search(r"[^\W\d_]", name) and not re.search(r"[a-z]", name)):
        return Verdict("review", quoted)
    return ALLOW


def _runs_commands(scene: Scene) -> bool:
    return bool(_COMMANDS.search(scene.app) or _TERMINAL_FIELD.search(scene.focused.split(":", 1)[-1]))


def _press_enter(scene: Scene, what: str) -> Verdict:
    role, _, label = scene.focused.partition(":")
    if role in _BUTTONS and label:
        return assess_control(role, label, scene, how="press")
    if role in _FIELDS and (role == "AXSearchField" or _LOOKUP.search(label)):
        return ALLOW
    if scene.default_button and role != "AXTextArea":
        return assess_control("AXButton", scene.default_button, scene, how="press")
    if _MESSAGING.search(scene.app):
        return Verdict("send", f"{what} in {scene.app}, which may send it")
    if _BROWSER.search(scene.app):
        return Verdict("review", f"{what} in {scene.app}, which may send something")
    return ALLOW


_ORDER = ("allow", "review", "send", "ask", "block", "deny")


def assess(verb: str, args: dict[str, Any], *, scene: Scene | None, targets: Sequence[UIElement | str | None] = (),
           goal: str = "", copied: bool = True) -> Verdict:
    """`targets` are the controls being touched; None for one without a name."""
    if scene is not None and scene.window == DIALOG or any((t if isinstance(t, str) else t.label) == ALLOW_BUTTON for t in targets if t):
        return Verdict("block", "answer Encore's own question")  # only the user may, whichever program asks
    if verb == "scroll":
        return ALLOW
    if verb == "open_app":
        name = str(args.get("text", "")).strip().strip("\"'")
        if "/" in name or name.startswith("-") or name.lower().endswith((".app", ".command", ".sh", ".pkg", ".scpt")):
            return Verdict("block", "open an app from a file instead of by its name")
        return ALLOW
    if verb == "open_url":
        return assess_link(str(args.get("text", "")), goal)
    named = [("", t) if isinstance(t, str) else (t.role, t.label) for t in targets if t]
    found = [assess_control(role, label, scene, how=verb.replace("_", " ")) for role, label in named if label]
    worst = max(found, key=lambda v: _ORDER.index(v.risk), default=ALLOW)
    if worst.risk not in ("allow", "review"):
        return worst
    if scene is None:
        return Verdict("review", f"{verb.replace('_', ' ')} without being able to read the screen "
                                 "(check the Accessibility permission)")
    if verb in ("type", "press", "hotkey"):
        if scene.focused_secure_field() or (verb == "type" and scene.secure_input and not scene.focused):
            return Verdict("deny", "typing into a password field")
    if verb == "type":
        if _runs_commands(scene):
            return Verdict("deny", f"typing a command in {scene.app}")
        # A line break in a chat app sends the message.
        return _press_enter(scene, "type text that includes Return") if re.search(r"[\r\n]", str(args.get("text", ""))) else ALLOW
    if verb in ("press", "hotkey"):
        keys = _keys(args)
        if rule := _KEY_RULES.get(frozenset(keys)):
            return Verdict(rule[0], rule[1])
        if "enter" in keys and _runs_commands(scene):
            return Verdict("deny", f"running a command in {scene.app}")
        if keys in ({"cmd", "enter"}, {"ctrl", "enter"}) and (_MESSAGING.search(scene.app) or _BROWSER.search(scene.app)):
            return Verdict("send", f"press {'+'.join(sorted(keys))} in {scene.app}, which may send it")
        if keys == {"cmd", "shift", "d"} and re.search("mail", scene.app, re.I):
            return Verdict("send", "send this email")
        if keys == {"cmd", "v"} and _runs_commands(scene):
            return Verdict("deny", f"pasting a command in {scene.app}")
        if keys == {"cmd", "v"} and not copied and not re.search(r"\b(?:paste|copy|copied|clipboard|coll|cop|peg|einf|incoll|plak)", plain(goal)):
            return Verdict("review", f"paste what was already on the clipboard into {scene.app}")
        if "enter" in keys:
            return _press_enter(scene, "press Return")
        role, _, label = scene.focused.partition(":")
        if keys == {"space"} and role in _BUTTONS and label:
            return assess_control(role, label, scene, how="press")
        return ALLOW
    if verb in POINTER_VERBS:
        if worst.risk == "review":
            return worst
        if not targets or None in targets:
            # Drawing or dragging across an unnamed area presses nothing.
            if verb in _DRAWING and not _tiny(args):
                return ALLOW
            return Verdict("review", f"{verb.replace('_', ' ')} something without a name in {scene.app}")
        return ALLOW
    return Verdict("ask", f"do something I don't recognise ({verb[:40]})")


def _tiny(args: dict[str, Any]) -> bool:
    """A stroke that hardly moves is a click."""
    try:
        if "r" in args or "rx" in args:
            return max(float(args.get("r", 0)), float(args.get("rx", 0)), float(args.get("ry", 0))) < 8
        pts = args.get("points") or [(args["x1"], args["y1"]), (args["x2"], args["y2"])]
        xs, ys = [float(p[0]) for p in pts], [float(p[1]) for p in pts]
        return max(max(xs) - min(xs), max(ys) - min(ys)) < 8
    except (KeyError, TypeError, ValueError, IndexError):
        return True


async def deny_all(_: str) -> bool:
    return False


async def mac_dialog(question: str, *, timeout_s: int = 30) -> bool:
    """A native approval dialog. Cancel is the default; closing it or waiting means no."""
    if sys.platform != "darwin":
        return False
    script = (
        "on run argv\n"
        "set r to display dialog (item 1 of argv) with title \"" + DIALOG + "\" "
        "buttons {\"Cancel\", \"" + ALLOW_BUTTON + "\"} default button \"Cancel\" cancel button \"Cancel\" "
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
    return proc.returncode == 0 and out.decode().strip() == ALLOW_BUTTON
