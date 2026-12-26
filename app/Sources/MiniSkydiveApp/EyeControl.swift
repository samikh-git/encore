// Part of the Encore project (2026-12-25): eye movements for Pick mode. The camera is on only while a panel needs it.
import AVFoundation
import AppKit
import MiniSkydiveKit
import SwiftUI

/// Apart from the view model, because it changes many times a second and only the panel shows it.
@MainActor
final class EyeControl: ObservableObject {
    static let forgottenS = 120.0
    static let sameSeatS = 600.0

    @Published private(set) var isOn: Bool
    /// Nil while the camera is off.
    @Published private(set) var state: GazeState?
    /// Right often enough to pick. Until then it watches and learns from the keys and the mouse.
    @Published private(set) var isTrusted = false
    /// ... and it has seen how you sit now, so "Do it" works by looking too.
    @Published private(set) var isSettled = false
    /// Measures where on the screen you look.
    @Published private(set) var dots: DotTest?
    /// Why it isn't watching, in words for the panel or Settings.
    @Published private(set) var problem: String?

    var onPick: ((Int) -> Void)?
    var openPrivacy: (() -> Void)?

    private let camera = EyeCamera()
    private let defaults = UserDefaults.standard
    private var picker: GazePicker?
    private var watching = false
    private var lastChange = 0.0
    private var lastRound: Double?
    private var dotsWindow: DotTestWindow?
    /// What it learned about your eyes so far. Numbers only.
    private var live: LiveReader {
        get {
            if let saved = defaults.data(forKey: "ms.eyeLive").flatMap({ try? JSONDecoder().decode(LiveReader.self, from: $0) }), saved.isUsable { return saved }
            var fresh = LiveReader()  // a dot test done before is worth something
            for name in ["dot-test-before", "dot-test"] {
                guard let data = try? Data(contentsOf: Self.folder.appendingPathComponent("\(name).json")),
                      let report = try? JSONDecoder().decode(DotTest.Report.self, from: data) else { continue }
                DotTest.replay(report, into: &fresh)
            }
            return fresh.isUsable ? fresh : LiveReader()
        }
        set { if newValue.isUsable, let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: "ms.eyeLive") } }
    }

    init() {
        isOn = defaults.bool(forKey: "ms.pickEyes") && EyeCamera.hasIris
        defaults.removeObject(forKey: "ms.eyeProfile")  // from when there was a setup
        camera.onSample = { [weak self] sample, at in MainActor.assumeIsolated { self?.saw(sample, at: at) } }
        camera.onProblem = { [weak self] text in MainActor.assumeIsolated { self?.fail(text) } }
    }

    /// The screen under the camera. That is where it can tell what you look at.
    static var screen: NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDisplayIsBuiltin($0.uint32Value) != 0 } ?? false
        } ?? NSScreen.main
    }

    func setOn(_ on: Bool) {
        problem = nil
        func set(_ on: Bool) { isOn = on; defaults.set(on, forKey: "ms.pickEyes") }
        guard on else { return set(false) }
        guard EyeCamera.hasIris else { return problem = "This needs Google’s iris model. The README says how to add it" }
        withCamera { set(true) }
    }

    /// Starts afresh, for someone else at this Mac.
    func forget() { live = LiveReader() }

    private func withCamera(_ go: @escaping () -> Void) {
        problem = nil
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: go()
        case .notDetermined:
            NSApp.activate(ignoringOtherApps: true)
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor [weak self] in
                    if granted { self?.withCamera(go) } else { self?.problem = "Encore may not use the camera" }
                }
            }
        default:
            problem = "Allow the camera in System Settings, then try again"
            openPrivacy?()
        }
    }

    /// Only you can read them. The time before stays next to it, to compare two.
    private static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Encore")
    private func write(_ data: Data, _ name: String) {
        let folder = Self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(name).json"), before = folder.appendingPathComponent("\(name)-before.json")
        try? FileManager.default.removeItem(at: before)
        try? FileManager.default.moveItem(at: file, to: before)
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    // MARK: Dot test

    /// Needs Google's model, the only one that also measures the way the face points well enough.
    var canTestDots: Bool { EyeCamera.hasIris }

    func startDots() {
        guard !watching || dots != nil else { return problem = "Close the Pick panel first" }
        withCamera { [self] in
            guard let screen = Self.screen, let size = Self.millimetres(screen) else { return problem = "This screen’s size isn’t known" }
            dots = DotTest(width: size.width, height: size.height, live: live)
            if dotsWindow == nil { dotsWindow = DotTestWindow(eyes: self) }
            dotsWindow?.present(on: screen)
            watch()
        }
    }

    func beginDots() {
        lastChange = ProcessInfo.processInfo.systemUptime
        dots?.begin(at: lastChange)
    }

    func closeDots() {
        guard dots != nil else { return }
        dots = nil
        dotsWindow?.orderOut(nil)
        stop()
    }

    private static func millimetres(_ screen: NSScreen) -> CGSize? {
        guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { return nil }
        let size = CGDisplayScreenSize(id)
        return size.width > 50 && size.height > 50 ? size : nil
    }

    /// Numbers only, no pictures, to find out how to do better.
    private func keepNumbers(of done: DotTest) {
        guard let data = try? JSONEncoder().encode(done.report) else { return }
        write(data, "dot-test")
    }

    // MARK: Picking

    func beginRound() {
        closeDots()  // one use of the camera at a time
        guard isOn else { return }
        problem = nil
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return problem = "Encore may not use the camera" }
        guard EyeCamera.hasIris else { return problem = "Google’s iris model is missing" }
        guard let screen = Self.screen, let size = Self.millimetres(screen) else { return problem = "This screen’s size isn’t known" }
        var reader = live
        let now = ProcessInfo.processInfo.systemUptime
        if now - (lastRound ?? -.infinity) > Self.sameSeatS { reader.sitDownAgain() }
        lastRound = now
        picker = GazePicker(reader: reader, zones: PickZones(width: size.width, height: size.height))
        (isTrusted, isSettled) = (reader.isTrusted, reader.isSettled)
        watch()
    }

    /// Only a screen that shows can be answered.
    func show(_ screen: PickScreen?) {
        picker?.show(screen)
        if picker != nil, watching { state = .ready }
        if screen != nil { lastChange = ProcessInfo.processInfo.systemUptime }
    }

    /// Every pick teaches it where you looked, whether by eye, key or mouse. "Back" takes the last lesson back.
    func picked(_ place: Int, on screen: PickScreen, byEye: Bool) {
        guard picker != nil, watching else { return }
        picker!.picked(place, byEye: byEye, takesBack: screen.takesBack(place), runs: screen.runs(place), at: ProcessInfo.processInfo.systemUptime)
        (isTrusted, isSettled) = (picker!.reader.isTrusted, picker!.reader.isSettled)
    }

    func endRound() {
        if let picker { live = picker.reader }
        picker = nil
        stop()
    }

    // MARK: Camera

    private func watch() {
        watching = true
        state = .ready
        lastChange = ProcessInfo.processInfo.systemUptime
        camera.start()
    }

    private func stop() {
        watching = false
        state = nil
        camera.stop()
    }

    private func fail(_ text: String) {
        guard watching else { return }
        problem = text
        stop()
        if dots != nil { closeDots(); problem = text }
    }

    private func saw(_ sample: EyeSample?, at t: Double) {
        guard watching else { return }  // a last picture after stopping
        if t - lastChange > Self.forgottenS { return fail("Camera off after two minutes") }
        if var now = dots {
            let running = now.isRunning
            now.feed(sample, at: t)
            dots = now
            guard running, !now.isRunning else { return }
            stop()
            if now.step == .done {
                keepNumbers(of: now)
                live = now.live
            }
            return
        }
        guard picker != nil else { return }
        let next = picker!.feed(sample, at: t)
        if next != state { state = next }
        if case .picked(let place) = next { onPick?(place) }
    }
}
