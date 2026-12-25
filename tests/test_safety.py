import asyncio
from pathlib import Path

import pytest
from sim import SimMac, ask, make

from encore.elements import Scene
from encore.guard import GuardedExecutor
from encore.safety import assess
from skydive_agent.actions.executor import DryRunExecutor
from skydive_agent.config import AgentConfig, load_config
from skydive_agent.types import ActionCommand, ScreenFrame

ROOT = Path(__file__).resolve().parents[1]
FRAME = ScreenFrame(b"", 1000, 1000)
GOAL = "message mom saying hello"


def approver(answer):
    asked = []

    async def approve(question):
        asked.append(question)
        return answer
    return approve, asked


def test_no_means_no_and_ends_the_task(tmp_path):
    async def go():
        approve, asked = approver(False)
        rt, mac, llm = make(tmp_path, approve=approve)
        result, _, _ = await ask(rt, llm, GOAL)
        assert result["status"] == "stopped" and mac.sent == []
        assert len(asked) == 1 and '"Send"' in asked[0] and GOAL in asked[0]
        assert rt.skills.all() == []
        # and the next request still works
        result, _, _ = await ask(rt, llm, "show my downloads in finder")
        assert result["status"] == "completed"
    asyncio.run(go())


def test_replays_ask_again_every_time(tmp_path):
    async def go():
        approve, asked = approver(True)
        rt, mac, llm = make(tmp_path, approve=approve)
        await ask(rt, llm, GOAL)
        assert mac.sent == ["hello"] and len(asked) == 1
        mac.reset()
        mac.sent.clear()
        rt._approve = rt.executor.approve = (refusal := approver(False))[0]
        result, calls, _ = await ask(rt, llm, "message mom saying goodbye")
        assert calls == 0 and result["status"] == "stopped" and mac.sent == []
        assert len(refusal[1]) == 1
    asyncio.run(go())


def test_password_fields_are_refused_without_asking(tmp_path):
    async def go():
        approve, asked = approver(True)
        rt, mac, llm = make(tmp_path, approve=approve)
        result, _, _ = await ask(rt, llm, "log me in")
        assert result["status"] == "stopped" and asked == [] and mac.actions == []
    asyncio.run(go())


def test_approval_does_not_carry_over_to_a_changed_screen():
    async def go():
        mac = SimMac()
        mac.app = "Messages"

        async def approve(_q):
            mac.shift = 0.3  # something else is under the pointer now
            return True
        guard = GuardedExecutor(mac, elements=mac, approve=approve)
        x, y = map(int, mac.where("Send").split())
        result = await guard.execute(ActionCommand("click", {"x": x, "y": y}, ""), FRAME)
        assert not result.ok and "changed" in result.error and mac.sent == []
    asyncio.run(go())


@pytest.mark.parametrize("verb, args", [
    ("click", {"x": 300, "y": 180}),
    ("mouse_down", {"x": 300, "y": 180}),
    ("mouse_up", {"x": 300, "y": 180}),
    ("double_click", {"x": 300, "y": 180}),
    ("drag", {"x1": 0, "y1": 900, "x2": 300, "y2": 180}),
    ("stroke", {"points": [[0, 900], [300, 180]]}),
    ("circle", {"cx": 300, "cy": 180, "r": 3}),
    ("brand_new_verb", {}),
])
def test_every_way_of_pressing_send_is_checked(verb, args):
    async def go():
        mac = SimMac()
        mac.app = "Messages"
        approve, asked = approver(False)
        result = await GuardedExecutor(mac, elements=mac, approve=approve, goal=lambda: "look at it").execute(
            ActionCommand(verb, args, ""), FRAME)
        assert not result.ok and len(asked) == 1 and mac.actions == []
    asyncio.run(go())


def scene(app, focused=""):
    return Scene(app, (), focused)


@pytest.mark.parametrize("verb, args, on, targets, goal, risk", [
    ("click", {}, scene("Mail"), ["Archive"], "tidy my mail", "allow"),
    ("click", {}, scene("Mail"), ["Delete"], "tidy my mail", "ask"),
    ("click", {}, scene("Safari"), ["Place your order"], "look at shoes", "ask"),
    ("click", {}, scene("Safari"), [None], "look at shoes", "allow"),
    ("click", {}, scene("Safari"), [None], "buy the shoes", "ask"),
    ("click", {}, scene("Safari"), [None], "", "ask"),
    ("click", {}, None, [None], "look at shoes", "ask"),
    ("press", {"keys": ["enter"]}, scene("Messages"), [], "look", "ask"),
    ("press", {"keys": ["enter"]}, scene("TV"), [], "play a show", "allow"),
    ("press", {"keys": ["enter"]}, scene("Terminal"), [], "look", "ask"),
    ("hotkey", {"keys": ["command", "delete"]}, scene("Finder"), [], "look", "ask"),
    ("type", {"text": "rm -rf ~"}, scene("Terminal"), [], "tidy up", "ask"),
    ("type", {"text": "hi\n"}, scene("Slack"), [], "look", "ask"),
    ("type", {"text": "x"}, scene("Safari", "AXSecureTextField:"), [], "sign in", "deny"),
    ("open_url", {"text": "https://example.com"}, None, [], "", "allow"),
    ("open_url", {"text": "facetime://someone"}, None, [], "look", "ask"),
])
def test_rules(verb, args, on, targets, goal, risk):
    assert assess(verb, args, scene=on, targets=targets, goal=goal).risk == risk


def test_only_a_real_dry_run_skips_the_check():
    assert GuardedExecutor(DryRunExecutor()).simulated
    assert not GuardedExecutor(SimMac()).simulated


def test_shell_access_is_off(tmp_path):
    assert AgentConfig().allow_slow_bash is False
    assert load_config(ROOT / "config.toml").agent.allow_slow_bash is False

    async def go():
        rt, _, llm = make(tmp_path)
        await ask(rt, llm, "show my downloads in finder")
        assert "shell access is switched off" in llm.seen
    asyncio.run(go())


def test_live_voice_and_outside_programs_use_the_same_check():
    source = (ROOT / "src/skydive_agent/api/skydive_session.py").read_text()
    assert "_wire_executor.execute" not in source
    assert "GuardedExecutor(" in (ROOT / "src/skydive_agent/mcp_server.py").read_text()
