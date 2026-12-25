import SwiftUI
import UIKit

/// The first question for Encore on iPhone: can it tap its own phone, with no
/// computer attached? Pair once, prove a tap on our own target, then open
/// Calculator and press one key. No model and no screen sharing yet.
@MainActor final class PhoneTest: ObservableObject {
    enum Step: Int, CaseIterable { case pair, own, calculator }
    enum Phase: Equatable {
        case unpaired, pairing(listed: Bool), ready
        case running(Step, String)
        /// The taps were sent. Only the person can say what Calculator shows.
        case asking, passed, offTarget, nothing
        case failed(FlightFault)
    }
    /// The 5 key, as a fraction of the screen. Estimated from Calculator's
    /// portrait layout and not measured yet; set it from a screenshot.
    static let five = CGPoint(x: 0.383, y: 0.675)
    static let calculator = "com.apple.calculator"

    @Published private(set) var phase: Phase = PairStore.present ? .ready : .unpaired
    @Published private(set) var done: Set<Step> = PairStore.present ? [.pair] : []
    /// Facts for finding a fault: fixed words and numbers, nothing from the screen.
    private(set) var report = ""
    weak var target: TapTarget?

    private var pairing: SelfPair?
    private var work: Task<Void, Never>?
    private var driver: FlightDriver?
    private var armed = false, landed = false
    /// Set while Encore sends itself to the background on purpose.
    private var away = false

    var busy: Bool {
        switch phase { case .pairing, .running: true; default: false }
    }

    // MARK: Pairing

    func pair() {
        guard !busy else { return }
        phase = .pairing(listed: false)
        let request = SelfPair()
        pairing = request
        request.onPublished = { [weak self] in self?.phase = .pairing(listed: true) }
        request.start { [weak self] result in
            guard let self else { return }
            pairing = nil
            do {
                try PairStore.save(result.get())
                done = [.pair]
                phase = .ready
            } catch is CancellationError {
                phase = done.contains(.pair) ? .ready : .unpaired
            } catch {
                phase = .failed(error as? FlightFault ?? .pairSetup)
            }
        }
    }

    // MARK: The test

    func run() {
        guard !busy, done.contains(.pair) else { return }
        done = [.pair]
        phase = .running(.own, "Connecting to this iPhone")
        work = Task { [self] in
            let path = FlightPath()
            path.mark("test")
            let connector = FlightConnector(route: RecoveryTunnel(), driver: FlightDriver(), path: path, host: .init(
                check: { try Task.checkCancellation() },
                waitActive: { try await self.waitUntilActive($0) },
                say: { self.phase = .running(.own, $0) },
                renewed: { self.driver = $1 }))
            var outcome: Phase
            do {
                outcome = try await steps(connector, path)
            } catch is CancellationError {
                outcome = .ready
            } catch {
                outcome = .failed(error as? FlightFault ?? .internalProblem)
            }
            armed = false
            driver = nil
            await connector.driver.close()
            // Cancelling the test must not cancel turning the local VPN off.
            let off = await Task { @MainActor in await connector.route.close() }.value
            if !off { outcome = .failed(.vpnStop) }
            if case .failed(let fault) = outcome { report = path.report(fault) } else { report = path.report(nil) }
            path.close()
            away = false
            work = nil
            phase = outcome
        }
    }

