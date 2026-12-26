"""Private apps are left out of pictures, not read and not used. Private providers and quiet Live, too."""
import io
import re
from pathlib import Path

import pytest
from PIL import Image
from starlette.testclient import TestClient

from encore import privacy
from encore.elements import MacElementSource, Scene
from encore.runtime import EncoreRuntime
from skydive_agent.actions import executor
from skydive_agent.api.server import create_app
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AppConfig, ContextConfig, LLMConfig, VADConfig, load_config
from skydive_agent.llm.client import UnifiedDualModeLLM
from skydive_agent.types import ScreenFrame
from test_front_app import TYPE, cmd, start

ROOT = Path(__file__).resolve().parents[1]
VAULT = "com.example.vault"


def jpeg():
    buf = io.BytesIO()
    Image.new("RGB", (80, 50), "red").save(buf, "JPEG")
    return buf.getvalue()


@pytest.fixture
def vault(monkeypatch):
    """Process 9 is the private app, process 5 is not."""
    monkeypatch.setattr(privacy, "apps", lambda: (VAULT,))
    monkeypatch.setattr(privacy, "_bundle_id", lambda pid: {9: VAULT, 5: "com.example.notes"}.get(pid))
    monkeypatch.setattr(privacy.sys, "platform", "darwin")


def window(pid, layer=0, alpha=1.0):
    return {"kCGWindowOwnerPID": pid, "kCGWindowLayer": layer, "kCGWindowAlpha": alpha}


def test_which_apps_count():
    assert privacy.listed("com.example.vault", [VAULT]) and privacy.listed("com.Example.Vault.helper", [VAULT])
    assert not privacy.listed("com.example.vaults", [VAULT]) and not privacy.listed(None, [VAULT])


@pytest.mark.parametrize("windows, hidden", [
    ([window(5)], False), ([window(5), window(9)], True), ([window(9, layer=3)], True),
    ([window(9, layer=25)], False), ([window(9, alpha=0)], False)])
def test_no_whole_screen_picture_while_one_is_visible(vault, monkeypatch, windows, hidden):
    taken = []
    monkeypatch.setattr(privacy, "_windows", lambda: windows)
    monkeypatch.setattr(executor, "_capture_whole_screen", lambda **k: taken.append(1) or ScreenFrame(b"x", 1, 1))
    if hidden:
        with pytest.raises(privacy.PrivateAppOnScreen):
            executor.capture_macos_screen()
        assert not taken
    else:
        assert executor.capture_macos_screen().jpeg_bytes == b"x"


def test_a_picture_is_dropped_when_one_appears_meanwhile(vault, monkeypatch):
    seen = [[window(5)], [window(9)]]
    monkeypatch.setattr(privacy, "_windows", lambda: seen.pop(0))
    monkeypatch.setattr(executor, "_capture_whole_screen", lambda **k: ScreenFrame(b"x", 1, 1))
    with pytest.raises(privacy.PrivateAppOnScreen):
        executor.capture_macos_screen()


def test_nothing_in_it_is_read(vault):
    source = MacElementSource()
    source._front_app = lambda: (9, "Vault")

    class NoReading:
        def __getattr__(self, name):
            raise AssertionError(f"read {name}")
    assert source._scene(NoReading(), full=True) == Scene("Vault", private=True)


async def _use(tmp_path, private_front, under):
    mac, guard, _, do = start(tmp_path)
    before = list(mac.actions)
    front = mac.snapshot
    mac.snapshot = lambda: Scene("Vault", private=True) if private_front else front()
    mac.under = under
    typed, clicked = await do(TYPE), await do(cmd("click", x=5, y=5))
    return typed, clicked, mac.actions[len(before):]


def test_it_is_not_used(vault, tmp_path):
    import asyncio

    typed, clicked, did = asyncio.run(_use(tmp_path, True, (9, "Vault")))
    assert "private" in typed.error and "private" in clicked.error and did == []


def test_a_click_on_its_window_behind_another_app_is_refused(vault, tmp_path):
    import asyncio

    _, clicked, _ = asyncio.run(_use(tmp_path, False, (9, "Vault")))
    assert "private" in clicked.error


@pytest.mark.parametrize("pages, hidden", [
    (["https://bank.example/"], True), (["https://login.bank.example:8443/a?b"], True), (["https://notbank.example/"], False),
    (["https://news.example/?next=https://bank.example/"], False), (["https://news.example/", "https://BANK.example"], True),
    ([None], False), ([privacy.NOT_SAID], True), (["http://[broken"], True), ([], False)])
def test_a_browser_is_private_while_it_shows_a_private_site(monkeypatch, pages, hidden):
    monkeypatch.setattr(privacy.sys, "platform", "darwin")
    monkeypatch.setattr(privacy, "sites", lambda: ("bank.example",))
    monkeypatch.setattr(privacy, "_browser_ids", lambda: ("com.example.browser",))
    monkeypatch.setattr(privacy, "_bundle_id", lambda pid: {3: "com.example.browser", 5: "com.example.notes"}[pid])
    monkeypatch.setattr(privacy, "_pages", lambda pid: pages)
    monkeypatch.setattr(privacy, "_windows", lambda: [window(3), window(5)])
    assert privacy.is_private(3) is hidden and privacy.on_screen() is hidden
    assert not privacy.is_private(5)  # not a browser


