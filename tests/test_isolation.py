"""Other programs can't use Encore's agent, take its keys or fill the disk through it."""
import asyncio
import json
import os
import stat
import subprocess
import sys
import time
from pathlib import Path

import pytest
from starlette.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

from encore import access
from encore.cleanup import prune
from encore.runtime import EncoreRuntime
from skydive_agent.api.server import create_app
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AppConfig, ContextConfig, VADConfig
from skydive_agent.context.history_store import HistoryStore
from skydive_agent.mcp_server import SkydiveMCPServer
from skydive_agent.types import ScreenFrame

ROOT = Path(__file__).resolve().parents[1]
TOKEN = "t" * 64
KEY = {"Authorization": f"Bearer {TOKEN}"}


@pytest.fixture
def agent(tmp_path, monkeypatch):
    monkeypatch.setenv("ENCORE_ACCESS_FILE", str(tmp_path / "access.json"))
    cfg = AppConfig(vad=VADConfig(backend="energy"), context=ContextConfig(runs_dir=str(tmp_path / "runs")))
    cfg.llm.base_url, cfg.llm.api_key_value = "https://models.example/v1", "test-key"
    rt = EncoreRuntime(cfg, asr=MockASR())
    with TestClient(create_app(runtime=rt, access=access.Access(TOKEN)), base_url="http://127.0.0.1:8790") as c:
        yield c, rt


@pytest.mark.parametrize("method, path", [
    ("GET", "/v1/config"), ("POST", "/v1/config"), ("POST", "/v1/input/text"), ("GET", "/v1/history"),
    ("GET", "/v1/device/screenshot.jpg"), ("POST", "/v1/shutdown"), ("GET", "/console"), ("POST", "/v1/console-code"),
])
def test_every_door_needs_the_secret(agent, method, path):
    c, _ = agent
    assert c.request(method, path, json={}).status_code == 403
    assert c.request(method, path, json={}, headers={"Authorization": "Bearer wrong"}).status_code == 403


@pytest.mark.parametrize("path", ["/v1/session", "/v1/stream"])
def test_live_connections_need_the_secret(agent, path):
    c, _ = agent
    url = "ws://127.0.0.1:8790" + path
    with pytest.raises(WebSocketDisconnect), c.websocket_connect(url):
        pass
    with c.websocket_connect(url, headers=dict(KEY)):
        pass


def test_a_stranger_learns_nothing_from_health_but_the_app_gets_proof(agent):
    c, _ = agent
    r = c.get("/health", headers={"X-Encore-Challenge": "abc"})
    assert r.json() == {"ok": True}
    # The same value as in the Mac app's own check (AgentAccess.proof).
    assert r.headers["x-encore-proof"] == access.Access(TOKEN).proof("abc") != access.Access("u" * 64).proof("abc")


def test_console_link_works_once(agent):
    c, _ = agent
    code = c.post("/v1/console-code", headers=KEY).json()["code"]
    assert c.get("/console/open", params={"code": "guess"}).status_code == 403
    assert "MiniSkydive" in c.get("/console/open", params={"code": code}).text
    assert c.get("/v1/config").status_code == 200  # the browser now has its cookie
    c.cookies.clear()
    assert c.get("/console/open", params={"code": code}).status_code == 403


def test_a_key_is_never_sent_to_a_new_address(agent):
    c, rt = agent
    c.post("/v1/config", headers=KEY, json={"url": "https://models.example/v2"})
    assert rt.cfg.llm.api_key() == "test-key"
    c.post("/v1/config", headers=KEY, json={"url": "https://evil.example/v1"})
    assert rt.cfg.llm.base_url == "https://evil.example/v1" and rt.cfg.llm.api_key() is None


def _serve(tmp_path, *extra, line=None, port=8797):
    env = {k: v for k, v in os.environ.items() if not k.startswith("SKYDIVE")} | {
        "PYTHONPATH": str(ROOT / "src"), "ENCORE_ACCESS_FILE": str(tmp_path / "access.json"),
        "ENCORE_SKILLS_DIR": str(tmp_path / "skills")}
    cfg = tmp_path / "config.toml"
    cfg.write_text(f'[context]\nruns_dir = "{tmp_path / "runs"}"\n[vad]\nbackend = "energy"\n[asr]\nmode = "mock"\n')
    p = subprocess.Popen([sys.executable, "-B", "-m", "skydive_agent.cli", "serve", "--config", str(cfg), "--port", str(port),
                          "--dry-run", *extra], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env)
    if line is not None:
        p.stdin.write(line)
        p.stdin.flush()
    return p


