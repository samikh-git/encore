"""The first real runs: Finder's sidebar item was never learned, so every run needed the model."""
import asyncio
import json

from sim import SimMac, ask, make

from encore.elements import Scene, UIElement

GOAL = "show my downloads in Finder"
SIDEBAR = ("AXWindow", "AXSplitGroup", "AXOutline", "AXRow", "AXStaticText")


class RealisticFinder(SimMac):
    """Sidebar items are plain text deep in the window, and the title repeats the folder's name."""

    reads_everything = True
    front_app = "Claude"

    def reset(self) -> None:
        super().reset()
        self.app = self.front_app

    def elements(self):
        if self.app != "Finder":
            return [UIElement("AXButton", "Send", 0.5, 0.5, 0.1, 0.05, "", ("AXWindow", "AXButton"))]
        title = {"home": "Recents"}.get(self.page, self.page)
        return [UIElement("AXWindow", title, 0.1, 0.1, 0.8, 0.8, "", ("AXWindow",)),
                UIElement("AXStaticText", title, 0.3, 0.1, 0.2, 0.05, "", ("AXWindow", "AXStaticText")),
                *(UIElement("AXStaticText", name, 0.12, 0.3 + self.shift + i * 0.05, 0.1, 0.03, "", SIDEBAR)
                  for i, name in enumerate(("Downloads", "Documents")))]

    def snapshot(self):
        if self.reads_everything:
            return super().snapshot()
        return Scene(self.app, tuple(e for e in self.elements() if len(e.path) <= 2), self.focus, 2)

    def _under(self, x, y):  # the smallest thing there, as macOS answers
        return min((e for e in self.elements() if e.contains(x, y)), key=lambda e: e.w * e.h, default=None)

    def find(self, role, label, near, path=()):
        return next((e for e in self.elements() if (e.role, e.label.casefold(), e.path) == (role, label.casefold(), path)), None)

    def where(self, label):
        e = next(e for e in self.elements() if e.label == label and e.path == SIDEBAR)
        return "{} {}".format(*(round(v * 1000) for v in e.center))


def start(tmp_path, **kw):
    mac = RealisticFinder()
    for k, v in kw.items():
        setattr(mac, k, v)
    return make(tmp_path, mac=mac)


def test_sidebar_click_is_learned_and_replayed(tmp_path):
    async def go(folder, **kw):
        rt, mac, llm = start(tmp_path / folder, **kw)
        await ask(rt, llm, GOAL)
        [skill] = rt.skills.all()
        assert skill.complete and [s.verb for s in skill.steps] == ["open_app", "click"]
        mac.reset()
        mac.shift = 0.1
        mac.actions.clear()
        result, calls, _ = await ask(rt, llm, GOAL)
        assert result["status"] == "completed" and calls == 0 and mac.page == "Downloads"
        assert mac.actions == ["open Finder", "click Downloads"]
        mac.reset()  # the same skill, another folder
        _, calls, _ = await ask(rt, llm, "show my documents in Finder")
        assert calls == 0 and mac.page == "Documents"
    asyncio.run(go("all"))
    asyncio.run(go("cut_short", reads_everything=False))  # reading stopped before the sidebar


def test_already_open_the_first_time(tmp_path):
    """Learned without a click, so opening Finder on another folder must not count as done."""
    async def go():
        rt, mac, llm = start(tmp_path)
        rt.replayer_options["open_wait_s"], rt.replayer_options["still_s"] = 8.0, 0.1
        execute = mac.execute

        async def finder_remembers_downloads(cmd, frame):
            result = await execute(cmd, frame)
            if cmd.verb == "open_app":
                mac.page = "Downloads"
            return result

        mac.execute = finder_remembers_downloads
        await ask(rt, llm, GOAL)
        assert mac.actions == ["open Finder"]
        mac.execute = execute
        mac.reset()
        result, calls, seconds = await ask(rt, llm, GOAL)
        assert result["status"] == "completed" and calls > 0 and mac.page == "Downloads"
        assert seconds < 4  # doesn't sit out the whole wait on a screen that isn't changing
        mac.reset()
        _, calls, _ = await ask(rt, llm, GOAL)
        assert calls == 0 and mac.page == "Downloads"
        [skill] = rt.skills.all()
        assert [s.verb for s in skill.steps] == ["open_app", "click"]
    asyncio.run(go())


