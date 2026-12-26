"""Pick mode: two choices and "Neither" have to reach every request, and nothing runs before "Do it"."""
import asyncio
import functools
import json
import time
from types import SimpleNamespace

import pytest

pytest.importorskip("starlette")
from starlette.testclient import TestClient  # noqa: E402

from encore.pick import moments, report, suggest  # noqa: E402
from encore.pick.picker import NONE, Picker  # noqa: E402
from encore.pick.suggest import Candidate, Past, arrange, combine, habits, same_key  # noqa: E402
from sim import SimMac, make  # noqa: E402
from skydive_agent.api.server import create_app  # noqa: E402

def sync(test):
    @functools.wraps(test)
    def run(*args, **kw):
        asyncio.run(test(*args, **kw))
    return run


IDEAS = [("Reply to this email", "Reply", .3), ("Archive this email", "Tidy", .1), ("Find mail from Ana", "Find", .1),
         ("Find mail with files", "Find", .08), ("Show unread mail", "Find", .07), ("Turn on dark mode", "Settings", .05),
         ("Turn off Wi-Fi", "Settings", .04)]


class Ideas:
    """Stands in for the model."""
    def __init__(self, rows=IDEAS, delay=0.0, broken=False):
        self.rows, self.delay, self.broken, self.asked = rows, delay, broken, []

    async def ask_json(self, messages, *, max_tokens=700):
        self.asked.append(messages[1]["content"])
        await asyncio.sleep(self.delay)
        if self.broken:
            raise RuntimeError("no")
        facts = json.loads(messages[1]["content"])
        rows = [] if facts.get("only_in_app") or facts.get("typed") else self.rows
        return json.dumps({"suggestions": [{"text": t, "group": g, "p": p} for t, g, p in rows]})


class Round:
    def __init__(self, llm=None, past=(), apps=("Mail", "Notes", "Music")):
        self.ran, self.logged, self.sent, self.apps = [], [], [], list(apps)

        async def emit(kind, **d):
            self.sent.append((kind, d))

        async def run(text):
            self.ran.append(text)
        self.p = Picker(llm=llm or Ideas(), elements=SimMac(), past=lambda: list(past), notes=lambda: [], skills=lambda: [],
                        open_apps=lambda: self.apps, installed_apps=lambda: [], emit=emit, run=run,
                        log=lambda kind, **d: self.logged.append((kind, d)))

    async def start(self):
        self.p.open()
        await self.p.settled()
        return self

    @property
    def labels(self):
        return [o.label for o in self.p.screen.options]

    async def pick(self, what):
        place = NONE if what == NONE else self.labels.index(what) + 1
        assert self.p.pick(place, self.p.screen.id)
        await self.p.settled()

    async def spell(self, letter):
        typed = self.p.typed
        while self.p.screen.kind != "letters":
            await self.pick(NONE)
        while (s := self.p.screen).kind == "letters" and self.p.typed == typed:
            await self.pick(self.labels[next(i for i, part in enumerate(self.p._parts(s.letters)) if letter in part)])


# --- what is offered

def test_likely_requests_get_their_own_place_and_the_rest_are_grouped():
    options, left = arrange(combine([Candidate(*r) for r in IDEAS], {}, 0))
    assert len(options) == 2 and not left
    assert "Reply to this email" in [o.label for o in options]
    assert sorted(c.text for o in options for c in o.items) == sorted(t for t, _, _ in IDEAS)


@pytest.mark.parametrize("n", range(1, 13))
@pytest.mark.parametrize("groups", [1, 2, 3, 5, 12])
def test_opening_a_group_always_leaves_fewer(n, groups):
    cands = [Candidate(f"request {i}", f"g{i % groups}", (n - i) / n) for i in range(n)]
    options, left = arrange(cands)
    assert 1 <= len(options) <= 2
    assert all(len(o.items) < n for o in options) or n == 1
    assert sorted(c.text for o in options for c in o.items) + sorted(c.text for c in left) and \
        sum(len(o.items) for o in options) + len(left) == n


def test_the_same_request_in_other_words_counts_once():
    out = combine([Candidate("Open the Downloads", "Open", .5), Candidate("open downloads", "Files", .5)], {"Please open downloads": 1.0}, .5)
    assert len(out) == 1 and out[0].p == pytest.approx(1)
    assert same_key("move A to B") != same_key("move B to A")


