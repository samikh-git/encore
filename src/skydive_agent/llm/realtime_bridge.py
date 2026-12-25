# Modified by the Encore project (2026-12-25): OpenAI's current Realtime format, safety checks know the request, clear errors.
"""Full-Duplex Realtime WebSocket Bridge for OpenAI Realtime API & Google Gemini Live API.

Runs completely side-by-side with the default `SkyDiveRuntime` HTTP Dual-Mode VLM engine
(zero modification to `runtime.py`, `memory.py`, or `reflector.py`):
  - `openai_realtime`: OpenAI `/v1/realtime` WebSocket (`input_audio_buffer.append` 24kHz PCM16,
    `conversation.item.create` live screen frames & text, `response.text.delta` / `audio_transcript.delta`)
  - `gemini_live`: Google `BidiGenerateContent` WebSocket (`realtimeInput` 16kHz PCM16 + live JPEG video frames,
    `clientContent` multi-step GUI continuation, `contextWindowCompression` + `sessionResumption` for 7x24 uptime)
  - Normalizes model coordinates on a `0..1000` grid (`X` horizontal, `Y` vertical) so server-side image
    resizing inside cloud Realtime APIs never causes pixel drift, then maps directly to the session's
    configured `coord_space` and dispatches line-by-line through `_SkydiveWireExecutor`!
"""
from __future__ import annotations

import asyncio
import base64
import importlib.util
import inspect
import json
import time
import urllib.request
from typing import Any, Awaitable, Callable
from urllib.parse import parse_qsl, urlencode, urlparse, urlunparse

from ..actions.parser import match_instant_clear, parse_action_line
from ..config import LLMConfig, sanitize_api_token, sanitize_ascii_field
from ..types import ActionCommand, ActionResult, ScreenFrame


OPENAI_MODEL = "gpt-realtime-2.1-mini"  # reads images and is the cheaper one
HEARD_WAIT_S = 3.0  # how long spoken words may take to arrive as text before an action goes on without them


def resolve_realtime_provider(cfg: LLMConfig) -> str | None:
    """Return `'openai_realtime'`, `'gemini_live'`, or `None` (standard HTTP VLM mode)."""
    dialect = (cfg.dialect or "").strip().lower()
    model = (cfg.model or "").strip().lower()
    url = (cfg.base_url or "").strip().lower()

    if dialect == "chatgpt":
        return None
    if dialect in ("gemini_live", "gemini-live"):
        return "gemini_live"
    if dialect in ("openai_realtime", "openai-realtime", "realtime"):
        return "openai_realtime"

    if "bidigeneratecontent" in url or ("gemini" in model and ("-live" in model or "_live" in model or model.endswith("live"))):
        return "gemini_live"
    if (url.startswith(("ws://", "wss://")) and "/realtime" in url) or ("realtime" in model and "gemini" not in model):
        return "openai_realtime"
    return None


def _is_loopback_url(url: str) -> bool:
    host = (urlparse(url).hostname or "").lower()
    return host in ("127.0.0.1", "localhost", "::1")


def resolve_ws_proxy(ws_url: str) -> str | None:
    """Resolve system/env proxy for WebSocket connections safely on Windows, macOS & Linux.

    On Windows 10/11 (Registry Internet Settings from Clash/v2rayN) and macOS, `getproxies()`
    often returns BOTH `socks` and `https`/`http`. Default `websockets` `proxy=True` prefers
    `socks`, which crashes with `ImportError: python-socks is required` when `python-socks`
    is not installed. Preferring `wss` -> `https` -> `http` uses stdlib HTTP CONNECT cleanly!
    """
    if _is_loopback_url(ws_url):
        return None
    parsed = urlparse(ws_url)
    port = parsed.port or (443 if parsed.scheme == "wss" else 80)
    if parsed.hostname and urllib.request.proxy_bypass(f"{parsed.hostname}:{port}"):
        return None
    proxies = urllib.request.getproxies()
    for scheme in ("wss", "https", "http", "ws"):
        cand = (proxies.get(scheme) or "").strip()
        if cand:
            if cand.startswith("socks") and importlib.util.find_spec("python_socks") is None:
                continue
            return cand
    socks_cand = (proxies.get("socks") or "").strip()
    if socks_cand and importlib.util.find_spec("python_socks") is not None:
        if socks_cand.startswith("http://"):
            return "socks5h://" + socks_cand[7:]
        return socks_cand
    return None


_STALE_DEFAULT_URLS = {
    "",
    "http://127.0.0.1:8000",
    "http://127.0.0.1:8000/v1",
    "http://localhost:8000",
    "http://localhost:8000/v1",
    "https://api.deepseek.com",
    "https://api.deepseek.com/v1",
}


