"""Checks how Tools/runs.py turns a kept run into a Raindrop run. Needs no phone, no Workshop and no Raindrop."""
import datetime
import importlib.util
import pathlib

path = pathlib.Path(__file__).resolve().parent.parent / "Tools/runs.py"
spec = importlib.util.spec_from_file_location("runs", path)
runs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runs)

run = {"id": "AB", "thread": "CD", "began": 0, "request": "Play At Last", "spoken": True, "model": "m", "ending": "DONE: Playing", "answers": 2, "took": 4300, "trouble": "",
       "parts": [{"at": 0, "took": 100, "kind": "time", "what": "connected", "on": "", "result": "", "failed": False},
                 {"at": 100, "took": 50, "kind": "time", "what": "look", "on": "", "result": "", "failed": False},
                 {"at": 150, "took": 70, "kind": "time", "what": "look, screenshot", "on": "", "result": "", "failed": False},
                 {"at": 230, "took": 60, "kind": "time", "what": "AI first line", "on": "", "result": "", "failed": False},
                 {"at": 300, "took": 200, "kind": "step", "what": "tap", "on": "Play", "result": "Not on screen", "failed": True},
                 {"at": 600, "took": 0, "kind": "owner", "what": "owner said", "on": "no, the other one", "result": "", "failed": False},
                 {"at": 900, "took": 100, "kind": "step", "what": "home", "on": "", "result": "Done", "failed": False}]}
event, steps, ending = runs.convert(run)
start = datetime.datetime(2001, 1, 1, tzinfo=datetime.timezone.utc)
assert event["timestamp"] == start and event["event"] == "encore.iphone" and event["event_id"] == "encore-ab" and event["input"] == "Play At Last"
facts = event["properties"]
assert facts["outcome"] == "done" and facts["seconds"] == 4.3 and facts["steps"] == 2 and facts["failed_steps"] == 1 and facts["corrections"] == 1
assert facts["look_ms"] == 120 and "trouble" not in facts
assert [step["name"] for step in steps] == ["connect", "AI answer", "tap", "owner said", "home"], "looks are only added up"
assert facts["ai_answers"] == 1 and facts["ai_ms"] == 60, "every answer counts, also the last and a cut-off one"
assert steps[2]["error"] == "Not on screen" and "output" not in steps[2] and steps[2]["start_time"] == start + datetime.timedelta(milliseconds=300)
assert steps[4]["output"] == "Done" and "error" not in steps[4]
assert runs.convert({**run, "model": "script"})[0]["event"] == "encore.iphone.test", "scripted tests stay apart from real tasks"
assert runs.fresh([run], {"AB"}) == [] and runs.fresh([run], set()) == [run]
assert runs.WORKSHOP == "http://127.0.0.1:5899", "runs never leave this Mac"
assert runs.bundle()
print("Runs for Raindrop: checks passed")
