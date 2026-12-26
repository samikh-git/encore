"""What the logs must tell, and what must never be in them."""
import asyncio
import io
import json
import re

import pytest
from sim import ask, make

from encore.discreet import Veil
from encore.stamps import Stamped
from skydive_agent.actions.parser import parse_action_line
from skydive_agent.api.skydive_session import SkydiveAppSession
from skydive_agent.audio.asr import ASREvent
from skydive_agent.context.history_store import HistoryStore
from skydive_agent.types import ActionResult, EngineEvent, ReflectionDecision


def events(rt, kind):
    return [e for e in map(json.loads, rt.history.events_path.read_text("utf-8").splitlines()) if e["kind"] == kind]


def everything(store):
    return store.events_path.read_text("utf-8") + store.history_path.read_text("utf-8")


def test_a_finished_task_says_so(tmp_path):
    async def go():
        rt, _, llm = make(tmp_path)
        await ask(rt, llm, "turn on dark mode")
        [end] = events(rt, "task_end")
        assert (end["status"], end["source"], end["reason"]) == ("completed", "text", "") and end["steps"] >= 1
        assert not events(rt, "error")
        await rt.aclose()
    asyncio.run(go())


def test_a_failed_task_keeps_the_error(tmp_path):
    async def go():
        rt, _, llm = make(tmp_path)

        async def broken(_messages):
            raise ConnectionError("All connection attempts failed")
            yield
        llm.stream_fast_action = broken
        await ask(rt, llm, "turn on dark mode")
        [end], [error] = events(rt, "task_end"), events(rt, "error")
        assert end["status"] == "error" and "connection attempts" in end["reason"]
        assert "connection attempts" in error["message"]
        await rt.aclose()
    asyncio.run(go())


def test_a_stopped_task_says_who_stopped_it(tmp_path):
    async def go():
        rt, _, llm = make(tmp_path, step_s=5)
        llm.goal = "turn on dark mode"
        await rt.submit_text(llm.goal, wait=False)
        await asyncio.sleep(0.1)
        await rt.stop_current("user_esc")
        [end] = events(rt, "task_end")
        assert (end["status"], end["reason"]) == ("stopped", "user_esc")
        await rt.aclose()
    asyncio.run(go())


@pytest.mark.parametrize("yes", [True, False])
def test_questions_and_answers_are_kept(tmp_path, yes):
    async def go():
        async def approve(_question):
            return yes
        rt, _, _ = make(tmp_path, approve=approve)
        await rt.executor._ask("empty the Trash", "tidy up")
        [asked] = events(rt, "safety")
        assert (asked["what"], asked["reason"], asked["answer"]) == ("asked", "empty the Trash", "yes" if yes else "no")
        await rt.aclose()
    asyncio.run(go())


def test_the_log_leaves_out_what_was_typed_but_keeps_what_was_asked_for(tmp_path):
    async def go():
        rt, mac, llm = make(tmp_path)
        await ask(rt, llm, "make a note with a haiku")
        assert "old pond" in json.dumps(mac.text)  # it was really typed
        assert "old pond" not in everything(rt.history) and "(25 characters)" in everything(rt.history)
        await rt.aclose()
        rt, _, llm = make(tmp_path / "2")
        await ask(rt, llm, "make a note that says buy milk")
        assert 'type \\"buy milk\\"' in rt.history.events_path.read_text("utf-8")
        await rt.aclose()
    asyncio.run(go())