def build_realtime_endpoint(cfg: LLMConfig, provider: str) -> tuple[str, dict[str, str]]:
    """Construct `(ws_url, headers)` for OpenAI Realtime or Google Gemini Live."""
    raw_url = sanitize_ascii_field(cfg.base_url).rstrip("/")
    model = sanitize_ascii_field(cfg.model)
    if model in ("", "your-vision-model"):
        model = "gemini-2.0-flash-live-001" if provider == "gemini_live" else OPENAI_MODEL
    token = sanitize_api_token(cfg.api_key())

    if provider == "gemini_live":
        if raw_url.startswith(("ws://", "wss://")) and "/v1/realtime" not in raw_url.lower():
            ws_url = raw_url
        else:
            ws_url = (
                "wss://generativelanguage.googleapis.com/ws/"
                "google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
            )
        parsed = urlparse(ws_url)
        q = dict(parse_qsl(parsed.query, keep_blank_values=True))
        if token and "key" not in q:
            q["key"] = token
        final_url = urlunparse(parsed._replace(query=urlencode(q)))
        headers: dict[str, str] = {}
        if token:
            headers["x-goog-api-key"] = token
        return final_url, headers

    # OpenAI Realtime (`/v1/realtime?model=...`)
    if raw_url.lower() in _STALE_DEFAULT_URLS or "generativelanguage.googleapis.com" in raw_url.lower():
        ws_url = "wss://api.openai.com/v1/realtime"
    elif raw_url.startswith(("ws://", "wss://")):
        ws_url = raw_url
        if not urlparse(ws_url).path or urlparse(ws_url).path == "/":
            ws_url = ws_url.rstrip("/") + "/v1/realtime"
    else:
        scheme_ws = "ws://" if raw_url.startswith("http://") else "wss://"
        stripped = raw_url.removeprefix("https://").removeprefix("http://") or "api.openai.com/v1"
        if not stripped.endswith("/realtime"):
            if stripped.endswith("/v1"):
                stripped = stripped + "/realtime"
            else:
                stripped = stripped.rstrip("/") + "/v1/realtime"
        ws_url = scheme_ws + stripped

    parsed = urlparse(ws_url)
    q = dict(parse_qsl(parsed.query, keep_blank_values=True))
    if model and "model" not in q:
        q["model"] = model
    final_url = urlunparse(parsed._replace(query=urlencode(q)))
    headers = {}  # the old "OpenAI-Beta" format was switched off in May 2026
    if token:
        headers["Authorization"] = f"Bearer {token}"
    return final_url, headers


def _connection_problem(status: int | None) -> str:
    if status in (401, 403):
        return "The service refused the API key. Check it in Settings, Model."
    if status in (400, 404):
        return "The service doesn't know this model or address. Check both in Settings, Model."
    if status == 429:
        return "The service says the limit or the credit of this key is used up."
    return "Could not reach the realtime service."


def build_realtime_system_prompt() -> str:
    return (
        "You are MiniSkydive, a real-time 7x24 desktop & mobile visual AI companion with direct GUI control.\n"
        "Output ONLY executable action lines (one command per line, NO markdown fences, NO prose explanations).\n"
        "All screen coordinates use a 0..1000 normalized grid where X is HORIZONTAL (0=left, 1000=right) "
        "and Y is VERTICAL (0=top, 1000=bottom).\n"
        "Allowed commands:\n"
        '  say "concise spoken/caption reply in user\'s language"\n'
        "  click X Y left\n"
        "  double_click X Y\n"
        "  right_click X Y\n"
        "  move X Y\n"
        "  drag X1 Y1 X2 Y2\n"
        "  scroll X Y DX DY\n"
        '  type "text to enter"\n'
        "  press ctrl+l\n"
        '  open_app "App Name"\n'
        '  open_url "https://..."\n'
        "  stroke X1 Y1 X2 Y2 X3 Y3 ...\n"
        "  circle CX CY R\n"
        '  label X Y "callout"\n'
        "  clear\n"
        "  wait 400\n"
        '  done "brief summary"\n'
        "  noop\n"
        "Rules:\n"
        "1. When answering a question or greeting without needing GUI clicks, emit `say \"...\"` followed by `done \"answered\"`.\n"
        "2. When performing GUI steps that change the screen (e.g. open_app, click), emit the immediate safe action(s) and stop so you can verify the updated screenshot on the next turn before emitting `done`.\n"
        "3. Always put horizontal X first and vertical Y second (`click X Y left`)."
    )


