"""Apps and websites the user keeps out of Encore's sight: left out of pictures, not read and not used.

The Mac app keeps the lists in its own settings, and this reads them from there, so every program that takes pictures
follows the same ones. To macOS a browser is one app, so while it shows a private website, all of it is private.
"""
from __future__ import annotations

import sys
import time
from typing import Iterable
from urllib.parse import urlsplit

APP_ID, KEY, SITES_KEY = "ai.miniskydive.app", "ms.privateApps", "ms.privateSites"
# Until the user changes the list. Must match PrivateApps.usual in PrivateApps.swift.
USUAL = (
    "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7",
    "com.bitwarden.desktop", "org.keepassxc.keepassxc", "me.proton.pass.electron", "in.sinew.Enpass-Desktop",
)
_MENU_BAR_LAYER = 25  # a small icon in the menu bar shows nothing private


class PrivateAppOnScreen(RuntimeError):
    """This way of taking pictures can't leave one window out, so it takes none."""


def _setting(key: str, usual: tuple[str, ...]) -> tuple[str, ...]:
    if sys.platform != "darwin":
        return ()
    try:
        import CoreFoundation as CF

        CF.CFPreferencesAppSynchronize(APP_ID)
        saved = CF.CFPreferencesCopyAppValue(key, APP_ID)
    except Exception:
        return usual
    return usual if saved is None else tuple(str(a) for a in saved)


def apps() -> tuple[str, ...]:
    return _setting(KEY, USUAL)


def sites() -> tuple[str, ...]:
    return _setting(SITES_KEY, ())


def listed(bundle_id: str | None, private: Iterable[str] | None = None) -> bool:
    """Helpers count too: `com.example.app.helper` belongs to `com.example.app`."""
    have = (bundle_id or "").lower()
    return bool(have) and any(have == p.lower() or have.startswith(p.lower() + ".") for p in (apps() if private is None else private))


def _bundle_id(pid: int) -> str | None:
    from AppKit import NSRunningApplication

    app = NSRunningApplication.runningApplicationWithProcessIdentifier_(pid)
    return str(app.bundleIdentifier()) if app is not None and app.bundleIdentifier() else None


def is_private(pid: int) -> bool:
    if sys.platform != "darwin" or pid <= 0:
        return False
    app = _bundle_id(pid)
    return listed(app) or shows_private_site(pid, app, sites())


# --- websites. PrivateSites.swift follows the same rules.

NOT_SAID = object()  # a browser that doesn't say where it is
_NO_VALUE = -25212
_browsers: tuple[float, tuple[str, ...]] = (-1e9, ())


def site_listed(address: str, private: Iterable[str]) -> bool:
    try:
        host = (urlsplit(address).hostname or "").lower()
    except ValueError:
        return True
    return any(host == s or host.endswith("." + s) for s in private)


def shows_private_site(pid: int, bundle_id: str | None, private: tuple[str, ...]) -> bool:
    """Unknown counts as private: better too little than too much."""
    if not private or not listed(bundle_id, _browser_ids()):
        return False
    return any(p is NOT_SAID or p is not None and site_listed(p, private) for p in _pages(pid))


def _browser_ids() -> tuple[str, ...]:
    global _browsers
    if time.monotonic() - _browsers[0] > 60:
        from AppKit import NSWorkspace
        from Foundation import NSURL, NSBundle

        found = NSWorkspace.sharedWorkspace().URLsForApplicationsToOpenURL_(NSURL.URLWithString_("https://example.com")) or []
        ids = (b.bundleIdentifier() for u in found if (b := NSBundle.bundleWithURL_(u)) is not None)
        _browsers = time.monotonic(), tuple(str(i) for i in ids if i)
    return _browsers[1]


def _pages(pid: int) -> list:
    """The address in each open window. None for a window without a page."""
    import ApplicationServices as AS

    def value(ref, name):
        return AS.AXUIElementCopyAttributeValue(ref, name, None)

    def page(window):
        AS.AXUIElementSetMessagingTimeout(window, 0.25)
        err, address = value(window, "AXDocument")
        if err == 0 and address:
            return str(address)
        if value(window, "AXSubrole")[1] != "AXStandardWindow":
            return None
        level, seen = [window], 0  # Safari keeps the address on the page instead of the window
        while level and seen < 300:
            below = []
            for ref in level:
                seen += 1
                if value(ref, "AXRole")[1] == "AXWebArea":
                    url = value(ref, "AXURL")[1]
                    return str(url.absoluteString()) if url is not None else NOT_SAID
                below += value(ref, "AXChildren")[1] or []
            level = below
        return NOT_SAID

    app = AS.AXUIElementCreateApplication(pid)
    AS.AXUIElementSetMessagingTimeout(app, 0.25)
    err, windows = value(app, "AXWindows")
    if err != 0 or windows is None:
        return [None if err == _NO_VALUE else NOT_SAID]
    return [page(w) for w in windows if not value(w, "AXMinimized")[1]]


def _windows() -> list[dict]:
    import Quartz

    return list(Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionOnScreenOnly, Quartz.kCGNullWindowID) or [])


def on_screen() -> bool:
    """Is a private app or website visible anywhere?"""
    if not apps() and not sites():
        return False
    owners = {int(w["kCGWindowOwnerPID"]) for w in _windows()
              if w.get("kCGWindowLayer") != _MENU_BAR_LAYER and (w.get("kCGWindowAlpha") or 0) > 0}
    return any(is_private(pid) for pid in owners)


def check_picture() -> None:
    if on_screen():
        raise PrivateAppOnScreen("a private app or website is on screen")