def test_habits_take_over_slowly_and_stand_alone_without_the_model():
    habit = {"Play jazz": 1.0}
    ideas = [Candidate("Open Mail", "Open", 1.0)]
    assert combine(ideas, habit, .1)[0].text == "Open Mail"
    assert combine(ideas, habit, .9)[0].text == "Play jazz"
    assert combine([], habit, 0)[0].text == "Play jazz"
    assert suggest.habit_share([Past("x y", "Mail", 0)] * 10, "Mail") == .5


def test_habits_prefer_this_app_and_recent_days():
    now = time.time()
    past = [Past("Play jazz", "Music", now), Past("Archive this", "Mail", now), Past("Old thing", "Mail", now - 90 * 86400)]
    order = list(habits(past, "Mail", now))
    assert order == ["Archive this", "Play jazz", "Old thing"]


def test_the_log_is_read_whichever_line_comes_first(tmp_path):
    log = tmp_path / "events.jsonl"
    rows = [("request_app", 1, "Play some jazz", "Music"), ("user_input", 2, "Play some jazz", ""), ("user_input", 50, "Open my mail", ""),
            ("request_app", 51, "Open my mail", "Finder"), ("request_app", 200, "Spoken live here", "Notes")]
    log.write_text("broken\n" + "\n".join(json.dumps({"kind": k, "ts": t, "text": x, "app": a, "source": "text"}) for k, t, x, a in rows))
    assert [(p.text, p.app) for p in suggest.read_past(log)] == [
        ("Play some jazz", "Music"), ("Open my mail", "Finder"), ("Spoken live here", "Notes")]


def test_field_contents_never_reach_the_model():
    mac = SimMac()
    mac.app, mac.text["Message"] = "Messages", "my secret plan"
    assert "secret" not in str(suggest.control_names(mac.snapshot())) and "Send" in suggest.control_names(mac.snapshot())
    mac.app, mac.focus = "Login", "AXSecureTextField:password"
    assert suggest.control_names(mac.snapshot()) == []


# --- a round

@sync
async def test_nothing_runs_before_do_it():
    r = await Round().start()
    await r.pick("Reply to this email")
    assert r.p.screen.kind == "confirm" and r.labels == ["Do it", "Back"] and not r.ran
    await r.pick("Back")
    assert r.p.screen.kind == "suggest" and not r.ran
    await r.pick("Reply to this email")
    await r.pick("Do it")
    assert r.ran == ["Reply to this email"] and r.p.closed
    assert r.sent[-1] == ("pick.closed", {"reason": "done"})


@sync
async def test_late_double_and_impossible_picks_are_ignored():
    r = await Round().start()
    first = r.p.screen.id
    place = r.labels.index("Reply to this email") + 1
    assert r.p.pick(place, first)
    assert not r.p.pick(place, first)      # still being worked out
    await r.p.settled()
    assert not r.p.pick(1, first)          # would have been "Do it"
    for bad in (0, NONE, 4, 9, -1):
        assert not r.p.pick(bad, r.p.screen.id)
    assert not r.ran
    await r.p.close()
    assert not r.p.pick(1, r.p.screen.id) and not r.ran


@sync
async def test_none_of_these_never_repeats_an_option():
    r = await Round(past=[Past(f"Habit number{i} here", "Finder", time.time()) for i in range(9)]).start()
    seen = set()
    while r.p.screen.kind == "suggest":
        now = {c.text for o in r.p.screen.options for c in o.items}
        assert not now & seen
        seen |= now
        await r.pick(NONE)
    assert r.p.screen.kind == "apps" and r.labels == ["Mail", "Notes"]
    await r.pick(NONE)
    assert r.p.screen.kind == "apps" and "Music" in r.labels
    await r.pick(NONE)
    assert r.p.screen.kind == "letters"


@sync
async def test_a_wrong_group_can_be_left():
    r = await Round(Ideas([(f"Do thing number{i}", f"Kind{i % 4}", .1) for i in range(10)])).start()
    await r.pick(NONE)
    a, b = [o for o in r.p.screen.options if len(o.items) > 1][:2]
    await r.pick(a.label)
    for _ in range(4):
        if {c.text for c in b.items} & {c.text for o in r.p.screen.options for c in o.items}:
            return
        await r.pick(NONE)
    pytest.fail("the other group is gone")


@sync
async def test_an_app_can_always_be_opened():
    r = await Round().start()
    while "Music" not in r.labels:
        await r.pick(NONE)
    await r.pick("Music")
    await r.pick("Open Music")
    await r.pick("Do it")
    assert r.ran == ["Open Music"] and r.p.picks <= 6


