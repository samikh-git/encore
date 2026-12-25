"""Who may talk to Encore's local agent.

The app makes up a secret each time it starts the agent and hands it over through a private pipe, together with the API
keys. Neither is ever in a file, a command line or the environment, where other programs could look. When the app goes
away the pipe closes and the agent stops, so no agent is left behind that would obey someone else.
"""
from __future__ import annotations

import atexit
import hashlib
import hmac
import json
import os
import secrets
import signal
import sys
import tempfile
import threading
import time
from http.cookies import CookieError, SimpleCookie
from pathlib import Path
from typing import Any

COOKIE = "encore_console"
CODE_LASTS_S = 60.0
# The only keys the app may hand over this way.
SECRET_NAMES = frozenset({"SKYDIVE_API_TOKEN", "SKYDIVE_ASR_TOKEN"})


def access_file() -> Path:
    if v := os.environ.get("ENCORE_ACCESS_FILE"):
        return Path(v)
    return Path.home() / "Library" / "Application Support" / "Encore" / "access.json"


class Access:
    def __init__(self, token: str) -> None:
        if len(token) < 32:
            raise ValueError("the access secret is too short")
        self._token = token
        self._codes: dict[str, float] = {}     # one-time codes for opening the console page
        self._browsers: set[str] = set()

    def proof(self, challenge: str) -> str:
        """Shows that this agent knows the secret, without saying it. Lets the app spot an impostor on its port."""
        return hmac.new(self._token.encode(), b"encore-health:" + challenge[:200].encode(), hashlib.sha256).hexdigest()

    def allows(self, headers: dict[str, str]) -> bool:
        scheme, _, given = headers.get("authorization", "").partition(" ")
        if scheme.lower() == "bearer" and hmac.compare_digest(given.strip().encode(), self._token.encode()):
            return True
        try:
            cookie = SimpleCookie(headers.get("cookie", "")).get(COOKIE)
        except CookieError:
            return False
        return cookie is not None and any(hmac.compare_digest(cookie.value.encode(), b.encode()) for b in self._browsers)

    def new_code(self) -> str:
        code = secrets.token_urlsafe(24)
        now = time.monotonic()
        self._codes = {c: t for c, t in self._codes.items() if now - t < CODE_LASTS_S} | {code: now}
        return code

    def redeem(self, code: str) -> str | None:
        """A browser cookie for a code, once."""
        made = self._codes.pop(code, None)
        if made is None or time.monotonic() - made >= CODE_LASTS_S:
            return None
        cookie = secrets.token_urlsafe(32)
        self._browsers.add(cookie)
        return cookie


def _stop() -> None:
    os.kill(os.getpid(), signal.SIGTERM)
    time.sleep(5)
    os._exit(0)  # an open connection can hold up a polite exit


def _watch_parent(fd: int) -> None:
    while True:
        try:
            if not os.read(fd, 4096):
                break
        except OSError:
            break
    print("[MiniSkydive] The app has gone, so the agent stops too.", flush=True)
    _stop()


def receive_secrets(fd: int = 0) -> tuple[str, dict[str, str]]:
    """Reads one JSON line from the app: {"token": "...", "env": {"SKYDIVE_API_TOKEN": "..."}}. Then watches the pipe."""
    line = b""
    while not line.endswith(b"\n"):
        c = os.read(fd, 1)
        if not c or len(line) > 65536:
            raise SystemExit("The app did not hand over its secret.")
        line += c
    data = json.loads(line)
    # Not put into the environment: programs started from here would inherit it.
    keys = {n: v for n, v in (data.get("env") or {}).items() if n in SECRET_NAMES and isinstance(v, str) and v}
    threading.Thread(target=_watch_parent, args=(fd,), daemon=True).start()
    return str(data["token"]), keys


def share(url: str, token: str) -> Path:
    """For an agent started by hand, or when other AI apps are allowed: leave the secret where this user's programs can read it."""
    path = access_file()
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd, tmp = tempfile.mkstemp(dir=path.parent)  # private to the user from the start
    with os.fdopen(fd, "w") as f:
        json.dump({"url": url, "token": token}, f)
    os.replace(tmp, path)

    def tidy() -> None:
        try:
            if json.loads(path.read_text()).get("token") == token:
                path.unlink()
        except (OSError, ValueError):
            pass
    atexit.register(tidy)
    return path


def shared() -> dict[str, Any] | None:
    """The running agent's address and secret, if it was shared."""
    try:
        data = json.loads(access_file().read_text())
        return data if isinstance(data, dict) and data.get("url") and data.get("token") else None
    except (OSError, ValueError):
        return None


def headers() -> dict[str, str]:
    return {"Authorization": f"Bearer {d['token']}"} if (d := shared()) else {}


def start(cfg: Any, from_app: bool) -> Access:
    """Called once when the agent starts. There is always a secret."""
    if from_app:
        token, keys = receive_secrets(sys.stdin.fileno())
        cfg.llm.api_key_value = keys.get("SKYDIVE_API_TOKEN") or cfg.llm.api_key_value
        cfg.asr.api_key_value = keys.get("SKYDIVE_ASR_TOKEN") or cfg.asr.api_key_value
    else:
        token = secrets.token_urlsafe(32)
    if not from_app or cfg.server.allow_other_apps:
        path = share(f"http://127.0.0.1:{cfg.server.port}", token)
        print(f"[MiniSkydive] Programs of this user can connect with the secret in {path}", flush=True)
    return Access(token)
