"""Turns one finished, verified task into a skill, or refuses when it can't do so safely."""
from __future__ import annotations

import re
from typing import Sequence

from .elements import STABLE_ROLES, TOGGLE_ROLES, Scene, best_match, norm
from .guard import Recorded
from .safety import is_risky
from .skill import Anchor, Evidence, Skill, Step, blank, clean_request, fill

_CLICKS = {"click", "double_click", "right_click"}
_REPLAYABLE = _CLICKS | {"open_app", "open_url", "type", "press", "hotkey", "scroll"}


def drop_detours(log: list[Recorded], end: Scene | None) -> list[Recorded]:
    """Remove trips to a wrong page and back.

    An unchanged screen does not prove nothing happened: a chat box is empty before typing and after
    sending. So a trip is only cut when it is pure navigation and every step in it was visible.
    """
    def sig(scene: Scene | None) -> tuple | None:
        return scene.signature() if scene and scene.depth_read >= 99 else None  # half-read screens prove nothing

    sigs = [sig(r.before) for r in log] + [sig(end)]

    def is_trip(i: int, j: int) -> bool:
        return (None not in sigs[i:j + 1] and sigs[i] == sigs[j]
                and all(sigs[k] != sigs[k + 1] for k in range(i, j))
                and all(_navigates(r) for r in log[i:j]))

    out: list[Recorded] = []
    i = 0
    while i < len(log):
        j = next((j for j in range(len(log), i + 1, -1) if is_trip(i, j)), None)
        if j is not None:
            i = j
            continue
        out.append(log[i])
        i += 1
    return out


def drop_repeats(log: list[Recorded], end: Scene | None) -> list[Recorded]:
    """Remove a second click on the same item when it changed nothing on screen."""
    def shown(scene: Scene | None):
        return (scene.app, {(e.role, norm(e.label), e.value) for e in scene.elements}) if scene else None

    out: list[Recorded] = []
    for i, r in enumerate(log):
        after = log[i + 1].before if i + 1 < len(log) else end
        last = out[-1] if out else None
        if (last is not None and r.cmd.verb == last.cmd.verb == "click" and _navigates(r) and last.target is not None
                and (r.target.role, r.target.label, r.target.path) == (last.target.role, last.target.label, last.target.path)
                and shown(r.before) is not None and shown(r.before) == shown(after)):
            continue
        out.append(r)
    return out


def _navigates(r: Recorded) -> bool:
    if r.cmd.verb in ("open_app", "scroll"):
        return True
    return (r.cmd.verb in _CLICKS and r.target is not None and r.target.role not in TOGGLE_ROLES
            and not is_risky(r.target.label))


def _in_request(value: str, request: str) -> bool:
    return bool(value) and re.search(rf"(?<!\w){re.escape(value)}(?!\w)", request, re.IGNORECASE) is not None


def find_slots(request: str, log: list[Recorded], known: dict[str, str]) -> dict[str, str]:
    """Words of the request that ended up typed, or named the item clicked."""
    values: list[str] = list(known.values())
    for r in log:
        if r.cmd.verb == "type":
            value = str(r.cmd.args.get("text", "")).strip()
        elif r.target is not None and r.target.role not in STABLE_ROLES:
            value = r.target.label.strip()
        else:
            continue
        if _in_request(value, request) and value.casefold() not in {v.casefold() for v in values}:
            values.append(value)
    slots = {chr(ord("a") + i): v for i, v in enumerate(values[:5])}
    # Too few fixed words left ("open {a}") would match unrelated requests.
    if slots and len(re.findall(r"\w+", re.sub(r"\{\w\}", " ", blank(request, slots)))) < 2:
        return {}
    return slots


# Words that say what kind of request it is, not which thing it is about.
_FILLER = frozenset("""a an the my me i to in on at of for from with and it its this that is show open play turn off make
create add new go find get see view list launch start switch bring up put set take look search type write says saying say
called named app application please now again first""".split())


def _words(text: str) -> set[str]:
    return set(re.findall(r"[^\W_]+", text.casefold()))


