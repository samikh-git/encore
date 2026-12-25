"""Runs Encore on the user's own ChatGPT plan, through OpenAI's "Sign in with ChatGPT".

Follows https://developers.openai.com/siwc/token-sharing-open-source, which is for open-source apps that run
on the user's own computer. A paid or hosted Encore would need OpenAI's agreement first.

The sign-in is kept in one file only this user can read. Its token only ever goes to OpenAI.
"""
from __future__ import annotations

import asyncio
import base64
import fcntl
import hashlib
import json
import os
import re
import secrets
import threading
import time
import uuid
import webbrowser
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from typing import Any, AsyncIterator, Callable, Iterator
from urllib.parse import parse_qs, urlencode, urlsplit

import httpx

DIALECT = "chatgpt"
AUTH = "https://auth.openai.com"
API = "https://api.openai.com/v1"
ACCOUNT = Path.home() / "Library/Application Support/Encore/chatgpt.json"
PLAN = "chatgpt.tokens.use.direct"
SCOPES = f"openid profile email offline_access resource.invoke {PLAN}"
USAGE_PAGE = "https://chatgpt.com/settings/usage"
AGENT = {"User-Agent": "Encore/0.1"}
SIGN_IN_S = 900.0
PAUSE_S = 300.0  # after the plan's limit is reached, so a watching Encore doesn't keep asking
NEEDS_PLAN = "Encore needs a ChatGPT Go, Plus, Pro or Business plan, and your OK on OpenAI's page to use it."
# The saved sign-in no longer works and only a new one helps.
_ENDED = {"invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
          "refresh_token_invalidated", "refresh_token_reused"}


class Problem(RuntimeError):
    """Something to tell the user in a sentence. Never holds a token."""


class Refused(Problem):
    """OpenAI took the user's OK but not the code that came with it."""


class Cancelled(Exception):
    pass


# --- the saved sign-in -------------------------------------------------------------------------

