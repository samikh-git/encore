"""The ChatGPT plan connection, against a pretend OpenAI. Nothing here has met the real one."""
import asyncio
import base64
import hashlib
import json
import stat
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

import httpx
import jwt
import pytest
from cryptography.hazmat.primitives.asymmetric import rsa

from encore import chatgpt
from skydive_agent.config import AppConfig, LLMConfig
from skydive_agent.llm.client import UnifiedDualModeLLM
from skydive_agent.llm.realtime_bridge import resolve_realtime_provider

KEY, OTHER_KEY = (rsa.generate_private_key(65537, 2048) for _ in range(2))
LIMIT = "subscription_sharing_usage_limit_exceeded"


class OpenAI:
    """Answers like the documents say. Tests change what it does."""

    def __init__(self):
        self.signer, self.scope, self.sub, self.nonce = KEY, chatgpt.SCOPES, "me", None
        self.challenge, self.ask = "", {}
        self.refuse_grant = self.refuse_call = self.refuse_models = None
        self.can_skip_thinking, self.finish = True, True
        self.grants, self.revoked, self.calls, self.tokens_seen = [], [], [], []
        self.reply = ["click 1", "0 20"]
        me = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def send(self, code, body, kind="application/json"):
                body = body if isinstance(body, bytes) else json.dumps(body).encode()
                self.send_response(code)
                self.send_header("Content-Type", kind)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                if "jwks" in self.path:
                    k = json.loads(jwt.algorithms.RSAAlgorithm.to_jwk(KEY.public_key()))
                    return self.send(200, {"keys": [k | {"kid": "k", "use": "sig", "alg": "RS256"}]})
                if me.refuse_models:
                    return self.send(me.refuse_models, {"detail": "no"})
                self.send(200, {"models": [{"slug": "gpt-sol", "display_name": "Sol", "visibility": "list"},
                                           {"slug": "gpt-luna", "display_name": "Luna", "visibility": "list"},
                                           {"slug": "gpt-secret", "visibility": "hide"}]})

            def do_POST(self):
                raw = self.rfile.read(int(self.headers["Content-Length"])).decode()
                if self.path.endswith("/responses"):
                    return self.model_call(json.loads(raw))
                q = {k: v[0] for k, v in parse_qs(raw).items()}
                if self.path.endswith("/revoke"):
                    me.revoked.append(q["token"])
                    return self.send(200, {})
                me.grants.append(q)
                if me.refuse_grant:
                    return self.send(400, {"error": me.refuse_grant, "error_description": "because"})
                if q["grant_type"] == "authorization_code":
                    made = base64.urlsafe_b64encode(hashlib.sha256(q["code_verifier"].encode()).digest()).rstrip(b"=").decode()
                    assert made == me.challenge and q["client_id"] == "oaiapp_1"
                now, n = int(time.time()), len(me.grants)
                claims = {"iss": chatgpt.AUTH, "aud": "oaiapp_1", "sub": me.sub, "nonce": me.nonce, "iat": now,
                          "exp": now + 600, "email": "me@example.com"}
                self.send(200, {"access_token": f"AT{n}", "refresh_token": f"RT{n}", "scope": me.scope, "expires_in": 3600,
                                "id_token": jwt.encode(claims, me.signer, "RS256", headers={"kid": "k"})})

            def model_call(self, body):
                me.calls.append(body)
                me.tokens_seen.append(self.headers["Authorization"])
                if me.refuse_call:
                    return self.send(me.refuse_call[0], {"error": {"code": me.refuse_call[1], "message": "no"}})
                if body["reasoning"]["effort"] == "none" and not me.can_skip_thinking:
                    return self.send(400, {"error": {"code": "unsupported_value", "param": "reasoning.effort", "message": "no"}})
                events = [{"type": "response.output_text.delta", "delta": p} for p in me.reply]
                if me.finish:
                    events.append({"type": "response.completed", "response": {"usage": {
                        "input_tokens": 100, "output_tokens": 5, "total_tokens": 105, "input_tokens_details": {"cached_tokens": 60}}}})
                self.send(200, b"".join(b"data: " + json.dumps(e).encode() + b"\n\n" for e in events), "text/event-stream")

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def browser(self, extra="&client_id=oaiapp_1", answer=True):
        """The user, saying yes. First a page that guesses the address tries its luck."""
        def visit(url):
            self.ask = {k: v[0] for k, v in parse_qs(urlsplit(url).query).items()}
            self.nonce, self.challenge = self.ask["nonce"], self.ask["code_challenge"]

            def go():
                back = self.ask["redirect_uri"]
                assert httpx.get(f"{back}?code=C&state=guess&client_id=evil").status_code == 404
                httpx.get(f"{back}?code=C&state={self.ask['state']}{extra}")
            if answer:
                threading.Thread(target=go, daemon=True).start()
        return visit

    def sign_in(self, extra="&client_id=oaiapp_1"):
        chatgpt.sign_in(self.browser(extra), threading.Event())


