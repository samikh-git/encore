// Adapted from Mobile Dive (Apache-2.0), FlightDriver.swift and FlightModel.swift.
// Changed: only opens an app and sends one checked tap. Every tap names the
// process it is meant for.
import CoreGraphics
import Foundation

/// The answer to "open this app": which process iOS brought to the front.
struct OpenedApp: Decodable, Equatable, Sendable {
    let ok: Bool
    var pid: Int32?
    static func read(_ data: Data) -> Int32? {
        guard let reply = try? JSONDecoder().decode(Self.self, from: data), reply.ok, let pid = reply.pid, pid > 0 else { return nil }
        return pid
    }
}

/// One link to this phone's developer services. Inputs run one at a time on
/// `hands`; questions about what is in front run beside them on `eyes`.
final class FlightDriver: @unchecked Sendable {
    enum Outcome: Equatable, Sendable {
        case tapped
        /// Another app was in front, so nothing was sent.
        case wrongApp
        case failed(TapReceipt)
    }

    private let hands = DispatchQueue(label: "Encore • input", qos: .userInitiated)
    private let eyes = DispatchQueue(label: "Encore • front app", qos: .userInitiated)
    /// Raised to end a native call early. The library reads it from its own threads.
    let stopFlag = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    private var device: OpaquePointer?      // Set on `hands` before `eyes` first runs.
    private var context: OpaquePointer?     // Only touched on `eyes`.
    private let lock = NSLock()
    private var cancelled = false
    private var pose: ScreenPose?

    init() { stopFlag.initialize(to: 0) }
    deinit { stopFlag.deinitialize(count: 1); stopFlag.deallocate() }

    private var stopped: Bool { lock.withLock { cancelled } }
    func stop() {
        lock.withLock { cancelled = true }
        rr_flag_raise(stopFlag)
    }
    private func run<T: Sendable>(on queue: DispatchQueue, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { reply in queue.async { reply.resume(returning: work()) } }
    }

    // MARK: Opening and closing

    func open(_ pairing: Data, port: UInt16) async -> FlightAttempt {
        let attempt: FlightAttempt = await run(on: hands) { [self] in
            guard !stopped else { return .at(.dial, .cancelled, port: port) }
            guard device == nil else { return .at(.done, .internalError, port: port) }
            var result = FlightReach()
            device = pairing.withUnsafeBytes { raw in
                flight_reach_open(port, raw.bindMemory(to: UInt8.self).baseAddress, raw.count, stopFlag, &result)
            }
            // An unknown number means the library is newer than this file.
            let attempt = FlightAttempt.at(FlightStage(rawValue: result.stage) ?? .done,
                                           FlightCause(rawValue: result.cause) ?? .internalError,
                                           port: port, ms: Int(result.total_ms))
            guard let device else { return attempt.opening == .ready ? .at(.done, .internalError, port: port) : attempt }
            rr_device_stop_at(device, stopFlag)
            rr_device_bare_inputs(device, true)
            return stopped ? .at(.done, .cancelled, port: port) : .at(.done, .none, port: port, ms: attempt.milliseconds)
        }
        guard attempt.opening == .ready else { return attempt }
        let ready = await run(on: eyes) { [self] in
            context = flight_context_new()
            return context != nil
        }
        return ready ? attempt : .at(.done, .internalError, port: port)
    }

    /// Everything the first tap would otherwise wait for. Sends no input.
    func prepare() async {
        await run(on: hands) { [self] in
            if !stopped, let device { _ = flight_warm(device) }
        }
        await run(on: eyes) { [self] in
            guard !stopped, let device, let raw = flight_screen_read(device, 1500) else { return }
            defer { rr_string_free(raw) }
            let next = try? JSONDecoder().decode(ScreenPose.self, from: Self.bytes(raw))
            lock.withLock { pose = next }
        }
    }

    struct Sweep: Sendable {
        var port: UInt16? = nil
        var tried = 0, milliseconds = 0
        var answeredForAll = false
    }
    func sweep(skipping ports: [UInt16]) async -> Sweep {
        await run(on: hands) { [self] in
            guard !stopped else { return Sweep() }
            var stats = FlightSweep()
            let port = ports.withUnsafeBufferPointer {
                flight_reach_sweep($0.baseAddress, $0.count, 32_000, stopFlag, &stats)
            }
            return Sweep(port: port == 0 ? nil : port, tried: Int(stats.tried),
                         milliseconds: Int(stats.total_ms), answeredForAll: stats.silent > 48)
        }
    }

    func close() async {
        stop()
        await run(on: eyes) { [self] in
            if let context { flight_context_free(context); self.context = nil }
        }
        await run(on: hands) { [self] in
            if let device { rr_device_close(device); self.device = nil }
        }
    }

    // MARK: Looking

    /// Are Apple's control files on this phone? Reads only.
    func support() async -> FlightSupport {
        await run(on: hands) { [self] in
            guard !stopped, let device else { return .unknown }
            return FlightSupport(rawValue: flight_image_probe(device)) ?? .unknown
        }
    }

    private struct Front: Decodable { let ok: Bool; var pid: Int32? }
    /// The process in front, or nil when iOS doesn't say.
    func front(budget: UInt32 = 950) async -> Int32? {
        await run(on: eyes) { [self] in
            guard !stopped, let device, let context,
                  let raw = flight_context_read(context, device, budget) else { return nil }
            defer { rr_string_free(raw) }
            guard let answer = try? JSONDecoder().decode(Front.self, from: Self.bytes(raw)), answer.ok else { return nil }
            return answer.pid
        }
    }

    // MARK: Acting

    /// Brings an app to the front without restarting it. Returns its process.
    func activate(_ bundle: String) async -> Int32? {
        await run(on: hands) { [self] in
            guard !stopped, let device, let raw = bundle.withCString({ rr_device_activate(device, $0) }) else { return nil }
            defer { rr_string_free(raw) }
            return OpenedApp.read(Self.bytes(raw))
        }
    }

    /// One tap, sent only if `process` is in front, and never sent twice.
    /// `point` is a fraction of the upright screen.
    func tap(_ point: CGPoint, in process: Int32) async -> Outcome {
        guard (0.02...0.98).contains(point.x), (0.02...0.98).contains(point.y) else { return .failed(.failed) }
        guard await front() == process else { return .wrongApp }
        return await run(on: hands) { [self] in
            guard !stopped, let device else { return .failed(.failed) }
            // A folding phone has two touch panels, and one may be turned.
            let screen = lock.withLock { pose }
            let spot = screen.map { $0.folds ? $0.touch(point) : point } ?? point
            let receipt = TapReceipt.consume(rr_device_tap(device, spot.x, spot.y)) { rr_string_free($0) }
            return receipt == .accepted ? .tapped : .failed(receipt)
        }
    }

    private static func bytes(_ raw: UnsafeMutablePointer<CChar>) -> Data {
        let count = strnlen(raw, 4097)
        return (1...4096).contains(count) ? Data(bytes: raw, count: count) : Data()
    }
}
