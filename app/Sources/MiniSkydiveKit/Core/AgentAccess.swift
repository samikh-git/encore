import CryptoKit
import Foundation
import Security

/// The secret between this app and the agent it started. It is new for every start and only exists in memory.
public enum AgentAccess {
    private static let lock = NSLock()
    private static var current = ""

    public static var token: String { lock.withLock { current } }

    static func renew() -> String {
        let made = random()
        lock.withLock { current = made }
        return made
    }

    static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            fatalError("No secure random numbers")
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// A request the agent accepts. Never goes to another computer.
    public static func request(_ url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        let secret = token
        if !secret.isEmpty, BrainLauncher.isLocalURL(url) {
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    /// What only an agent that knows the secret can answer. Must match `Access.proof` in encore/access.py.
    public static func proof(of challenge: String, token: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("encore-health:\(challenge)".utf8), using: SymmetricKey(data: Data(token.utf8)))
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    /// The one line the agent reads from its private pipe.
    static func handover(token: String, keys: [String: String]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["token": token, "env": keys]) + Data("\n".utf8)
    }
}