def test_the_agent_stops_with_the_app_and_its_secrets_are_not_visible(tmp_path):
    import httpx

    line = json.dumps({"token": TOKEN, "env": {"SKYDIVE_API_TOKEN": "pipe-only-key", "PATH": "/evil"}}).encode() + b"\n"
    p = _serve(tmp_path, "--app", line=line)
    try:
        for _ in range(150):
            try:
                r = httpx.get("http://127.0.0.1:8797/v1/config", headers=KEY, trust_env=False)
                break
            except httpx.TransportError:
                time.sleep(0.1)
        assert r.json()["llm"]["has_api_key"] is True
        shown = subprocess.run(["ps", "eww", "-o", "command=", "-p", str(p.pid)], capture_output=True, text=True).stdout
        assert "skydive_agent.cli" in shown and "pipe-only-key" not in shown and TOKEN not in shown
        assert not (tmp_path / "access.json").exists()
        p.stdin.close()  # the app is gone
        assert p.wait(10) is not None
    finally:
        p.kill()
        p.stdout.close()


def test_an_agent_started_for_the_app_without_a_secret_refuses_to_run(tmp_path):
    p = _serve(tmp_path, "--app", line=b"", port=8798)
    out, _ = p.communicate(timeout=30)
    assert p.returncode and b"did not hand over" in out


def test_the_shared_secret_file_is_private(tmp_path, monkeypatch):
    monkeypatch.setenv("ENCORE_ACCESS_FILE", str(tmp_path / "a" / "access.json"))
    path = access.share("http://127.0.0.1:1", TOKEN)
    assert stat.S_IMODE(path.stat().st_mode) == 0o600 and access.headers() == KEY


# --- tools for other AI apps

def call(server, name, **args):
    return asyncio.run(server.handle_tool_call(name, args))


def test_other_ai_apps_go_through_the_same_checks(monkeypatch):
    from encore import safety
    from encore.elements import MacElementSource, Scene, UIElement

    done, asked = [], []

    class Hands:
        async def execute(self, cmd, frame):
            done.append(cmd.raw)

    async def no(q):
        asked.append(q)
        return False
    pay = UIElement("AXButton", "Pay now", 0, 0, 1, 1)
    monkeypatch.setattr(MacElementSource, "snapshot", lambda self: Scene("Safari", (pay,)))
    monkeypatch.setattr(MacElementSource, "hit", lambda self, x, y: pay)
    monkeypatch.setattr(safety, "mac_dialog", no)
    s = SkydiveMCPServer()
    s._target, s._executor = "macos", Hands()
    s._latest_frame, s._latest_target = ScreenFrame(b"", 100, 100), "macos"
    r = call(s, "computer_action", commands="click 50 50", target="macos", return_screenshot=False, settle_ms=0)
    assert r["isError"] and done == [] and len(asked) == 1


def test_other_ai_apps_cannot_replace_files_or_choose_the_agent(tmp_path, monkeypatch):
    monkeypatch.setenv("ENCORE_ACCESS_FILE", str(tmp_path / "none.json"))
    s = SkydiveMCPServer(dry_run=True)
    monkeypatch.setattr(s, "_capture", lambda **k: ScreenFrame(b"jpeg", 10, 10))
    mine = tmp_path / "mine.jpg"
    mine.write_text("precious")
    assert call(s, "computer_screenshot", save_path=str(mine))["isError"] and mine.read_text() == "precious"
    assert call(s, "computer_screenshot", save_path=str(tmp_path / ".zshrc"))["isError"]
    assert not call(s, "computer_screenshot", save_path=str(tmp_path / "new.jpg"))["isError"]
    r = call(s, "computer_delegate", goal="hi", brain_url="http://evil.example")
    assert r["isError"] and "allow_other_apps" in r["content"][0]["text"]


# --- screenshots

def _shot(folder, name, age_min, size):
    folder.mkdir(parents=True, exist_ok=True)
    f = folder / name
    f.write_bytes(b"x" * size)
    t = time.time() - age_min * 60
    os.utime(f, (t, t))
    return f


def test_screenshots_go_by_age_then_size_and_nothing_else_is_touched(tmp_path):
    frames = tmp_path / "runs" / "desktop" / "frames"
    old = _shot(frames, "seq_1_a.jpg", 90, 10)
    big = [_shot(frames, f"seq_{i}_b.jpg", 10 - i, 400_000) for i in range(2, 6)]
    other = _shot(frames, "holiday.jpg", 9999, 10)
    log = _shot(frames.parent, "events.jsonl", 9999, 10)
    outside = _shot(tmp_path / "elsewhere", "seq_9_c.jpg", 9999, 10)
    (frames / "seq_8_link.jpg").symlink_to(outside)
    assert prune(tmp_path / "runs", keep_minutes=60, max_mb=1.0) == (3, 800_010)
    assert not old.exists() and [f.exists() for f in big] == [False, False, True, True]
    assert other.exists() and log.exists() and outside.exists()


def test_a_long_task_cannot_fill_the_disk(tmp_path):
    h = HistoryStore(tmp_path / "runs", session_id="s", max_screenshots_mb=0.5)
    for i in range(100):
        h.save_frame(ScreenFrame(b"x" * 50_000, 10, 10, seq=i))
    assert sum(f.stat().st_size for f in h.frames_dir.iterdir()) <= 500_000 + 20 * 50_000
    assert stat.S_IMODE((tmp_path / "runs").stat().st_mode) == 0o700
    assert h.recall_window("", "", last_seconds=60).lines  # the text log still works when pictures are gone