@pytest.fixture
def ai(monkeypatch, tmp_path):
    s = OpenAI()
    monkeypatch.setattr(chatgpt, "AUTH", s.url)
    monkeypatch.setattr(chatgpt, "API", f"{s.url}/v1")
    monkeypatch.setattr(chatgpt, "ACCOUNT", tmp_path / "Encore/chatgpt.json")
    monkeypatch.setattr(chatgpt, "_paused_until", 0.0)
    monkeypatch.setattr(chatgpt, "_least_effort", {})
    yield s
    s.server.shutdown()
    s.server.server_close()


def plan_llm(**kw):
    return UnifiedDualModeLLM(LLMConfig(dialect="chatgpt", base_url="https://openrouter.ai/api/v1", model="gpt-luna",
                                        api_key_value="openrouter-key", **kw))


async def act(llm, talk=({"role": "user", "content": "go"},)):
    return "".join([p async for p in llm.stream_fast_action(list(talk))])


def wait_for(check):
    end = time.monotonic() + 5
    while not check():
        assert time.monotonic() < end
        time.sleep(0.02)


def test_signing_in_registers_this_mac_and_keeps_the_account_private(ai):
    ai.sign_in()
    assert ai.ask["client_id"] == "dynamic_agent_client" and ai.ask["agent_name_hint"] == "Encore"
    assert chatgpt.PLAN in ai.ask["scope"].split() and ai.ask["redirect_uri"].startswith("http://127.0.0.1:")
    assert stat.S_IMODE(chatgpt.ACCOUNT.stat().st_mode) == 0o600
    status = chatgpt.SignIn().status()
    assert status["state"] == "ready" and status["email"] == "me@example.com"
    assert [m["id"] for m in status["models"]] == ["gpt-luna", "gpt-sol"]  # the quick one first, the hidden one not at all
    assert "AT1" not in json.dumps(status) and "RT1" not in json.dumps(status)


def test_a_second_sign_in_reuses_the_registration(ai):
    ai.sign_in()
    mac = chatgpt.load()["ext_agent_host_id"]
    ai.sign_in("")  # the service may leave the registration out this time
    assert ai.ask["client_id"] == "oaiapp_1" and "agent_name_hint" not in ai.ask and ai.ask["id_token_hint"]
    assert ai.ask["ext_agent_host_id"] == mac
    ai.sub = "someone-else"
    with pytest.raises(chatgpt.Problem, match="different"):
        ai.sign_in("")


@pytest.mark.parametrize("change, extra, says", [
    ({"signer": OTHER_KEY}, "&client_id=oaiapp_1", "verified"),
    ({}, "&client_id=dynamic_agent_client", "did not finish"),
    ({}, "&error=access_denied", "said no"),
    ({}, "&client_id=oaiapp_1&iss=https://evil.example", "wrong service"),
    ({"scope": "openid"}, "&client_id=oaiapp_1", "Go, Plus, Pro or Business"),
    ({"refuse_grant": "invalid_grant"}, "&client_id=oaiapp_1", "without saying why.*Go, Plus, Pro or Business"),
    ({"refuse_grant": "server_error"}, "&client_id=oaiapp_1", "server_error because"),
    ({"refuse_models": 403}, "&client_id=oaiapp_1", "Go, Plus, Pro or Business"),
])
def test_a_sign_in_that_goes_wrong_is_explained_and_not_used(ai, change, extra, says):
    for k, v in change.items():
        setattr(ai, k, v)
    with pytest.raises(chatgpt.Problem, match=says):
        ai.sign_in(extra)
    assert chatgpt.SignIn().status()["state"] == "signed_out"


