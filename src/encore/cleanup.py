"""Keeps screenshots only as long as a task may still look back at them."""
from __future__ import annotations

import os
import stat
import time
from pathlib import Path


def _screenshots(runs: Path):
    for folder in runs.glob("*/frames"):
        if folder.is_symlink() or folder.parent.is_symlink():
            continue
        try:
            entries = list(os.scandir(folder))
        except OSError:
            continue
        for e in entries:
            if e.name.startswith("seq_") and e.name.endswith((".jpg", ".png")):
                try:
                    info = e.stat(follow_symlinks=False)
                except OSError:
                    continue
                if stat.S_ISREG(info.st_mode):
                    yield info.st_mtime, info.st_size, e.path


def prune(runs: str | Path, *, keep_minutes: float, max_mb: float, now: float | None = None) -> tuple[int, int]:
    """Deletes screenshots that are too old, then the oldest until the rest fit. Returns (files, bytes). Never touches the text log."""
    oldest_ok = (time.time() if now is None else now) - keep_minutes * 60
    shots = sorted(_screenshots(Path(runs)), reverse=True)  # newest first
    kept = files = freed = 0
    for made, size, path in shots:
        if made >= oldest_ok and kept + size <= max_mb * 1_000_000:
            kept += size
            continue
        try:
            os.unlink(path)
        except OSError:
            continue
        files, freed = files + 1, freed + size
    return files, freed


def make_private(folder: str | Path) -> None:
    """Only this user may open it, whatever the files inside allow."""
    try:
        os.chmod(folder, 0o700)
    except OSError:
        pass
