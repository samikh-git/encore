"""Nothing on screen goes to the model unless the user asks for something or turns Live on."""
import io
import time

from PIL import Image
from starlette.testclient import TestClient

from encore.runtime import EncoreRuntime
from skydive_agent.api.server import create_app
from skydive_agent.api.skydive_session import MEDIA_HEADER
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AgentConfig, AppConfig, ContextConfig, VADConfig


class CountingLLM:
    last_usage: dict = {}
    last_ttft_ms = 1.0

    def __init__(self):
        self.calls = 0

    async def stream_fast_action(self, messages):
        self.calls += 1
        yield "noop\n"

    async def aclose(self):
        return None


def jpeg(shade):
    buf = io.BytesIO()
    Image.new("RGB", (800, 500), (shade, 20, 20)).save(buf, "JPEG")
    return buf.getvalue()


def test_screen_changes_reach_the_model_only_while_live_is_on(tmp_path, monkeypatch):
    monkeypatch.setenv("SKYDIVE_ALLOWED_HOSTS", "testserver")
    llm = CountingLLM()
    cfg = AppConfig(
        vad=VADConfig(backend="energy"),
        context=ContextConfig(runs_dir=str(tmp_path)),
        agent=AgentConfig(proactive_screen_watch=True, watch_min_interval_s=0.0, watch_post_action_cooldown_s=0.0),
    )
    app = create_app(runtime=EncoreRuntime(cfg, llm=llm, asr=MockASR()))
    seq = 0

    def change_screen(ws):
        nonlocal seq
        for _ in range(4):
            seq += 1
            ws.send_bytes(MEDIA_HEADER.pack(1, float(seq), seq) + jpeg(seq * 20))
            ws.send_json({"type": "media.frame.meta", "data": {
                "seq": seq, "width": 800, "height": 500, "display": 1, "changed_rect": [0, 0, 800, 500]}})
            time.sleep(0.1)

    with TestClient(app) as client, client.websocket_connect("/v1/session") as ws:
        # exactly what the Mac app sends: it does not mention Live
        ws.send_json({"type": "session.create", "data": {"mode": "drive", "modes": ["drive", "dry-run"], "displays": []}})
        assert ws.receive_json()["type"] == "session.created"
        change_screen(ws)
        assert llm.calls == 0

        ws.send_json({"type": "live.start", "data": {}})
        change_screen(ws)
        assert llm.calls > 0

        ws.send_json({"type": "live.stop", "data": {}})
        time.sleep(0.2)
        before = llm.calls
        change_screen(ws)
        assert llm.calls == before
