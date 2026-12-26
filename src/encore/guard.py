"""The one door every action goes through: check it, clear it, run it, note it down."""
from __future__ import annotations

import asyncio
import time
import weakref
from collections import Counter
from dataclasses import dataclass
from typing import Any, Awaitable, Callable

from skydive_agent.actions.executor import DryRunExecutor
from skydive_agent.types import ActionCommand, ActionResult, ScreenFrame

from .elements import ElementSource, NullElementSource, Scene, UIElement, norm
from . import privacy, safety
from .review import Opinion, Reviewer
from .safety import POINTER_VERBS, Approver, Verdict, assess

DECLINED = "declined"
# Nothing happens on the computer for these.
PASSIVE = {"say", "done", "noop", "escalate", "wait", "move", "pen", "marker", "label", "caption", "clear"}
KEYS = {"type", "press", "hotkey"}
OPEN_WAIT_S = 5.0
BACK_WAIT_S = 8.0  # how long to wait for the user to come back to the app Encore is working in
_LOG_LIMIT = 200
_MAX_POINTS = 12  # of a drawn line, spread evenly
NOTICE_S = 3.0
CLICKS = {"click", "double_click", "right_click", "triple_click", "tap"}
SAME_SPOT = 12       # clicks on one spot in a single answer of the model, which it wrote without looking in between
SAME_SPOT_TASK = 40  # ... and in a whole task
_SLOW_S = 0.25  # a check that took longer than this may have been overtaken by the screen
_locks: "weakref.WeakKeyDictionary[asyncio.AbstractEventLoop, asyncio.Lock]" = weakref.WeakKeyDictionary()


def _one_at_a_time() -> asyncio.Lock:
    """Shared by every session, so nothing else can click while a question is open."""
    return _locks.setdefault(asyncio.get_running_loop(), asyncio.Lock())


@dataclass
class Recorded:
    cmd: ActionCommand
    before: Scene | None
    target: UIElement | None
    at: float