def test_typed_text_hides_everywhere_in_the_log(tmp_path):
    store = HistoryStore(tmp_path, session_id="s")
    store.log_user_input("log me in", source="text")
    cmd = parse_action_line('type "correct horse"')
    # The second line was never carried out, the third is the rest of a text with a line break.
    store.log_actions(1, '# go\nclick 5 5\ntype "correct horse"\ntype "battery\nstaple"', [ActionResult(cmd)])
    store.log_reflection(1, ReflectionDecision(task_completed=False, should_continue=True, next_action_plan="Typed correct horse, press Return"),
                         elapsed_ms=1, reasoning_preview="correct horse is in the field")
    kept = everything(store)
    assert not [w for w in ("horse", "battery", "staple") if w in kept]
    assert "# go" in kept and "click 5 5" in kept and "press Return" in kept
    store.log_actions(2, '<｜DSML｜invoke name="type">\n<｜DSML｜parameter name="text">tr0ub4dor</｜DSML｜parameter>\n</｜DSML｜invoke>',
                      [ActionResult(parse_action_line('type "tr0ub4dor"'))])
    assert "tr0ub4dor" not in everything(store)


def test_only_typing_is_hidden():
    veil = Veil()
    veil.asked("Search for Jazz  Piano")
    for line in ('type "jazz piano"', 'say "hello there"', 'open_app "Music"', "click 5 5"):
        cmd = parse_action_line(line)
        assert veil.command(cmd.verb, cmd.args, cmd.raw) == cmd.raw
    assert veil.text("nothing typed yet") == "nothing typed yet"


def test_every_line_has_a_time():
    out = io.StringIO()
    stream = Stamped(out)
    print("one", file=stream, flush=True)
    print("two\nthree", file=stream)
    stream.write("half ")
    stream.write("a line\n")
    lines = out.getvalue().splitlines()
    assert [re.sub(r"^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3} ", "", x) for x in lines] == ["one", "two", "three", "half a line"]
    assert all(re.match(r"\d{4}-", x) for x in lines) and not stream.isatty()


def test_speech_and_typing_stay_out_of_what_the_agent_prints(tmp_path, capsys):
    async def go():
        rt, _, _ = make(tmp_path)
        s, started = bare_session(rt)
        await s._on_runtime_event(EngineEvent("action.emit", {"step": 1, "verb": "type", "args": {"text": "hunter22"}, "raw": 'type "hunter22"'}))
        await s._on_runtime_event(EngineEvent("reflection.json", {"step": 1, "elapsed_ms": 1, "decision": {"next_action_plan": "Typed hunter22"}}))
        for heard in ("Um.", "open my private diary"):
            async def transcribe(*_a, text=heard):
                return ASREvent(text, elapsed_ms=1.0)
            rt.asr.transcribe = transcribe
            s._spawn_asr_job(b"")
            await asyncio.sleep(0.05)
        assert started == ["open my private diary"]  # it still reaches the agent
        await rt.aclose()
    asyncio.run(go())
    said = capsys.readouterr().out
    assert "[FAST step=1]" in said and "[REFLECT step=1]" in said and "[ASR] 1ms, 21 characters" in said and "Ignored filler noise" in said
    assert not [w for w in ("hunter22", "Um.", "diary") if w in said]


def test_learning_a_task_prints_no_request(tmp_path, capsys):
    async def go():
        rt, mac, llm = make(tmp_path)
        await ask(rt, llm, "turn on dark mode")
        mac.app, mac.page, mac.dark = "Finder", "", False
        await ask(rt, llm, "turn on dark mode")
        await rt.aclose()
    asyncio.run(go())
    said = capsys.readouterr().out
    assert "[LEARNED]" in said and "[REPLAY]" in said and "dark mode" not in said


def bare_session(rt):
    """Just enough of the app's session to hear events and speech."""
    s, started = SkydiveAppSession.__new__(SkydiveAppSession), []
    s.runtime, s._consecutive_watch_noops, s._tasks, s._active_task_id = rt, 0, {}, None
    s._asr_in_flight, s._speech_cancel_gen, s.live_on, s._asr_tasks = 0, 0, True, set()

    async def nothing(*_a, **_k):
        return None

    async def start(text, **_k):
        started.append(text)
    s.set_label, s.emit, s._start_task, s.append_task_note = nothing, nothing, start, lambda _t: None
    return s, started
