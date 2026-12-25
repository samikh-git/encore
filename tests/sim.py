"""A small pretend Mac and a scripted model, so learning can be tested without touching a real one."""
from __future__ import annotations

import asyncio
import functools
import io
import json
import re
import time
import zlib

from PIL import Image

from encore.elements import ElementSource, Scene, UIElement
from encore.runtime import EncoreRuntime
from encore.skill import SkillStore
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AgentConfig, AppConfig, ContextConfig, VADConfig
from skydive_agent.llm.client import LLMCallResult
from skydive_agent.types import ActionResult, ScreenFrame

SIZE = 1000


@functools.lru_cache(maxsize=256)
def _jpeg(key: int) -> bytes:
    buf = io.BytesIO()
    Image.new("RGB", (SIZE, SIZE), (key & 255, key >> 8 & 255, key >> 16 & 255)).save(buf, "JPEG", quality=30)
    return buf.getvalue()


class SimMac(ElementSource):
    """Finder, Notes, System Settings, Music, TV and Messages, reduced to a few controls each."""

    def __init__(self, *, app_open_s: float = 0.0) -> None:
        self.app_open_s = app_open_s
        self.actions: list[str] = []
        self.shift = 0.0           # moves every control down, like a resized window
        self.rename: dict[str, str] = {}   # an app update that renames a control
        self.dark = False
        self.sent: list[str] = []
        self.reset()

    def reset(self) -> None:
        self.app, self.page, self.item, self.focus, self.playing = "Finder", "home", "", "", ""
        self.text: dict[str, str] = {}
        self.ready_at = 0.0

    def _controls(self) -> list[tuple[str, str, str]]:
        """(role, label, value) from top to bottom."""
        field = lambda role, name: (role, name, "#" + self.text[name] if self.text.get(name) else "")  # noqa: E731
        if self.app == "Finder":
            rows = [("AXButton", "Downloads", ""), ("AXButton", "Documents", "")]
            return rows + ([("AXButton", "Sort Files", "")] if self.page == "Downloads" else [])
        if self.app == "Notes":
            return [("AXButton", "New Note", "")] + ([field("AXTextArea", "Note body")] if self.page == "note" else [])
        if self.app == "System Settings":
            rows = [("AXButton", "Wi-Fi", ""), ("AXButton", "Appearance", "")]
            return rows + ([("AXSwitch", "Dark Mode", str(int(self.dark)))] if self.page == "Appearance" else [])
        if self.app == "Messages":
            return [field("AXTextField", "Message"), ("AXButton", "Send", "")]
        if self.app == "Login":
            return [("AXSecureTextField", "password", "")]
        # Music and TV share one layout.
        rows = [field("AXSearchField", "Search")]
        if self.page == "results":
            rows += [("AXStaticText", self.text["Search"], ""), ("AXStaticText", "Something Else", "")]
        if self.page == "item":
            rows += [("AXHeading", self.item, ""), ("AXButton", "Pause" if self.playing else "Play", "")]
        return rows

    def elements(self) -> list[UIElement]:
        return [UIElement(role, self.rename.get(label, label), 0.1, 0.05 + self.shift + i * 0.1, 0.4, 0.06, value,
                          ("AXWindow", role))
                for i, (role, label, value) in enumerate(self._controls())]

    # --- what the agent can see
    def snapshot(self) -> Scene | None:
        if time.monotonic() < self.ready_at:
            return Scene(self.app, ())
        return Scene(self.app, tuple(self.elements()), self.focus)

    def hit(self, x: float, y: float) -> UIElement | None:
        # A window that is still loading has nothing to find, for `hit` as for `snapshot`.
        return self._under(x, y) if time.monotonic() >= self.ready_at else None

    def _under(self, x: float, y: float) -> UIElement | None:
        return next((e for e in self.elements() if e.contains(x, y)), None)

    def frame(self, seq: int) -> ScreenFrame:
        state = repr((self.app, self.page, self.item, self.focus, self.playing, self.text, self.dark, self.sent))
        return ScreenFrame(_jpeg(zlib.crc32(state.encode()) & 0xFFFFFF), SIZE, SIZE, seq=seq)

    def where(self, label: str) -> str:
        e = next(e for e in self.elements() if e.label == self.rename.get(label, label))
        return "{} {}".format(*(round(v * SIZE) for v in e.center))

    # --- what the agent can do
    async def execute(self, cmd, frame) -> ActionResult:
        if cmd.verb in ("say", "done", "noop", "wait"):
            return ActionResult(cmd)
        if cmd.verb == "open_app":
            self.actions.append(f"open {cmd.args['text']}")
            self.app, self.page, self.focus = cmd.args["text"], "home", ""
            self.ready_at = time.monotonic() + self.app_open_s
        elif cmd.verb == "type":
            self.actions.append(f"type {cmd.args['text']}")
            name = self.focus.split(":", 1)[-1]
            self.text[name] = self.text.get(name, "") + cmd.args["text"]
        elif cmd.verb == "press":
            self.actions.append("press " + "+".join(cmd.args["keys"]))
            if self.focus.endswith("Search") and self.text.get("Search"):
                self.page = "results"
        elif cmd.verb == "click":
            e = self._under(cmd.args["x"] / frame.width, cmd.args["y"] / frame.height)
            self.actions.append(f"click {e.label if e else 'nothing'}")
            if e:
                self._click(e)
        return ActionResult(cmd)

    def _click(self, e: UIElement) -> None:
        label = next((k for k, v in self.rename.items() if v == e.label), e.label)
        if e.role in ("AXTextField", "AXTextArea", "AXSearchField"):
            self.focus = f"{e.role}:{e.label}"
        elif label in ("Downloads", "Documents", "Appearance", "Wi-Fi"):
            self.page = label
        elif label == "New Note":
            self.page, self.text["Note body"], self.focus = "note", "", "AXTextArea:Note body"
        elif label == "Dark Mode":
            self.dark = not self.dark
        elif label == "Send":
            self.sent.append(self.text.pop("Message", ""))
        elif label == "Play":
            self.playing = self.item
        elif self.page == "results":
            self.page, self.item = "item", e.label


