"""What is on screen, as named controls instead of pixels.

A `Scene` is a snapshot of the front app's controls. Positions are fractions of
the display (0..1), so a scene means the same thing on any screen size.
"""
from __future__ import annotations

import ctypes
import hashlib
import math
import sys
import time
from dataclasses import dataclass, replace

from . import privacy

# Controls that belong to the app itself and keep their name between visits.
STABLE_ROLES = frozenset({
    "AXButton", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton", "AXTextField",
    "AXTextArea", "AXSearchField", "AXComboBox", "AXCheckBox", "AXSwitch", "AXRadioButton",
    "AXTab", "AXSlider", "AXDisclosureTriangle", "AXToolbarButton",
})
TEXT_ROLES = frozenset({"AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"})
TOGGLE_ROLES = frozenset({"AXCheckBox", "AXSwitch", "AXRadioButton"})
SECURE_ROLES = frozenset({"AXSecureTextField"})


@dataclass(frozen=True)
class UIElement:
    role: str
    label: str
    x: float
    y: float
    w: float
    h: float
    value: str = ""
    # Roles from the window down to this control. Tells a sidebar item from a window title.
    path: tuple[str, ...] = ()

    @property
    def center(self) -> tuple[float, float]:
        return self.x + self.w / 2, self.y + self.h / 2

    def contains(self, px: float, py: float) -> bool:
        return self.x <= px <= self.x + self.w and self.y <= py <= self.y + self.h


@dataclass(frozen=True)
class Scene:
    app: str
    elements: tuple[UIElement, ...] = ()
    focused: str = ""
    # How many levels of the window were read completely. Reading stops early on huge windows.
    depth_read: int = 99
    window: str = ""          # the front window's title
    default_button: str = ""  # the button that Return presses
    secure_input: bool = False  # macOS says a password field somewhere has the keyboard
    private: bool = False     # the user keeps this app out of sight, so nothing in it was read

    def at(self, px: float, py: float) -> UIElement | None:
        """The smallest named control under a point."""
        hits = [e for e in self.elements if e.label and e.contains(px, py)]
        return min(hits, key=lambda e: e.w * e.h) if hits else None

    def focused_secure_field(self) -> bool:
        return self.focused.split(":", 1)[0] in SECURE_ROLES

    def focused_value(self) -> str:
        """A fingerprint of the text in the field being typed into, or "" if unknown."""
        return next((e.value for e in self.elements if f"{e.role}:{e.label}" == self.focused), "")

    def signature(self) -> tuple:
        """Equal signatures mean the user would see the same screen."""
        return (self.app, self.focused, tuple(sorted(
            (e.role, norm(e.label), e.value, round(e.x, 2), round(e.y, 2)) for e in self.elements)))

    def labels(self) -> frozenset[str]:
        return frozenset(norm(e.label) for e in self.elements if e.label)


def norm(text: str) -> str:
    return " ".join(text.split()).casefold()


class ElementSource:
    """Reads the screen. Subclasses provide `snapshot` and `hit`; the rest can be made faster."""

    def snapshot(self) -> Scene | None:
        """Every control in the front window, or None when the screen cannot be read."""
        return None

    def hit(self, px: float, py: float) -> UIElement | None:
        """The named control that a click at this point would really land on."""
        return None

    def front(self) -> Scene | None:
        """Only the front app and the focused field. Quick enough to run before every action."""
        return self.snapshot()

    def keys_go_to(self) -> tuple[int, str] | None:
        """Process id (0 if unknown) and name of the app that gets the keys."""
        scene = self.front()
        return (0, scene.app) if scene and scene.app else None

    def app_at(self, px: float, py: float) -> tuple[int, str] | None:
        """The app whose window is under this point. None for the Dock, the menu bar, or when unknown."""
        return None

    def find(self, role: str, label: str, near: tuple[float, float], path: tuple[str, ...] = ()) -> UIElement | None:
        scene = self.snapshot()
        return best_match(scene.elements, role, label, near, path) if scene else None


def best_match(elements, role: str, label: str, near: tuple[float, float], path: tuple[str, ...]) -> UIElement | None:
    """Same kind of place in the window first, then the closest."""
    want = norm(label)
    hits = [e for e in elements if e.role == role and norm(e.label) == want]
    return min(hits, key=lambda e: (e.path != path, math.dist(e.center, near)), default=None)


class NullElementSource(ElementSource):
    pass


