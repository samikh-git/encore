// Part of the Encore project (2026-12-26): the AI key goes from the Mac to the iPhone over the local network.
// Encore for iPhone compiles this same file (ios/project.yml).
//
// The Mac shows a QR code with a one-time secret and its own address, never the key. The phone proves it knows the secret,
// then both agree on a fresh key for this one transfer. So neither someone listening in, nor someone who sees the code later,
// can read what was sent. The first phone that proves it ends the offer.
import CryptoKit
import Foundation
import Network

public enum KeyTransfer {
    /// What travels, always sealed.
    public struct Parcel: Codable, Equatable, Sendable {
        public var key: String, model: String, privately: Bool
        public init(key: String, model: String, privately: Bool) {
            self.key = key
            self.model = model
            self.privately = privately
        }
        /// Fit to be a key and a model name, and nothing else.
        public var isSound: Bool {
            func plain(_ text: String, _ most: Int) -> Bool { text.count <= most && text.utf8.allSatisfy { (33...126).contains($0) } }
            return !key.isEmpty && plain(key, 512) && plain(model, 200)
        }
    }

    /// What the phone did with it.
    public enum Answer: String, Sendable { case saved, refused, failed }

    /// How the offer ended on the Mac.
    public enum Ending: Equatable, Sendable { case answered(Answer), lost, expired, cancelled, noNetwork }

    public enum Problem: Error, Equatable, Sendable { case notACode, gone, unreachable, notAllowed, broken }

    /// What the QR code says.
    public struct Code: Equatable, Sendable {
        let secret: Data
        let hosts: [String]
        let port: UInt16

        public var text: String { "encore-key:1:\(secret.base64EncodedString()):\(port):\(hosts.joined(separator: ","))" }

        init(secret: Data, hosts: [String], port: UInt16) {
            self.secret = secret
            self.hosts = hosts
            self.port = port
        }
        public init?(_ text: String) {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard text.count < 300, parts.count == 5, parts[0] == "encore-key", parts[1] == "1",
                  let secret = Data(base64Encoded: parts[2]), secret.count == 32, let port = UInt16(parts[3]), port > 0 else { return nil }
            let hosts = parts[4].split(separator: ",").map(String.init)
            guard (1...4).contains(hosts.count), hosts.allSatisfy({ IPv4Address($0) != nil }) else { return nil }
            self.init(secret: secret, hosts: hosts, port: port)
        }
    }

    // MARK: Sealing