def learn(request: str, log: list[Recorded], end: Scene | None, *, seconds: float = 0.0,
          prefix: Sequence[Step] = (), slots: dict[str, str] | None = None) -> Skill | None:
    """`prefix` and `slots`: steps an earlier version of the skill already got right in this run."""
    if end is None or any(r.before is None and r.cmd.verb not in ("open_app", "open_url") for r in log):
        return None  # without named controls a replay would be blind
    request = clean_request(request)
    if "{" in request:
        return None  # would be mistaken for a blank
    log = drop_repeats(drop_detours([r for r in log if r.cmd.verb in _REPLAYABLE or r.cmd.verb == "drag"], end), end)
    slots = find_slots(request, log, slots or {})
    steps: list[Step] = list(prefix)
    complete = True
    for i, r in enumerate(log):
        step = _step(r, log[i + 1].before if i + 1 < len(log) else end, request, slots)
        if step is None:
            complete = False  # leave the rest to the live model
            break
        if step.verb == "open_app" and steps and (steps[-1].verb, steps[-1].args) == ("open_app", step.args):
            continue
        steps.append(step)
    if not steps:
        return None
    skill = Skill(request=blank(request, slots), steps=steps, end_app=end.app, complete=complete,
                  first_run_s=round(seconds, 2))
    if skill.match(request) is None:
        return None
    if complete:
        skill.evidence = _evidence(request, log[-1].before if log else None, end, slots)
        if not skill.evidence and log:  # the last step changed nothing visible, so compare with the start
            skill.evidence = _evidence(request, log[0].before, end, slots)
        said = {w for e in skill.evidence for w in _words(e.label)} | {w for v in slots.values() for w in _words(v)}
        for s in steps:
            said |= _words(s.app) | _words(str(s.args.get("text", ""))) | (_words(s.anchor.label) if s.anchor else set())
        # "Play Severance" learned while its page was already open would play whatever is open next time.
        skill.complete = not (_words(request) - _FILLER - said)
    return skill


def _step(r: Recorded, after: Scene | None, request: str, slots: dict[str, str]) -> Step | None:
    """The step in a form that can be repeated, or None if it only made sense this once."""
    verb, args = r.cmd.verb, r.cmd.args
    step = Step(verb=verb, app=r.before.app if r.before else "")
    if verb in _CLICKS:
        t = r.target
        if t is None or not (t.path or t in r.before.elements):
            return None  # unnamed spot, or a menu that is closed by now
        label = blank(t.label, slots)
        if t.role not in STABLE_ROLES and label == t.label and not _in_request(label, request):
            return None  # today's content ("newest email"), not a fixed control
        if re.search(r"\d", label) and not _in_request(label, request):
            return None  # "1h 5m" or "3 unread": a button named after what it holds right now
        step.anchor = Anchor(t.role, label, *(round(v, 4) for v in t.center), t.path)
        if "button" in args:
            step.args["button"] = args["button"]
        if t.role in TOGGLE_ROLES:
            twin = best_match(after.elements, t.role, t.label, t.center, t.path) if after else None
            if twin is None or not twin.value:
                return None  # replaying blind could switch it the wrong way
            step.end_value = twin.value
    elif verb == "type":
        text = str(args.get("text", ""))
        if not _in_request(text.strip(), request):
            return None  # words the model wrote for this occasion
        step.args["text"] = blank(text, slots)
        if fill(step.args["text"], slots) != text:
            return None
    elif verb == "drag":
        return None
    elif verb == "scroll":
        step.args = {"dx": args.get("dx", 0), "dy": args.get("dy", 0)}
    else:
        step.args = dict(args)
    return step


def _evidence(request: str, before: Scene | None, end: Scene, slots: dict[str, str]) -> list[Evidence]:
    """What the finished screen shows that the screen before the last step didn't."""
    # Below the levels read completely, "new" may only mean "not reached last time".
    deepest = min(before.depth_read if before else 0, end.depth_read)
    old = {(e.role, norm(e.label), e.path) for e in before.elements} if before else set()
    asked = _words(request) - _FILLER
    out: list[Evidence] = []
    for e in end.elements:
        if (e.role, norm(e.label), e.path) in old or len(e.path) > deepest:
            continue
        label = blank(e.label, slots)
        # A window or heading that names what was asked for is the best proof there is.
        must = "{" in label or (e.role not in STABLE_ROLES and bool(_words(e.label) & asked)
                                and _words(e.label) <= _words(request))
        if (must or e.role in STABLE_ROLES) and all((x.role, x.label) != (e.role, label) for x in out):
            out.append(Evidence(e.role, label, must))
    return sorted(out, key=lambda x: not x.must)[:6]
