import Foundation

/// A connection with the address and model that belong to it.
public struct ModelChoice: Equatable, Sendable {
    public var connection: String
    public var address: String
    public var model: String

    public init(connection: String, address: String, model: String) {
        self.connection = connection
        self.address = address
        self.model = model
    }
}

/// Keeps each connection's address and model apart while you look around on the Model page.
public struct ModelForm: Sendable {
    public private(set) var saved: ModelChoice
    private var drafts: [String: ModelChoice] = [:]

    public init(saved: ModelChoice) { self.saved = saved }

    public static func usualAddress(_ connection: String) -> String {
        switch connection {
        case "openai_realtime": return "wss://api.openai.com/v1/realtime"
        default: return "https://openrouter.ai/api/v1"
        }
    }

    /// The one that reads images and costs least. Must match OPENAI_MODEL in realtime_bridge.py.
    public static func usualModel(_ connection: String) -> String {
        connection == "openai_realtime" ? "gpt-realtime-2.1-mini" : ""
    }

    /// What the page shows after picking `connection`: what you typed there before, what is saved, or its usual address.
    public mutating func pick(_ connection: String, leaving shown: ModelChoice) -> ModelChoice {
        drafts[shown.connection] = shown
        if let draft = drafts[connection] { return draft }
        if connection == saved.connection { return saved }
        // The ChatGPT plan has its own address. Keeping the saved one keeps its key usable when you switch back.
        if connection == "chatgpt" { return ModelChoice(connection: connection, address: saved.address, model: "") }
        return ModelChoice(connection: connection, address: Self.usualAddress(connection), model: Self.usualModel(connection))
    }

    /// Does a key entered for the saved address belong to this one too?
    public func keyFits(_ address: String) -> Bool { Self.sameServer(saved.address, address) }

    /// A middleman that passes requests on to many companies, each with its own rules.
    public static func isOpenRouter(_ choice: ModelChoice) -> Bool {
        choice.connection == "deepseek" && URLComponents(string: choice.address)?.host?.lowercased() == "openrouter.ai"
    }

    public static func sameServer(_ a: String, _ b: String) -> Bool {
        guard let x = URLComponents(string: a), let y = URLComponents(string: b) else { return false }
        return x.scheme == y.scheme && x.host == y.host && x.port == y.port
    }
}
