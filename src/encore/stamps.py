"""Puts the time in front of every line the agent prints."""
from __future__ import annotations

import sys
import threading
from datetime import datetime
from typing import Any


class Stamped:
    def __init__(self, stream: Any) -> None:
        self._stream, self._lock, self._fresh = stream, threading.Lock(), True

    def write(self, text: str) -> int:
        if text:
            now = datetime.now().strftime("%Y-%m-%d %H:%M:%S.%f")[:-3] + " "
            with self._lock:
                body = text[:-1].replace("\n", "\n" + now) + text[-1]
                self._stream.write((now if self._fresh else "") + body)
                self._fresh = text.endswith("\n")
        return len(text)

    def __getattr__(self, name: str) -> Any:
        return getattr(self._stream, name)


def stamp_output() -> None:
    sys.stdout, sys.stderr = Stamped(sys.stdout), Stamped(sys.stderr)
