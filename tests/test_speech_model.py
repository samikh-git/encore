"""Voice without the speech model: the app is told, a click downloads it, and nobody sees a raw error.

Uses the real speech engine, wrapper included, with a small stand-in file served from this Mac.
"""
import functools
import hashlib
import http.server
import threading

import pytest

pytest.importorskip("starlette")
from starlette.testclient import TestClient  # noqa: E402

from skydive_agent.agent.runtime import SkyDiveRuntime  # noqa: E402
from skydive_agent.api.server import create_app  # noqa: E402
from skydive_agent.audio import asr  # noqa: E402
from skydive_agent.config import AppConfig  # noqa: E402
from skydive_agent.context.history_store import HistoryStore  # noqa: E402

MODEL = b"model" * 200_000


class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


@pytest.fixture
def session(tmp_path, monkeypatch):
    site, folder = tmp_path / "site", tmp_path / "models"
    site.mkdir()
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Quiet, directory=str(site)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    monkeypatch.setattr(asr, "_SENSEVOICE_MIRRORS", (f"http://127.0.0.1:{server.server_port}",))
    monkeypatch.setattr(asr, "_SENSEVOICE_SHA256", {"model.int8.onnx": hashlib.sha256(MODEL).hexdigest()})
    monkeypatch.setattr(asr, "resolve_sensevoice_dir", lambda _="": folder)
    monkeypatch.setattr(asr.LocalSenseVoiceASR, "_ensure_loaded_sync", lambda self: None)
    cfg = AppConfig()
    cfg.asr.mode = "local"
    cfg.vad.backend = "energy"
    cfg.context.runs_dir = str(tmp_path)
    rt = SkyDiveRuntime(cfg, llm=object(), asr=asr.make_asr(cfg.asr), history=HistoryStore(tmp_path, session_id="s"))
    with TestClient(create_app(runtime=rt)) as client, client.websocket_connect("/v1/session") as ws:
        ask(ws, "session.create", live=False)
        yield ws, site, folder
    server.shutdown()


def ask(ws, kind, **data):
    ws.send_json({"type": kind, "id": "x", "ts": 0.0, "data": data})


def states(ws, *until):
    seen = []
    for _ in range(200):
        ev = ws.receive_json()
        assert ev["type"] != "error", ev
        if ev["type"] == "speech.state":
            seen.append(ev["data"]["state"])
            if seen[-1] in until:
                return seen
    pytest.fail(f"only saw {seen}")


def test_one_click_downloads_the_model(session):
    ws, site, folder = session
    (site / "tokens.txt").write_text("a 1\n")
    (site / "model.int8.onnx").write_bytes(MODEL)
    ask(ws, "speech.status")
    assert states(ws, "missing", "ready") == ["missing"]
    assert not folder.exists()  # nothing is fetched before the click
    ask(ws, "speech.download")
    assert states(ws, "ready", "failed")[-1] == "ready"
    assert (folder / "model.int8.onnx").read_bytes() == MODEL
    ask(ws, "speech.status")
    assert states(ws, "missing", "ready") == ["ready"]


def test_a_failed_or_altered_download_can_be_tried_again(session):
    ws, site, folder = session
    (site / "tokens.txt").write_text("a 1\n")
    (site / "model.int8.onnx").write_bytes(b"something else")
    ask(ws, "speech.download")
    assert states(ws, "ready", "failed")[-1] == "failed"
    assert not (folder / "model.int8.onnx").exists()
    (site / "model.int8.onnx").write_bytes(MODEL)
    ask(ws, "speech.download")
    assert states(ws, "ready", "failed")[-1] == "ready"


@pytest.mark.parametrize("live", [False, True])
def test_speaking_without_the_model_offers_it_instead_of_an_error(session, live):
    import numpy as np

    from skydive_agent.api.skydive_session import MEDIA_HEADER

    ws, _, _ = session
    if live:
        ask(ws, "live.start")
    voice = (np.sin(2 * np.pi * 220 * np.arange(12000) / 24000) * 12000).astype("<i2").tobytes()
    ws.send_bytes(MEDIA_HEADER.pack(2, 0.1, 1) + voice)
    ws.send_bytes(MEDIA_HEADER.pack(2, 0.6, 2) + bytes(24000 * 2))  # then a second of silence
    if not live:
        ask(ws, "input.audio.end")
    assert states(ws, "missing", "ready") == ["missing"]