@sync
async def test_letters_reach_a_request_nobody_suggested():
    r = await Round().start()
    want = "buy milk"
    for i, letter in enumerate(want):
        await r.spell(letter)
        assert r.p.typed == want[:i + 1]
    await r.pick(want)
    await r.pick("Do it")
    assert r.ran == [want]


@sync
async def test_letters_find_what_was_hidden_in_a_group_turned_down():
    r = await Round().start()
    await r.spell("w")
    assert "Turn off Wi-Fi" in r.labels


@sync
async def test_deleting_a_letter():
    r = await Round(Ideas(rows=[])).start()
    await r.spell("q")
    assert r.p.typed == "q" and r.p.screen.kind == "letters"
    await r.pick(NONE)
    assert r.p.typed == ""


@sync
async def test_a_broken_or_slow_model_leaves_the_habits(monkeypatch):
    monkeypatch.setattr(suggest.ask_model, "__kwdefaults__", {"timeout_s": .05})
    past = [Past("Play some jazz", "Finder", time.time())]
    for llm in (Ideas(broken=True), Ideas(delay=5), object()):
        r = await Round(llm, past).start()
        assert r.labels == ["Play some jazz"]


@sync
async def test_with_nothing_to_go_on_there_are_still_apps_and_letters():
    assert (await Round(Ideas(rows=[])).start()).p.screen.kind == "apps"
    assert (await Round(Ideas(rows=[]), apps=()).start()).p.screen.kind == "letters"


@sync
async def test_first_come_the_two_likeliest_by_themselves_and_chance_says_which_is_on_top():
    tops = set()
    for _ in range(30):
        r = await Round().start()
        assert set(r.labels) == {"Reply to this email", "Archive this email"} or set(r.labels) == {"Reply to this email", "Find mail from Ana"}
        assert all(len(o.items) == 1 for o in r.p.screen.options)
        tops.add(r.labels[0])
    assert len(tops) == 2


@pytest.mark.parametrize("text,p", [(t, p) for t, _, p in IDEAS])
@sync
async def test_every_suggestion_is_reached_in_a_few_picks(text, p):
    r = await Round().start()
    while text not in r.labels:
        inside = [o.label for o in r.p.screen.options if text in [c.text for c in o.items]]
        await r.pick(inside[0] if inside else NONE)
    await r.pick(text)
    await r.pick("Do it")
    assert r.ran == [text] and r.p.picks <= 5


@sync
async def test_every_letter_is_two_way_picks_away():
    r = await Round(Ideas(rows=[]), apps=()).start()
    for letter in suggest.LETTERS[:-1]:
        before = r.p.picks
        await r.spell(letter)
        assert r.p.typed == letter and r.p.picks - before <= 6
        while r.p.typed:
            await r.pick(NONE)


@sync
async def test_the_log_gives_comparisons_and_back_takes_one_back(tmp_path):
    r = await Round().start()
    first = r.labels
    await r.pick(first[1])
    await r.pick("Back")
    await r.pick(first[0])
    await r.pick("Do it")
    other = await Round().start()
    await other.pick(NONE)
    log = tmp_path / "e.jsonl"
    log.write_text("\n".join(json.dumps({"kind": k, "ts": 1.0, **d}) for k, d in r.logged + other.logged))
    kept, neither = report.read_pairs(log)
    assert [kept.top, kept.bottom] == first and kept.took == first[0] and kept.seconds >= 0
    assert (kept.p_top > kept.p_bottom) == (first[0] == "Reply to this email")
    assert neither.took == "" and report.compare([kept, neither]).startswith("2 comparisons, neither in 50%.")
    assert report.read_pairs(tmp_path / "none") == [] and report.compare([]) == ""


@sync
async def test_back_leaves_an_earlier_comparison_when_the_undone_pick_was_not_one(tmp_path):
    r = await Round().start()
    first = r.labels
    await r.pick(NONE)
    options = r.p.screen.options
    assert sorted(len(o.items) > 1 for o in options) == [False, True]   # a single request next to a group: no comparison
    await r.pick(next(o.label for o in options if len(o.items) == 1))
    assert r.p.screen.kind == "confirm"
    await r.pick("Back")
    log = tmp_path / "e.jsonl"
    log.write_text("\n".join(json.dumps({"kind": k, "ts": 1.0, **d}) for k, d in r.logged))
    pairs = report.read_pairs(log)
    assert [(p.top, p.bottom, p.took) for p in pairs] == [(*first, "")]