def _convert_norm1000_cmd_to_session_space(
    cmd: ActionCommand,
    frame: ScreenFrame | None,
    session_coord_space: str,
) -> ActionCommand:
    """Convert `0..1000` normalized model coordinates to pixel coordinates when session uses `coord_space='pixel'`."""
    if session_coord_space != "pixel":
        return cmd
    w = frame.width if frame and frame.width > 0 else 1280
    h = frame.height if frame and frame.height > 0 else 800

    def _mx(v: Any) -> int:
        f = float(v)
        # If model already emitted >1000 raw pixel, clamp within frame width
        if f > 1000.0:
            return max(0, min(w - 1, int(round(f))))
        return max(0, min(w - 1, int(round((max(0.0, min(1000.0, f)) / 1000.0) * max(1, w - 1)))))

    def _my(v: Any) -> int:
        f = float(v)
        if f > 1000.0:
            return max(0, min(h - 1, int(round(f))))
        return max(0, min(h - 1, int(round((max(0.0, min(1000.0, f)) / 1000.0) * max(1, h - 1)))))

    args = dict(cmd.args)
    if "x" in args and "y" in args and args["x"] is not None and args["y"] is not None:
        args["x"], args["y"] = _mx(args["x"]), _my(args["y"])
    if "x1" in args and "y1" in args:
        args["x1"], args["y1"] = _mx(args["x1"]), _my(args["y1"])
    if "x2" in args and "y2" in args:
        args["x2"], args["y2"] = _mx(args["x2"]), _my(args["y2"])
    if "cx" in args and "cy" in args:
        args["cx"], args["cy"] = _mx(args["cx"]), _my(args["cy"])
        if "r" in args:
            args["r"] = max(2, int(round(float(args["r"]) / 1000.0 * min(w, h))))
        if "rx" in args:
            args["rx"] = max(2, int(round(float(args["rx"]) / 1000.0 * w)))
        if "ry" in args:
            args["ry"] = max(2, int(round(float(args["ry"]) / 1000.0 * h)))
    if "points" in args and isinstance(args["points"], list):
        args["points"] = [(_mx(px), _my(py)) for px, py in args["points"]]
    return ActionCommand(verb=cmd.verb, args=args, raw=cmd.raw)


_NON_GUI_VERBS = {"say", "done", "noop", "clear", "pen", "marker", "label", "caption"}


