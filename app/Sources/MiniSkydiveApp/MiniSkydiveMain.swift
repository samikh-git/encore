// Modified by the Encore project (2026-12-25): Dock icon, full menus, Encore's own windows.
import AppKit
import Combine
import MiniSkydiveKit
import SwiftUI

/// Borderless, draggable, non-activating floating NSPanel hosting Encore's input line.
final class FloatingBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        sharingType = .readOnly
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }
}

@MainActor
final class MiniSkydiveAppDelegate: NSObject, NSApplicationDelegate {
    private let vm = MiniSkydiveViewModel()
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var floatingPanel: FloatingBarPanel?
    private var pickPanel: PickPanel?
    private var settingsWindow: NSWindow?
    private var tasksWindow: NSWindow?
    private var lastOtherApp: NSRunningApplication?
    private var editKeyMonitor: Any?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)  // Dock icon, menus, and Quit where people expect them
        setupMainMenu()
        installEditShortcutMonitor()
        setupMenuBar()
        setupFloatingPanel()

        vm.overlay.floatingBarWindow = floatingPanel
        vm.onToggleBarRequested = { [weak self] in
            self?.toggleFloatingPanel(focus: true)
        }

        vm.onPickPanel = { [weak self] show in
            guard let self else { return }
            if show {
                if self.pickPanel == nil { self.pickPanel = PickPanel(vm: self.vm) }
                self.pickPanel?.present()
            } else {
                self.pickPanel?.orderOut(nil)
            }
        }

        vm.onWillRunTask = { [weak self] in self?.giveBackFocus() }
        lastOtherApp = NSWorkspace.shared.frontmostApplication.flatMap { $0 == .current ? nil : $0 }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app != .current else { return }
            MainActor.assumeIsolated { self?.lastOtherApp = app }
        }

        // Keep the Floating Bar clickable above the full-screen Metal ink canvas during Draw mode (⌥D)
        vm.overlay.model.$drawModeActive
            .receive(on: DispatchQueue.main)
            .sink { [weak self] drawing in
                self?.floatingPanel?.level = drawing
                    ? NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
                    : .floating
            }
            .store(in: &cancellables)

        // Reflect active/idle state on menu bar accessibility label
        vm.$phase
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase in
                self?.statusItem?.button?.setAccessibilityLabel(
                    phase == .idle ? "Encore" : "Encore, \(phase.displayTitle)"
                )
            }
            .store(in: &cancellables)

        vm.startApp()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showFloatingPanel(focus: true)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let monitor = editKeyMonitor {
            NSEvent.removeMonitor(monitor)
            editKeyMonitor = nil
        }
        vm.shutdown()
    }

    /// Opening Encore from the Dock makes it the active app. Hand that back before a task starts,
    /// or Encore's own keystrokes would land in Encore.
    private func giveBackFocus() {
        guard NSApp.isActive, let app = lastOtherApp, !app.isTerminated else { return }
        if #available(macOS 14.0, *) {
            NSApp.yieldActivation(to: app)
            app.activate(from: .current)
        } else {
            app.activate(options: [])
        }
    }

    // MARK: - Menus

    /// Right-click on the Dock icon. macOS adds Quit itself.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        add(to: menu, "New Request", #selector(menuShowBar))
        add(to: menu, "Tasks", #selector(menuOpenTasks))
        add(to: menu, "Settings", #selector(menuOpenSettings))
        return menu
    }

    @discardableResult
    private func add(to menu: NSMenu, _ title: String, _ action: Selector, key: String = "", _ mods: NSEvent.ModifierFlags = .command,
                     target: AnyObject? = nil, chain: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        if !chain { item.target = target ?? self }
        menu.addItem(item)
        return item
    }

    private func setupMainMenu() {
        let bar = NSMenu()
        func section(_ title: String) -> NSMenu {
            let item = NSMenuItem(), menu = NSMenu(title: title)
            item.submenu = menu
            bar.addItem(item)
            return menu
        }

        let app = section("Encore")
        add(to: app, "About Encore", #selector(menuAbout))
        app.addItem(.separator())
        add(to: app, "Settings…", #selector(menuOpenSettings), key: ",")
        app.addItem(.separator())
        add(to: app, "Hide Encore", #selector(NSApplication.hide(_:)), key: "h", target: NSApp)
        add(to: app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h", [.command, .option], target: NSApp)
        app.addItem(.separator())
        add(to: app, "Quit Encore", #selector(menuQuit), key: "q")

        let task = section("Task")
        add(to: task, "New Request", #selector(menuShowBar), key: "n")
        add(to: task, "Stop", #selector(menuStop), key: ".")
        task.addItem(.separator())
        add(to: task, "Tasks", #selector(menuOpenTasks), key: "t")
        add(to: task, "Draw on Screen", #selector(menuToggleDraw))

        // Cmd+C, V, X, A and Z in every text field.
        let edit = section("Edit")
        add(to: edit, "Undo", Selector(("undo:")), key: "z", chain: true)
        add(to: edit, "Redo", Selector(("redo:")), key: "z", [.command, .shift], chain: true)
        edit.addItem(.separator())
        add(to: edit, "Cut", #selector(NSText.cut(_:)), key: "x", chain: true)
        add(to: edit, "Copy", #selector(NSText.copy(_:)), key: "c", chain: true)
        add(to: edit, "Paste", #selector(NSText.paste(_:)), key: "v", chain: true)
        add(to: edit, "Select All", #selector(NSText.selectAll(_:)), key: "a", chain: true)

        let window = section("Window")
        add(to: window, "Close", #selector(NSWindow.performClose(_:)), key: "w", chain: true)
        add(to: window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m", chain: true)

        NSApp.mainMenu = bar
        NSApp.windowsMenu = window
    }

    /// Route Cmd+V/C/X/A/Z directly to the focused text field even inside a `.nonactivatingPanel`
    /// (where `NSApp.isActive` is false and menu-bar key equivalents would otherwise be ignored).
    private func installEditShortcutMonitor() {
        editKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags.contains(.command), !flags.contains(.control), !flags.contains(.option) else {
                return event
            }
            guard let key = event.charactersIgnoringModifiers?.lowercased() else {
                return event
            }
            if flags == [.command, .shift], key == "z" {
                if NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) { return nil }
                return event
            }
            guard flags == [.command] else { return event }
            let action: Selector?
            switch key {
            case "v": action = #selector(NSText.paste(_:))
            case "c": action = #selector(NSText.copy(_:))
            case "x": action = #selector(NSText.cut(_:))
            case "a": action = #selector(NSText.selectAll(_:))
            case "z": action = Selector(("undo:"))
            default: action = nil
            }
            if let action, NSApp.sendAction(action, to: nil, from: nil) {
                return nil
            }
            return event
        }
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = Swiss.menuBarMark()
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("Encore")
        }
        let menu = NSMenu()
        add(to: menu, "Show or Hide Encore", #selector(menuToggleBar), key: " ", .option)
        add(to: menu, "Live", #selector(menuToggleLive), key: " ", .control)
        add(to: menu, "Draw on Screen", #selector(menuToggleDraw), key: "d", .option)
        add(to: menu, "Pick", #selector(menuPick), key: "p", .option)
        menu.addItem(.separator())
        add(to: menu, "Tasks", #selector(menuOpenTasks))
        add(to: menu, "Settings…", #selector(menuOpenSettings))
        menu.addItem(.separator())
        add(to: menu, "Quit Encore", #selector(menuQuit))
        statusMenu = menu
        statusItem = item
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = (event?.type == .rightMouseUp) || (event?.modifierFlags.contains(.control) == true)
        if isRightClick, let menu = statusMenu, let item = statusItem {
            menu.items.first { $0.action == #selector(menuToggleLive) }?.state = vm.liveEnabled ? .on : .off
            menu.items.first { $0.action == #selector(menuPick) }?.isHidden = !vm.pickMode
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
        } else {
            toggleFloatingPanel(focus: true)
        }
    }

    /// The sheet plus room for its shadow.
    private let panelWidth = Grid8.barWidth + 40

    private func setupFloatingPanel() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = panelWidth
        let height: CGFloat = 92
        let origin = NSPoint(
            x: visible.midX - width / 2,
            y: visible.minY + 18
        )
        let rect = NSRect(origin: origin, size: NSSize(width: width, height: height))
        let panel = FloatingBarPanel(contentRect: rect)

        let contentView = FloatingCompanionView(
            vm: vm,
            openSettings: { [weak self] in self?.openSettingsWindow() },
            openTasks: { [weak self] in self?.openTasksWindow() },
            onHeightChange: { [weak self] newHeight in
                self?.resizeFloatingPanel(toHeight: newHeight)
            }
        )
        let hostView = NSHostingView(rootView: contentView)
        hostView.frame = NSRect(origin: .zero, size: rect.size)
        hostView.autoresizingMask = [.width, .height]
        hostView.wantsLayer = true
        hostView.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hostView
        panel.setFrame(rect, display: true)
        panel.orderFrontRegardless()
        self.floatingPanel = panel
    }

    private func resizeFloatingPanel(toHeight targetHeight: CGFloat) {
        guard let panel = floatingPanel else { return }
        let clamped = max(92, min(680, ceil(targetHeight)))
        var frame = panel.frame
        let widthChanged = abs(frame.size.width - panelWidth) > 1
        guard widthChanged || abs(frame.size.height - clamped) > 1 else { return }
        // Keep bottom edge anchored so messages grow upward
        frame.size.width = panelWidth
        frame.size.height = clamped
        panel.setFrame(frame, display: true, animate: false)
    }

    func showFloatingPanel(focus: Bool = false) {
        guard let panel = floatingPanel else { return }
        panel.orderFrontRegardless()
        if focus {
            panel.makeKey()
        }
    }

    func toggleFloatingPanel(focus: Bool = false) {
        guard let panel = floatingPanel else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            showFloatingPanel(focus: focus)
        }
    }

    func openSettingsWindow() {
        if settingsWindow == nil { settingsWindow = makeWindow("Settings", SettingsWindowView(vm: vm)) }
        present(settingsWindow)
    }

    func openTasksWindow() {
        if tasksWindow == nil { tasksWindow = makeWindow("Tasks", TasksWindowView(vm: vm)) }
        vm.refreshMemory()
        present(tasksWindow)
    }

    private func makeWindow<Content: View>(_ title: String, _ content: Content) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Grid8.window),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = title // for Mission Control and VoiceOver; the page has its own heading
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content)
        window.contentMinSize = Grid8.window
        window.setContentSize(Grid8.window)
        window.center()
        return window
    }

    private func present(_ window: NSWindow?) {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func menuToggleBar() { toggleFloatingPanel(focus: true) }
    @objc private func menuShowBar() { showFloatingPanel(focus: true) }
    @objc private func menuStop() { vm.stopCurrentTask() }
    @objc private func menuToggleLive() { vm.toggleLive() }
    @objc private func menuPick() { vm.openPick() }
    @objc private func menuToggleDraw() { vm.overlay.toggleDrawMode() }
    @objc private func menuOpenSettings() { openSettingsWindow() }
    @objc private func menuOpenTasks() { openTasksWindow() }
    @objc private func menuAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string: "Built on MiniSkydive, Apache License 2.0.",
                                         attributes: [.font: Swiss.font(11), .foregroundColor: NSColor.labelColor]),
        ])
    }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}

@main
struct MiniSkydiveEntrypoint {
    static func main() {
        let app = NSApplication.shared
        let delegate = MiniSkydiveAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