# --- memory

NOON = time.mktime((2026, 12, 21, 12, 0, 0, 0, 0, 0))


def sittings(*texts, app="Finder", days=5):
    """The same few requests in a row, a minute apart, day after day."""
    out = []
    for d in range(days):
        for i, t in enumerate(texts):
            out.append(Past(t, app, NOON - (days - d) * 86400 + i * 60, texts[i - 1] if i else "", True))
    return out


def test_what_usually_comes_next_beats_what_is_asked_most():
    past = sittings("open downloads", "sort files by date", "empty the inbox") + [Past("play some jazz", "Finder", NOON - 5000 - i) for i in range(6)]
    past.sort(key=lambda p: p.ts)
    first = lambda d: next(iter(d))  # noqa: E731
    assert first(habits(past, "Finder", NOON)) == "play some jazz"
    now = [*past, Past("open downloads", "Finder", NOON - 60)]
    shares, weight = moments.likely(now, "Finder", NOON)
    assert first(shares) == "sort files by date"
    assert weight >= 5 / 8
    # Long after the last request it's a new subject, so only habit is left.
    assert moments.likely(now, "Finder", NOON + 3 * 3600)[0] == habits(now, "Finder", NOON + 3 * 3600)


def test_a_second_try_is_no_next_step_and_scattered_follow_ups_are_not_trusted():
    """From the real log: right after showing Downloads, it offered to show Downloads."""
    then = ["show my downloads in Finder"] * 5 + ["hello there", "open the first episode", "message me hello", "open music", "open applications"]
    past = []
    for i, t in enumerate(then):
        past += [Past("show my downloads in Finder", "", NOON - 9e4 - i * 9000), Past(t, "", NOON - 9e4 - i * 9000 + 60, "show my downloads in Finder", True)]
    past = sorted(past, key=lambda p: p.ts) + [Past("show my downloads in Finder", "Finder", NOON - 60, "", True)]
    shares, weight = moments.likely(past, "Finder", NOON)
    assert next(iter(shares)) != "show my downloads in Finder" and sum(shares.values()) == pytest.approx(1)
    assert weight < .15                     # so the model leads
    past[-1] = Past("show my downloads in Finder", "Finder", NOON - 60, "", False)
    assert next(iter(moments.likely(past, "Finder", NOON)[0])) == "show my downloads in Finder"   # it failed, so trying again is likely


def test_similar_moments_say_what_happened_then():
    past = [*sittings("open downloads", "sort files by date"), Past("send the report", "Mail", NOON - 90000), Past("open downloads", "Finder", NOON - 60)]
    found = moments.similar(past, "Finder", NOON)
    assert found[0] == {"asked": "sort files by date", "app": "Finder", "after": "open downloads", "worked": True, "times": 5}
    assert "send the report" not in json.dumps(found)
    assert moments.similar(past, "Music", NOON + 9999) == [] and moments.similar([], "", NOON) == []


def test_the_log_tells_what_came_before_and_how_it_ended(tmp_path):
    log = tmp_path / "e.jsonl"
    asked = lambda ts, t: dict(kind="user_input", ts=ts, source="text", text=t)  # noqa: E731
    check = lambda ts, ok: dict(kind="reflection", ts=ts, decision={"task_completed": ok})  # noqa: E731
    log.write_text("\n".join(map(json.dumps, [
        asked(1000, "open downloads"), check(1005, False), check(1009, True), asked(1060, "sort files"), check(1070, False),
        asked(9000, "play jazz"), dict(kind="reflection", ts=9001)])))
    assert [(p.text, p.before, p.worked) for p in suggest.read_past(log)] == [
        ("open downloads", "", True), ("sort files", "open downloads", False), ("play jazz", "", None)]


@sync
async def test_the_model_gets_the_moment_and_the_log_gets_the_odds():
    now = time.time()
    past = [Past("open downloads", "Finder", now - 9e4), Past("sort files by date", "Finder", now - 9e4 + 60, "open downloads", True),
            Past("open downloads", "Finder", now - 60, "", True)]
    llm = Ideas()
    r = await Round(llm, past).start()
    facts = json.loads(llm.asked[0])
    assert facts["just_before"] == [{"asked": "open downloads", "worked": True}]
    assert facts["similar_moments"][0]["asked"] == "sort files by date"
    screen = next(d for k, d in r.logged if k == "pick_screen")
    assert [len(x) for x in screen["p"]] == [len(x) for x in screen["shown"]] == [len(x) for x in screen["habit"]]
    p, habit = (sum(map(sum, screen[k])) for k in ("p", "habit"))
    assert .3 < p <= 1.01 and 0 < habit < p
    assert all(h <= q + .002 for a, b in zip(screen["habit"], screen["p"]) for h, q in zip(a, b))


