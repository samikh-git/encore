"""One round of Pick mode: from opening the panel to a request, a place number at a time.

suggestions -> (group) -> ... -> "Do this?" -> the request runs
     | Neither
which app -> what to do there
     | Neither
letters -> what begins with them, or the letters as they are

Nothing runs before "Do it". The picker only hands over a text; it can't click or type.
"""
from __future__ import annotations

import asyncio
import itertools
import random
import time
import uuid
from dataclasses import dataclass, field, replace
from typing import Any, Awaitable, Callable, Sequence

from ..elements import ElementSource, Scene, norm
from .moments import just_before, likely, similar
from .suggest import (LETTERS, PLACES, Candidate, Option, Past, arrange, ask_model, begins, combine, control_names, habits, letter_name,
                      pair, same_key, usable)

NONE = PLACES + 1
NONE_LABEL = "Neither"
APPS = 3 * PLACES       # as many are offered before spelling
_ids = itertools.count(1)  # never the same twice, not even in the next round
LETTER_WAIT_S = 5.0  # spelling should keep moving


@dataclass
class Screen:
    kind: str                      # suggest, apps, letters, confirm
    title: str
    options: list[Option]
    none: str = NONE_LABEL         # what the last place says; "" when it does nothing
    left: list[Candidate] = field(default_factory=list)   # didn't fit; shown after "Neither"
    apps: list[str] = field(default_factory=list)         # the same for apps
    app: str = ""                  # suggestions for this app only
    letters: str = LETTERS         # those still to choose from
    id: int = 0


