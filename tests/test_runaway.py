"""A model can get stuck writing the same click again and again. On 25 December 2026 it clicked "6" in Calculator 248 times."""
import asyncio
import json

import pytest

from encore.guard import SAME_SPOT, SAME_SPOT_TASK
from sim import ScriptedLLM, make
from skydive_agent.llm.client import LLMCallResult
from skydive_agent.types import ActionCommand


def click(x=100, y=100, verb="click"):
    return ActionCommand(verb=verb, args={"x": x, "y": y}, raw=f"{verb} {x} {y}")


class Stuck(ScriptedLLM):
    """Gives the same long list every time, and its checker always says to go on."""
    async def stream_fast_action(self, messages):
        yield "\n".join(self.lines) + "\n"

    async def reflect_low_thinking(self, messages):
        return LLMCallResult(json.dumps({"task_completed": False, "should_continue": True, "next_action_plan": "go on"}), elapsed_ms=1.0)


def test_one_answer_cannot_click_the_same_spot_forever(tmp_path):
    async def go():
        rt, mac, _ = make(tmp_path, approve=_yes)
        rt._current_goal = "calculate"
        frame, guard = mac.frame(0), rt.executor
        results = [await guard.execute(click(), frame) for _ in range(50)]
        assert [r.ok for r in results].count(True) == SAME_SPOT and "without looking" in results[SAME_SPOT].error
        assert not (await guard.execute(click(300, 300), frame)).ok       # the rest of that answer was written blind
        guard.new_answer()
        assert (await guard.execute(click(), frame)).ok                   # after looking it may go on
        guard.new_task()
        for i in range(30):                                               # different spots are ordinary work
            assert (await guard.execute(click(10 + 25 * i, 100), frame)).ok
    asyncio.run(go())


def test_a_task_that_goes_round_in_circles_is_stopped_and_says_so(tmp_path):
    async def go():
        rt, mac, llm = make(tmp_path, learning=False)
        llm.__class__, llm.lines = Stuck, [f"click {mac.where('Documents')}"] + [f"click {mac.where('Downloads')}"] * 50
        told, spot = [], mac.where("Downloads")
        rt._guard.give_up = lambda text: _note(told, text)
        result = await asyncio.wait_for(rt.submit_text("calculate 15 percent of 240"), 20)
        assert result["status"] == "stopped" and len(told) == 1 and "circles" in told[0]
        done = [r.cmd.raw for r in rt._guard.log]
        assert done.count(f"click {spot}") == SAME_SPOT_TASK
        # The next task starts clean.
        llm.__class__, llm.goal = ScriptedLLM, "turn on dark mode"
        assert (await asyncio.wait_for(rt.submit_text("turn on dark mode"), 20))["status"] == "completed" and mac.dark
    asyncio.run(go())


async def _yes(question):
    return True


async def _note(told, text):
    told.append(text)


@pytest.mark.parametrize("line", ["scroll 500 500 0 -300", "press down"])
def test_scrolling_and_keys_may_repeat(tmp_path, line):
    from skydive_agent.actions.parser import LineActionParser

    async def go():
        rt, mac, _ = make(tmp_path)
        rt._current_goal = "read this"
        parser = LineActionParser()
        for cmd in [*parser.feed((line + "\n") * 30), *parser.flush()]:
            assert "same spot" not in ((await rt.executor.execute(cmd, mac.frame(0))).error or "")
            assert not rt.executor._looping
    asyncio.run(go())
