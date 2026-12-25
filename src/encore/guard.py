"""The one door every action goes through: check it, clear it, run it, note it down."""
from __future__ import annotations

import asyncio
import time
import weakref
from dataclasses import dataclass
from typing import Any, Awaitable, Callable

from skydive_agent.actions.executor import DryRunExecutor
from skydive_agent.types import ActionCommand, ActionResult, ScreenFrame

from .elements import ElementSource, NullElementSource, Scene, UIElement, norm
from . import safety
from .review import Opinion, Reviewer
from .safety import POINTER_VERBS, Approver, Verdict, assess

DECLINED = "declined"
# Nothing happens on the computer for these.
PASSIVE = {"say", "done", "noop", "escalate", "wait", "move", "pen", "marker", "label", "caption", "clear"}
KEYS = {"type", "press", "hotkey"}
OPEN_WAIT_S = 5.0
_LOG_LIMIT = 200
_MAX_POINTS = 12  # of a drawn line, spread evenly
NOTICE_S = 3.0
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
        self.log: list[Recorded] = []
        # During a replay the steps are already known, so only what the safety check needs is read.
        self.replaying = False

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
        if verb in KEYS and not self.replaying and not await self._opened_app_is_in_front():
            return refuse("the app that was just opened isn't in front yet; look at the screen again")
        before = await (self.front() if self.replaying else self.scene())
        points = self._points(cmd.args, frame) if verb in POINTER_VERBS else []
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
        result = await self.inner.execute(cmd, frame)
        if result.ok:
            self.log.append(Recorded(cmd, before, targets[0] if targets else None, time.time()))
            del self.log[:-_LOG_LIMIT]
            if self._on_action is not None:
                await self._on_action(self.log[-1])
        return result

    async def _clear(self, verdict: Verdict, verb: str, cmd: ActionCommand, before: Scene | None, points: list,
                     targets: list[UIElement | None], goal: str, frame: ScreenFrame | None) -> Verdict:
        """Turns an open verdict into allow, block, declined or deny. Asks the user only when nothing else settles it."""
        if verdict.risk == "review":
            if self.reviewer is None:
                return Verdict("block", verdict.reason) if verb == "open_url" else await self._ask(verdict.reason, goal)
            return await self._settle(await self._opinion(verdict, verb, cmd, before, points, targets, goal, frame), verdict, verb, goal)
        if verdict.risk == "send":
            if self.announce is None or (self.reviewer is None and not safety.asked_to_send(goal)):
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
        if opinion.effect in ("delete", "disrupt") and opinion.requested:
            return safety.ALLOW
        if opinion.effect == "send" and opinion.requested and self.announce is not None and verdict.risk == "review":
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
            if app and (app in want or want in app or app != norm(last.before.app)):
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