def test_a_refused_sign_in_keeps_the_registration_for_the_retry(ai):
    ai.refuse_grant = "invalid_grant"
    with pytest.raises(chatgpt.Problem):
        ai.sign_in()
    ai.refuse_grant = None
    ai.sign_in("")
    assert ai.ask["client_id"] == "oaiapp_1"


def test_a_refused_code_gets_one_fresh_try_with_the_same_registration(ai):
    ai.refuse_grant, asked = "invalid_grant", []
    visit = ai.browser()

    def browser(url):
        if asked:
            ai.refuse_grant = None
        visit(url)
        asked.append(ai.ask["client_id"])
    chatgpt.sign_in(browser, threading.Event())
    assert asked == ["dynamic_agent_client", "oaiapp_1"] and chatgpt.SignIn().status()["state"] == "ready"


def test_signing_in_never_holds_encore_up_and_a_second_press_starts_over(ai):
    s = chatgpt.SignIn(ai.browser(answer=False))
    s.start()
    assert s.status()["state"] == "waiting"
    wait_for(lambda: ai.ask)
    s.open_browser = ai.browser()
    s.start()
    wait_for(lambda: s.status()["state"] == "ready")
    s.forget()
    assert s.status()["state"] == "signed_out" and ai.revoked == ["RT1"]
    assert set(chatgpt.load()) == {"ext_agent_host_id"}


def test_an_old_token_is_renewed_once_however_many_ask(ai):
    ai.sign_in()
    chatgpt._save(chatgpt.load() | {"expires_at": 0})

    async def go():
        return await asyncio.gather(*(chatgpt.access_token() for _ in range(5)))
    assert set(asyncio.run(go())) == {"AT2"}
    assert [g["grant_type"] for g in ai.grants] == ["authorization_code", "refresh_token"]
    assert ai.grants[-1]["refresh_token"] == "RT1" and chatgpt.load()["refresh_token"] == "RT2"


def test_only_an_ended_sign_in_is_thrown_away(ai):
    ai.sign_in()
    chatgpt._save(chatgpt.load() | {"expires_at": 0})
    ai.refuse_grant = "server_error"
    with pytest.raises(chatgpt.Problem, match="right now"):
        asyncio.run(chatgpt.access_token())
    assert chatgpt.load()["refresh_token"] == "RT1"
    ai.refuse_grant = "refresh_token_reused"
    with pytest.raises(chatgpt.Problem, match="Sign in again"):
        asyncio.run(chatgpt.access_token())
    assert "refresh_token" not in chatgpt.load() and chatgpt.load()["client_id"] == "oaiapp_1"


def test_a_step_goes_to_openai_in_the_shape_it_takes(ai):
    ai.sign_in()
    llm = plan_llm()
    talk = [{"role": "system", "content": "rules"},
            {"role": "user", "content": [{"type": "text", "text": "look"}, {"type": "image_url", "image_url": {"url": "data:x"}}]},
            {"role": "assistant", "content": "noop"}, {"role": "system", "content": "note"}, {"role": "user", "content": "go"}]
    assert asyncio.run(act(llm, talk)) == "click 10 20"
    body = ai.calls[0]
    assert body["store"] is False and body["stream"] is True and body["instructions"] == "rules"
    assert body["reasoning"] == {"effort": "none"} and set(body) == {"model", "instructions", "input", "store", "stream", "reasoning"}
    assert body["input"][0]["content"] == [{"type": "input_text", "text": "look"}, {"type": "input_image", "image_url": "data:x"}]
    assert [m["role"] for m in body["input"]] == ["user", "assistant", "developer", "user"]
    assert ai.tokens_seen == ["Bearer AT1"]  # never the OpenRouter key
    assert llm.last_usage["prompt_tokens"] == 100 and llm.last_usage["prompt_tokens_details"]["cached_tokens"] == 60
    assert llm.last_ttft_ms > 0


