import Foundation

/// How the ChatGPT sign-in stands. The agent keeps the sign-in itself; the app never sees it.
public struct ChatGPTAccount: Equatable, Sendable {
    public enum State: String, Sendable { case signedOut = "signed_out", waiting, ready }

    public struct Model: Equatable, Sendable {
        public let id: String
        public let name: String
    }

    public var state: State = .signedOut
    public var problem = ""
    public var email = ""
    /// The quick ones first.
    public var models: [Model] = []

    public init() {}

    public init?(_ raw: [String: Any]) {
        guard let state = (raw["state"] as? String).flatMap(State.init) else { return nil }
        self.state = state
        problem = raw["problem"] as? String ?? ""
        email = raw["email"] as? String ?? ""
        models = (raw["models"] as? [[String: Any]] ?? []).compactMap {
            guard let id = $0["id"] as? String, !id.isEmpty else { return nil }
            return Model(id: id, name: $0["name"] as? String ?? id)
        }
    }

    /// The model to use: the one already chosen if this account has it, otherwise the quickest.
    public func model(keeping chosen: String) -> String {
        models.contains { $0.id == chosen } ? chosen : models.first?.id ?? ""
    }

    public enum Request: String, Sendable { case look = "GET", signIn = "POST", signOut = "DELETE" }

    /// nil when the agent can't be reached.
    public static func ask(_ what: Request, wsURL: URL) async -> ChatGPTAccount? {
        guard var parts = URLComponents(url: wsURL, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = parts.scheme == "wss" ? "https" : "http"
        parts.path = "/v1/chatgpt"
        parts.query = nil
        guard let url = parts.url else { return nil }
        var req = AgentAccess.request(url)
        req.httpMethod = what.rawValue
        req.timeoutInterval = 40
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return ChatGPTAccount(raw)
    }
}
