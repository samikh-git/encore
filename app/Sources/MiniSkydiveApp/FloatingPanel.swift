// Part of the Encore project (2026-12-26): what Encore's floating windows share: on top of everything, and movable from anywhere.
import AppKit

/// Lies above the Dock and the menu bar, and follows the mouse wherever you take hold of it, also on text fields and buttons.
/// macOS's own dragging by the background leaves out every control, and in the bar those cover most of the sheet.
class FloatingPanel: NSPanel {
    static let restingLevel = NSWindow.Level.statusBar
    /// Below this many points a press is still a click.
    private static let slack: CGFloat = 4

    var canBeDragged = true

    /// A press that is not yet a click or a drag.
    private var press: (event: NSEvent, mouse: CGPoint, origin: CGPoint)?
    private var dragging = false

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = Self.restingLevel
        isOpaque = false
        backgroundColor = .clear
        isMovableByWindowBackground = false  // it is moved here
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown where canBeDragged && !selectsText(at: event.locationInWindow):
            press = (event, Self.mouse(event), frame.origin)
            dragging = false
        case .leftMouseDragged:
            guard let press else { return super.sendEvent(event) }
            let mouse = Self.mouse(event)
            let way = CGVector(dx: mouse.x - press.mouse.x, dy: press.mouse.y - mouse.y)  // Quartz counts from the top
            if !dragging && hypot(way.dx, way.dy) < Self.slack { return }
            dragging = true
            setFrameOrigin(NSPoint(x: press.origin.x + way.dx, y: press.origin.y + way.dy))
        case .leftMouseUp:
            guard let press else { return super.sendEvent(event) }
            self.press = nil
            if dragging {
                dragging = false
            } else {
                // It was a click after all. A text field waits for the release itself, so that has to be in the queue first.
                NSApp.postEvent(event, atStart: true)
                super.sendEvent(press.event)
            }
        default:
            super.sendEvent(event)
        }
    }

    /// Where the mouse was on the screen, whatever the window did since.
    private static func mouse(_ event: NSEvent) -> CGPoint {
        event.cgEvent?.location ?? .zero
    }

    /// In a field with text in it, dragging selects that text.
    private func selectsText(at point: CGPoint) -> Bool {
        guard let content = contentView, let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else { return false }
        if hit is NSScroller { return true }
        if let text = hit as? NSText { return !text.string.isEmpty }
        if let field = hit as? NSTextField { return !field.stringValue.isEmpty }
        return false
    }
}
