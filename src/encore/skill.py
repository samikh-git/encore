"""A learned task: a request with blanks, and the steps that completed it."""
from __future__ import annotations

import json
import os
import re
import tempfile
import time
import uuid
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any

from .elements import norm

FORMAT = 2
_SLOT = re.compile(r"\{([a-z])\}")


def fill(template: str, slots: dict[str, str]) -> str:
    return _SLOT.sub(lambda m: slots.get(m.group(1), m.group(0)), template)


def blank(text: str, slots: dict[str, str]) -> str:
    """Replace each slot's value inside `text` with its blank, longest value first."""
    for name, value in sorted(slots.items(), key=lambda kv: -len(kv[1])):
        text = re.sub(rf"(?<!\w){re.escape(value)}(?!\w)", "{" + name + "}", text, flags=re.IGNORECASE)
    return text


@dataclass
class Anchor:
    """How to find a control again: by name first, position only to break ties."""

    role: str
    label: str
    x: float
    y: float
    path: tuple[str, ...] = ()


@dataclass
class Evidence:
    """Something on screen that shows the task is done."""

    role: str
    label: str
    must: bool = False  # it names what was asked for, so nothing else can stand in for it


@dataclass
class Step:
    verb: str
    args: dict[str, Any] = field(default_factory=dict)
    anchor: Anchor | None = None
    app: str = ""
    # For checkboxes and switches: the value it had after the click.
    end_value: str = ""


@dataclass
class Skill:
    request: str
    steps: list[Step]
    # Names that appeared once the task was done. Proof that a replay worked.
    evidence: list[Evidence] = field(default_factory=list)
    end_app: str = ""
    # False when the learned steps stop early and the live model finishes the job.
    complete: bool = True
    id: str = field(default_factory=lambda: uuid.uuid4().hex[:12])
    version: int = 1
    replays: int = 0
    failures_in_a_row: int = 0
    first_run_s: float = 0.0
    last_run_s: float = 0.0
    updated_at: float = field(default_factory=time.time)

    @property
    def usable(self) -> bool:
        return self.failures_in_a_row < 2 and bool(self.steps)

    def literal_words(self) -> int:
        return len(re.findall(r"\w+", _SLOT.sub(" ", self.request)))

    def match(self, request: str) -> dict[str, str] | None:
        """The blanks' values if `request` is this task, else None."""
        parts = _SLOT.split(clean_request(self.request))
        seen: set[str] = set()
        pattern = ""
        for i, part in enumerate(parts):
            if i % 2 == 0:
                pattern += re.escape(part)
            else:  # the same blank twice must hold the same words
                pattern += f"(?P={part})" if part in seen else f"(?P<{part}>.+?)"
                seen.add(part)
        m = re.fullmatch(pattern, clean_request(request), re.IGNORECASE)
        if m is None:
            return None
        slots = {k: v.strip() for k, v in m.groupdict().items()}
        return slots if all(_plain_value(v) for v in slots.values()) else None

    def to_json(self) -> str:
        return json.dumps({"format": FORMAT, **asdict(self)}, ensure_ascii=False, indent=2)

    @classmethod
    def from_json(cls, raw: str) -> "Skill":
        d = json.loads(raw)
        if d.pop("format", None) != FORMAT:
            raise ValueError("unknown skill format")

        def anchor(a: dict | None) -> Anchor | None:
            return Anchor(**{**a, "path": tuple(a["path"])}) if a else None

        steps = [Step(**{**s, "anchor": anchor(s.get("anchor"))}) for s in d.pop("steps")]
        return cls(steps=steps, evidence=[Evidence(**e) for e in d.pop("evidence")], **d)


_POLITE = re.compile(r"^(?:(?:hey|please|can you|could you|would you)\s+)+|\s+(?:please|for me)$", re.IGNORECASE)


def clean_request(text: str) -> str:
    text = " ".join(text.split()).strip().rstrip(".!?").strip()
    prev = None
    while prev != text:
        prev, text = text, _POLITE.sub("", text).strip()
    return text


def _plain_value(value: str) -> bool:
    """A blank holds a name or phrase, never a second instruction."""
    return 0 < len(value.split()) <= 8 and not re.search(r"\b(and|then|after|instead|but|don't|do not)\b", value, re.I)


class SkillStore:
    """One readable JSON file per skill, private to the user."""

    def __init__(self, folder: str | Path) -> None:
        self.folder = Path(folder).expanduser()
        self._skills: dict[str, Skill] = {}
        for path in sorted(self.folder.glob("*.json")):
            try:
                skill = Skill.from_json(path.read_text("utf-8"))
                self._skills[skill.id] = skill
            except (ValueError, TypeError, KeyError) as exc:
                print(f"[ENCORE] skipped unreadable skill {path.name}: {exc}", flush=True)

    def all(self) -> list[Skill]:
        return list(self._skills.values())

    def save(self, skill: Skill) -> None:
        self.folder.mkdir(parents=True, exist_ok=True, mode=0o700)
        skill.updated_at = time.time()
        self._skills[skill.id] = skill
        fd, tmp = tempfile.mkstemp(dir=self.folder, suffix=".tmp")
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(skill.to_json())
        os.replace(tmp, self.folder / f"{skill.id}.json")

    def forget(self, skill_id: str) -> bool:
        if self._skills.pop(skill_id, None) is None:
            return False
        (self.folder / f"{skill_id}.json").unlink(missing_ok=True)
        return True

    def same_task(self, request: str) -> Skill | None:
        key = norm(clean_request(request))
        return next((s for s in self._skills.values() if norm(clean_request(s.request)) == key), None)

    def find(self, request: str) -> tuple[Skill, dict[str, str]] | None:
        """The most specific usable skill for a request. A tie means none: ask the model."""
        hits = [(s, m) for s in self._skills.values() if s.usable and (m := s.match(request)) is not None]
        if not hits:
            return None

        def rank(hit: tuple[Skill, dict[str, str]]) -> tuple[int, int]:
            return hit[0].literal_words(), -len(hit[1])

        hits.sort(key=rank, reverse=True)
        if len(hits) > 1 and rank(hits[0]) == rank(hits[1]):
            return None
        return hits[0]