def test_the_goal_line_is_read_and_never_needed():
    assert suggest.finishing('{"finishing": "Tidy the  \\"old\\" files", "suggestions": []}').startswith("Tidy the")
    assert suggest.finishing('{"suggestions": []}') == "" == suggest.finishing('{"finishing": 3}')


def test_the_past_alone_is_compared_fairly():
    n, ways = report.from_the_past(sittings("one thing", "two things", "three things", "four things", "five things", days=6))
    # The first day can't be known, which leaves 24 of 29.
    assert n == 29 and ways["habit and memory"] > max(ways["habit"], ways["most frequent"]) and ways["habit and memory"] > .6
    assert report.from_the_past([]) == (0, {"most frequent": 0, "habit": 0, "habit and memory": 0})


# --- in Encore's session

@pytest.fixture
def session(tmp_path, monkeypatch):
    from encore import access
    from encore.elements import MacElementSource
    from skydive_agent.api import skydive_session
    rt, mac, llm = make(tmp_path)

    async def fresh(_self, *a, **k):
        return mac.frame(0)
    begun, really = [], type(rt).submit_text

    async def submit(self, text, **kw):
        begun.append(self.picked)
        return await really(self, text, **kw)
    monkeypatch.setattr(type(rt), "submit_text", submit)
    rt.begun = begun
    # A session has its own executor, eyes and screen, so each is pointed at the pretend Mac.
    monkeypatch.setattr(skydive_session._SkydiveWireExecutor, "execute", lambda self, cmd, frame: mac.execute(cmd, frame))
    monkeypatch.setattr(skydive_session.SkydiveAppSession, "_provide_latest_frame", lambda self, seq: mac.frame(seq))
    monkeypatch.setattr(skydive_session.SkydiveAppSession, "_capture_fresh_frame", fresh)
    for name in ("snapshot", "front"):
        monkeypatch.setattr(MacElementSource, name, lambda self: mac.snapshot())
    monkeypatch.setattr(MacElementSource, "hit", lambda self, x, y: mac.hit(x, y))
    ideas = Ideas()
    llm.ask_json = ideas.ask_json
    llm.goal = "turn on dark mode"
    token = "t" * 40
    with TestClient(create_app(runtime=rt, access=access.Access(token)), base_url="http://127.0.0.1:8790") as client, \
            client.websocket_connect("ws://127.0.0.1:8790/v1/session", headers={"Authorization": f"Bearer {token}"}) as ws:
        say(ws, "session.create", live=False)
        yield ws, rt, mac, ideas


def say(ws, kind, **data):
    ws.send_json({"type": kind, "id": "x", "ts": 0.0, "data": data})


def until(ws, kind, **match):
    for _ in range(300):
        ev = ws.receive_json()
        assert ev["type"] != "error", ev
        assert ev["type"] != "task.outcome" or ev["data"]["outcome"] == "completed" or kind == "task.outcome", ev  # don't wait for ever
        if ev["type"] == kind and match.items() <= ev["data"].items():
            return ev["data"]
    pytest.fail(f"no {kind}")


def kinds(rt):
    path = rt.history.events_path
    return [json.loads(x)["kind"] for x in path.read_text().splitlines()] if path.exists() else []


def test_off_means_off(session):
    ws, rt, _, ideas = session
    say(ws, "pick.open")
    say(ws, "pick.choose", place=1, screen=1)
    say(ws, "pick.report")
    say(ws, "input.text.append", text="turn on dark mode")
    for _ in range(300):
        ev = ws.receive_json()
        assert not ev["type"].startswith("pick.")
        if ev["type"] == "task.updated" and ev["data"]["state"] == "done":
            break
    assert not ideas.asked
    assert not [k for k in kinds(rt) if k.startswith("pick") or k == "request_app"]


def choose(ws, screen, label):
    say(ws, "pick.choose", place=[o["label"] for o in screen["options"]].index(label) + 1, screen=screen["screen"])