def test_checks_and_memory_use_the_plan_too_but_warming_up_does_not(ai):
    ai.sign_in()
    ai.reply = ['{"task_completed": true}']
    llm = plan_llm()

    async def go():
        check = await llm.reflect_low_thinking([{"role": "user", "content": "done?"}])
        asked = await llm.ask_json([{"role": "user", "content": "safe?"}])
        return check.content, asked, await llm.prefill_cache([]), await llm.detect_max_model_len()
    assert asyncio.run(go()) == ('{"task_completed": true}', '{"task_completed": true}', 0.0, None)
    assert [c["reasoning"]["effort"] for c in ai.calls] == ["low", "low"]


def test_a_model_that_must_think_is_only_asked_wrongly_once(ai):
    ai.sign_in()
    ai.can_skip_thinking = False

    async def go():
        llm = plan_llm()
        return [await act(llm), await act(llm)]
    assert asyncio.run(go()) == ["click 10 20"] * 2
    assert [c["reasoning"]["effort"] for c in ai.calls] == ["none", "low", "low"]


def test_the_usage_limit_stops_the_calls_and_never_uses_the_other_key(ai):
    ai.sign_in()
    ai.refuse_call = (429, LIMIT)
    llm = plan_llm(fallback_base_url="https://openrouter.ai/api/v1")
    for _ in range(3):
        with pytest.raises(chatgpt.Problem, match="usage limit"):
            asyncio.run(act(llm))
    assert len(ai.calls) == 1 and not llm._fallback_active


def test_half_an_answer_is_an_error(ai):
    ai.sign_in()
    ai.finish = False
    with pytest.raises(chatgpt.Problem, match="complete"):
        asyncio.run(act(plan_llm()))


def test_without_a_sign_in_nothing_is_sent(ai):
    with pytest.raises(chatgpt.Problem, match="Sign in"):
        asyncio.run(act(plan_llm()))
    assert not ai.calls


def test_a_saved_realtime_address_does_not_change_the_plan_connection():
    assert resolve_realtime_provider(LLMConfig(dialect="chatgpt", base_url="wss://api.openai.com/v1/realtime", model="gpt-realtime")) is None


def test_the_app_can_sign_in_look_and_sign_out(ai, monkeypatch, tmp_path):
    from starlette.testclient import TestClient

    from skydive_agent.api.server import create_app

    monkeypatch.setattr(chatgpt.webbrowser, "open", lambda _url: pytest.fail("a test opened the real browser"))
    monkeypatch.setattr("skydive_agent.api.server.SignIn", lambda: chatgpt.SignIn(ai.browser()))
    cfg = AppConfig()
    cfg.context.runs_dir, cfg.asr.mode = str(tmp_path / "runs"), "mock"
    with TestClient(create_app(cfg), base_url="http://127.0.0.1") as client:
        assert client.get("/v1/chatgpt").json()["state"] == "signed_out"
        assert client.post("/v1/chatgpt").json()["state"] == "waiting"
        wait_for(lambda: client.get("/v1/chatgpt").json()["state"] == "ready")
        assert client.delete("/v1/chatgpt").json()["state"] == "signed_out"


def test_the_trial_script_reads_a_click(ai):
    import random

    import chatgpt_signin as trial

    ai.sign_in()

    async def go():
        async with httpx.AsyncClient() as http:
            return await trial.trial(http, "gpt-luna", 2)
    assert "right button 0/2" in trial.report("gpt-luna", asyncio.run(go()))
    _, _, box = trial.screen(random.Random(1))
    assert trial.hit(f"click {box[0] + 5} {box[1] + 5}", box) and not trial.hit("click 1 1", box)
