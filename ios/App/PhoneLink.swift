import SwiftUI
import UIKit

/// The one connection to this phone's controls, kept open between requests. A new one costs up to three
/// seconds before iOS delivers its first tap, a kept one about 50 ms.
@MainActor final class PhoneLink: ObservableObject {
    enum State: Equatable { case off, connecting, ready, failed(FlightFault) }
    @Published private(set) var state = State.off
    /// Encore's own mark, which the first tap of every connection goes to.
    weak var target: TapTarget?

    private var connector: FlightConnector?
    /// How the last connection was made, for "Copy details".
    private var path: FlightPath?
    func report(_ fault: FlightFault?) -> String { path?.report(fault) ?? [FlightReport.heading(fault), FlightReport.device].joined(separator: "\n") }
    private var opening: Task<FlightDriver, Error>?
    /// The finished connection, if there is one.
    var ready: FlightDriver? { state == .ready ? connector?.driver : nil }
    private var apps = [Int32: String]()

    /// A connection that has just answered, or a new one. Several callers share one attempt.
    func driver() async throws -> FlightDriver {
        if let opening { return try await opening.value }
        let attempt = Task { try await self.open() }
        opening = attempt
        defer { opening = nil }
        do {
            let driver = try await attempt.value
            state = .ready
            return driver
        } catch {
            let fault = FlightFault.from(error)
            state = error is CancellationError ? .off : .failed(fault)
            throw error
        }
    }
    /// Connects ahead of the first request, quietly.
    func warm() { Look.warmUp(); if opening == nil, PairStore.present { Task { _ = try? await driver() } } }

    /// Ends an attempt that is still under way, at once. A finished connection stays.
    func cancel() {
        guard let opening else { return }
        opening.cancel()
        connector?.driver.stop()
    }
    /// Nothing is left open that could stay behind if iOS or the owner closes Encore. The connection itself stays.
    func lookAway() async { await connector?.driver.lookAway() }
    func close() async {
        cancel()
        _ = try? await opening?.value
        await drop()
        state = .off
    }
    private func drop() async {
        guard let old = connector else { return }
        connector = nil
        apps = [:]
        await old.driver.close()
        _ = await old.route.close()
    }

    private func open() async throws -> FlightDriver {
        if let kept = connector, kept.route.connected, await kept.driver.front() != nil { return kept.driver }
        state = .connecting
        await drop()
        let path = FlightPath()
        self.path = path
        defer { path.close() }
        path.mark("assistant")
        let pairing = try PairStore.read()
        let next = FlightConnector(route: RecoveryTunnel(), driver: FlightDriver(), path: path, host: .init(
            check: { try Task.checkCancellation() }, waitActive: { try await StartGate.active(within: $0) }, say: { _ in }))
        connector = next
        do {
            try await next.route.start(service: FlightPort.remembered() ?? FlightPort.usual)
            try await StartGate.active(within: 4)
            try await next.open(pairing)
            let support = await next.driver.support()
            path.mark(support.stage)
            if support == .missing { throw FlightFault.missingControls }
            if let fault = support.fault { throw fault }
            await next.driver.prepare()
            // Without the names Encore couldn't tell a private app from another.
            var named = await next.driver.loadNames()
            if !named { named = await next.driver.loadNames() }
            guard named else { throw FlightFault.services }
            try await prove(next.driver, path)
            await next.driver.rest()   // A picture left over from last time.
            return next.driver
        } catch {
            path.mark("stopped", note: FlightFault.from(error).label)
            await drop()
            throw error
        }
    }

    /// Feels one tap in Encore itself. Until it lands no other app is touched: a late tap would hit whatever is in front by then.
    private func prove(_ driver: FlightDriver, _ path: FlightPath) async throws {
        try await StartGate.active(within: 4)
        try await Task.sleep(for: .milliseconds(150))
        guard let target, let point = target.centre else { throw FlightFault.panelOpen }
        // The first question opens its own channel, which can take iOS longer than the usual limit.
        let asked = ContinuousClock.now
        var first = await driver.front(budget: 3000)
        if first == nil {
            // Usually an Encore that was cut off earlier still holds it. That used to need a restart of the iPhone.
            let ended = await driver.unjam()
            path.mark("unjam", note: "\(driver.frontProblem ?? "nothing"), ended \(ended)")
            if ended { first = await driver.front(budget: 5000) }
        }
        path.mark("front", note: "\(first == nil ? driver.frontProblem ?? "nothing" : "answered") \(Int((.now - asked) / .milliseconds(1))) ms")
        guard first != nil else { throw FlightFault.foreground }
        var landed = false
        target.felt = { landed = true }
        defer { target.felt = {} }
        var sent = ContinuousClock.now
        var outcome = await driver.tap(point, in: ProcessInfo.processInfo.processIdentifier)
        // iOS can go on naming the app before Encore for a few seconds. Nothing was sent then, so asking again is safe.
        let limit = sent + .seconds(6)
        while outcome == .wrongApp, .now < limit {
            try await Task.sleep(for: .milliseconds(150))
            try await StartGate.active(within: 2)
            sent = .now
            outcome = await driver.tap(point, in: ProcessInfo.processInfo.processIdentifier)
        }
        guard outcome == .tapped else {
            var other = "nothing"
            if let front = await driver.front() { other = await driver.identify(front) ?? "process \(front)" }
            path.mark("own-tap", note: "refused \(outcome), front \(other), Encore is \(ProcessInfo.processInfo.processIdentifier)")
            throw FlightFault.noTouch
        }
        while !landed, .now - sent < .seconds(8) { try await Task.sleep(for: .milliseconds(10)) }
        path.mark("own-tap", note: "\(landed ? "landed" : "not-felt") \(Int((.now - sent) / .milliseconds(1))) ms")
        guard landed else { throw FlightFault.noTouch }
    }

    /// Which app a process is. Asked once for each.
    func app(_ process: Int32, _ driver: FlightDriver) async -> String? {
        if let known = apps[process] { return known }
        let found = await driver.identify(process)
        apps[process] = found
        return found
    }
}
