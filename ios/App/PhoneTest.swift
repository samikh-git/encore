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
        /// Apple's control files aren't on this iPhone. Nothing is fetched before the owner says so.
        case offer
        case preparing(SupportStep)
        /// The taps were sent. Only the person can say what Calculator shows.
        case asking, passed, offTarget, nothing
        case failed(FlightFault)
    }
    /// The 5 key, as a fraction of the screen. Measured on an iPhone 16 Pro with iOS 27.2.1 and
    /// Calculator in Scientific mode. Basic mode has taller rows, so 5 is higher up there.
    static let five = CGPoint(x: 0.382, y: 0.7735)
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
    /// Left Encore while it was installing.
    private var left = false
    private var connector: FlightConnector?
    private var installing: Bool { if case .preparing = phase { true } else { false } }

    var busy: Bool {
        switch phase { case .pairing, .running, .preparing: true; default: false }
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

    /// `install` is the owner's OK to download and install Apple's control files, if they're missing.
    func run(install: Bool = false) {
        guard !busy, done.contains(.pair) else { return }
        done = [.pair]
        left = false
        phase = install ? .preparing(.downloading(0)) : .running(.own, "Connecting to this iPhone")
        UIApplication.shared.isIdleTimerDisabled = install      // Auto-Lock would end the download.
        work = Task { [self] in
            let path = FlightPath()
            path.mark("test")
            var outcome: Phase
            do {
                let files = install ? try await download(path) : nil
                outcome = try await steps(files, path)
            } catch is CancellationError {
                outcome = !installing ? .ready : left ? .failed(.paused) : .offer
            } catch is SupportOffer {
                outcome = .offer
            } catch {
                outcome = .failed(readable(error))
            }
            armed = false
            driver = nil
            if let connector {
                await connector.driver.close()
                // Cancelling the test must not cancel turning the local VPN off.
                let off = await Task { @MainActor in await connector.route.close() }.value
                if !off { outcome = .failed(.vpnStop) }
            }
            connector = nil
            if case .failed(let fault) = outcome { report = path.report(fault) } else { report = path.report(nil) }
            path.close()
            away = false
            work = nil
            UIApplication.shared.isIdleTimerDisabled = false
            phase = outcome
        }
    }
    private func readable(_ error: Error) -> FlightFault {
        if let problem = error as? FlightAssets.Problem { return problem.fault.traced("\(problem) · \(FlightAssets.source)") }
        return error as? FlightFault ?? .internalProblem
    }

    private func steps(_ files: URL?, _ path: FlightPath) async throws -> Phase {
        let pairing = try PairStore.read()
        if installing { phase = .preparing(.connecting) }
        let first = FlightConnector(route: RecoveryTunnel(), driver: FlightDriver(), path: path, host: .init(
            check: { try Task.checkCancellation() },
            waitActive: { try await self.waitUntilActive($0) },
            say: { if !self.installing { self.phase = .running(.own, $0) } },
            renewed: { self.driver = $1 }))
        try await open(first, pairing)

        let support = await first.driver.support()
        try Task.checkCancellation()
        path.mark(support.stage)
        if support == .missing {
            guard let files else { throw SupportOffer() }
            let receipt = try await install(files, first, path)
            try await reopen(first, pairing, receipt, path)
        } else if let fault = support.fault { throw fault }
        guard let driver = connector?.driver else { throw FlightFault.internalProblem }
        phase = .running(.own, "Getting ready to tap")
        await driver.prepare()
        try Task.checkCancellation()

        // One: our own target. We know where it is and can feel the touch.
        phase = .running(.own, "Tapping the square. Hands off for a moment")
        try await Task.sleep(for: .milliseconds(450))
        guard let point = targetCentre() else { throw FlightFault.panelOpen }
        landed = false
        armed = true
        target?.felt = { [weak self] in if self?.armed == true { self?.landed = true } }
        let own = await driver.tap(point, in: ProcessInfo.processInfo.processIdentifier)
        // After several quick reconnections iOS takes up to 3 seconds to deliver the first tap, and
        // about 50 ms from then on. Never touch another app before this one has landed: a late tap
        // would reach whatever is in front by then.
        let sent = ContinuousClock.now
        while !landed, .now - sent < .seconds(8) { try await Task.sleep(for: .milliseconds(10)) }
        let waited = Int((.now - sent) / .milliseconds(1))
        armed = false
        path.mark("own-\(own)", note: (landed ? "landed" : "not-felt") + " \(waited) ms")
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

    private func open(_ next: FlightConnector, _ pairing: Data) async throws {
        connector = next
        driver = next.driver
        try await next.route.start(service: FlightPort.remembered() ?? FlightPort.usual)
        try await waitUntilActive(4)
        try await next.open(pairing)
        driver = next.driver
    }

    // MARK: Apple's control files

    private func download(_ path: FlightPath) async throws -> URL {
        path.mark("image-download")
        do {
            let files = try await FlightAssets.prepare { [weak self] percent in
                Task { @MainActor [weak self] in
                    // Late or out-of-order news never moves the bar back.
                    guard let self, case .preparing(.downloading(let last)) = phase, percent > last else { return }
                    phase = .preparing(.downloading(percent))
                }
            }
            path.mark("image-verified", note: FlightAssets.source)
            return files
        } catch let problem as FlightAssets.Problem {
            path.mark("download-failed", note: FlightAssets.source)
            throw problem
        }
    }

    /// Asks Apple to sign for this iPhone, then sends the files once. Never sends them again by itself.
    private func install(_ files: URL, _ link: FlightConnector, _ path: FlightPath) async throws -> SupportReceipt {
        func allowed() throws {
            try Task.checkCancellation()
            guard link.route.connected else { throw FlightFault.vpnLost }
            guard path.kind == .wifi else { throw FlightFault.supportWiFi }
        }
        try allowed()
        phase = .preparing(.approving)
        guard let request = await link.driver.appleRequest(files) else {
            try Task.checkCancellation()
            throw FlightFault.request
        }
        try allowed()
        path.mark("ticket-request")
        let ticket = try await FlightAssets.ticket(for: request)
        try allowed()
        phase = .preparing(.installing)
        path.mark("image-install")
        let receipt = await link.driver.install(files, ticket: ticket)
        try Task.checkCancellation()
        path.mark(receipt.stage)
        if receipt == .refusedHere { throw FlightFault.install.traced(receipt.stage) }
        return receipt
    }

    /// iOS starts the controls some seconds after the files arrive, and lists them only on a new
    /// connection. This only looks. It also settles an installation that iOS didn't confirm.
    private func reopen(_ link: FlightConnector, _ pairing: Data, _ receipt: SupportReceipt, _ path: FlightPath) async throws {
        phase = .preparing(.checking)
        var last = link, seen = FlightSupport.unknown
        for delay in [2200, 3500, 6000] {
            await last.driver.close()
            guard await last.route.close() else { throw FlightFault.vpnStop }
            try await Task.sleep(for: .milliseconds(delay))
            try await waitUntilActive(6)
            last = last.successor()
            try await open(last, pairing)
            seen = await last.driver.support()
            try Task.checkCancellation()
            path.mark(seen.stage)
            if seen == .ready { return }
            if seen == .developerDisabled { throw FlightFault.developerMode }
        }
        let arrived = receipt.confirmed || seen == .alreadyInstalled || seen == .partial
        throw (arrived ? FlightFault.settling : .install).traced("\(receipt.stage) · \(seen.stage)")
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

    /// Shows what installing Apple's controls does, before it starts.
    func offerInstall() { if !busy { phase = .offer } }

    func answer(_ phase: Phase) {
        guard self.phase == .asking else { return }
        if phase == .passed { done.insert(.calculator) }
        self.phase = phase
    }

    #if DEBUG
    /// Started from the Mac with ENCORE_RUNS=10: the same test again and again, one line each in
    /// Documents/runs.txt. The taps still come from this phone. Calculator's display is the proof.
    func rehearse() async {
        guard let count = ProcessInfo.processInfo.environment["ENCORE_RUNS"].flatMap(Int.init), (1...20).contains(count) else { return }
        var lines = [String]()
        for number in 1...count {
            try? await waitUntilActive(10)
            let began = ProcessInfo.processInfo.systemUptime
            run()
            UIApplication.shared.isIdleTimerDisabled = true
            await work?.value
            let result = switch phase {
            case .asking: "tapped"
            case .failed(let fault): "\(fault.label) \(fault.trace ?? "")"
            default: "\(phase)"
            }
            lines.append("\(number) \(result) \(Int((ProcessInfo.processInfo.systemUptime - began) * 1000)) ms")
            try? lines.joined(separator: "\n").write(to: .documentsDirectory.appending(path: "runs.txt"), atomically: true, encoding: .utf8)
            try? await Task.sleep(for: .seconds(1))
        }
        UIApplication.shared.isIdleTimerDisabled = false
    }
    #endif

    // MARK: Stopping

    func stop() {
        pairing?.cancel()
        driver?.stop()
        work?.cancel()
    }
    /// Someone left Encore while it was installing or testing its own target.
    func leftScreen() {
        if work != nil, !away { left = true; stop() }
    }

    // MARK: The target

    /// Where the square is, only if a tap there would reach it.
    private func targetCentre() -> CGPoint? { target?.centre }

    private func waitUntilActive(_ limit: Double) async throws { try await StartGate.active(within: limit) }
}

extension StartGate {
    /// Returns once Encore has been in front for a moment.
    @MainActor static func active(within limit: Double) async throws {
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
    /// A touch ended in the middle.
    var felt: () -> Void = {}
    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        super.endTracking(touch, with: event)
        guard let point = touch?.location(in: self), abs(point.x - bounds.midX) < 12, abs(point.y - bounds.midY) < 12 else { return }
        felt()
    }
    /// As fractions of the screen, only if a tap there would reach it.
    var centre: CGPoint? {
        guard UIApplication.shared.applicationState == .active, let window,
              window.rootViewController?.presentedViewController == nil else { return nil }
        let point = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: window)
        guard window.hitTest(point, with: nil) === self else { return nil }
        return CGPoint(x: point.x / window.bounds.width, y: point.y / window.bounds.height)
    }
}

struct Target: UIViewRepresentable {
    let use: (TapTarget) -> Void
    func makeUIView(context: Context) -> TapTarget {
        let view = TapTarget()
        view.backgroundColor = .clear
        view.isAccessibilityElement = true
        view.accessibilityLabel = "Square that Encore taps"
        use(view)
        return view
    }
    func updateUIView(_ view: TapTarget, context: Context) {}
}
