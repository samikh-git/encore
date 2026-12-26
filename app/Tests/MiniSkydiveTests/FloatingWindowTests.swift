// Part of the Encore project (2026-12-26): the real floating bar on the real screen, used with real mouse events.
import AppKit
import Testing
@testable import MiniSkydiveApp

/// The app's real event loop, running under the tests until they are all done.
@MainActor
private enum AppLoop {
    private static var started = false

    static func start() async {
        guard !started else { return }
        started = true
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        // Not from a main queue block or task: nothing else on the main queue would run until it returned.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { NSApp.run() }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        while !NSApp.isRunning { try? await Task.sleep(for: .milliseconds(10)) }
    }
}

/// The app's own window, set up by the app's own code. The brain is not started.
/// Mouse events go only into this process, so the pointer of whoever runs the tests stays where it is.
@Suite(.serialized, .enabled(if: !NSScreen.screens.isEmpty, "needs a screen"))
@MainActor
struct FloatingWindowTests {
    private let delegate: MiniSkydiveAppDelegate
    private let bar: FloatingBarPanel

    init() async throws {
        await AppLoop.start()
        delegate = MiniSkydiveAppDelegate()
        delegate.setupFloatingPanel()
        bar = try #require(delegate.floatingPanel)
        try await settle()
    }

    // MARK: Dragging

    /// One place on the sheet's edge, one on the text field, one on the Settings button.
    @Test(arguments: [CGPoint(x: 340, y: 28), CGPoint(x: 300, y: 48), CGPoint(x: 625, y: 48)])
    func followsTheMouseFromAnywhere(place: CGPoint) async throws {
        defer { bar.orderOut(nil) }
        let before = bar.frame.origin
        try await drag(from: place, by: CGVector(dx: -120, dy: 200))
        #expect(abs(bar.frame.origin.x - (before.x - 120)) <= 1)
        #expect(abs(bar.frame.origin.y - (before.y + 200)) <= 1)
        #expect(delegate.settingsWindow == nil, "a drag is not a click")

        // It stays where it was put, and can be picked up again.
        try await drag(from: place, by: CGVector(dx: 60, dy: -50))
        #expect(abs(bar.frame.origin.x - (before.x - 60)) <= 1)
        #expect(abs(bar.frame.origin.y - (before.y + 150)) <= 1)
    }

    @Test func aClickStillReachesTheTextField() async throws {
        defer { bar.orderOut(nil) }
        let before = bar.frame
        try await drag(from: CGPoint(x: 300, y: 48), by: .zero)
        #expect(bar.frame == before)
        #expect(bar.firstResponder is NSTextView, "the text field is ready for typing")
    }

    @Test func aClickStillPressesAButton() async throws {
        defer { bar.orderOut(nil); delegate.settingsWindow?.close() }
        try await drag(from: CGPoint(x: 625, y: 48), by: .zero)
        #expect(delegate.settingsWindow?.isVisible == true)
    }

    @Test func draggingOverTypedTextSelectsIt() async throws {
        defer { bar.orderOut(nil) }
        delegate.vm.draftText = "Open the document from last week"
        try await settle()
        let before = bar.frame
        try await drag(from: CGPoint(x: 190, y: 48), by: CGVector(dx: 120, dy: 0))
        #expect(bar.frame == before)
        #expect(((bar.firstResponder as? NSTextView)?.selectedRange().length ?? 0) > 0)
    }

    /// Pick moves like the bar, except with eye movements: the squares are measured from the middle of the screen.
    @Test(arguments: [false, true])
    func pickFloatsToo(byEye: Bool) async throws {
        bar.orderOut(nil)
        let pick = PickPanel(vm: delegate.vm)
        defer { pick.orderOut(nil) }
        pick.present(byEye: byEye)
        try await settle()
        #expect(pick.level.rawValue > Int(CGWindowLevelForKey(.dockWindow)))
        let before = pick.frame.origin
        try await drag(pick, from: CGPoint(x: 320, y: 120), by: CGVector(dx: 80, dy: 60))
        #expect(abs(pick.frame.origin.x - (before.x + (byEye ? 0 : 80))) <= 1)
        #expect(abs(pick.frame.origin.y - (before.y + (byEye ? 0 : 60))) <= 1)
    }

    // MARK: On top

    @Test func liesAboveTheDockAndOtherWindows() async throws {
        defer { bar.orderOut(nil) }
        let layer = try #require(info(bar)?[kCGWindowLayer as String] as? Int)
        #expect(layer > Int(CGWindowLevelForKey(.dockWindow)))
        #expect(layer > Int(CGWindowLevelForKey(.normalWindow)))

        // Put on the Dock, in the window server's own front to back order.
        let screen = try #require(bar.screen)
        bar.setFrameOrigin(NSPoint(x: screen.frame.midX - bar.frame.width / 2, y: screen.frame.minY))
        try await settle()
        let order = windowsOnScreen()
        let ours = try #require(order.firstIndex { $0[kCGWindowNumber as String] as? Int == bar.windowNumber })
        if let dock = order.firstIndex(where: { $0[kCGWindowOwnerName as String] as? String == "Dock" }) {
            #expect(ours < dock)
        }
    }

    @Test func startsFreeOfTheDock() throws {
        defer { bar.orderOut(nil) }
        let screen = try #require(bar.screen)
        #expect(screen.visibleFrame.contains(bar.frame))
    }

    @Test func returnsAboveTheDockAfterDrawing() async throws {
        defer { bar.orderOut(nil) }
        delegate.keepBarAboveDrawing()
        delegate.vm.overlay.model.drawModeActive = true
        try await settle()
        #expect(bar.level > .screenSaver)
        delegate.vm.overlay.model.drawModeActive = false
        try await settle()
        #expect(bar.level.rawValue > Int(CGWindowLevelForKey(.dockWindow)))
        #expect(bar.level < .screenSaver)
    }

    // MARK: Tools

    /// Press, move in steps, let go. Without a distance it is a click. Points count from the window's lower left corner.
    private func drag(_ window: NSWindow? = nil, from place: CGPoint, by way: CGVector) async throws {
        let window = window ?? bar
        let start = window.convertPoint(toScreen: place)
        try send(window, .leftMouseDown, at: start)
        try await settle(0.05)
        if way != .zero {
            for step in 1...10 {
                let part = CGFloat(step) / 10
                try send(window, .leftMouseDragged, at: CGPoint(x: start.x + way.dx * part, y: start.y + way.dy * part))
                try await settle(0.02)
            }
        }
        try send(window, .leftMouseUp, at: CGPoint(x: start.x + way.dx, y: start.y + way.dy))
        try await settle()
    }

    /// Into the app's own event queue, as if the window server had sent it.
    private func send(_ window: NSWindow, _ type: NSEvent.EventType, at point: CGPoint) throws {
        let event = try #require(NSEvent.mouseEvent(
            with: type, location: window.convertPoint(fromScreen: point), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        // The window reads the place on the screen from here.
        let top = try #require(NSScreen.screens.first).frame.maxY  // Quartz counts from the top
        let place = try #require(event.cgEvent).location
        try #require(abs(place.x - point.x) < 1 && abs(place.y - (top - point.y)) < 1, "made at \(place), meant \(point)")
        NSApp.postEvent(event, atStart: false)
    }

    /// Time for the event loop and for SwiftUI.
    private func settle(_ seconds: Double = 0.3) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }

    private func windowsOnScreen() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    private func info(_ window: NSWindow) -> [String: Any]? {
        windowsOnScreen().first { $0[kCGWindowNumber as String] as? Int == window.windowNumber }
    }
}
