"""Keys go to whatever app is in front. On 25 December 2026 the user switched apps while Encore was calculating."""
import asyncio
import time

import pytest

from encore.elements import Scene
from sim import SimMac, make
from skydive_agent.types import ActionCommand, ActionResult


class TwoApps(SimMac):
    """The user can put another app in front. Encore's own steps go on in `app`."""
    def __init__(self):
        super().__init__()
        self.over, self.user_at, self.pids = "", 0.0, []
        self.under = None      # the app under every click; None is the Dock

    def user_opens(self, app):
        self.over, self.user_at = app, time.time()

    def snapshot(self):
        return Scene(self.over, ()) if self.over else super().snapshot()

    def keys_go_to(self):
        return (7, self.over) if self.over else (5, self.app)

    def app_at(self, x, y):
        return self.under

    async def execute(self, cmd, frame):
        if self.over and cmd.verb in ("type", "press", "click") and self.under is None and cmd.verb != "click":
            self.actions.append(f"WRONG APP {cmd.raw}")
            return ActionResult(cmd)
        self.pids.append(self.only_pid)
        if cmd.verb == "open_app":
            self.over = ""
        return await super().execute(cmd, frame)


def cmd(verb, **args):
    return ActionCommand(verb=verb, args=args, raw=verb)


TYPE = cmd("type", text="hello")


def start(tmp_path, wait=0.3):
    async def yes(question):
        return True

    mac = TwoApps()
    rt, _, _ = make(tmp_path, mac=mac, approve=yes)
    rt._current_goal = "make a note that says hello"
    rt.user_touched = lambda since: mac.user_at > since
    guard, told = rt.executor, []

    async def announce(text, seconds):
        told.append(text)
    guard.announce, guard.back_wait_s = announce, wait

    async def do(c):
        return await guard.execute(c, mac.frame(0))
    return mac, guard, told, do


async def in_notes(mac, do):
    assert (await do(cmd("open_app", text="Notes"))).ok
    x, y = map(int, mac.where("New Note").split())
    assert (await do(cmd("click", x=x, y=y))).ok
    assert (await do(TYPE)).ok


@pytest.mark.parametrize("step", [TYPE, cmd("press", keys=["enter"])])
def test_nothing_is_typed_after_the_user_switches(tmp_path, step):
    async def go():
        mac, guard, told, do = start(tmp_path)
        await in_notes(mac, do)
        assert mac.pids[-1] == 5                       # the typing itself may only reach Notes too
        mac.user_opens("Google Chrome")
        r = await do(step)
        assert not r.ok and "Google Chrome" in r.error and "Notes" in r.error
        assert "go back to Notes" in told[0] and told[-1] == ""
        t0 = time.monotonic()
        assert not (await do(step)).ok and time.monotonic() - t0 < 0.2   # the rest of that answer doesn't wait again
        guard.new_answer()
        assert not (await do(step)).ok                 # looking again is no permission to type into Chrome
        assert not any("WRONG" in a for a in mac.actions)
        guard.new_answer()
        assert (await do(cmd("open_app", text="Notes"))).ok and (await do(TYPE)).ok   # going back on purpose is
    asyncio.run(go())


def test_it_goes_on_when_the_user_comes_back(tmp_path):
    async def go():
        mac, guard, told, do = start(tmp_path, wait=5)
        await in_notes(mac, do)
        mac.user_opens("Google Chrome")
        asyncio.get_running_loop().call_later(0.3, lambda: setattr(mac, "over", ""))
        t0 = time.monotonic()
        r = await do(TYPE)
        assert not r.ok and "back in Notes" in r.error and time.monotonic() - t0 < 2
        guard.new_answer()
        assert (await do(TYPE)).ok
    asyncio.run(go())


def test_a_click_may_go_back_but_not_into_the_users_app(tmp_path):
    async def go():
        mac, guard, _, do = start(tmp_path)
        await in_notes(mac, do)
        mac.user_opens("Google Chrome")
        mac.under = (7, "Google Chrome")
        assert not (await do(cmd("click", x=500, y=500))).ok
        for under in ((5, "Notes"), None):             # its own window, or the Dock
            guard.new_answer()
            mac.under = under
            assert (await do(cmd("click", x=900, y=900))).ok
    asyncio.run(go())


def test_encores_own_switch_is_no_reason_to_wait(tmp_path):
    async def go():
        mac, _, told, do = start(tmp_path)
        await in_notes(mac, do)
        mac.over = "Google Chrome"                     # a link it clicked opened the browser; the user did nothing
        await do(cmd("scroll", x=500, y=500, dx=0, dy=100))
        assert not told
    asyncio.run(go())


def test_a_switch_while_an_app_opens_is_not_mistaken_for_that_app(tmp_path, monkeypatch):
    monkeypatch.setattr("encore.guard.OPEN_WAIT_S", 0.4)

    async def go():
        mac, _, _, do = start(tmp_path)
        assert (await do(cmd("open_app", text="Notes"))).ok
        mac.user_opens("Google Chrome")
        assert not (await do(TYPE)).ok and not any("WRONG" in a for a in mac.actions)
    asyncio.run(go())


def test_a_new_task_starts_in_the_app_in_front(tmp_path):
    async def go():
        mac, guard, told, do = start(tmp_path)
        await in_notes(mac, do)
        mac.user_opens("Google Chrome")
        guard.new_task()
        await do(TYPE)
        assert not told
    asyncio.run(go())


def test_the_mac_stops_halfway_through_a_word(monkeypatch):
    Quartz = pytest.importorskip("Quartz")
    from encore.elements import MacElementSource
    from skydive_agent.actions.executor import MacOSExecutor

    sent, fronts = [], iter([(5, "Notes")] * 3 + [(7, "Chrome")] * 9)
    monkeypatch.setattr(Quartz, "CGEventPost", lambda tap, ev: sent.append(ev))   # nothing reaches the real Mac
    monkeypatch.setattr(MacElementSource, "_front_app", classmethod(lambda cls: next(fronts)))
    ex = MacOSExecutor()
    ex.only_pid = 5
    with pytest.raises(RuntimeError, match="after 3 of 5"):
        ex._type_text_sync("hello")
    assert len(sent) == 6                              # down and up for each of three letters
    with pytest.raises(RuntimeError):
        ex._press_keys_sync(["enter"])
    assert len(sent) == 6
