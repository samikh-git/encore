import asyncio
import json

import pytest
from sim import SimMac, ask, make

from encore.skill import Skill, SkillStore, Step


async def yes(_q):
    return True


def run(coro):
    return asyncio.run(coro)


def test_learns_once_then_replays_without_the_model(tmp_path):
    async def go():
        rt, mac, llm = make(tmp_path)
        first, calls, _ = await ask(rt, llm, "play Pluribus in TV")
        assert first["status"] == "completed" and calls >= 6 and mac.playing == "Pluribus"
        [skill] = rt.skills.all()
        assert skill.request == "play {a} in TV" and skill.complete

        mac.reset()
        mac.shift = 0.23  # the window moved
        again, calls, _ = await ask(rt, llm, "Please play Ted Lasso in TV")
        assert again["status"] == "completed" and again["replayed"] == skill.id
        assert calls == 0 and mac.playing == "Ted Lasso"
        assert rt.is_idle
    run(go())


def test_skills_survive_a_restart_and_are_private(tmp_path):
    async def go():
        rt, mac, llm = make(tmp_path)
        await ask(rt, llm, "play Pluribus in TV")
        [path] = (tmp_path / "skills").glob("*.json")
        assert path.stat().st_mode & 0o077 == 0
        assert "Pluribus" not in path.read_text()  # the blank is stored, not what was watched
        rt2, mac2, llm2 = make(tmp_path)
        _, calls, _ = await ask(rt2, llm2, "play Severance in TV")
        assert calls == 0 and mac2.playing == "Severance"
    run(go())


def test_renamed_button_hands_over_midway_and_relearns(tmp_path):
    async def go():
        rt, mac, llm = make(tmp_path)
        await ask(rt, llm, "play Pluribus in TV")
        mac.reset()
        mac.rename = {"Play": "Watch Now"}
        mac.actions.clear()
        result, calls, _ = await ask(rt, llm, "play Ted Lasso in TV")
        assert result["status"] == "completed" and mac.playing == "Ted Lasso"
        assert 0 < calls <= 3                              # only the changed part needed the model
        assert mac.actions.count("open TV") == 1           # finished steps were not repeated
        assert "Do not repeat finished steps" in llm.seen
        [skill] = rt.skills.all()
        assert skill.version == 2 and skill.failures_in_a_row == 0
        mac.reset()
        _, calls, _ = await ask(rt, llm, "play Severance in TV")
        assert calls == 0 and mac.playing == "Severance"
    run(go())


def test_a_switch_that_is_already_on_is_left_on(tmp_path):
    async def go():
        rt, mac, llm = make(tmp_path)
        await ask(rt, llm, "turn on dark mode")
        mac.reset()
        assert mac.dark
        result, calls, _ = await ask(rt, llm, "turn on dark mode")
        assert result["status"] == "completed" and calls == 0 and mac.dark
    run(go())


def test_sending_is_not_mistaken_for_a_detour(tmp_path):
    async def go():
        rt, mac, llm = make(tmp_path, approve=yes)
        await ask(rt, llm, "message mom saying hello")
        [skill] = rt.skills.all()
        assert [s.verb for s in skill.steps] == ["open_app", "click", "type", "click"]
    run(go())


def test_a_wrong_page_and_back_is_not_learned():
    from encore.elements import Scene, UIElement
    from encore.guard import Recorded
    from encore.learner import drop_detours
    from skydive_agent.types import ActionCommand

    def on(page):
        return Scene("App", (UIElement("AXHeading", page, 0, 0, 1, 1),))

    def click(label, page):
        return Recorded(ActionCommand("click", {}, ""), on(page), UIElement("AXButton", label, 0, 0, 1, 1), 0)

    log = [click("Wrong", "home"), click("Back", "wrong"), click("Right", "home")]
    assert [r.target.label for r in drop_detours(log, on("right"))] == ["Right"]
    # one click with no visible effect may still have done something, so it stays
    assert len(drop_detours([click("Next track", "home")], on("home"))) == 1


def test_model_written_text_is_never_replayed(tmp_path):
    async def go():
        rt, mac, llm = make(tmp_path)
        await ask(rt, llm, "make a note with a haiku")
        [skill] = rt.skills.all()
        assert not skill.complete and all(s.verb != "type" for s in skill.steps)
        mac.reset()
        result, calls, _ = await ask(rt, llm, "make a note with a haiku")
        assert result["status"] == "completed" and calls > 0
        assert rt.skills.all()[0].usable
    run(go())


def test_unverified_runs_are_not_learned(tmp_path):
    async def go():
        rt, _, llm = make(tmp_path, verdict=False)
        await ask(rt, llm, "play Pluribus in TV")
        assert rt.skills.all() == []
    run(go())


def test_unreadable_screen_teaches_nothing(tmp_path):
    async def go():
        rt, mac, llm = make(tmp_path, approve=yes)
        mac.snapshot = lambda: None
        await ask(rt, llm, "show my downloads in finder")
        assert rt.skills.all() == []
    run(go())


def test_stopping_a_replay_leaves_the_agent_ready(tmp_path):
    async def go():
        rt, mac, llm = make(tmp_path)
        await ask(rt, llm, "play Pluribus in TV")
        mac.reset()
        mac.app_open_s = 5
        rt.replayer_options["open_wait_s"] = 5
        await rt.submit_text("play Ted Lasso in TV", wait=False)
        await asyncio.sleep(0.05)
        await rt.stop_current()
        assert rt.is_idle and not mac.playing
    run(go())


@pytest.mark.parametrize("request_text, matches", [
    ("play Ted Lasso in TV", True),
    ("can you play Ted Lasso in TV please?", True),
    ("play Ted Lasso in Music", False),
    ("play Ted Lasso and then delete it in TV", False),
    ("don't play Ted Lasso in TV", False),
])
def test_matching(request_text, matches):
    assert (Skill("play {a} in TV", [Step("open_app", {"text": "TV"})]).match(request_text) is not None) is matches


def test_same_blank_twice_must_agree():
    skill = Skill("copy {a} to {a} backup", [Step("open_app")])
    assert skill.match("copy Notes to Notes backup") == {"a": "Notes"}
    assert skill.match("copy Notes to Files backup") is None


def test_ambiguous_or_broken_skills_go_to_the_live_model(tmp_path):
    store = SkillStore(tmp_path)
    store.save(Skill("open {a} now", [Step("open_app")]))
    store.save(Skill("open {a} now", [Step("open_app")]))
    assert store.find("open x now") is None
    (tmp_path / "bad.json").write_text("{oops")
    assert len(SkillStore(tmp_path).all()) == 2


def test_turned_off_means_off(tmp_path):
    async def go():
        rt, _, llm = make(tmp_path, learning=False)
        await ask(rt, llm, "play Pluribus in TV")
        assert rt.skills.all() == []
    run(go())


def test_saved_skill_is_readable_json(tmp_path):
    async def go():
        rt, _, llm = make(tmp_path)
        await ask(rt, llm, "show my downloads in finder")
        [path] = (tmp_path / "skills").glob("*.json")
        assert json.loads(path.read_text())["request"] == "show my downloads in finder"
    run(go())