class GuardedExecutor:
    def __init__(
        self,
        inner: Any,
        *,
        elements: ElementSource | None = None,
        approve: Approver | None = None,
        reviewer: Reviewer | None = None,
        announce: Callable[[str, float], Awaitable[None]] | None = None,
        look: Callable[[], ScreenFrame | None] | None = None,
        goal: Callable[[], str | None] = lambda: "",
        coord_space: Callable[[], str] = lambda: "pixel",
        on_declined: Callable[[str], None] = lambda reason: None,
        on_action: Callable[[Recorded], Awaitable[None]] | None = None,
    ) -> None:
        self.inner = inner
        self.elements = elements or NullElementSource()
        self.approve = approve
        self.reviewer = reviewer
        self.announce = announce  # shows "about to send" with a way to stop it; without one, the user is asked
        self.notice_s = NOTICE_S
        self.leave_to_user: Callable[[str], Awaitable[None]] | None = None  # says which step Encore never does itself
        self._look = look
        self._goal, self._coord_space = goal, coord_space  # a goal of None means nobody asked for anything
        self._on_declined = on_declined
        self._on_action = on_action
        self.asked: Callable[[str, bool], None] = lambda reason, yes: None  # hears every question and its answer
        self.log: list[Recorded] = []
        # During a replay the steps are already known, so only what the safety check needs is read.
        self.replaying = False
        self.give_up: Callable[[str], Awaitable[None]] | None = None  # tells the user why a task was stopped
        self._spots: Counter[tuple[float, float]] = Counter()
        self._spots_task: Counter[tuple[float, float]] = Counter()
        self._looping = False
        # The app Encore is working in, and when that was last certain.
        self._home: tuple[int, str] | None = None
        self._sure_at = 0.0
        self.back_wait_s = BACK_WAIT_S
        self.touched: Callable[[float], bool] = lambda since: False  # did the user click or press a key since then?
        # Encore worded this request and the user only picked it, perhaps by mistake. So it is no permission to send or delete.
        self.picked: Callable[[], bool] = lambda: False

    @property
    def simulated(self) -> bool:
        """Read from the executor itself, so a wrong setting can't switch the checks off."""
        return isinstance(self.inner, DryRunExecutor) or getattr(self.inner, "simulated", False) is True

    def __getattr__(self, name: str) -> Any:
        if name == "inner":
            raise AttributeError(name)
        return getattr(self.inner, name)

    async def scene(self) -> Scene | None:
        return await asyncio.to_thread(self.elements.snapshot)

    async def front(self) -> Scene | None:
        return await asyncio.to_thread(self.elements.front)

    def _points(self, args: dict[str, Any], frame: ScreenFrame | None) -> list[tuple[float, float]]:
        """Every place this action touches, as fractions of the screen."""
        if self._coord_space() == "normalized":
            w = h = 1000.0
        elif frame is not None and frame.width and frame.height:
            w, h = float(frame.width), float(frame.height)
        else:
            return []
        raw = [(args[a], args[b]) for a, b in (("x", "y"), ("x1", "y1"), ("x2", "y2"), ("cx", "cy"))
               if a in args and b in args]
        path = args.get("points") or []
        raw += path if len(path) <= _MAX_POINTS else [path[round(i * (len(path) - 1) / (_MAX_POINTS - 1))] for i in range(_MAX_POINTS)]
        try:
            return [(float(p[0]) / w, float(p[1]) / h) for p in raw]
        except (TypeError, ValueError, IndexError):
            return []

    async def _target(self, scene: Scene | None, point: tuple[float, float]) -> UIElement | None:
        found = await asyncio.to_thread(self.elements.hit, *point)
        return found or (scene.at(*point) if scene else None)

    def new_task(self) -> None:
        self._spots_task.clear()
        self._home = None
        self.new_answer()

    def new_answer(self) -> None:
        """The model has seen the screen again."""
        self._spots.clear()
        self._looping = False

    async def _runaway(self, points: list[tuple[float, float]]) -> str:
        """A model can get stuck writing the same click over and over. Why this one is too many, or ""."""
        spot = (round(points[0][0], 2), round(points[0][1], 2))
        if self._spots_task[spot] >= SAME_SPOT_TASK:
            self._looping = True
            reason = f"clicked the same spot {SAME_SPOT_TASK} times"
            self._on_declined(reason)
            if self.give_up is not None:
                await self.give_up(f"I stopped: I had {reason} and was going round in circles.")
            return f"{DECLINED}: {reason}"
        if self._spots[spot] >= SAME_SPOT:
            self._looping = True
            return f"already clicked this spot {SAME_SPOT} times without looking; check what it did before going on"
        self._spots[spot] += 1
        self._spots_task[spot] += 1
        return ""

    async def _user_switched(self, points: list[tuple[float, float]]) -> str:
        """Keys go to whatever app is in front. If the user moved to another one, wait for them. Why not to go on, or ""."""
        front = await asyncio.to_thread(self.elements.keys_go_to)
        if front is None:
            return ""
        home, now = self._home, time.time()
        # Without a click or key from the user, Encore's own last step brought this app to the front.
        if home is None or front[1] == home[1] or not self.touched(self._sure_at):
            self._home, self._sure_at = front, now
            return ""
        if points:
            under = [await asyncio.to_thread(self.elements.app_at, *p) for p in points]
            if all(app is None or app[1] == home[1] for app in under):
                return ""  # a click on the app itself, or on the Dock, is how to get back to it
        self._looping = True  # what comes after it was meant for the same app
        if self.announce is not None:
            await self.announce(f"Waiting for you to go back to {home[1]}. Stop or Esc cancels.", self.back_wait_s)
        try:
            while time.time() - now < self.back_wait_s:
                await asyncio.sleep(0.1)
                front = await asyncio.to_thread(self.elements.keys_go_to) or front
                if front[1] == home[1]:
                    self._sure_at = time.time()
                    return f"not done: the user was in another app for a moment and is back in {home[1]}; look at the screen again"
        finally:
            if self.announce is not None:
                await self.announce("", 0.0)
        return (f"not done: the user switched to {front[1]}, and this was meant for {home[1]}. "
                f"To go on, first use open_app for the app it belongs in")

    async def execute(self, cmd: ActionCommand, frame: ScreenFrame | None) -> ActionResult:
        verb = cmd.verb.lower()
        if verb in PASSIVE or self.simulated:
            return await self.inner.execute(cmd, frame)
        async with _one_at_a_time():
            return await self._checked(verb, cmd, frame)

    async def _checked(self, verb: str, cmd: ActionCommand, frame: ScreenFrame | None) -> ActionResult:
        t0 = time.perf_counter()

        def refuse(error: str) -> ActionResult:
            return ActionResult(command=cmd, ok=False, error=error, elapsed_ms=(time.perf_counter() - t0) * 1000)

        goal = self._goal()
        if goal is None:
            return refuse("nobody asked for this. Without a request you may only speak, so tell the user instead")
        if self._looping:
            return refuse("skipped, because the step before it was stopped; look at the screen again")
        points = self._points(cmd.args, frame) if verb in POINTER_VERBS else []
        if verb not in ("open_app", "open_url") and (why := await self._user_switched(points)):
            return refuse(why)
        if verb in CLICKS and points and not self.replaying and (why := await self._runaway(points)):
            return refuse(why)
        if verb in KEYS and not self.replaying and not await self._opened_app_is_in_front():
            return refuse("the app that was just opened isn't in front yet; look at the screen again")
        before = await (self.front() if self.replaying else self.scene())
        if verb not in ("open_app", "open_url") and await self._private(before, points):
            return refuse("blocked: the user keeps this app or website private, so you can't see or use it. Don't look for "
                          "another way in. Tell the user this step is theirs")
        targets = [await self._target(before, p) for p in points]
        verdict = assess(verb, cmd.args, scene=before, targets=targets, goal=goal, copied=self._copied())
        if verdict.risk != "allow":
            t1 = time.perf_counter()
            verdict = await self._clear(verdict, verb, cmd, before, points, targets, goal, frame)
            if verdict.risk == "block":
                return refuse(f"blocked: {verdict.reason}. Find another way, or tell the user what you can't do")
            if verdict.risk != "allow":
                self._on_declined(verdict.reason)
                if verdict.risk == "deny" and self.leave_to_user is not None:
                    await self.leave_to_user(verdict.reason)
                return refuse(f"{DECLINED}: {verdict.reason}")
            approved = bool(verdict.reason)
            if (before is not None and verb != "open_url" and (approved or time.perf_counter() - t1 > _SLOW_S)
                    and not await self._unchanged(before, points, targets)):
                return refuse("the screen changed while this was being checked; look at it again")
        lands_in = await asyncio.to_thread(self.elements.app_at, *points[-1]) if points else None
        # The typing itself checks this before every character.
        self.inner.only_pid = self._home[0] if verb in KEYS and self._home else 0
        try:
            result = await self.inner.execute(cmd, frame)
        finally:
            self.inner.only_pid = 0
        if result.ok:
            if verb in ("open_app", "open_url"):
                self._home = None
            elif lands_in is not None and verb != "scroll":
                self._home, self._sure_at = lands_in, time.time()
            self.log.append(Recorded(cmd, before, targets[0] if targets else None, time.time()))
            del self.log[:-_LOG_LIMIT]
            if self._on_action is not None:
                await self._on_action(self.log[-1])
        return result

    async def _private(self, before: Scene | None, points: list[tuple[float, float]]) -> bool:
        """Would this land in an app the user keeps out of sight? Keys go to the front app, clicks to what is under them."""
        if not points:
            return before is not None and before.private
        for p in points:
            owner = await asyncio.to_thread(self.elements.app_at, *p)
            if await asyncio.to_thread(privacy.is_private, owner[0]) if owner else before is not None and before.private:
                return True
        return False

    async def _clear(self, verdict: Verdict, verb: str, cmd: ActionCommand, before: Scene | None, points: list,
                     targets: list[UIElement | None], goal: str, frame: ScreenFrame | None) -> Verdict:
        """Turns an open verdict into allow, block, declined or deny. Asks the user only when nothing else settles it."""
        if verdict.risk == "review":
            if self.reviewer is None:
                return Verdict("block", verdict.reason) if verb == "open_url" else await self._ask(verdict.reason, goal)
            return await self._settle(await self._opinion(verdict, verb, cmd, before, points, targets, goal, frame), verdict, verb, goal)
        if verdict.risk == "send":
            if self.picked() or self.announce is None or (self.reviewer is None and not safety.asked_to_send(goal)):
                return await self._ask(verdict.reason, goal)
            return await self._send(verdict, verb, cmd, before, points, targets, goal, frame)
        if verdict.risk == "ask":
            return await self._ask(verdict.reason, goal)
        return verdict

    async def _send(self, verdict: Verdict, verb: str, *facts: Any) -> Verdict:
        """Says what is about to go out and leaves time to stop it. The second check runs during that time."""
        goal = facts[-2]
        assert self.announce is not None
        end = time.monotonic() + self.notice_s
        await self.announce("About to send. Stop or Esc cancels.", self.notice_s)
        try:
            if self.reviewer is not None:
                opinion = await self._opinion(verdict, verb, *facts)
                if opinion.effect != "send" or not opinion.requested:
                    return await self._settle(opinion, verdict, verb, goal)
                if opinion.what:
                    await self.announce(f"{opinion.what[0].upper()}{opinion.what[1:]}. Stop or Esc cancels.", self.notice_s)
                    end = max(end, time.monotonic() + self.notice_s / 2)  # long enough to read the name
            await asyncio.sleep(max(0.0, end - time.monotonic()))  # stopping the task cancels this
            return safety.ALLOW
        finally:
            await self.announce("", 0.0)

    async def _opinion(self, verdict: Verdict, verb: str, cmd: ActionCommand, before: Scene | None, points: list,
                       targets: list[UIElement | None], goal: str, frame: ScreenFrame | None) -> Opinion:
        assert self.reviewer is not None
        app = before.app if before else ""
        target = next((t for t in reversed(targets) if t), None)
        place = None if target or not points else (round(points[-1][0], 2), round(points[-1][1], 2))
        what = str(cmd.args.get("text", "") or "+".join(map(str, cmd.args.get("keys") or [])))
        fresh = await asyncio.to_thread(self._look) if self._look is not None else None
        return await self.reviewer.look(
            goal=goal, action=verdict.reason + (f' ("{what[:200]}")' if what else ""), app=app, frame=fresh or frame,
            point=points[-1] if points else None,
            key=(goal, app, before.window if before else "", verb, target and (target.role, target.label), place, what,
                 before.focused if before else ""))

    async def _settle(self, opinion: Opinion, verdict: Verdict, verb: str, goal: str) -> Verdict:
        reason = opinion.what or verdict.reason
        if opinion.effect == "harmless":
            return safety.ALLOW
        if opinion.effect in ("secret", "command"):
            return Verdict("deny", reason)
        if opinion.effect == "leak" or (verb == "open_url" and opinion.effect == "unclear"):
            return Verdict("block", verdict.reason)
        if opinion.effect in ("delete", "disrupt") and opinion.requested and not self.picked():
            return safety.ALLOW
        if opinion.effect == "send" and opinion.requested and not self.picked() and self.announce is not None and verdict.risk == "review":
            await self.announce(f"{reason[0].upper()}{reason[1:]}. Stop or Esc cancels.", self.notice_s)
            try:
                await asyncio.sleep(self.notice_s)
            finally:
                await self.announce("", 0.0)
            return safety.ALLOW
        # The rule's own words come first: the opinion was written by a model that read the screen.
        return await self._ask(verdict.reason + (f". It looks like this would {opinion.what}" if opinion.what else ""), goal)

    async def _ask(self, reason: str, goal: str) -> Verdict:
        question = f"Encore wants to {reason}." + (f"\n\nYour request: {goal[:120]}" if goal else "")
        yes = await (self.approve or safety.mac_dialog)(question)
        self.asked(reason, bool(yes))
        return Verdict("allow" if yes else "ask", reason)

    def _copied(self) -> bool:
        """Did Encore itself put something on the clipboard during this task?"""
        return any(r.cmd.verb.lower() in ("press", "hotkey") and safety._keys(r.cmd.args) in ({"cmd", "c"}, {"cmd", "x"}) for r in self.log)

    async def _opened_app_is_in_front(self) -> bool:
        """Several lines can arrive at once. Keys meant for an app that is still opening must not reach another one."""
        last = self.log[-1] if self.log else None
        if last is None or last.cmd.verb.lower() != "open_app" or last.before is None or time.time() - last.at > OPEN_WAIT_S:
            return True
        want = norm(str(last.cmd.args.get("text", "")))
        while True:
            now = await self.front()
            app = norm(now.app) if now is not None else ""
            # Names can differ ("Chrome", "Google Chrome"), so a switch to any other app counts too.
            # Unless the user did something: then it may be their switch.
            if app and (app in want or want in app or (app != norm(last.before.app) and not self.touched(last.at))):
                return True
            if time.time() - last.at > OPEN_WAIT_S:
                return False
            await asyncio.sleep(0.1)

    async def _unchanged(self, before: Scene, points: list, targets: list[UIElement | None]) -> bool:
        """An approval covers what the user saw. Allow a moment for the dialog to close."""
        want = [(t.role, t.label) if t else None for t in targets]
        for _ in range(10):
            now = await self.front()
            if now is not None and now.app == before.app and now.focused == before.focused:
                again = [await self._target(now, p) for p in points]
                if [(t.role, t.label) if t else None for t in again] == want:
                    return True
            await asyncio.sleep(0.1)
        return False
