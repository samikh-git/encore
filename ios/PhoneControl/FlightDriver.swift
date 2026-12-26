// Adapted from Mobile Dive (Apache-2.0), FlightDriver.swift and FlightModel.swift.
// Changed: installs the control files, takes screenshots, opens apps, and sends
// touches and keys. Each input names the process it is meant for.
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
    private let list = DispatchQueue(label: "Encore • app names", qos: .userInitiated)
    /// Raised to end a native call early. The library reads it from its own threads.
    let stopFlag = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    private var device: OpaquePointer?      // Set on `hands` before `eyes` first runs.
    private var context: OpaquePointer?     // Only touched on `eyes`.
    private var names: OpaquePointer?       // Only touched on `list`.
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

    /// The live picture, started on first use. It ends with `rest` or with the connection.
    private var live: LiveScreen?
    func watch() async -> LiveScreen? {
        await run(on: hands) { [self] in
            guard !stopped, let device else { return nil }
            if live == nil { Self.left = true; live = LiveScreen(); live?.start(device) }
            return live
        }
    }
    /// Ends the picture at once: iOS silences the microphone for as long as it runs. One that an earlier Encore left behind, because it
    /// was closed or crashed in the middle, ends too.
    @discardableResult func rest() async -> Bool {
        await run(on: hands) { [self] in
            live?.stop()
            live = nil
            guard Self.left, let device else { return true }
            guard sky_stream_end(device) else { return false }
            Self.left = false
            return true
        }
    }
    /// Remembered across launches: a picture was started and not yet ended.
    private static var left: Bool {
        get { UserDefaults.standard.bool(forKey: "encore.pictureRuns") }
        set { UserDefaults.standard.set(newValue, forKey: "encore.pictureRuns") }
    }

    func close() async {
        stop()
        await rest()
        await run(on: list) { [self] in
            if let names { flight_names_free(names); self.names = nil }
        }
        await run(on: eyes) { [self] in
            if let context, let device { _ = flight_context_rest(context, device) }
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

    // MARK: Installing Apple's control files

    /// What Apple has to sign for this iPhone. Checks the files again first.
    func appleRequest(_ files: URL) async -> Data? {
        await run(on: hands) { [self] in
            guard !stopped, let device else { return nil }
            var bytes: UnsafeMutablePointer<UInt8>?
            var count = 0
            let status = flight_image_request(device, files.path, &bytes, &count)
            defer { if let bytes { flight_image_free(bytes, count) } }
            guard status == 1, !stopped, let bytes, (1...262_144).contains(count) else { return nil }
            return Data(bytes: bytes, count: count)
        }
    }
    /// Sent once. The library looks at what is installed right before and after.
    func install(_ files: URL, ticket: Data) async -> SupportReceipt {
        await run(on: hands) { [self] in
            guard !stopped, let device, (1...1_048_576).contains(ticket.count) else { return .unknown }
            let status = ticket.withUnsafeBytes { raw in
                flight_image_install(device, files.path, raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
            }
            return SupportReceipt(rawValue: status) ?? .unknown
        }
    }

    /// Lets go of iOS's service that says what is in front. Left open by an app that is closed, it answers nobody until a restart.
    func lookAway() async { await run(on: eyes) { [self] in if let context, let device { _ = flight_context_rest(context, device) } } }
    /// Ends that service when it answers nobody any more. iOS starts a new one for the next question.
    func unjam() async -> Bool {
        await lookAway()
        return await run(on: eyes) { [self] in guard !stopped, let device else { return false }; return flight_context_unjam(device) }
    }
    private struct Front: Decodable { let ok: Bool; var pid: Int32?; var reason: String? }
    /// Why iOS last didn't say what is in front. A fixed word, for the log.
    private(set) var frontProblem: String?
    /// The process in front, or nil when iOS doesn't say.
    func front(budget: UInt32 = 950) async -> Int32? {
        await run(on: eyes) { [self] in
            guard !stopped, let device, let context,
                  let raw = flight_context_read(context, device, budget) else { return nil }
            defer { rr_string_free(raw) }
            guard let answer = try? JSONDecoder().decode(Front.self, from: Self.bytes(raw)), answer.ok else {
                frontProblem = (try? JSONDecoder().decode(Front.self, from: Self.bytes(raw)))?.reason ?? "unreadable"
                return nil
            }
            return answer.pid
        }
    }

    /// The screen as iOS draws it, in PNG. No screen sharing starts.
    func screenshot() async -> Data? {
        await run(on: hands) { [self] in
            guard !stopped, let device else { return nil }
            var count = 0
            guard let bytes = rr_device_screenshot(device, &count, nil) else { return nil }
            defer { rr_bytes_free(bytes, count) }
            return (1...50_000_000).contains(count) ? Data(bytes: bytes, count: count) : nil
        }
    }

    /// Reads the names of the installed apps. They stay on this phone.
    func loadNames() async -> Bool {
        await run(on: list) { [self] in
            guard !stopped, let device else { return false }
            if names == nil { names = flight_names_new() }
            return flight_names_load(names, device)
        }
    }
    private func named(_ ask: @escaping @Sendable (OpaquePointer, OpaquePointer) -> UnsafeMutablePointer<CChar>?) async -> String? {
        await run(on: list) { [self] in
            guard !stopped, let device, let names, let raw = ask(names, device) else { return nil }
            defer { rr_string_free(raw) }
            return String(decoding: Self.bytes(raw), as: UTF8.self)
        }
    }
    /// The identifier of the one app with this name.
    func app(named name: String) async -> String? {
        await named { names, device in name.withCString { flight_resolve_application(names, device, $0) } }
    }
    /// The app a process belongs to, or "home". Nil when iOS doesn't say.
    func identify(_ process: Int32) async -> String? { await named { flight_identify($0, $1, process) } }
    /// Puts the app a process belongs to in front again. False when nothing happened.
    func bringBack(_ process: Int32) async -> Bool {
        await named { flight_bring_back($0, $1, process) }.map { $0.contains("\"ok\":true") } ?? false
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

    enum Input: Equatable, Sendable {
        case tap(CGPoint), hold(CGPoint)
        case swipe(CGPoint, CGPoint, milliseconds: UInt32)
        /// Keys of a US keyboard. Everything else is pasted.
        case type(String), paste(String)
        case home

        static func typeable(_ text: String) -> Bool { text.unicodeScalars.allSatisfy { (32...126).contains($0.value) || [8, 10].contains($0.value) } }
        fileprivate var points: [CGPoint] {
            switch self { case .tap(let p), .hold(let p): [p]; case .swipe(let a, let b, _): [a, b]; default: [] }
        }
    }

    func tap(_ point: CGPoint, in process: Int32) async -> Outcome { await send(.tap(point), in: process) }

    /// One input, sent only if `process` is in front, and never sent twice.
    /// Points are fractions of the upright screen.
    func send(_ input: Input, in process: Int32) async -> Outcome {
        guard input.points.allSatisfy({ (0.005...0.995).contains($0.x) && (0.005...0.995).contains($0.y) }) else { return .failed(.failed) }
        guard await front() == process else { return .wrongApp }
        return await run(on: hands) { [self] in
            guard !stopped, let device else { return .failed(.failed) }
            // A folding phone has two touch panels, and one may be turned.
            let screen = lock.withLock { pose }
            func place(_ p: CGPoint) -> CGPoint { screen.map { $0.folds ? $0.touch(p) : p } ?? p }
            let answer: UnsafeMutablePointer<CChar>?
            switch input {
            case .tap(let p): let p = place(p); answer = rr_device_tap(device, p.x, p.y)
            // A drag that stays where it is.
            case .hold(let p): let p = place(p); answer = rr_device_swipe(device, p.x, p.y, p.x, p.y, 900)
            case .swipe(let a, let b, let ms): let a = place(a), b = place(b); answer = rr_device_swipe(device, a.x, a.y, b.x, b.y, ms)
            case .type(let text): answer = rr_device_type(device, text)
            case .paste(let text): answer = rr_device_paste(device, text)
            case .home: answer = rr_device_button(device, "home")
            }
            let receipt = TapReceipt.consume(answer) { rr_string_free($0) }
            return receipt == .accepted ? .tapped : .failed(receipt)
        }
    }

    private static func bytes(_ raw: UnsafeMutablePointer<CChar>) -> Data {
        let count = strnlen(raw, 4097)
        return (1...4096).contains(count) ? Data(bytes: raw, count: count) : Data()
    }
}