def load() -> dict[str, Any]:
    try:
        data = json.loads(ACCOUNT.read_text())
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def _save(account: dict[str, Any]) -> None:
    ACCOUNT.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    part = ACCOUNT.with_name(f"{ACCOUNT.name}.{secrets.token_hex(4)}")
    try:
        with os.fdopen(os.open(part, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as f:
            json.dump(account, f)
        part.replace(ACCOUNT)
    finally:
        part.unlink(missing_ok=True)


@contextmanager
def _only_one() -> Iterator[None]:
    """One change at a time, across programs too: a renewal token works once."""
    ACCOUNT.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd = os.open(ACCOUNT.with_suffix(".lock"), os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def _keep(account: dict[str, Any], tokens: dict[str, Any]) -> None:
    account |= {k: tokens[k] for k in ("access_token", "refresh_token", "id_token") if tokens.get(k)}
    account["expires_at"] = time.time() + float(tokens.get("expires_in") or 3600)
    if isinstance(tokens.get("scope"), str):
        account["scopes"] = tokens["scope"].split()
    _save(account)


def _usable(account: dict[str, Any]) -> bool:
    return bool(account.get("access_token")) and PLAN in account.get("scopes", [])


def _error(r: httpx.Response) -> tuple[str, str]:
    """The service's code and its explanation, whichever shape it used."""
    try:
        body = r.json()
    except ValueError:
        return "", ""
    if not isinstance(body, dict):
        return "", ""
    err = body.get("error")
    if isinstance(err, dict):
        return str(err.get("code") or ""), " ".join(str(err[k]) for k in ("param", "message") if err.get(k))[:300]
    return str(err or "")[:80], str(body.get("error_description") or body.get("detail") or "")[:300]


# --- signing in --------------------------------------------------------------------------------

def _wait_for_browser(server: HTTPServer, state: str, stop: threading.Event) -> dict[str, str]:
    got: dict[str, str] = {}

    class Callback(BaseHTTPRequestHandler):
        timeout = 5  # a connection that says nothing must not hold up the real one

        def do_GET(self) -> None:
            url = urlsplit(self.path)
            q = {k: v[0] for k, v in parse_qs(url.query).items()}
            ours = url.path == "/auth/callback" and secrets.compare_digest(q.get("state", "").encode(), state.encode())
            if ours:
                got.update(q)
            self.send_response(200 if ours else 404)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            self.wfile.write(b"You can close this page and go back to Encore." if ours else b"Not found.")

        def log_message(self, *_: Any) -> None:  # the address holds the sign-in code
            pass

    server.RequestHandlerClass = Callback
    server.timeout = 0.5
    end = time.monotonic() + SIGN_IN_S
    while not got:
        if stop.is_set():
            raise Cancelled
        if time.monotonic() > end:
            raise Problem("Nobody finished signing in.")
        server.handle_request()
    return got


def _check_id_token(token: str, client_id: str, nonce: str) -> dict[str, Any]:
    import jwt

    try:
        key = jwt.PyJWKClient(f"{AUTH}/.well-known/jwks.json", headers=AGENT).get_signing_key_from_jwt(token).key
        claims = jwt.decode(token, key, algorithms=["RS256"], audience=client_id, issuer=AUTH, leeway=30,
                            options={"require": ["exp", "iat", "sub", "aud", "iss"]})
    except jwt.PyJWTError as e:
        raise Problem(f"The sign-in could not be verified, so it was not used ({type(e).__name__}).") from None
    if not secrets.compare_digest(str(claims.get("nonce", "")).encode(), nonce.encode()):
        raise Problem("The answer did not belong to this sign-in, so it was not used.")
    return claims


def _models(http: httpx.Client, token: str) -> list[dict[str, str]]:
    """What this account can use, the small quick ones first."""
    r = http.get(f"{API}/models", headers={"Authorization": f"Bearer {token}"})
    if r.status_code != 200:
        code, why = _error(r)
        if r.status_code == 403:
            raise Problem(NEEDS_PLAN)
        raise Problem(f"OpenAI did not list any models (HTTP {r.status_code} {code or why}).")
    found = [{"id": str(m["slug"]), "name": str(m.get("display_name") or m["slug"])}
             for m in r.json().get("models", []) if m.get("visibility") == "list" and m.get("slug")]
    return sorted(found, key=lambda m: not re.search(r"luna|mini|nano|flash|spark", m["id"]))


def sign_in(open_browser: Callable[[str], Any], stop: threading.Event) -> None:
    """Blocks until the user is done in the browser. Raises Problem with what to tell them.

    A refused code gets one fresh try with the same registration, as in OpenAI's own example.
    """
    try:
        _sign_in(open_browser, stop)
    except Refused:
        _sign_in(open_browser, stop)


def _sign_in(open_browser: Callable[[str], Any], stop: threading.Event) -> None:
    with _only_one():
        account = load()
        account.setdefault("ext_agent_host_id", f"urn:uuid:{uuid.uuid4()}")
        _save(account)  # this Mac keeps one identity, even if signing in fails
    try:
        server = HTTPServer(("127.0.0.1", 1455), BaseHTTPRequestHandler)
    except OSError:
        server = HTTPServer(("127.0.0.1", 0), BaseHTTPRequestHandler)
    known = account.get("client_id")
    state, nonce, verifier = (secrets.token_urlsafe(48) for _ in range(3))
    with server:
        redirect = f"http://127.0.0.1:{server.server_port}/auth/callback"
        ask = {
            "client_id": known or "dynamic_agent_client", "ext_agent_host_id": account["ext_agent_host_id"],
            "response_type": "code", "redirect_uri": redirect, "scope": SCOPES, "resource": API, "state": state,
            "nonce": nonce, "code_challenge_method": "S256",
            "code_challenge": base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode(),
        }
        if not known:
            ask["agent_name_hint"] = "Encore"
        elif account.get("id_token"):
            ask["id_token_hint"] = account["id_token"]
        open_browser(f"{AUTH}/api/accounts/authorize?{urlencode(ask)}")
        got = _wait_for_browser(server, state, stop)
    if got.get("iss", AUTH) != AUTH:
        raise Problem("The answer came from the wrong service, so it was not used.")
    if got.get("error") == "access_denied":
        raise Problem("You said no on OpenAI's page, so nothing was connected.")
    client_id = got.get("client_id") or known
    if got.get("error") or "code" not in got or not client_id or client_id == "dynamic_agent_client" or (known and client_id != known):
        raise Problem(f"OpenAI did not finish connecting Encore ({got.get('error', 'no registration')[:80]}).")

    with httpx.Client(timeout=30, headers=AGENT) as http:
        with _only_one():
            if stop.is_set():
                raise Cancelled
            account["client_id"] = client_id
            _save(account)  # a retry must reuse this registration
            r = http.post(f"{AUTH}/api/accounts/oauth/token", data={
                "grant_type": "authorization_code", "client_id": client_id, "code": got["code"],
                "code_verifier": verifier, "redirect_uri": redirect, "resource": API})
            if r.status_code != 200:
                code, why = _error(r)
                if code == "invalid_grant":  # it gives no reason, and answers a wrong code and a wrong plan alike
                    raise Refused("OpenAI refused the sign-in without saying why. It does this for accounts that can't share "
                                  f"their plan, such as free ones. {NEEDS_PLAN} If you have one, try again.")
                raise Problem(f"OpenAI could not finish the sign-in ({code or r.status_code} {why}".strip() + ").")
            tokens = r.json()
            claims = _check_id_token(str(tokens.get("id_token") or ""), client_id, nonce)
            if account.get("subject") not in (None, claims["sub"]):
                raise Problem("That is a different ChatGPT account. Sign out first to switch.")
            if stop.is_set():
                raise Cancelled
            account |= {"subject": claims["sub"], "email": str(claims.get("email") or "")}
            _keep(account, tokens)
            if not _usable(account):
                raise Problem(f"You are signed in, but Encore can't use your plan. {NEEDS_PLAN}")
            account["models"] = _models(http, account["access_token"])
            _save(account)


class SignIn:
    """The one sign-in that can be going on. It runs beside everything else and never holds Encore up."""

    def __init__(self, open_browser: Callable[[str], Any] = webbrowser.open) -> None:
        self.open_browser = open_browser
        self.problem = ""
        self._stop: threading.Event | None = None
        self._lock = threading.Lock()

    def start(self) -> None:
        """A second press opens a fresh page and drops the first."""
        global _paused_until
        with self._lock:
            if self._stop:
                self._stop.set()
            stop = self._stop = threading.Event()
            self.problem, _paused_until = "", 0.0
        threading.Thread(target=self._run, args=(stop,), daemon=True, name="chatgpt-sign-in").start()

    def _run(self, stop: threading.Event) -> None:
        problem = ""
        try:
            sign_in(self.open_browser, stop)
        except Cancelled:
            return
        except Problem as e:
            problem = str(e)
        except httpx.HTTPError as e:
            problem = f"Could not reach OpenAI ({type(e).__name__})."
        except Exception as e:  # shown, or the page would wait forever
            problem = f"Signing in stopped unexpectedly ({type(e).__name__})."
        with self._lock:
            if self._stop is stop:
                self._stop, self.problem = None, problem

    def cancel(self) -> None:
        with self._lock:
            if self._stop:
                self._stop.set()
            self._stop, self.problem = None, ""

    def forget(self) -> None:
        """Signs out here and, if it can be reached, at OpenAI."""
        self.cancel()
        with _only_one():
            account = load()
            if account:
                _save({k: account[k] for k in ("ext_agent_host_id",) if k in account})
        if account.get("refresh_token") and account.get("client_id"):
            try:
                httpx.post(f"{AUTH}/api/accounts/oauth/revoke", timeout=5, headers=AGENT,
                           data={"token": account["refresh_token"], "client_id": account["client_id"]})
            except httpx.HTTPError:
                pass

    def status(self) -> dict[str, Any]:
        account = load()
        ready = _usable(account) and bool(account.get("models"))
        return {"state": "waiting" if self._stop else "ready" if ready else "signed_out", "problem": self.problem,
                "email": account.get("email", "") if ready else "", "models": account.get("models", []) if ready else [],
                "usage_page": USAGE_PAGE}


# --- using it ----------------------------------------------------------------------------------

def _renew() -> str:
    with _only_one():
        account = load()  # another program may just have renewed it
        if not _usable(account):
            raise Problem("Sign in to ChatGPT on Encore's Model page first.")
        if account.get("expires_at", 0) - time.time() > 300:
            return account["access_token"]
        r = httpx.post(f"{AUTH}/api/accounts/oauth/token", timeout=20, headers=AGENT, data={
            "grant_type": "refresh_token", "client_id": account["client_id"],
            "refresh_token": account.get("refresh_token", ""), "resource": API})
        if r.status_code == 200:
            _keep(account, r.json())
            if _usable(account):
                return account["access_token"]
            raise Problem(f"Encore can no longer use your ChatGPT plan. {NEEDS_PLAN}")
        code, _ = _error(r)
        if code in _ENDED:
            for k in ("access_token", "refresh_token"):
                account.pop(k, None)
            _save(account)
            raise Problem("Your ChatGPT sign-in ended. Sign in again on Encore's Model page.")
        raise Problem(f"OpenAI could not renew your sign-in right now (HTTP {r.status_code} {code}).")


async def access_token() -> str:
    account = load()
    if _usable(account) and account.get("expires_at", 0) - time.time() > 300:
        return account["access_token"]
    return await asyncio.to_thread(_renew)


def to_input(messages: list[dict[str, Any]]) -> tuple[str, list[dict[str, Any]]]:
    """Encore's chat messages in the shape this service takes: the first instructions apart, then the talk."""
    instructions, out = "", []
    for i, m in enumerate(messages):
        role, content = m.get("role"), m.get("content")
        if role == "system":
            if i == 0 and isinstance(content, str):
                instructions = content
                continue
            role = "developer"
        if isinstance(content, list):
            parts = []
            for p in content:
                if p.get("type") == "image_url":
                    url = p["image_url"]["url"] if isinstance(p["image_url"], dict) else p["image_url"]
                    parts.append({"type": "input_image", "image_url": url})
                elif p.get("type") == "text":
                    parts.append({"type": "output_text" if role == "assistant" else "input_text", "text": p["text"]})
            content = parts
        out.append({"role": role, "content": content or "(nothing)"})
    return instructions, out


def _explain(status: int, code: str, why: str) -> Problem:
    global _paused_until
    if code == "subscription_sharing_usage_limit_exceeded":
        _paused_until = time.monotonic() + PAUSE_S
        return Problem(f"Encore reached a ChatGPT usage limit. See {USAGE_PAGE}")
    if code == "subscription_sharing_user_not_eligible":
        return Problem(f"This ChatGPT account can't be used here. {NEEDS_PLAN}")
    if status == 401:
        return Problem("ChatGPT did not accept the sign-in. Sign in again on Encore's Model page.")
    return Problem(f"ChatGPT could not answer (HTTP {status} {code} {why}".strip()[:300] + ")")


_paused_until = 0.0
_least_effort: dict[str, str] = {}  # models that can't skip thinking


async def _stream(http: httpx.AsyncClient, body: dict[str, Any]) -> AsyncIterator[tuple[str, Any]]:
    token = await access_token()
    done = False
    async with http.stream("POST", f"{API}/responses", json=body,
                           headers=AGENT | {"Authorization": f"Bearer {token}"}) as r:
        if r.status_code != 200:
            await r.aread()
            raise _explain(r.status_code, *_error(r))
        async for line in r.aiter_lines():
            if not line.startswith("data:") or line[5:].strip() in ("", "[DONE]"):
                continue
            ev = json.loads(line[5:])
            kind = ev.get("type")
            if kind == "response.output_text.delta":
                yield "text", ev.get("delta") or ""
            elif kind == "response.completed":
                done = True
                yield "usage", (ev.get("response") or {}).get("usage") or {}
            elif kind in ("response.failed", "response.incomplete", "error"):
                err = (ev.get("response") or {}).get("error") or ev
                raise _explain(200, str(err.get("code") or kind), str(err.get("message") or ""))
    if not done:
        raise Problem("ChatGPT stopped before its answer was complete.")


async def answer(http: httpx.AsyncClient, model: str, messages: list[dict[str, Any]], *,
                 effort: str = "none") -> AsyncIterator[tuple[str, Any]]:
    """Yields ("text", piece) and at the end ("usage", counts in the shape the rest of Encore reads)."""
    if time.monotonic() < _paused_until:
        raise Problem(f"Encore reached a ChatGPT usage limit and is waiting a few minutes. See {USAGE_PAGE}")
    instructions, talk = to_input(messages)
    body = {"model": model, "instructions": instructions, "input": talk, "store": False, "stream": True}
    if effort == "none":
        effort = _least_effort.get(model, "none")
    while True:
        started = False
        try:
            async for kind, value in _stream(http, body | {"reasoning": {"effort": effort}}):
                started = True
                if kind == "usage":
                    value = {"prompt_tokens": value.get("input_tokens", 0), "completion_tokens": value.get("output_tokens", 0),
                             "total_tokens": value.get("total_tokens", 0),
                             "prompt_tokens_details": value.get("input_tokens_details") or {},
                             "completion_tokens_details": value.get("output_tokens_details") or {}}
                yield kind, value
            return
        except Problem as e:
            if started or effort != "none" or "HTTP 400" not in str(e) or "effort" not in str(e):
                raise
            effort = _least_effort[model] = "low"