class MacElementSource(ElementSource):
    """Reads the front app's controls through macOS Accessibility.

    Returns None (never a guess) without the Accessibility permission.
    """

    # One request per control instead of one per property: many times faster.
    _ATTRS = ("AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXPlaceholderValue", "AXValue", "AXPosition",
              "AXSize", "AXVisibleRows", "AXChildren")

    def __init__(self, *, max_elements: int = 1500, budget_s: float = 1.2) -> None:
        self.max_elements = max_elements
        self.budget_s = budget_s

    # ---- public
    def snapshot(self) -> Scene | None:
        return self._safely(lambda AS: self._scene(AS, full=True))

    def front(self) -> Scene | None:
        return self._safely(lambda AS: self._scene(AS, full=False))

    def hit(self, px: float, py: float) -> UIElement | None:
        """Asks macOS directly, so menus, the Dock and overlapping windows count too."""
        return self._safely(lambda AS: self._hit(AS, AS.AXUIElementCreateSystemWide(), px, py))

    def keys_go_to(self) -> tuple[int, str] | None:
        return self._safely(lambda AS: self._front_app())

    def app_at(self, px: float, py: float) -> tuple[int, str] | None:
        def look(AS):
            ox, oy, dw, dh = self._bounds()
            err, ref = AS.AXUIElementCopyElementAtPosition(AS.AXUIElementCreateSystemWide(), ox + px * dw, oy + py * dh, None)
            if err != 0 or ref is None:
                return None
            # A web page can be another process than its browser, so ask the window first.
            err, pid = AS.AXUIElementGetPid(self._attr(AS, ref, "AXWindow") or ref, None)
            return next((app for app in self._window_owners() if app[0] == pid), None) if err == 0 else None
        return self._safely(look)

    def find(self, role: str, label: str, near: tuple[float, float], path: tuple[str, ...] = ()) -> UIElement | None:
        def search(AS):
            front = self._front_app()
            if front is None or privacy.is_private(front[0]):
                return None
            want, other = norm(label), []
            for e in self._walk(AS, self._window(AS, front[0]), self._bounds(), [0]):
                if e.role == role and norm(e.label) == want:
                    if e.path == path:
                        return e
                    other.append(e)
            return best_match(other, role, label, near, path)
        return self._safely(search)

    # ---- reading
    @staticmethod
    def _safely(read):
        if sys.platform != "darwin":
            return None
        try:
            import ApplicationServices as AS

            if not AS.AXIsProcessTrusted():
                return None
            # Set on the system-wide object, this limits every request: one stuck app can't stall us.
            AS.AXUIElementSetMessagingTimeout(AS.AXUIElementCreateSystemWide(), 0.3)
            return read(AS)
        except Exception as exc:  # a broken app must not break the agent
            print(f"[ENCORE] could not read on-screen controls: {exc}", flush=True)
            return None

    @staticmethod
    def _bounds() -> tuple[float, float, float, float]:
        from skydive_agent.actions.executor import get_macos_logical_bounds

        return get_macos_logical_bounds()

    @classmethod
    def _front_app(cls) -> tuple[int, str] | None:
        return next(cls._window_owners(), None)

    @staticmethod
    def _window_owners():
        """Apps with an ordinary window on screen, front to back. QuartzActionExecutor.frontPid follows the same rule."""
        import Quartz

        rows = Quartz.CGWindowListCopyWindowInfo(
            Quartz.kCGWindowListOptionOnScreenOnly | Quartz.kCGWindowListExcludeDesktopElements,
            Quartz.kCGNullWindowID,
        ) or []
        for row in rows:
            if row.get("kCGWindowLayer") == 0 and (row.get("kCGWindowAlpha") or 0) > 0:
                yield int(row["kCGWindowOwnerPID"]), str(row.get("kCGWindowOwnerName") or "")

    @staticmethod
    def _secure_input() -> bool:
        """On while a password field has the keyboard, also in apps that don't say which field that is."""
        try:
            carbon = ctypes.CDLL("/System/Library/Frameworks/Carbon.framework/Carbon")
            carbon.IsSecureEventInputEnabled.restype = ctypes.c_bool
            return bool(carbon.IsSecureEventInputEnabled())
        except (OSError, AttributeError):
            return False

    def _window_facts(self, AS, window) -> dict:
        title = button = ""
        if window is not None:
            title = str(self._attr(AS, window, "AXTitle") or "")[:120]
            ref = self._attr(AS, window, "AXDefaultButton")
            if ref is not None:
                button = str(self._attr(AS, ref, "AXTitle") or self._attr(AS, ref, "AXDescription") or "")[:120]
        return {"window": title, "default_button": button, "secure_input": self._secure_input()}

    @staticmethod
    def _attr(AS, ref, name):
        err, val = AS.AXUIElementCopyAttributeValue(ref, name, None)
        return val if err == 0 else None

    def _window(self, AS, pid: int):
        app = AS.AXUIElementCreateApplication(pid)
        window = self._attr(AS, app, "AXFocusedWindow") or self._attr(AS, app, "AXMainWindow")
        return window or next(iter(self._attr(AS, app, "AXWindows") or []), None)

    def _read(self, AS, ref) -> dict | None:
        err, values = AS.AXUIElementCopyMultipleAttributeValues(ref, self._ATTRS, 0, None)
        if err != 0 or values is None:
            return None
        out = {}
        for name, v in zip(self._ATTRS, values):
            is_ax = type(v).__name__.startswith("AXValue")
            out[name] = None if is_ax and AS.AXValueGetType(v) == AS.kAXValueAXErrorType else v
        sub = str(out["AXSubrole"] or "")
        out["role"] = sub if sub in ("AXSecureTextField", "AXSearchField", "AXSwitch") else str(out["AXRole"] or "")
        return out

    @staticmethod
    def _element(AS, a: dict, bounds, path: tuple[str, ...]) -> UIElement | None:
        """One control, or None when it has no name or no visible size."""
        ox, oy, dw, dh = bounds
        role, raw = a["role"], a["AXValue"]
        names = (a["AXTitle"], a["AXDescription"], a["AXPlaceholderValue"])
        label = next((str(v).strip() for v in names if v and str(v).strip()), "")
        value = ""
        if role in SECURE_ROLES:  # never use what is in a password field
            label = label or "password"
        elif role in TOGGLE_ROLES and raw is not None:
            value = str(int(bool(raw)))
        elif role in TEXT_ROLES and raw:
            # Only "did it change?" matters, so keep a fingerprint, not the text.
            value = "#" + hashlib.sha256(str(raw).encode()).hexdigest()[:10]
        elif role == "AXStaticText" and raw and not label:
            label = str(raw).strip()
        if not label or a["AXPosition"] is None or a["AXSize"] is None:
            return None
        ok_p, p = AS.AXValueGetValue(a["AXPosition"], AS.kAXValueCGPointType, None)
        ok_s, z = AS.AXValueGetValue(a["AXSize"], AS.kAXValueCGSizeType, None)
        if not (ok_p and ok_s) or z.width < 2 or z.height < 2:
            return None
        return UIElement(role, label[:120], (p.x - ox) / dw, (p.y - oy) / dh, z.width / dw, z.height / dh, value, path)

    def _walk(self, AS, window, bounds, depth_read: list[int]):
        """Named controls, top levels first. `depth_read[0]` ends as the last level read completely."""
        level = [(window, ())] if window is not None else []
        deadline = time.monotonic() + self.budget_s
        seen = 0
        while level:
            below = []
            for ref, path in level:
                if time.monotonic() > deadline or seen >= self.max_elements:
                    return
                seen += 1
                a = self._read(AS, ref)
                if a is None:
                    continue
                here = path + (a["role"],)
                # Long lists: only the rows the user can see.
                below += [(kid, here) for kid in (a["AXVisibleRows"] or a["AXChildren"] or [])]
                element = self._element(AS, a, bounds, here)
                if element is not None:
                    yield element
            depth_read[0] += 1
            level = below
        depth_read[0] = 99

    def _scene(self, AS, *, full: bool) -> Scene | None:
        front = self._front_app()
        if front is None:
            return None
        pid, app = front
        if privacy.is_private(pid):
            return Scene(app, private=True)
        focused, bounds = "", self._bounds()
        err, ref = AS.AXUIElementCopyAttributeValue(AS.AXUIElementCreateApplication(pid), "AXFocusedUIElement", None)
        if err == AS.kAXErrorCannotComplete:
            return None  # the app isn't answering, so a password field could be in focus
        extra = []
        a = self._read(AS, ref) if err == 0 and ref is not None else None
        if a is not None:
            named = self._element(AS, a, bounds, ())
            focused = f"{a['role']}:{named.label if named else ''}"
            extra = [named] if named else []
        window = self._window(AS, pid)
        facts = self._window_facts(AS, window)
        if not full:
            return Scene(app, tuple(extra), focused, 0, **facts)
        depth = [0]
        elements = tuple(self._walk(AS, window, bounds, depth))
        return Scene(app, elements, focused, depth[0], **facts)

    def _hit(self, AS, root, px: float, py: float) -> UIElement | None:
        bounds = ox, oy, dw, dh = self._bounds()
        err, ref = AS.AXUIElementCopyElementAtPosition(root, ox + px * dw, oy + py * dh, None)
        if err == 0 and ref is not None:
            err, pid = AS.AXUIElementGetPid(ref, None)
            if err == 0 and privacy.is_private(pid):
                return None
        chain, found = [], None  # from the control up to its window
        while err == 0 and ref is not None and len(chain) < 40:
            a = self._read(AS, ref)
            if a is None or a["role"] == "AXApplication":
                break
            chain.append(a["role"])
            if found is None and len(chain) <= 4:  # an icon inside a button counts as the button
                named = self._element(AS, a, bounds, ())
                found = (named, len(chain) - 1) if named else None
            err, ref = AS.AXUIElementCopyAttributeValue(ref, "AXParent", None)
        if found is None:
            return None
        element, at = found
        in_window = chain[-1] in ("AXWindow", "AXSheet")  # menus and the Dock can't be found again by path
        return replace(element, path=tuple(reversed(chain[at:])) if in_window else ())