    private static let name = "encore key transfer 1 "
    private static func seal(_ data: Data, _ key: SymmetricKey, _ what: String) throws -> Data {
        try ChaChaPoly.seal(data, using: key, authenticating: Data((name + what).utf8)).combined
    }
    private static func open(_ data: Data, _ key: SymmetricKey, _ what: String) throws -> Data {
        try ChaChaPoly.open(.init(combined: data), using: key, authenticating: Data((name + what).utf8))
    }
    private static func greetingKey(_ secret: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: .init(data: secret), info: Data((name + "greeting").utf8), outputByteCount: 32)
    }
    private static func sessionKey(_ mine: Curve25519.KeyAgreement.PrivateKey, with theirs: Data, secret: Data, phone: Data, mac: Data) throws -> SymmetricKey {
        try mine.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: theirs))
            .hkdfDerivedSymmetricKey(using: SHA256.self, salt: secret, sharedInfo: Data((name + "session").utf8) + phone + mac, outputByteCount: 32)
    }

    // MARK: The Mac

    /// Offers the parcel once. `show` gets the code as soon as a phone could use it. Cancelling the task withdraws the offer.
    public static func offer(_ parcel: Parcel, for lifetime: Duration = .seconds(120), hosts: [String]? = nil,
                             show: @escaping @Sendable (Code) -> Void) async -> Ending {
        let hosts = hosts ?? addresses()
        guard !hosts.isEmpty, let listener = try? NWListener(using: .tcp, on: .any) else { return .noNetwork }
        let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let (greeted, arrivals) = AsyncStream.makeStream(of: (Wire, Data).self)
        listener.newConnectionLimit = 32
        listener.newConnectionHandler = { connection in
            Task {
                let wire = Wire(connection)
                wire.end(within: 5)
                // Only a phone that read the code gets further than this.
                guard await wire.start(), let hello = try? await wire.receive(),
                      let phone = try? open(hello, greetingKey(secret), "hello"), phone.count == 32 else { return wire.close() }
                if case .terminated = arrivals.yield((wire, phone)) { wire.close() }
            }
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: if let port = listener.port?.rawValue { show(Code(secret: secret, hosts: hosts, port: port)) }
            case .failed: arrivals.finish()
            default: break
            }
        }
        listener.start(queue: .global(qos: .userInitiated))
        let timer = Task { try? await Task.sleep(for: lifetime); arrivals.finish() }
        defer { timer.cancel(); listener.cancel(); arrivals.finish() }

        var phones = greeted.makeAsyncIterator()
        guard let (wire, phone) = await phones.next(), !Task.isCancelled else { return Task.isCancelled ? .cancelled : .expired }
        listener.cancel()   // Used up.
        arrivals.finish()
        defer { wire.close() }
        wire.end(within: 60)   // The phone asks the AI service about the key first.
        do {
            let mine = Curve25519.KeyAgreement.PrivateKey(), mac = mine.publicKey.rawRepresentation
            let session = try sessionKey(mine, with: phone, secret: secret, phone: phone, mac: mac)
            try await wire.send(mac + seal(JSONEncoder().encode(parcel), session, "parcel"))
            let answer = try open(await wire.receive(), session, "answer")
            return Answer(rawValue: String(decoding: answer, as: UTF8.self)).map(Ending.answered) ?? .lost
        } catch { return Task.isCancelled ? .cancelled : .lost }
    }

    /// This Mac's own addresses on Wi-Fi and cable.
    static func addresses() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var found = [String]()
        for entry in sequence(first: first, next: { $0?.pointee.ifa_next }).compactMap({ $0?.pointee }) {
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET), entry.ifa_flags & UInt32(IFF_UP) != 0,
                  String(cString: entry.ifa_name).hasPrefix("en") else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let host = String(cString: text)
            if !host.hasPrefix("169.254."), !found.contains(host) { found.append(host) }
        }
        return Array(found.prefix(4))
    }

    // MARK: The iPhone

    /// Gets the parcel, lets `keep` check and store it, and tells the Mac what came of it.
    public static func fetch(_ code: Code, keep: (Parcel) async -> Answer) async throws -> Answer {
        let wire = try await reach(code)
        defer { wire.close() }
        wire.end(within: 10)
        let mine = Curve25519.KeyAgreement.PrivateKey(), phone = mine.publicKey.rawRepresentation
        let reply: Data
        do {
            try await wire.send(seal(phone, greetingKey(code.secret), "hello"))
            reply = try await wire.receive()
        } catch { throw wire.ranOut ? Problem.unreachable : .gone }   // Silence is a firewall or a network, not a used code.
        guard reply.count > 32 else { throw Problem.broken }
        let mac = Data(reply.prefix(32))
        guard let session = try? sessionKey(mine, with: mac, secret: code.secret, phone: phone, mac: mac),
              let bytes = try? open(Data(reply.dropFirst(32)), session, "parcel"),
              let parcel = try? JSONDecoder().decode(Parcel.self, from: bytes), parcel.isSound else { throw Problem.broken }
        wire.end(within: 50)
        let answer = await keep(parcel)
        // Kept or not is settled by now, whether or not the Mac still hears it.
        if let sealed = try? seal(Data(answer.rawValue.utf8), session, "answer") { try? await wire.send(sealed) }
        return answer
    }

    /// Over Wi-Fi itself first: a VPN on the phone could otherwise swallow it.
    private static func reach(_ code: Code) async throws -> Wire {
        var worst = Problem.unreachable
        for wifi in [true, false] {
            for host in code.hosts {
                try Task.checkCancellation()
                let how = NWParameters.tcp
                if wifi { how.requiredInterfaceType = .wifi }
                let wire = Wire(NWConnection(host: .init(host), port: .init(rawValue: code.port)!, using: how))
                wire.end(within: 4)
                if await wire.start() { return wire }
                wire.close()
                if wire.refused { throw Problem.gone }
                if wire.forbidden { worst = .notAllowed }
            }
        }
        throw worst
    }
}

/// Whole messages over one connection. Everything on it ends by a deadline.
private final class Wire: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "encore.key-transfer")
    private var deadline: DispatchWorkItem?
    private(set) var refused = false, forbidden = false, ranOut = false
    private static let most = 4096

    init(_ connection: NWConnection) { self.connection = connection }

    func end(within seconds: Double) {
        queue.async { [self] in
            deadline?.cancel()
            let stop = DispatchWorkItem { [weak self, connection] in self?.ranOut = true; connection.cancel() }
            deadline = stop
            queue.asyncAfter(deadline: .now() + seconds, execute: stop)
        }
    }
    func close() { queue.async { [self] in deadline?.cancel(); connection.cancel() } }

    func start() async -> Bool {
        await withCheckedContinuation { done in
            // Only used on `queue`.
            nonisolated(unsafe) var waiting: CheckedContinuation<Bool, Never>? = done
            @Sendable func finish(_ ok: Bool) { waiting?.resume(returning: ok); waiting = nil }
            connection.stateUpdateHandler = { [self] state in
                switch state {
                case .ready: finish(true)
                case .waiting(let error):
                    if case .posix(.ECONNREFUSED) = error { refused = true; finish(false) }
                    if connection.currentPath?.unsatisfiedReason == .localNetworkDenied { forbidden = true }
                case .failed(let error):
                    if case .posix(.ECONNREFUSED) = error { refused = true }
                    finish(false)
                case .cancelled: finish(false)
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }
    func send(_ message: Data) async throws {
        precondition(message.count <= Self.most)
        let size = withUnsafeBytes(of: UInt16(message.count).bigEndian) { Data($0) }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: size + message, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }
    func receive() async throws -> Data {
        let size = try await take(2).reduce(0) { $0 << 8 | Int($1) }
        guard (1...Self.most).contains(size) else { throw KeyTransfer.Problem.broken }
        return try await take(size)
    }
    private func take(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count { done.resume(returning: Data(data)) }
                else { done.resume(throwing: error ?? KeyTransfer.Problem.broken as Error) }
            }
        }
    }
}
