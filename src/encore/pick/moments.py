"""Memory for Pick mode: moments from the past that look like now, and what was asked then.

A moment is one request with the app it was made in, what was asked just before, and how it ended. All of it comes from the activity log.
"""
from __future__ import annotations

import time
from collections import Counter
from typing import Any, Sequence

from ..elements import norm
from .suggest import TOGETHER_S, Past, habit_share, habits, same_key

ALIKE = 0.5             # two requests that share this much are about the same thing
SAME = 0.8              # ... and this much, the same request
RECENT_DAYS = 30.0
DONE = 0.1              # what just worked is rarely wanted again right away
SEQUENCE_HALF = 3       # after seeing "this, then that" so often, it counts as much as the model


def alike(a: str, b: str) -> float:
    """How many words two requests share, from 0 to 1."""
    x, y = set(same_key(a)), set(same_key(b))
    return len(x & y) / len(x | y) if x and y else 0.0


def just_before(past: Sequence[Past], now: float | None = None) -> list[Past]:
    """What was asked in this sitting, the latest last."""
    out: list[Past] = []
    until = time.time() if now is None else now
    for p in reversed(past):
        if until - p.ts > TOGETHER_S or len(out) == 5:
            break
        out.insert(0, p)
        until = p.ts
    return out


def similar(past: Sequence[Past], app: str, now: float | None = None, limit: int = 8) -> list[dict[str, Any]]:
    """The past moments that look most like this one, as facts for the model. The same moment twice is one line with a count."""
    now = time.time() if now is None else now
    recent = just_before(past, now)
    before, here = recent[-1].text if recent else "", time.localtime(now)
    found: dict[tuple, dict[str, Any]] = {}
    score: Counter[tuple] = Counter()
    for p in past:
        same_app = bool(app and p.app and norm(p.app) == norm(app))
        step = alike(before, p.before) if before and p.before else 0.0
        if not same_app and step < ALIKE:
            continue  # nothing in common but the clock
        then = time.localtime(p.ts)
        apart = abs(then.tm_hour - here.tm_hour)
        points = 2.0 * same_app + 3.0 * step + 0.5 * (min(apart, 24 - apart) <= 1) + 0.25 * ((then.tm_wday > 4) == (here.tm_wday > 4))
        key = (same_key(p.text), same_key(p.before) if step >= ALIKE else ())
        score[key] += points * 0.5 ** (max(0.0, now - p.ts) / 86400 / RECENT_DAYS)
        row = found.setdefault(key, {"times": 0})
        row.update({"asked": p.text, "app": p.app, "after": p.before if step >= ALIKE else "", "worked": p.worked, "times": row["times"] + 1})
    return [{k: v for k, v in found[key].items() if v not in ("", None)} for key, _ in score.most_common(limit)]


def likely(past: Sequence[Past], app: str, now: float | None = None) -> tuple[dict[str, float], float]:
    """Habits that also look at what was asked just before. Returns them with how much they should count against the model."""
    now = time.time() if now is None else now
    recent = just_before(past, now)
    last = recent[-1] if recent else Past("", "", 0.0)

    def follows(p: Past) -> float:
        # Asking the same thing again is a second try, not a next step.
        return alike(last.text, p.before) if last.text and alike(p.text, last.text) < SAME else 0.0

    shares = habits(past, app, now, follows=follows)
    if last.worked:
        shares = {t: p * (DONE if alike(t, last.text) >= SAME else 1.0) for t, p in shares.items()}
        total = sum(shares.values())
        shares = {t: p / total for t, p in sorted(shares.items(), key=lambda kv: -kv[1])}
    # Ten different things after this one say nothing about the next. Ten times the same thing does.
    then = Counter(same_key(p.text) for p in past if follows(p) >= ALIKE)
    agreed = max(then.values(), default=0)
    agreed = agreed if agreed > 1 else 0
    return shares, max(habit_share(past, app), agreed / (agreed + SEQUENCE_HALF) * agreed / max(1, sum(then.values())))