def test_a_picked_request_runs_like_any_other(session):
    ws, rt, mac, ideas = session
    ideas.rows = [("turn on dark mode", "Settings", .9)]
    say(ws, "pick.enable", on=True)
    say(ws, "pick.open")
    choose(ws, until(ws, "pick.screen"), "turn on dark mode")
    choose(ws, until(ws, "pick.screen", view="confirm"), "Do it")
    until(ws, "pick.closed", reason="done")
    until(ws, "task.updated", state="done")
    assert mac.dark and rt.begun == [True]
    assert {"pick_open", "pick_screen", "pick", "pick_done", "request_app", "user_input"} <= set(kinds(rt))
    say(ws, "pick.report")
    assert "1 round" in until(ws, "pick.report")["text"]


def test_another_request_closes_the_panel(session):
    ws, rt, *_ = session
    say(ws, "pick.enable", on=True)
    say(ws, "pick.open")
    until(ws, "pick.screen")
    say(ws, "input.text.append", text="turn on dark mode")
    until(ws, "pick.closed", reason="other_request")
    until(ws, "task.updated", state="done")
    assert rt.begun == [False]


def test_turning_it_off_closes_the_panel(session):
    ws, *_ = session
    say(ws, "pick.enable", on=True)
    say(ws, "pick.open")
    until(ws, "pick.screen")
    say(ws, "pick.enable", on=False)
    until(ws, "pick.closed", reason="off")


# --- safety

@pytest.mark.parametrize("picked", [True, False])
@sync
async def test_a_picked_request_is_no_permission_to_send(tmp_path, picked):
    asked = []

    async def approve(question):
        asked.append(question)
        return False
    rt, mac, llm = make(tmp_path, approve=approve)
    told = []

    async def announce(text, seconds):
        told.append(text)
    rt._guard.announce, rt._guard.notice_s = announce, 0.01
    rt.picked = picked
    llm.goal = goal = "message mom saying hello"
    try:
        await asyncio.wait_for(rt.submit_text(goal), 20)
    finally:
        await rt.stop_current(reason="test")
    if picked:
        assert asked and not told and not mac.sent
    else:
        assert told and not asked and mac.sent == ["hello"]


@sync
async def test_a_picked_request_never_goes_on_by_itself(tmp_path):
    rt, _, llm = make(tmp_path)
    llm.goal = "turn on dark mode"
    for picked in (True, False):
        rt.picked = picked
        await rt.submit_text("tell me when the download is done")
        assert bool(rt._standing) is (not picked)
    await rt.stop_current(reason="test")


# --- the report

def test_the_report(tmp_path):
    log = tmp_path / "e.jsonl"
    rows = []
    for i in range(4):
        r, t = f"r{i}", 1000.0 + i
        rows += [dict(kind="pick_open", ts=t, round=r), dict(kind="pick_screen", ts=t, round=r, shown=[["Play jazz"], ["Open Mail", "Open Maps"]])]
        rows.append(dict(kind="pick_closed", ts=t, round=r, reason="user") if i == 3 else
                    dict(kind="pick_done", ts=t, round=r, text=["Open Maps", "play jazz", "Buy milk"][i], picks=i + 2, seconds=9))
    log.write_text("\n".join(map(json.dumps, rows)))
    m = report.measure(log)
    assert (m.rounds, m.first_screen, m.picks, m.given_up) == (4, pytest.approx(2 / 3), 3, .25)
    assert "4 rounds" in report.summary(log)
    assert report.summary(tmp_path / "none") == "Nothing yet."


def test_worse_headsets_do_worse():
    perfect, some, bad = (report.simulate([3, 4], e) for e in (0, .05, .2))
    assert perfect == (1, 0, 3.5)
    assert some[0] > bad[0] and some[1] < bad[1] and some[2] < bad[2]


def test_the_log_says_whether_a_pick_was_made_with_the_eyes() -> None:
    logged: list[dict[str, object]] = []
    picker = object.__new__(Picker)
    picker.closed, picker._work, picker.picks, picker.round = False, None, 0, "r"
    picker._shown_at = 0.0
    picker.screen = SimpleNamespace(id=1, none="Neither", options=[])  # type: ignore[assignment]
    picker._log = lambda kind, **d: logged.append(d)  # type: ignore[method-assign]
    picker._start = lambda work: work.close()  # type: ignore
    assert picker.pick(NONE, 1, by="eyes") and picker.pick(NONE, 1)
    assert [d["by"] for d in logged] == ["eyes", "hand"]
