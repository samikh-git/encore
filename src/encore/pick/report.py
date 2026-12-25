"""How well do the suggestions work, and how accurate would a headset have to be?

    uv run python -m encore.pick.report [events.jsonl]
"""
from __future__ import annotations

import json
import random
import sys
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Sequence

from .moments import likely
from .suggest import Past, habits, read_past, same_key

ENOUGH = 30  # fewer rounds than this say little


@dataclass
class Round:
    first: list[list[str]] = field(default_factory=list)   # what the first screen offered, place by place
    text: str = ""
    ts: float = 0.0
    picks: int = 0
    seconds: float = 0.0
    done: bool = False
    given_up: bool = False


def read_rounds(log: Path) -> list[Round]:
    rounds: dict[str, Round] = {}
    try:
        lines: Iterable[str] = log.read_text("utf-8").splitlines()
    except OSError:
        return []
    for raw in lines:
        try:
            e = json.loads(raw)
            kind, key = e["kind"], e.get("round")
        except (ValueError, KeyError, TypeError):
            continue
        if kind == "pick_open":
            rounds[key] = Round(ts=e["ts"])
        r = rounds.get(key)
        if r is None:
            continue
        if kind == "pick_screen" and not r.first:
            r.first = e.get("shown") or []
        elif kind == "pick_done":
            r.done, r.text, r.picks, r.seconds = True, e["text"], e["picks"], e["seconds"]
        elif kind == "pick_closed" and e.get("reason") == "user":
            r.given_up = True
    return [r for r in rounds.values() if r.done or r.given_up]


@dataclass
class Result:
    rounds: int = 0
    first_screen: float = 0.0   # the wanted request, or its group, was on the first screen
    frequent: float = 0.0       # the same, had it always shown the three most frequent requests
    picks: float = 0.0
    seconds: float = 0.0
    given_up: float = 0.0


def measure(log: Path) -> Result:
    rounds = read_rounds(log)
    done = [r for r in rounds if r.done]
    if not rounds:
        return Result()
    past, hits, plain = read_past(log), 0, 0
    for r in done:
        want = same_key(r.text)
        hits += any(same_key(t) == want for place in r.first for t in place)
        before = Counter(same_key(p.text) for p in past if p.ts < r.ts)
        plain += want in [k for k, _ in before.most_common(3)]
    n = len(done) or 1
    return Result(len(rounds), hits / n, plain / n, sum(r.picks for r in done) / n, sum(r.seconds for r in done) / n,
                  1 - len(done) / len(rounds))


def summary(log: Path) -> str:
    r = measure(log)
    if not r.rounds:
        return "Nothing yet."
    text = f"{r.rounds} rounds, {r.picks:.1f} picks each. The first screen had it {r.first_screen:.0%} of the time."
    return text if r.rounds >= ENOUGH else text + f" After about {ENOUGH} rounds these numbers start to mean something."


# --- the past alone, without the model

def from_the_past(past: Sequence[Past], last: int = 300) -> tuple[int, dict[str, float]]:
    """How often three guesses from earlier requests would have had the next one. Every request counts, typed ones too,
    so this doesn't depend on what was offered. Each guess only knows what came before it."""
    ways = {"most frequent": lambda old, p: Counter(same_key(x.text) for x in old),
            "habit": lambda old, p: _keys(habits(old, p.app, p.ts)),
            "habit and memory": lambda old, p: _keys(likely(old, p.app, p.ts)[0])}
    start = max(1, len(past) - last)
    hits = Counter({w: 0 for w in ways})
    for i in range(start, len(past)):
        for way, guess in ways.items():
            hits[way] += same_key(past[i].text) in [k for k, _ in guess(past[:i], past[i]).most_common(3)]
    n = max(0, len(past) - start)
    return n, {w: h / n if n else 0.0 for w, h in hits.items()}


def _keys(shares: dict[str, float]) -> Counter[tuple[str, ...]]:
    return Counter({same_key(t): p for t, p in shares.items()})


# --- a headset that sometimes reads the wrong place

def simulate(picks: Sequence[int], error: float, *, seed: int = 0, runs: int = 200, limit: int = 60) -> tuple[float, float, float]:
    """(share that ran the right request, share that ran a wrong one, picks each). `picks` is what each round took by keyboard.

    A wrong pick on the way leads somewhere else, and the user needs two good picks to get back. On the last screen a wrong
    pick means "Back" when they wanted "Do it", or "Do it" on a request they didn't want.
    """
    rng = random.Random(seed)
    right = wrong = total = 0
    rounds = [p for p in picks if p >= 2] * runs
    for need in rounds:
        at, lost, used = 0, 0, 0   # good picks so far, picks needed to get back on the way
        while used < limit:
            used += 1
            good = rng.random() >= error
            if lost:
                # Being lost can also mean facing "Do it" for the wrong request.
                if lost == 1 and not good:
                    wrong += 1
                    break
                lost = lost - 1 if good else 2
            elif at == need - 1:
                if good:
                    right += 1
                    break
                at -= 1    # "Back" instead of "Do it"
            elif good:
                at += 1
            else:
                lost = 2
        total += used
    n = len(rounds) or 1
    return right / n, wrong / n, total / n


def main() -> None:
    log = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("runs/desktop/events.jsonl")
    r = measure(log)
    n, ways = from_the_past(read_past(log))
    if n:
        print(f"Three guesses from the past alone, for {n} requests:")
        for way, share in ways.items():
            print(f"  {way:18}{share:5.0%}")
        print()
    print(summary(log))
    if not r.rounds:
        return
    print(f"\n{'':44}so far   goal")
    print(f"{'Wanted request or its group on first screen':44}{r.first_screen:6.0%}   70%")
    print(f"{'... if it showed your 3 most frequent':44}{r.frequent:6.0%}   lower")
    print(f"{'Picks each, with Do it':44}{r.picks:6.1f}   4 or fewer")
    print(f"{'Given up':44}{r.given_up:6.0%}   under 10%")
    print(f"{'Seconds each':44}{r.seconds:6.0f}")
    print("\nWith a headset (a rough simulation of these rounds):\n  misreads   right   wrong one   picks")
    picks = [x.picks for x in read_rounds(log) if x.done]
    for error in (0.05, 0.10, 0.20):
        ok, bad, each = simulate(picks, error)
        print(f"  {error:8.0%}{ok:8.0%}{bad:12.0%}{each:8.1f}")


if __name__ == "__main__":
    main()