def _browser(monkeypatch, window):
    """A made-up accessibility tree: each element is a dict, a missing name answers "no value"."""
    import ApplicationServices as AS

    monkeypatch.setattr(AS, "AXUIElementCreateApplication", lambda pid: {"AXWindows": [window]})
    monkeypatch.setattr(AS, "AXUIElementSetMessagingTimeout", lambda *a: 0)
    monkeypatch.setattr(AS, "AXUIElementCopyAttributeValue",
                        lambda ref, name, _: (0, ref[name]) if name in ref else (privacy._NO_VALUE, None))
    return privacy._pages(1)


class Url(str):
    def absoluteString(self):
        return self


def test_where_browsers_keep_the_address(monkeypatch):
    std = {"AXSubrole": "AXStandardWindow"}
    page = {"AXRole": "AXWebArea", "AXURL": Url("https://bank.example/")}
    assert _browser(monkeypatch, {**std, "AXDocument": "https://bank.example/"}) == ["https://bank.example/"]  # Chrome
    assert _browser(monkeypatch, {**std, "AXChildren": [{"AXChildren": [page]}]}) == ["https://bank.example/"]  # Safari
    assert _browser(monkeypatch, std) == [privacy.NOT_SAID]
    assert _browser(monkeypatch, {"AXSubrole": "AXDialog"}) == [None]
    assert _browser(monkeypatch, {**std, "AXMinimized": True}) == []


def test_no_list_means_no_browser_is_asked(monkeypatch):
    monkeypatch.setattr(privacy, "_pages", lambda pid: pytest.fail("asked"))
    assert not privacy.shows_private_site(3, "com.example.browser", ())


def test_both_halves_start_with_the_same_list():
    swift = (ROOT / "app/Sources/MiniSkydiveKit/Core/PrivateApps.swift").read_text()
    usual = swift[swift.index("static let usual"):]
    assert tuple(re.findall(r'"([\w.-]+)"', usual[:usual.index("]\n")])) == privacy.USUAL
    assert f'"{privacy.KEY}"' in swift
    assert f'"{privacy.SITES_KEY}"' in (ROOT / "app/Sources/MiniSkydiveKit/Core/PrivateSites.swift").read_text()


def test_a_new_private_app_clears_old_pictures_and_keeps_the_text(tmp_path):
    cfg = AppConfig(vad=VADConfig(backend="energy"), context=ContextConfig(runs_dir=str(tmp_path / "runs")))
    rt = EncoreRuntime(cfg, asr=MockASR())
    rt.update_frame(jpeg(), 80, 50, label="screen")
    rt.memory.append_user("look", frame=rt._latest_frame)
    with TestClient(create_app(runtime=rt), base_url="http://127.0.0.1:8790") as c:
        assert c.delete("/v1/pictures").json() == {"ok": True}
    assert rt._latest_frame is None and rt.memory.stats()["attached_images"] == 0
    assert not list((tmp_path / "runs").glob("*/frames/*"))
    assert "SCREENSHOT:screen" in rt.history.history_path.read_text()


def test_private_providers_are_a_choice(monkeypatch):
    def hosts(url, on):
        llm = UnifiedDualModeLLM(LLMConfig(base_url=url, private_providers=on))
        return [p.get("provider") for p in (llm.build_fast_action_payload([]), llm.build_low_reflect_payload([]))]
    for p in hosts("https://openrouter.ai/api/v1", True):
        assert p["data_collection"] == "deny" and p["zdr"] is True and p["sort"] == "latency"
    assert all("zdr" not in p for p in hosts("https://openrouter.ai/api/v1", False))
    assert hosts("http://127.0.0.1:8000/v1", True) == [None, None]
    assert load_config(ROOT / "config.toml").llm.private_providers is False
    monkeypatch.setenv("ENCORE_PRIVATE_PROVIDERS", "1")
    assert load_config(ROOT / "config.toml").llm.private_providers is True


def test_the_app_can_switch_private_providers(tmp_path):
    cfg = AppConfig(vad=VADConfig(backend="energy"), context=ContextConfig(runs_dir=str(tmp_path)))
    rt = EncoreRuntime(cfg, asr=MockASR())
    model = rt.cfg.llm.model
    with TestClient(create_app(runtime=rt), base_url="http://127.0.0.1:8790") as c:
        assert c.post("/v1/config", json={"llm": {"private_providers": True}}).json()["llm"]["private_providers"] is True
    assert rt.cfg.llm.private_providers and rt.cfg.llm.model == model


def test_no_private_provider_is_explained_in_words():
    llm = UnifiedDualModeLLM(LLMConfig(base_url="https://openrouter.ai/api/v1", private_providers=True))
    assert "turn off Private providers" in llm._problem("x", 404, "{}")
    assert llm._problem("x", 500, "oops") == "x HTTP 500: oops"


def test_only_the_usual_model_has_a_price_limit():
    """GPT 6.1 Terra costs more than the limit, so OpenRouter said nobody offers it."""
    def payloads(model):
        llm = UnifiedDualModeLLM(LLMConfig(base_url="https://openrouter.ai/api/v1", model=model))
        return llm.build_fast_action_payload([]), llm.build_low_reflect_payload([])

    for p in payloads(load_config(ROOT / "config.toml").llm.model):
        assert p["provider"]["max_price"] == {"prompt": 0.25, "completion": 1.0} and "service_tier" not in p
    for p in payloads("openai/gpt-6.1-terra"):
        assert "max_price" not in p["provider"] and p["service_tier"] == "default"
