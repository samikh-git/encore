"""The one door every action goes through: check it, get approval, run it, note it down."""
from __future__ import annotations

import asyncio
import time
from dataclasses import dataclass
from typing import Any, Awaitable, Callable

from skydive_agent.actions.executor import DryRunExecutor
from skydive_agent.types import ActionCommand, ActionResult, ScreenFrame

from .elements import ElementSource, NullElementSource, Scene, UIElement, norm
from . import safety
from .safety import POINTER_VERBS, Approver, assess

DECLINED = "declined"
# Nothing happens on the computer for these.
PASSIVE = {"say", "done", "noop", "escalate", "wait", "move", "pen", "marker", "label", "caption", "clear"}
KEYS = {"type", "press", "hotkey"}
OPEN_WAIT_S = 5.0
_LOG_LIMIT = 200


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
        goal: Callable[[], str] = lambda: "",
        coord_space: Callable[[], str] = lambda: "pixel",
        on_declined: Callable[[str], None] = lambda reason: None,
        on_action: Callable[[Recorded], Awaitable[None]] | None = None,
    ) -> None:
        self.inner = inner
        self.elements = elements or NullElementSource()
        self.approve = approve
        self._goal, self._coord_space = goal, coord_space
        self._on_declined = on_declined
        self._on_action = on_action
        self.log: list[Recorded] = []
        self._one_at_a_time = asyncio.Lock()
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
        raw += [path[0], path[-1]] if path else []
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
        async with self._one_at_a_time:
            return await self._checked(verb, cmd, frame)

    async def _checked(self, verb: str, cmd: ActionCommand, frame: ScreenFrame | None) -> ActionResult:
        t0 = time.perf_counter()

        def refuse(error: str) -> ActionResult:
            return ActionResult(command=cmd, ok=False, error=error, elapsed_ms=(time.perf_counter() - t0) * 1000)

        if verb in KEYS and not self.replaying and not await self._opened_app_is_in_front():
            return refuse("the app that was just opened isn't in front yet; look at the screen again")
        before = await (self.front() if self.replaying else self.scene())
        points = self._points(cmd.args, frame) if verb in POINTER_VERBS else []
        targets = [await self._target(before, p) for p in points]
        goal = self._goal()
        verdict = assess(verb, cmd.args, scene=before, targets=[t.label if t else None for t in targets], goal=goal)
        if verdict.risk != "allow":
            question = f"Encore wants to {verdict.reason}." + (f"\n\nYour request: {goal[:120]}" if goal else "")
            approve = self.approve or safety.mac_dialog
            if verdict.risk == "deny" or not await approve(question):
                self._on_declined(verdict.reason)
                return refuse(f"{DECLINED}: {verdict.reason}")
            if before is not None and not await self._unchanged(before, points, targets):
                return refuse("the screen changed while waiting for approval")
        result = await self.inner.execute(cmd, frame)
        if result.ok:
            self.log.append(Recorded(cmd, before, targets[0] if targets else None, time.time()))
            del self.log[:-_LOG_LIMIT]
            if self._on_action is not None:
                await self._on_action(self.log[-1])
        return result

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