def test_skills_from_the_old_version_are_ignored(tmp_path):
    async def go():
        rt, mac, llm = start(tmp_path)
        folder = tmp_path / "skills"
        folder.mkdir(exist_ok=True)
        (folder / "e410ab0a66cc.json").write_text(json.dumps({
            "format": 1, "request": "show my {a} in Finder", "steps": [], "evidence": [], "id": "e410ab0a66cc"}))
        result, calls, _ = await ask(rt, llm, GOAL)
        assert result["status"] == "completed" and calls > 0
        mac.reset()
        _, calls, _ = await ask(rt, llm, GOAL)
        assert calls == 0
    asyncio.run(go())


def test_buttons_named_after_their_content_are_not_learned():
    """Apple TV's play button was called "1h 5m". Next time that could be any show."""
    from encore.guard import Recorded
    from encore.learner import learn
    from skydive_agent.types import ActionCommand

    def scene(app, *names):
        return Scene(app, tuple(UIElement("AXButton", n, 0.1, i / 10, 0.1, 0.05, "", ("AXWindow", "AXButton"))
                                for i, n in enumerate(names)))

    def run(name):
        tv = scene("TV", name)
        log = [Recorded(ActionCommand("open_app", {"text": "TV"}, ""), scene("Claude", "Send"), None, 0),
               Recorded(ActionCommand("click", {}, ""), tv, tv.elements[0], 1)]
        return learn("open pluribus", log, scene("TV", "Pluribus"))

    skill = run("1h 5m")
    assert not skill.complete and [s.verb for s in skill.steps] == ["open_app"]
    assert run("Pluribus").complete


def test_a_busy_app_in_front_does_not_stop_learning(tmp_path):
    """Opening Finder needs nothing from the app that was in front, so it may be unreadable."""
    async def go():
        rt, mac, llm = start(tmp_path)
        read = mac.snapshot
        mac.snapshot = lambda: None if mac.app == "Claude" else read()
        await ask(rt, llm, GOAL)
        mac.reset()
        _, calls, _ = await ask(rt, llm, GOAL)
        assert calls == 0 and mac.page == "Downloads"
    asyncio.run(go())


def test_a_needless_second_click_leaves_proof_of_success(tmp_path):
    """A real run clicked Downloads twice, so nothing on screen told the replay it had worked."""
    from encore import learner
    from encore.guard import Recorded
    from skydive_agent.types import ActionCommand

    def finder(page):
        mac = RealisticFinder()
        mac.app, mac.page = "Finder", page
        return mac.snapshot()

    item = finder("home").elements[2]
    claude = Scene("Claude", ())
    click = ActionCommand("click", {}, "")

    def lesson(first_page):
        log = [Recorded(ActionCommand("open_app", {"text": "Finder"}, ""), claude, None, 0),
               Recorded(click, finder(first_page), item, 1), Recorded(click, finder("Downloads"), item, 2)]
        return learner.learn("show my downloads", log, finder("Downloads"))

    for page in ("home", "Downloads"):  # also when Finder opened on Downloads by itself
        skill = lesson(page)
        assert [s.verb for s in skill.steps] == ["open_app", "click"]
        assert any(e.must for e in skill.evidence)


def test_steps_are_described_in_plain_words():
    from encore.guard import Recorded
    from encore.runtime import in_words
    from skydive_agent.types import ActionCommand

    def say(verb, target=None, **args):
        return in_words(Recorded(ActionCommand(verb, args, ""), None, target, 0))

    button = UIElement("AXButton", "Downloads", 0, 0, 1, 1)
    assert say("click", button) == "Click Downloads"
    assert say("click") == "Click"
    assert say("double_click", button) == "Double-click Downloads"
    assert say("hotkey", keys=["cmd", "shift", "g"]) == "Press ⇧⌘G"
    assert say("press", keys=["enter"]) == "Press Return"
    assert say("open_app", text="Finder") == "Open Finder"
    assert say("type", text="hello") == "Type “hello”"


def test_steps_are_reported_as_they_happen(tmp_path):
    async def go():
        rt, mac, llm = start(tmp_path)
        seen = []
        rt.on_event(lambda ev: seen.append((ev.data["text"], ev.data["memory"])) if ev.type == "step.done" else None)
        await ask(rt, llm, GOAL)
        assert seen == [("Open Finder", False), ("Click Downloads", False)]
        seen.clear()
        mac.reset()
        await ask(rt, llm, GOAL)
        assert seen == [("Open Finder", True), ("Click Downloads", True)]
    asyncio.run(go())
