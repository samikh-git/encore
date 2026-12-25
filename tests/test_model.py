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
