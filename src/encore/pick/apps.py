"""Names of apps to offer: the ones that are open, then the ones that are installed."""
from __future__ import annotations

import sys
from pathlib import Path

_HIDDEN = {"Encore", "Dock", "Window Server", "Control Center", "Control Centre", "Notification Center", "Notification Centre",
           "Spotlight", "loginwindow", "universalAccessAuthWarn"}
_FOLDERS = ("/Applications", "/System/Applications", "/System/Applications/Utilities")


def open_apps() -> list[str]:
    """Apps with a window, front to back."""
    if sys.platform != "darwin":
        return []
    try:
        import Quartz

        rows = Quartz.CGWindowListCopyWindowInfo(
            Quartz.kCGWindowListOptionAll | Quartz.kCGWindowListExcludeDesktopElements, Quartz.kCGNullWindowID) or []
        names = [str(r.get("kCGWindowOwnerName") or "") for r in sorted(rows, key=lambda r: not r.get("kCGWindowIsOnscreen"))
                 if r.get("kCGWindowLayer") == 0 and (r.get("kCGWindowAlpha") or 0) > 0]
    except Exception as exc:
        print(f"[PICK] can't list open apps: {exc}", flush=True)
        return []
    known = {n.casefold() for n in installed_apps()} | {"finder"}  # leaves out helpers without an icon of their own
    return [n for n in dict.fromkeys(names) if n not in _HIDDEN and n.casefold() in known]


def installed_apps() -> list[str]:
    names: dict[str, None] = {}
    for folder in (*_FOLDERS, str(Path.home() / "Applications")):
        try:
            for p in sorted(Path(folder).glob("*.app")):
                names.setdefault(p.stem)
        except OSError:
            continue
    return [n for n in names if n not in _HIDDEN]