    private func steps(_ connector: FlightConnector, _ path: FlightPath) async throws -> Phase {
        let pairing = try PairStore.read()
        try await connector.route.start(service: FlightPort.remembered() ?? FlightPort.usual)
        try await waitUntilActive(4)
        driver = connector.driver
        try await connector.open(pairing)
        let driver = connector.driver
        self.driver = driver

        let support = await driver.support()
        path.mark(support.stage)
        if let fault = support.fault { throw fault }
        await driver.prepare()
        try Task.checkCancellation()

        // One: our own target. We know where it is and can feel the touch.
        phase = .running(.own, "Tapping the square. Hands off for a moment")
        try await Task.sleep(for: .milliseconds(450))
        guard let point = targetCentre() else { throw FlightFault.panelOpen }
        landed = false
        armed = true
        let own = await driver.tap(point, in: ProcessInfo.processInfo.processIdentifier)
        for _ in 0..<40 where !landed { try await Task.sleep(for: .milliseconds(20)) }
        armed = false
        path.mark("own-\(own)", note: landed ? "landed" : "not-felt")
        if own == .wrongApp { throw FlightFault.foreground }
        guard own == .tapped, landed else { return .nothing }
        done.insert(.own)

        // Two: another app, which is the whole point.
        phase = .running(.calculator, "Opening Calculator")
        let background = Background()
        defer { background.end() }
        away = true
        guard let calculator = await driver.activate(Self.calculator) else { throw FlightFault.calculator }
        guard await settled(calculator, driver) else { await home(driver); throw FlightFault.calculator }
        let press = await driver.tap(Self.five, in: calculator)
        path.mark("calculator-\(press)")
        // Leave the number up long enough to read.
        try await Task.sleep(for: .seconds(2))
        await home(driver)
        switch press {
        case .tapped: return .asking
        case .wrongApp: throw FlightFault.calculator
        case .failed: return .nothing
        }
    }

    /// The same app in front three times in a row, so its opening animation is over.
    private func settled(_ process: Int32, _ driver: FlightDriver) async -> Bool {
        var seen = 0
        for _ in 0..<16 {
            if Task.isCancelled { return false }
            seen = await driver.front() == process ? seen + 1 : 0
            if seen == 3 { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }
    private func home(_ driver: FlightDriver) async {
        if let me = Bundle.main.bundleIdentifier { _ = await driver.activate(me) }
    }

    func answer(_ phase: Phase) {
        guard self.phase == .asking else { return }
        if phase == .passed { done.insert(.calculator) }
        self.phase = phase
    }

    // MARK: Stopping

    func stop() {
        pairing?.cancel()
        driver?.stop()
        work?.cancel()
    }
    /// Someone left Encore while it was testing its own target.
    func leftScreen() {
        if work != nil, !away { stop() }
    }

    // MARK: The target

    /// Where the square is, only if a tap there would reach it.
    private func targetCentre() -> CGPoint? {
        guard UIApplication.shared.applicationState == .active, let target, let window = target.window,
              window.rootViewController?.presentedViewController == nil else { return nil }
        let point = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: window)
        guard window.hitTest(point, with: nil) === target else { return nil }
        return CGPoint(x: point.x / window.bounds.width, y: point.y / window.bounds.height)
    }
    func touched(at point: CGPoint, in view: TapTarget) {
        guard armed, view === target, abs(point.x - view.bounds.midX) < 12, abs(point.y - view.bounds.midY) < 12 else { return }
        landed = true
    }

    private func waitUntilActive(_ limit: Double) async throws {
        var gate = StartGate()
        let end = ProcessInfo.processInfo.systemUptime + limit
        while ProcessInfo.processInfo.systemUptime < end {
            try Task.checkCancellation()
            if gate.sample(active: UIApplication.shared.applicationState == .active,
                           at: ProcessInfo.processInfo.systemUptime) { return }
            try await Task.sleep(for: .milliseconds(60))
        }
        throw FlightFault.panelOpen
    }
}

/// iOS gives an app about half a minute after it leaves the screen. The
/// Calculator step takes a few seconds.
@MainActor private final class Background {
    private var id = UIBackgroundTaskIdentifier.invalid
    init() {
        id = UIApplication.shared.beginBackgroundTask(withName: "Calculator test") { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

final class TapTarget: UIControl {
    weak var test: PhoneTest?
    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        super.endTracking(touch, with: event)
        if let touch { test?.touched(at: touch.location(in: self), in: self) }
    }
}

struct Target: UIViewRepresentable {
    let test: PhoneTest
    func makeUIView(context: Context) -> TapTarget {
        let view = TapTarget()
        view.backgroundColor = .clear
        view.isAccessibilityElement = true
        view.accessibilityLabel = "Square that Encore taps"
        view.test = test
        test.target = view
        return view
    }
    func updateUIView(_ view: TapTarget, context: Context) {}
}
