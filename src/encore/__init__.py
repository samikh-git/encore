"""Encore: an agent that learns your tasks and gets faster each time.

Built on MiniSkydive (Apache 2.0). See NOTICE.
"""
from importlib import import_module
from typing import Any

_HOME = {"GuardedExecutor": "guard", "EncoreRuntime": "runtime", "Skill": "skill", "SkillStore": "skill"}
__all__ = ["EncoreRuntime", "GuardedExecutor", "Skill", "SkillStore"]


def __getattr__(name: str) -> Any:
    # Loaded when first used, so MiniSkydive's own modules can import small parts of Encore without a circle.
    if name in _HOME:
        return getattr(import_module(f".{_HOME[name]}", __name__), name)
    raise AttributeError(name)
