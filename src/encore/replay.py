"""Runs a learned skill, checking the screen before and after every step."""
from __future__ import annotations

import asyncio
import time
from dataclasses import dataclass
from typing import Awaitable, Callable, Literal

from skydive_agent.types import ActionCommand, ScreenFrame

from .elements import Scene, UIElement, norm
from .guard import DECLINED, GuardedExecutor
from .skill import Skill, Step, fill

# Only the size matters here: it gives clicks 1/10000-of-a-screen precision.
_GRID = 10_000
_CLICKS = {"click", "double_click", "right_click"}


@dataclass
class Outcome:
    status: Literal["done", "handoff", "diverged", "declined"]
    done: int
    reason: str = ""


class Replayer:
    def __init__(self, executor: GuardedExecutor, *, wait_s: float = 3.0, open_wait_s: float = 8.0,
                 poll_s: float = 0.05, still_s: float = 1.0, coord_space: str = "pixel",
                 gate: Callable[[], Awaitable[object]] | None = None) -> None:
        self.executor = executor
        self.wait_s, self.open_wait_s, self.poll_s = wait_s, open_wait_s, poll_s
        self.still_s = still_s  # a screen that stays wrong this long is not going to become right
        self.coord_space = coord_space
        self.gate = gate  # waits here while the user is speaking

    async def _until(self, look, seconds: float, hopeless: Callable[[], bool] = lambda: False):
        """Repeat `look` until it gives the same answer twice, so nothing is mid-animation."""
        deadline = time.monotonic() + seconds
        last = None
        while True:
            now = await look()
            if now is not None and now == last:
                return now
            last = now
            if time.monotonic() >= deadline or hopeless():
                return None
            await asyncio.sleep(self.poll_s)

    async def _in_front(self, app: str) -> Scene | None:
        scene = await self.executor.front()
        return scene if scene is not None and scene.app == app else None

    async def _locate(self, step: Step, slots: dict[str, str]) -> UIElement | None:
        """Look where the control was last time first. That is instant; searching the window is not."""
        if await self._in_front(step.app) is None:
            return None
        a, source = step.anchor, self.executor.elements
        label = fill(a.label, slots)
        there = await asyncio.to_thread(source.hit, a.x, a.y)
        if there is not None and (there.role, norm(there.label), there.path) == (a.role, norm(label), a.path):
            return there
        return await asyncio.to_thread(source.find, a.role, label, (a.x, a.y), a.path)

    async def run(self, skill: Skill, slots: dict[str, str]) -> Outcome:
        self.executor.replaying = True
        try:
            return await self._run(skill, slots)
        finally:
            self.executor.replaying = False

    async def _run(self, skill: Skill, slots: dict[str, str]) -> Outcome:
        opened = False
        typed_over = ""
        for i, step in enumerate(skill.steps):
            if self.gate is not None:
                await self.gate()
            limit = self.open_wait_s if opened else self.wait_s
            args = {k: fill(v, slots) if isinstance(v, str) else v for k, v in step.args.items()}
            if step.verb in _CLICKS:
                target = await self._until(lambda: self._locate(step, slots), limit)
                if target is None:
                    return Outcome("diverged", i, f'could not find "{fill(step.anchor.label, slots)}" in {step.app}')
                if step.end_value and target.value == step.end_value:
                    continue  # already switched the right way
                args |= self._xy(*target.center)
            elif step.verb not in ("open_app", "open_url"):
                if await self._until(lambda: self._in_front(step.app), limit) is None:
                    return Outcome("diverged", i, f"{step.app} is not in front")
                if step.verb == "scroll":
                    args |= self._xy(0.5, 0.5)
                if step.verb == "type":
                    scene = await self.executor.front()
                    typed_over = scene.focused_value() if scene else ""
            cmd = ActionCommand(step.verb, args, f"{step.verb} (replay)")
            result = await self.executor.execute(cmd, ScreenFrame(b"", _GRID, _GRID))
            if not result.ok:
                if (result.error or "").startswith(DECLINED):
                    return Outcome("declined", i, result.error or "")
                return Outcome("diverged", i, result.error or f"{step.verb} failed")
            opened = step.verb in ("open_app", "open_url")
        if not skill.complete:
            return Outcome("handoff", len(skill.steps), "the rest of this task is different every time")
        return await self._verify(skill, slots, typed_over)

    async def _verify(self, skill: Skill, slots: dict[str, str], typed_over: str) -> Outcome:
        n, last = len(skill.steps), skill.steps[-1]
        want = [(e.role, norm(fill(e.label, slots)), e.must) for e in skill.evidence]
        still: tuple | None = None  # the finished-loading screen, and since when it hasn't changed
        since = 0.0

        def settled_on_something_else() -> bool:
            return still is not None and time.monotonic() - since >= self.still_s

        async def proof() -> str | None:
            nonlocal still, since
            if last.end_value:
                e = await self._locate(last, slots)
                return "switch" if e is not None and e.value == last.end_value else None
            if last.verb == "type":
                scene = await self._in_front(skill.end_app)
                return "typed" if scene and scene.focused_value() not in ("", typed_over) else None
            if want:
                scene = await self.executor.scene()
                if scene is None or scene.app != skill.end_app:
                    still = None
                    return None
                now = scene.signature() if scene.elements else None  # an empty window is still loading
                if now != still:
                    still, since = now, time.monotonic()
                have = {(e.role, norm(e.label)) for e in scene.elements}
                found = sum((role, label) in have for role, label, _ in want)
                must = all((role, label) in have for role, label, needed in want if needed)
                # What was asked for must be there. Without such a name, most of the rest must be.
                return "seen" if must and (any(m for *_, m in want) or found * 3 >= len(want) * 2) else None
            return "app" if last.verb == "open_app" and await self._in_front(skill.end_app) else None

        if await self._until(proof, self.open_wait_s if last.verb == "open_app" else self.wait_s,
                             settled_on_something_else):
            return Outcome("done", n)
        return Outcome("diverged" if want or last.end_value else "handoff", n,
                       "all steps ran, but the result could not be confirmed on screen")

    def _xy(self, x: float, y: float) -> dict[str, int]:
        scale = 1000 if self.coord_space == "normalized" else _GRID
        return {"x": round(x * scale), "y": round(y * scale)}