class RealtimeSessionBridge:
    """Bidirectional WebSocket bridge connecting a `SkydiveAppSession` to OpenAI Realtime or Gemini Live."""

    def __init__(
        self,
        *,
        cfg_getter: Callable[[], LLMConfig],
        coord_space_getter: Callable[[], str],
        max_steps_getter: Callable[[], int],
        latest_frame_getter: Callable[[], ScreenFrame | None],
        fresh_frame_capturer: Callable[[int], Awaitable[ScreenFrame | None]],
        action_executor: Callable[[ActionCommand, ScreenFrame | None], Awaitable[ActionResult]],
        event_emitter: Callable[..., Awaitable[None]],
        label_setter: Callable[[str, str | None], Awaitable[None]],
        on_task_open: Callable[[str], Awaitable[None]],
        on_task_close: Callable[[str, str], Awaitable[None]],
        pcm24_to_16k: Callable[[bytes], bytes],
        on_request: Callable[[str | None], None] = lambda text: None,
        extra_instructions: Callable[[], str] = lambda: "",
    ) -> None:
        self._on_request = on_request  # what the user asked for; None when nothing was understood
        self._extra_instructions = extra_instructions
        self._problem = ""  # why the last connection failed, in words for the user
        self._response_id: str | None = None
        self._voice_turn = False
        self._heard = asyncio.Event()
        self._acting: asyncio.Task[ActionResult] | None = None
        self._turn_frame: ScreenFrame | None = None
        self._turn_errors: list[str] = []
        self._get_cfg = cfg_getter
        self._get_coord_space = coord_space_getter
        self._get_max_steps = max_steps_getter
        self._get_latest_frame = latest_frame_getter
        self._capture_fresh = fresh_frame_capturer
        self._execute_action = action_executor
        self._emit = event_emitter
        self._set_label = label_setter
        self._open_task = on_task_open
        self._close_task = on_task_close
        self._pcm24_to_16k = pcm24_to_16k

        self.provider: str | None = None
        self._ws: Any = None
        self._conn_task: asyncio.Task[Any] | None = None
        self._ready = asyncio.Event()
        self._send_lock = asyncio.Lock()
        self._closed = False

        self._resume_handle: str | None = None
        self._conn_sig: tuple[str, str, str, str] | None = None
        self._openai_supports_image: bool = True
        self._last_openai_goal: str = ""
        self._last_video_sent_at: float = 0.0
        self._frame_dirty_for_openai: bool = True
        self._last_openai_frame_seq: int = -1

        # Current turn / multi-step task tracking
        self._line_buf: str = ""
        self._turn_acted_gui: bool = False
        self._turn_saw_terminal: bool = False
        self._turn_any_cmd: bool = False
        self._step_count: int = 0
        self._turn_cancelled: bool = False
        self._active_turn_opened_task: bool = False
        self._gemini_transcript_buf: str = ""
        self._exec_queue: asyncio.Queue[str | None] = asyncio.Queue()
        self._exec_worker_task: asyncio.Task[Any] | None = None
        self._turn_t0: float = 0.0
        self.last_ttft_ms: float | None = None

    def active_provider(self) -> str | None:
        return resolve_realtime_provider(self._get_cfg())

    def _config_signature(self, prov: str) -> tuple[str, str, str, str]:
        cfg = self._get_cfg()
        ws_url, _ = build_realtime_endpoint(cfg, prov)
        return (prov, ws_url, sanitize_ascii_field(cfg.model), sanitize_api_token(cfg.api_key()))

    async def on_config_updated(self) -> None:
        prov = self.active_provider()
        if prov is None:
            await self._teardown_socket()
            self._conn_sig = None
            return
        if self._conn_sig is not None and self._config_signature(prov) != self._conn_sig:
            await self._teardown_socket()
            self._conn_sig = None

    async def ensure_connected(self) -> bool:
        prov = self.active_provider()
        if prov is None or self._closed:
            return False
        sig = self._config_signature(prov)
        if (
            self._ws is not None
            and self.provider == prov
            and self._conn_sig == sig
            and self._conn_task is not None
            and not self._conn_task.done()
        ):
            return True
        await self._teardown_socket()
        self.provider = prov
        self._conn_sig = sig
        self._openai_supports_image = True
        self._ready.clear()
        self._problem = ""
        self._conn_task = asyncio.create_task(self._connection_loop(prov, sig))
        try:
            await asyncio.wait_for(self._ready.wait(), timeout=8.0)
            return self._ws is not None and not self._problem
        except TimeoutError:
            self._problem = self._problem or "The service did not answer."
            return False

    async def _teardown_socket(self) -> None:
        ws = self._ws
        self._ws = None
        self._ready.clear()
        if ws is not None:
            try:
                await ws.close()
            except Exception:
                pass
        if self._conn_task is not None and not self._conn_task.done():
            self._conn_task.cancel()
            await asyncio.gather(self._conn_task, return_exceptions=True)
        self._conn_task = None
        if self._exec_worker_task is not None and not self._exec_worker_task.done():
            self._exec_worker_task.cancel()
            await asyncio.gather(self._exec_worker_task, return_exceptions=True)
        self._exec_worker_task = None

    async def aclose(self) -> None:
        self._closed = True
        await self._teardown_socket()

    async def _ws_send(self, obj: dict[str, Any]) -> bool:
        ws = self._ws
        if ws is None:
            return False
        raw = json.dumps(obj, ensure_ascii=False)
        async with self._send_lock:
            try:
                await ws.send(raw)
                return True
            except Exception:
                return False

    def _reset_turn_state(self, *, reset_steps: bool = False) -> None:
        self._line_buf = ""
        self._turn_acted_gui = False
        self._turn_saw_terminal = False
        self._turn_any_cmd = False
        self._turn_cancelled = False
        self._turn_errors = []
        self._turn_t0 = time.perf_counter()
        self.last_ttft_ms = None
        if reset_steps:
            self._step_count = 0

    async def cancel_current(self, reason: str = "user_stop") -> None:
        self._turn_cancelled = True
        self._line_buf = ""
        while not self._exec_queue.empty():
            try:
                self._exec_queue.get_nowait()
            except asyncio.QueueEmpty:
                break
        acting = self._acting
        if acting is not None and not acting.done():
            acting.cancel()  # also while a message is announced but not sent yet
        # Speaking makes the service stop its own answer, and clearing the audio would lose the first words.
        if self.provider == "openai_realtime" and self._ws is not None and reason != "barge_in":
            if self._response_id is not None:
                await self._ws_send({"type": "response.cancel", "response_id": self._response_id})
            await self._ws_send({"type": "input_audio_buffer.clear"})
        self._response_id = None
        if self._active_turn_opened_task:
            self._active_turn_opened_task = False
            await self._close_task("cancelled", reason)

    async def push_audio_24k(self, pcm24k: bytes) -> None:
        if not pcm24k or not await self.ensure_connected():
            return
        if self.provider == "gemini_live":
            pcm16k = self._pcm24_to_16k(pcm24k)
            b64 = base64.b64encode(pcm16k).decode("ascii")
            await self._ws_send(
                {
                    "realtimeInput": {
                        "audio": {
                            "mimeType": "audio/pcm;rate=16000",
                            "data": b64,
                        }
                    }
                }
            )
        elif self.provider == "openai_realtime":
            b64 = base64.b64encode(pcm24k).decode("ascii")
            await self._ws_send({"type": "input_audio_buffer.append", "audio": b64})

    async def push_frame(self, frame: ScreenFrame, change_ratio: float = 0.0) -> None:
        self._frame_dirty_for_openai = True
        if self.active_provider() != "gemini_live":
            return
        now = time.monotonic()
        # Stream changed screen frames into Gemini Live at ~1.25 FPS (or 3s heartbeat)
        if change_ratio < 0.015 and (now - self._last_video_sent_at) < 3.0:
            return
        if (now - self._last_video_sent_at) < 0.75:
            return
        if not await self.ensure_connected():
            return
        self._last_video_sent_at = now
        b64 = base64.b64encode(frame.jpeg_bytes).decode("ascii")
        await self._ws_send(
            {
                "realtimeInput": {
                    "video": {
                        "mimeType": "image/jpeg",
                        "data": b64,
                    }
                }
            }
        )

    async def _attach_openai_screen_item_if_needed(self, frame: ScreenFrame | None, *, force: bool = False) -> None:
        if frame is None or not self._openai_supports_image:
            return
        if not force and not self._frame_dirty_for_openai and frame.seq == self._last_openai_frame_seq:
            return
        self._frame_dirty_for_openai = False
        self._last_openai_frame_seq = frame.seq
        b64 = base64.b64encode(frame.jpeg_bytes).decode("ascii")
        await self._ws_send(
            {
                "type": "conversation.item.create",
                "item": {
                    "type": "message",
                    "role": "user",
                    "content": [
                        {
                            "type": "input_image",
                            "image_url": f"data:image/jpeg;base64,{b64}",
                        },
                        {
                            "type": "input_text",
                            "text": f"[Live screen frame seq={frame.seq} ({frame.width}x{frame.height}); coordinates 0..1000]",
                        },
                    ],
                },
            }
        )

    async def submit_text(self, text: str) -> bool:
        goal = text.strip()
        if not goal:
            return False
        if match_instant_clear(goal):
            await self._emit("ink.draw", shape="clear", params={})
            return True
        if not await self.ensure_connected():
            await self._emit(
                "error",
                code="realtime",
                message=self._problem or "Could not connect to the realtime service.",
            )
            return False

        await self.cancel_current(reason="superseded_by_new_input")
        self._reset_turn_state(reset_steps=True)
        self._active_turn_opened_task = True
        self._voice_turn = False
        await self._open_task(goal)
        self._on_request(goal)
        await self._set_label("Working", "Action")

        # Without Live no pictures come in by themselves, so the last one can be old.
        last = self._get_latest_frame()
        frame = await self._capture_fresh(last.seq + 1 if last else 1) or self._get_latest_frame()
        if self._turn_cancelled:
            return False
        self._turn_frame = frame
        if self.provider == "openai_realtime":
            self._last_openai_goal = goal
            content_parts: list[dict[str, Any]] = []
            if frame is not None and self._openai_supports_image:
                b64 = base64.b64encode(frame.jpeg_bytes).decode("ascii")
                content_parts.append({"type": "input_image", "image_url": f"data:image/jpeg;base64,{b64}"})
                self._frame_dirty_for_openai = False
                self._last_openai_frame_seq = frame.seq
            content_parts.append({"type": "input_text", "text": f"User request: {goal}\nEmit executable action line(s) now."})
            await self._ws_send(
                {
                    "type": "conversation.item.create",
                    "item": {"type": "message", "role": "user", "content": content_parts},
                }
            )
            await self._ws_send({"type": "response.create", "response": {"output_modalities": ["text"]}})
            return True

        # Gemini Live `clientContent`
        parts: list[dict[str, Any]] = []
        if frame is not None:
            b64 = base64.b64encode(frame.jpeg_bytes).decode("ascii")
            parts.append({"inlineData": {"mimeType": "image/jpeg", "data": b64}})
            self._last_video_sent_at = time.monotonic()
        parts.append({"text": f"User request: {goal}\nEmit executable action line(s) now."})
        await self._ws_send(
            {
                "clientContent": {
                    "turns": [{"role": "user", "parts": parts}],
                    "turnComplete": True,
                }
            }
        )
        return True

    def _enqueue_text_delta(self, chunk: str) -> None:
        if self._turn_cancelled or not chunk:
            return
        if self.last_ttft_ms is None and self._turn_t0 > 0:
            self.last_ttft_ms = round((time.perf_counter() - self._turn_t0) * 1000.0, 1)
        self._line_buf += chunk
        while "\n" in self._line_buf:
            line, self._line_buf = self._line_buf.split("\n", 1)
            stripped = line.strip()
            if stripped:
                self._exec_queue.put_nowait(stripped)

    def _enqueue_turn_complete(self) -> None:
        if self._turn_cancelled:
            self._line_buf = ""
            return
        rem = self._line_buf.strip()
        self._line_buf = ""
        if rem:
            self._exec_queue.put_nowait(rem)
        self._exec_queue.put_nowait(None)  # sentinel marking end of model turn

    async def _action_worker_loop(self) -> None:
        while not self._closed:
            item = await self._exec_queue.get()
            if item is None:
                await self._on_turn_finished()
                continue
            if self._turn_cancelled:
                continue
            raw_line = item.strip().strip("`")
            if not raw_line or raw_line.lower() in ("plaintext", "text", "bash"):
                continue
            parsed = parse_action_line(raw_line)
            if parsed is None:
                continue
            self._turn_any_cmd = True
            verb = parsed.verb.lower()
            if verb in ("done", "noop"):
                self._turn_saw_terminal = True
            elif verb not in _NON_GUI_VERBS:
                self._turn_acted_gui = True

            if self._voice_turn and verb != "noop":
                try:
                    await asyncio.wait_for(self._heard.wait(), HEARD_WAIT_S)
                except TimeoutError:
                    self._on_request(None)
                if self._turn_cancelled:
                    continue

            if not self._active_turn_opened_task and verb != "noop":
                self._active_turn_opened_task = True
                await self._open_task("Realtime voice command")

            frame = self._turn_frame or self._get_latest_frame()
            mapped_cmd = _convert_norm1000_cmd_to_session_space(parsed, frame, self._get_coord_space())
            self._acting = asyncio.ensure_future(self._execute_action(mapped_cmd, frame))
            try:
                result = await self._acting
            except asyncio.CancelledError:
                me = asyncio.current_task()
                if me is not None and me.cancelling():  # the connection is closing, not only this action
                    self._acting.cancel()
                    raise
                continue
            except Exception as exc:
                self._turn_errors.append(f"{raw_line[:80]}: {str(exc)[:160]}")
                continue
            finally:
                self._acting = None
            error = getattr(result, "error", None)
            if error and error.startswith("declined"):
                await self.cancel_current(reason="declined")  # a "no" ends the task
                await self._set_label("Listening", None)
            elif error:
                self._turn_errors.append(f"{raw_line[:80]}: {error[:160]}")

    async def _on_turn_finished(self) -> None:
        if self._turn_cancelled:
            return
        self._step_count += 1
        max_steps = max(1, self._get_max_steps())

        if self._turn_acted_gui and not self._turn_saw_terminal:
            if self._step_count >= max_steps:
                if self._active_turn_opened_task:
                    self._active_turn_opened_task = False
                    await self._close_task("max_steps", "max_steps")
                await self._set_label("Listening", None)
                return

            # Closed-loop GUI continuation: pull fresh post-action confirmation screenshot & request next step!
            await self._set_label("Working", "Planning")
            cur_seq = (self._get_latest_frame().seq + 1) if self._get_latest_frame() else self._step_count
            fresh = await self._capture_fresh(cur_seq)
            next_frame = fresh or self._get_latest_frame()
            if self._turn_cancelled:
                return
            failed = "".join(f" NOT DONE: {e}." for e in self._turn_errors)
            self._reset_turn_state(reset_steps=False)
            self._turn_frame = next_frame
            await self._set_label("Working", "Action")
            cont_prompt = (
                f"[Step {self._step_count}/{max_steps} executed.{failed} Inspect the updated screen above: "
                'emit the next required action line(s), or `done "completed"` if the goal is achieved.]'
            )
            if self.provider == "openai_realtime":
                await self._attach_openai_screen_item_if_needed(next_frame, force=True)
                await self._ws_send(
                    {
                        "type": "conversation.item.create",
                        "item": {
                            "type": "message",
                            "role": "user",
                            "content": [{"type": "input_text", "text": cont_prompt}],
                        },
                    }
                )
                await self._ws_send({"type": "response.create", "response": {"output_modalities": ["text"]}})
            elif self.provider == "gemini_live":
                parts: list[dict[str, Any]] = []
                if next_frame is not None:
                    b64 = base64.b64encode(next_frame.jpeg_bytes).decode("ascii")
                    parts.append({"inlineData": {"mimeType": "image/jpeg", "data": b64}})
                    self._last_video_sent_at = time.monotonic()
                parts.append({"text": cont_prompt})
                await self._ws_send(
                    {
                        "clientContent": {
                            "turns": [{"role": "user", "parts": parts}],
                            "turnComplete": True,
                        }
                    }
                )
            return

        if self._active_turn_opened_task:
            self._active_turn_opened_task = False
            await self._close_task("completed", "completed")
        await self._set_label("Listening", None)

    async def _connection_loop(self, provider: str, expected_sig: tuple[str, str, str, str]) -> None:
        import websockets

        self._exec_worker_task = asyncio.create_task(self._action_worker_loop())
        conn_params = inspect.signature(websockets.connect).parameters
        while not self._closed and self.active_provider() == provider and self._config_signature(provider) == expected_sig:
            cfg = self._get_cfg()
            ws_url, headers = build_realtime_endpoint(cfg, provider)
            ws_kwargs: dict[str, Any] = {"max_size": 24 * 1024 * 1024}
            if "additional_headers" in conn_params:
                ws_kwargs["additional_headers"] = headers
            elif "extra_headers" in conn_params:
                ws_kwargs["extra_headers"] = headers
            if "proxy" in conn_params:
                ws_kwargs["proxy"] = resolve_ws_proxy(ws_url)
            try:
                async with websockets.connect(ws_url, **ws_kwargs) as ws:
                    self._ws = ws
                    if provider == "openai_realtime":
                        await self._ws_send(
                            {
                                "type": "session.update",
                                "session": {
                                    "type": "realtime",
                                    "output_modalities": ["text"],
                                    "instructions": build_realtime_system_prompt() + self._extra_instructions(),
                                    "audio": {
                                        "input": {
                                            "format": {"type": "audio/pcm", "rate": 24000},
                                            "transcription": {"model": "gpt-transcribe"},
                                            "turn_detection": {
                                                "type": "server_vad",
                                                "threshold": 0.55,
                                                "prefix_padding_ms": 250,
                                                "silence_duration_ms": 450,
                                            },
                                        }
                                    },
                                    # Old screenshots would otherwise be paid for again at every step.
                                    "truncation": {
                                        "type": "retention_ratio",
                                        "retention_ratio": 0.5,
                                        "token_limits": {"post_instructions": 16000},
                                    },
                                },
                            }
                        )
                        await self._consume_openai_realtime(ws)  # ready once the service accepts these settings
                    else:
                        raw_model = sanitize_ascii_field(cfg.model) or "gemini-2.0-flash-live-001"
                        model_path = raw_model if raw_model.startswith("models/") else f"models/{raw_model}"
                        setup_obj: dict[str, Any] = {
                            "model": model_path,
                            "generationConfig": {
                                "responseModalities": ["TEXT"],
                                "temperature": 0.2,
                            },
                            "systemInstruction": {
                                "parts": [{"text": build_realtime_system_prompt() + self._extra_instructions()}],
                            },
                            "inputAudioTranscription": {},
                            "contextWindowCompression": {"slidingWindow": {}},
                        }
                        if self._resume_handle:
                            setup_obj["sessionResumption"] = {"handle": self._resume_handle}
                        else:
                            setup_obj["sessionResumption"] = {}
                        await self._ws_send({"setup": setup_obj})
                        await self._consume_gemini_live(ws)
                if self._problem:
                    self._ready.set()
                    break
                await asyncio.sleep(1.0)  # closed by the service, as it does after an hour
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                status = getattr(getattr(exc, "response", None), "status_code", None)
                # Not the error itself: Gemini's address has the key in it.
                print(f"[REALTIME:{provider}] Connection error: {type(exc).__name__} {status or ''}", flush=True)
                self._ws = None
                self._problem = _connection_problem(status)
                if status is not None and 400 <= status < 500 and status != 429:
                    self._ready.set()
                    break  # trying again can't help
                self._ready.set()  # unblock waiters cleanly on fatal auth/connect failure
                if self._closed:
                    break
                await asyncio.sleep(1.5)
            finally:
                self._ws = None

    async def _consume_openai_realtime(self, ws: Any) -> None:
        async for raw in ws:
            if isinstance(raw, bytes):
                raw = raw.decode("utf-8", errors="replace")
            ev = json.loads(raw)
            etype = str(ev.get("type") or "")

            if etype == "session.updated":
                self._problem = ""
                self._ready.set()
            elif etype == "response.created":
                if not self._turn_cancelled:
                    self._response_id = str((ev.get("response") or {}).get("id") or "")
            elif etype == "input_audio_buffer.speech_started":
                self._voice_turn = True
                self._heard.clear()
                await self.cancel_current(reason="barge_in")
                self._reset_turn_state(reset_steps=True)
                await self._emit("live.activity", who="user", active=True)
                await self._set_label("Listening", None)
                self._turn_frame = self._get_latest_frame() or await self._capture_fresh(1)
                await self._attach_openai_screen_item_if_needed(self._turn_frame, force=False)
            elif etype == "input_audio_buffer.speech_stopped":
                await self._emit("live.activity", who="user", active=False)
                self._turn_t0 = time.perf_counter()
            elif etype == "conversation.item.input_audio_transcription.completed":
                tr = str(ev.get("transcript") or "").strip()
                if self._voice_turn:
                    self._on_request(tr or None)
                    self._heard.set()
                if tr:
                    await self._emit("live.transcript", role="user", text=tr, final=True)
                    if not self._active_turn_opened_task:
                        self._active_turn_opened_task = True
                        await self._open_task(tr)
            elif etype == "conversation.item.input_audio_transcription.failed":
                if self._voice_turn:
                    self._on_request(None)
                    self._heard.set()
            elif etype == "response.output_text.delta":
                if ev.get("response_id") == self._response_id:  # not from an answer that was stopped
                    self._enqueue_text_delta(str(ev.get("delta") or ""))
            elif etype == "response.done":
                resp = ev.get("response") or {}
                if resp.get("id") != self._response_id:
                    continue
                self._response_id = None
                if resp.get("status") == "failed":
                    why = ((resp.get("status_details") or {}).get("error") or {})
                    await self._fail(str(why.get("message") or why.get("code") or "The model could not answer."))
                elif resp.get("status") != "cancelled":
                    self._enqueue_turn_complete()
            elif etype == "error":
                err_obj = ev.get("error") or {}
                msg = str(err_obj.get("message") or ev.get("message") or "Realtime API error")
                if "input_image" in msg and self._openai_supports_image:
                    # Graceful downgrade for audio/text-only OpenAI Realtime deployments
                    self._openai_supports_image = False
                    if self._last_openai_goal:
                        await self._ws_send(
                            {
                                "type": "conversation.item.create",
                                "item": {
                                    "type": "message",
                                    "role": "user",
                                    "content": [{"type": "input_text", "text": f"User request: {self._last_openai_goal}\nEmit executable action line(s) now."}],
                                },
                            }
                        )
                        await self._ws_send({"type": "response.create", "response": {"output_modalities": ["text"]}})
                    continue
                if not self._ready.is_set():  # the service refused the settings or the model
                    self._problem = msg[:200]
                    return
                if "cancel" not in msg.lower():
                    await self._fail(msg)

    async def _fail(self, message: str) -> None:
        """Says what went wrong, and doesn't leave the task hanging."""
        await self._emit("error", code="realtime", message=message[:200])
        if self._response_id is None:
            await self.cancel_current(reason="error")
            await self._set_label("Listening", None)

    async def _consume_gemini_live(self, ws: Any) -> None:
        async for raw in ws:
            if isinstance(raw, bytes):
                raw = raw.decode("utf-8", errors="replace")
            ev = json.loads(raw)

            if "setupComplete" in ev:
                self._ready.set()
                continue

            if "sessionResumptionUpdate" in ev:
                upd = ev["sessionResumptionUpdate"] or {}
                if upd.get("resumable") and upd.get("newHandle"):
                    self._resume_handle = str(upd["newHandle"])

            sc = ev.get("serverContent")
            if not isinstance(sc, dict):
                continue

            if sc.get("interrupted") is True:
                await self.cancel_current(reason="barge_in")
                self._reset_turn_state(reset_steps=True)
                continue

            in_tr = sc.get("inputTranscription")
            if isinstance(in_tr, dict) and in_tr.get("text"):
                piece = str(in_tr["text"])
                self._gemini_transcript_buf += piece
                clean_tr = self._gemini_transcript_buf.strip()
                if clean_tr:
                    self._voice_turn = False
                    self._on_request(clean_tr)
                    is_fin = bool(in_tr.get("finished", False))
                    await self._emit("live.transcript", role="user", text=clean_tr, final=is_fin)
                    if is_fin:
                        self._gemini_transcript_buf = ""

            mt = sc.get("modelTurn")
            if isinstance(mt, dict):
                if self._turn_t0 <= 0:
                    self._turn_t0 = time.perf_counter()
                for part in mt.get("parts") or []:
                    if isinstance(part, dict) and isinstance(part.get("text"), str):
                        self._enqueue_text_delta(part["text"])

            if sc.get("turnComplete") is True:
                if self._gemini_transcript_buf.strip():
                    tr_done = self._gemini_transcript_buf.strip()
                    self._gemini_transcript_buf = ""
                    await self._emit("live.transcript", role="user", text=tr_done, final=True)
                self._enqueue_turn_complete()