class Picker:
    def __init__(self, *, llm: Any, elements: ElementSource, past: Callable[[], Sequence[Past]], notes: Callable[[], list[str]],
                 skills: Callable[[], list[str]], open_apps: Callable[[], list[str]], installed_apps: Callable[[], list[str]],
                 log: Callable[..., None], emit: Callable[..., Awaitable[None]], run: Callable[[str], Awaitable[None]]) -> None:
        self.llm, self.elements = llm, elements
        self._read_past, self._notes, self._skills = past, notes, skills
        self._open_apps, self._installed_apps = open_apps, installed_apps
        self._log, self._emit, self._run = log, emit, run
        self.round = uuid.uuid4().hex[:12]
        self.screen: Screen | None = None
        self.closed = False
        self.picks = 0
        self.typed = ""
        self._t0 = self._shown_at = time.monotonic()
        self._sides = random.Random()        # which of two goes on top
        self._back: Screen | None = None     # where "Back" on the last screen leads
        self._first: Screen | None = None
        self._rejected: list[str] = []
        self._not_spelled: list[str] = []    # turned down while spelling
        self._scene: Scene | None = None
        self._past: Sequence[Past] = ()
        self._pool: dict[tuple[str, ...], Candidate] = {}   # everything thought of so far
        self._ahead: dict[tuple[str, str], asyncio.Task[list[Candidate]]] = {}
        self._work: asyncio.Task[None] | None = None

    @property
    def app(self) -> str:
        return self._scene.app if self._scene else ""

    # --- from outside: open, pick, close

    def open(self) -> None:
        self._start(self._opening())

    def pick(self, place: int, screen: int, by: str = "hand") -> bool:
        """Ignored unless it answers the screen that is showing, so a late or double pick can't hit the next one."""
        now = self.screen
        if self.closed or now is None or now.id != screen or (self._work is not None and not self._work.done()):
            return False
        if place == NONE:
            if not now.none:
                return False
            chosen = None
        elif 1 <= place <= len(now.options):
            chosen = now.options[place - 1]
        else:
            return False
        self.picks += 1
        self._log("pick", round=self.round, screen=now.id, place=place, label=chosen.label if chosen else now.none, by=by,
                  seconds=round(time.monotonic() - self._shown_at, 2))
        self._start(self._none(now) if chosen is None else self._chosen(now, chosen))
        return True

    async def close(self, reason: str = "closed") -> None:
        if self.closed:
            return
        self._end()
        self._log("pick_closed", round=self.round, reason=reason, picks=self.picks)
        await self._emit("pick.closed", reason=reason)

    async def settled(self) -> None:
        """Waits until the last pick has been worked out."""
        while self._work is not None and not self._work.done():
            await asyncio.gather(self._work, return_exceptions=True)

    # --- inside

    def _start(self, work: Any) -> None:
        async def safely() -> None:
            try:
                await work
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                print(f"[PICK] {type(exc).__name__}: {exc}", flush=True)
                await self.close("error")
        self._work = asyncio.create_task(safely())

    def _end(self) -> None:
        self.closed = True
        me = asyncio.current_task()
        for t in (self._work, *self._ahead.values()):
            if t is not None and t is not me and not t.done():
                t.cancel()

    async def _show(self, screen: Screen) -> None:
        if self.closed:
            return
        screen.id = next(_ids)
        self.screen, self._shown_at = screen, time.monotonic()
        self._log("pick_screen", round=self.round, screen=screen.id, view=screen.kind, app=self.app,
                  shown=[[c.text for c in o.items] or [o.label] for o in screen.options],
                  # How likely each one was, and how much of that came from the past. Needed to compare other ways of choosing later.
                  **({"p": [[round(c.p, 3) for c in o.items] for o in screen.options],
                      "habit": [[round(c.habit, 3) for c in o.items] for o in screen.options]} if screen.kind == "suggest" else {}))
        await self._emit("pick.screen", screen=screen.id, view=screen.kind, title=screen.title, none=screen.none, typed=self.typed,
                         options=[{"label": o.label, "detail": o.detail, "group": len(o.items) > 1} for o in screen.options])

    async def _busy(self, text: str) -> None:
        await self._emit("pick.busy", text=text)

    async def _opening(self) -> None:
        await self._busy("Looking at what you could ask")
        self._scene, self._past = await asyncio.gather(asyncio.to_thread(self.elements.snapshot), asyncio.to_thread(self._read_past))
        self._log("pick_open", round=self.round, app=self.app)
        self._first = await self._suggestions(await self._ask(), likely(self._past, self.app))
        await self._show(self._first)

    # What to ask the model, now or ahead of time

    async def _ask(self, app: str = "", typed: str = "", timeout_s: float | None = None) -> list[Candidate]:
        facts = {
            "app_in_front": self.app,
            "controls": control_names(self._scene) if not app or norm(app) == norm(self.app) else [],
            "in_focus": (self._scene.focused.split(":", 1)[0] if self._scene else ""),
            "just_before": [{"asked": p.text, **({} if p.worked is None else {"worked": p.worked})} for p in just_before(self._past)],
            "similar_moments": similar(self._past, app or self.app),
            "recent_requests": [p.text for p in self._past[-5:]],
            "knows_how_to": self._skills()[:15],
            "notes": self._notes()[:30],
            "local_time": time.strftime("%A %H:%M"),
            "only_in_app": app, "typed": typed, "not_wanted": self._rejected[-30:],
        }
        found = await ask_model(self.llm, facts, tell=lambda goal: goal and self._log("pick_goal", round=self.round, app=app or self.app, text=goal),
                                **({"timeout_s": timeout_s} if timeout_s else {}))
        for c in found:
            self._pool.setdefault(same_key(c.text), c)
        return found

    def _prepare(self, app: str = "", typed: str = "") -> None:
        """The next screen, worked out while the user is still reading this one."""
        if (app, typed) not in self._ahead:
            self._ahead[(app, typed)] = asyncio.create_task(self._ask(app, typed, LETTER_WAIT_S if typed else None))

    async def _prepared(self, app: str = "", typed: str = "") -> list[Candidate]:
        self._prepare(app, typed)
        return await self._ahead[(app, typed)]

    # Screens

    async def _suggestions(self, model: list[Candidate], habit: tuple[dict[str, float], float], app: str = "") -> Screen:
        cands = combine(model, *habit, rejected=self._rejected)
        for c in cands:
            self._pool.setdefault(same_key(c.text), c)
        if not cands:
            return await self._apps() if not app else self._letters()
        return self._lay_out(cands, app or self.app or "What next?", app)

    def _lay_out(self, cands: list[Candidate], title: str, app: str = "", grouped: bool = False) -> Screen:
        total = sum(c.p for c in cands)
        even = [replace(c, p=c.p / total, habit=c.habit / total) if total else replace(c, p=1 / len(cands)) for c in cands]
        # First the two likeliest themselves. After a "Neither", groups find the rest in fewer picks.
        options, left = arrange(even) if grouped else pair(even)
        # By chance, so that a liking for the top one isn't mistaken for a liking for what is there.
        self._sides.shuffle(options)
        return Screen("suggest", title, options, left=left, app=app)

    async def _apps(self) -> Screen:
        running, installed = await asyncio.gather(asyncio.to_thread(self._open_apps), asyncio.to_thread(self._installed_apps))
        used = [p.app for p in reversed(self._past) if p.app]
        unique: dict[str, str] = {}
        for n in (*running, *used, *installed):
            unique.setdefault(norm(n), n)
        names = [n for n in unique.values() if n]
        # The first suggestions were already about the app in front.
        names.sort(key=lambda n: norm(n) == norm(self.app))
        for n in names:
            self._pool.setdefault(same_key(f"Open {n}"), Candidate(f"Open {n}", "Open", 0.01))
        return self._app_pair(names[:APPS])

    def _app_pair(self, names: list[str]) -> Screen:
        if not names:
            return self._letters()
        for n in names[:PLACES]:
            self._prepare(app=n)
        return Screen("apps", "In which app?", [Option(n) for n in names[:PLACES]], apps=names[PLACES:])

    def _letters(self, letters: str = LETTERS) -> Screen:
        parts = self._parts(letters)
        def name(part: str) -> str:
            return letter_name(part) if len(part) == 1 else f"{letter_name(part[0])} to {letter_name(part[-1])}"
        none = "Back" if len(letters) < len(LETTERS) else "Delete last letter" if self.typed else "Start over"
        for part in parts:
            if len(part) == 1:
                self._prepare(typed=self.typed + part)
        return Screen("letters", "Next letter" if self.typed else "How does it begin?", [Option(name(p)) for p in parts], none, letters=letters)

    @staticmethod
    def _parts(letters: str) -> list[str]:
        size = -(-len(letters) // PLACES)
        return [letters[i:i + size] for i in range(0, len(letters), size)]

    async def _matches(self) -> Screen:
        """What begins with the letters so far. The letters themselves are always one of the choices, so anything can be reached."""
        model = await self._prepared(typed=self.typed)
        # Not `_rejected`: a request inside a group was turned down without being seen.
        no = {same_key(r) for r in self._not_spelled}
        found = {same_key(c.text): c for c in [*model, *self._pool.values()] if begins(c.text, self.typed)}
        for text in habits(self._past, self.app):
            if begins(text, self.typed):
                found.setdefault(same_key(text), Candidate(text))
        cands = [c for k, c in found.items() if k not in no and k != same_key(self.typed)]
        as_typed = [Option(self.typed.strip(), [Candidate(self.typed.strip())], "Just what you spelled")] if usable(self.typed.strip()) else []
        options = [Option(c.text, [c]) for c in cands[:PLACES - len(as_typed)]] + as_typed
        if not options:
            return self._letters()
        return Screen("suggest", "Is it one of these?", options, "Keep spelling")

    # Picks

    async def _chosen(self, now: Screen, option: Option) -> None:
        if now.kind == "confirm":
            if option is now.options[0]:
                return await self._do(option.items[0].text)
            self._log("pick_back", round=self.round)
            assert self._back is not None
            return await self._show(self._back)
        if now.kind == "apps":
            await self._busy(f"Looking at what you could do in {option.label}")
            habit = {p.text: 0.0 for p in self._past if norm(p.app) == norm(option.label)}
            by_now, share = likely(self._past, option.label)
            habit = {t: s for t, s in by_now.items() if t in habit}
            model = await self._prepared(app=option.label)
            just_open = Candidate(f"Open {option.label}", "Open", max((c.p for c in model), default=1.0))
            if norm(option.label) != norm(self.app) and same_key(just_open.text) not in {same_key(c.text) for c in model}:
                model = [just_open, *model]
            return await self._show(await self._suggestions(model, (habit, share), option.label))
        if now.kind == "letters":
            part = self._parts(now.letters)[now.options.index(option)]
            if len(part) > 1:
                return await self._show(self._letters(part))
            self.typed += part
            if self.typed.strip():
                await self._busy(f"Looking for “{self.typed.strip()}”")
                return await self._show(await self._matches())
            self.typed = ""
            return await self._show(self._letters())
        if len(option.items) > 1:
            screen = self._lay_out(option.items, option.label, now.app)
            # The other groups come next, in case this was the wrong one.
            screen.left += [c for o in now.options if o is not option and len(o.items) > 1 for c in o.items] + now.left
            return await self._show(screen)
        self._back = now
        text = option.items[0].text
        await self._show(Screen("confirm", text, [Option("Do it", [Candidate(text)]), Option("Back")], ""))

    async def _none(self, now: Screen) -> None:
        if now.kind == "letters":
            if len(now.letters) < len(LETTERS):
                return await self._show(self._letters())
            if self.typed:
                self.typed = self.typed[:-1]
                return await self._show(self._letters())
            self._not_spelled.clear()
            self._rejected.clear()  # starting over means a "none" may have been a mistake
            assert self._first is not None
            return await self._show(self._first if self._first.kind == "suggest" else await self._apps())
        if now.kind == "apps":
            return await self._show(self._app_pair(now.apps))
        shown = [c.text for o in now.options for c in o.items]
        if now.none != NONE_LABEL:  # "Keep spelling"
            self._not_spelled += shown
            return await self._show(self._letters())
        self._rejected += shown
        if now.left:
            return await self._show(self._lay_out(now.left, now.title, now.app, grouped=True))
        if now.app:
            return await self._show(self._letters())
        await self._show(await self._apps())

    async def _do(self, text: str) -> None:
        self._end()
        self._log("pick_done", round=self.round, text=text, app=self.app, picks=self.picks, seconds=round(time.monotonic() - self._t0, 1))
        await self._emit("pick.closed", reason="done")
        await self._run(text)