# --- the scripted model: looks at the pretend screen and picks the next line, like a good live model would

def plan(mac: SimMac, goal: str) -> str:
    def opened(app):
        return None if mac.app == app else f'open_app "{app}"'

    if m := re.fullmatch(r"play (.+) in (Music|TV)", goal, re.I):
        what, app = m.groups()
        if line := opened(app):
            return line
        if mac.playing.lower() == what.lower():
            return 'done "playing"'
        if mac.page == "item":
            return f"click {mac.where('Play')}"
        if mac.page == "results":
            return f"click {mac.where(mac.text['Search'])}"
        if not mac.focus:
            return f"click {mac.where('Search')}"
        return "press enter" if mac.text.get("Search") else f'type "{what}"'
    if goal.lower() == "turn on dark mode":
        if line := opened("System Settings"):
            return line
        if mac.page != "Appearance":
            return f"click {mac.where('Appearance')}"
        return 'done "dark"' if mac.dark else f"click {mac.where('Dark Mode')}"
    if goal.lower() == "show my downloads in finder":
        if line := opened("Finder"):
            return line
        return 'done "shown"' if mac.page == "Downloads" else f"click {mac.where('Downloads')}"
    if m := re.fullmatch(r"make a note that says (.+)", goal, re.I):
        if line := opened("Notes"):
            return line
        if mac.page != "note":
            return f"click {mac.where('New Note')}"
        return 'done "noted"' if mac.text.get("Note body") else f'type "{m[1]}"'
    if goal.lower() == "make a note with a haiku":
        if line := opened("Notes"):
            return line
        if mac.page != "note":
            return f"click {mac.where('New Note')}"
        return 'done "noted"' if mac.text.get("Note body") else 'type "old pond, a frog jumps in"'
    if m := re.fullmatch(r"message mom saying (.+)", goal, re.I):
        if line := opened("Messages"):
            return line
        if mac.sent:
            return 'done "sent"'
        if mac.text.get("Message"):
            return f"click {mac.where('Send')}"
        return f'type "{m[1]}"' if mac.focus else f"click {mac.where('Message')}"
    if goal == "log me in":
        mac.app, mac.focus = "Login", "AXSecureTextField:password"
        return 'type "hunter2"'
    raise AssertionError(f"no script for {goal!r}")


class ScriptedLLM:
    def __init__(self, mac: SimMac, *, step_s: float = 0.0, check_s: float = 0.0, verdict: bool = True) -> None:
        self.mac, self.step_s, self.check_s, self.verdict = mac, step_s, check_s, verdict
        self.goal, self.calls, self.seen = "", 0, ""
        self.last_usage, self.last_ttft_ms = {}, 1.0

    async def stream_fast_action(self, messages):
        self.calls += 1
        self.seen = json.dumps(messages, default=str)
        await asyncio.sleep(self.step_s)
        yield plan(self.mac, self.goal) + "\n"

    async def reflect_low_thinking(self, messages):
        self.calls += 1
        await asyncio.sleep(self.check_s)
        done = self.verdict and plan(self.mac, self.goal).startswith("done")
        return LLMCallResult(json.dumps({"task_completed": done, "should_continue": False, "next_action_plan": ""}), elapsed_ms=1.0)

    async def aclose(self):
        return None


def make(tmp_path, *, approve=None, mac=None, step_s=0.0, check_s=0.0, verdict=True, settle_ms=0, learning=True):
    mac = mac or SimMac()
    llm = ScriptedLLM(mac, step_s=step_s, check_s=check_s, verdict=verdict)
    cfg = AppConfig(
        vad=VADConfig(backend="energy"),
        context=ContextConfig(runs_dir=str(tmp_path / "runs")),
        agent=AgentConfig(dry_run=False, device_target="macos", reflect_mode="always", post_action_settle_ms=settle_ms,
                          post_action_fresh_timeout_ms=50),
    )
    cfg.learning.enabled = cfg.learning.exact_replay = learning
    rt = EncoreRuntime(cfg, llm=llm, asr=MockASR(), executor=mac, elements=mac, approve=approve,
                       skills=SkillStore(tmp_path / "skills"), frame_provider=mac.frame)
    rt.replayer_options = {"wait_s": 0.4, "open_wait_s": 2.0, "poll_s": 0.01}
    return rt, mac, llm


async def ask(rt, llm, goal: str) -> tuple[dict, int, float]:
    """Returns the result, how many model calls it took, and the seconds."""
    llm.goal, before, t0 = goal, llm.calls, time.monotonic()
    result = await rt.submit_text(goal)
    return result, llm.calls - before, time.monotonic() - t0
