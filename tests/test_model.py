import pytest

from skydive_agent.config import LLMConfig
from skydive_agent.llm.client import UnifiedDualModeLLM


def payloads(url):
    llm = UnifiedDualModeLLM(LLMConfig(base_url=url))
    return llm.build_fast_action_payload([]), llm.build_low_reflect_payload([])


def test_openrouter_acts_without_thinking_and_checks_with_a_little():
    fast, check = payloads("https://openrouter.ai/api/v1")
    assert fast["reasoning"] == {"enabled": False} and check["reasoning"] == {"effort": "low"}
    assert "chat_template_kwargs" not in fast and "chat_template_kwargs" not in check


@pytest.mark.parametrize("url", ["http://127.0.0.1:8000/v1", "https://openrouter.ai.example.com/v1"])
def test_other_servers_are_unchanged(url):
    fast, _ = payloads(url)
    assert "reasoning" not in fast and fast["chat_template_kwargs"]["enable_thinking"] is False


def test_the_connection_saved_in_the_app_survives_a_restart(monkeypatch, tmp_path):
    from pathlib import Path

    from skydive_agent.config import load_config

    app = Path(__file__).resolve().parents[1] / "app/Sources/MiniSkydiveApp/MiniSkydiveViewModel.swift"
    name = "SKYDIVE_DS_DIALECT"
    assert f'env["{name}"] = savedDialect' in app.read_text()
    monkeypatch.setenv(name, "openai_realtime")
    cfg = tmp_path / "config.toml"
    cfg.write_text("")
    assert load_config(cfg).llm.dialect == "openai_realtime"


def test_the_usual_addresses_on_the_model_page_reach_the_right_service():
    import re
    from pathlib import Path

    from skydive_agent.config import LLMConfig
    from skydive_agent.llm.realtime_bridge import build_realtime_endpoint

    swift = (Path(__file__).resolve().parents[1] / "app/Sources/MiniSkydiveKit/Core/ModelForm.swift").read_text()
    usual = dict(re.findall(r'case "(\w+)": return "([^"]+)"', swift))
    openai, _ = build_realtime_endpoint(LLMConfig(base_url=usual["openai_realtime"], model=""), "openai_realtime")
    assert openai == "wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1-mini"
