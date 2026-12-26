// In the app and in the island's extension.
import ActivityKit
import AppIntents

struct EncoreActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// What Encore is doing, in a few words.
        var step: String
        var number = 0
        /// Set while the owner has to decide. The buttons carry its number, so an old button answers nothing.
        var question: Int?
        var over = false
    }
}

/// What the island's buttons do. iOS runs them inside the app, which fills these in.
@MainActor enum IslandHands {
    static var stop: () -> Void = {}
    static var answer: (_ question: Int, _ yes: Bool) -> Void = { _, _ in }
}

struct StopIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Encore"
    static let isDiscoverable = false
    func perform() async throws -> some IntentResult {
        await MainActor.run { IslandHands.stop() }
        return .result()
    }
}

/// Not offered to Siri or Shortcuts, and it needs the phone unlocked: only the owner's finger may say yes.
struct AnswerIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Answer Encore"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Question") var question: Int
    @Parameter(title: "Allow") var yes: Bool
    init() {}
    init(_ question: Int, yes: Bool) { self.question = question; self.yes = yes }
    func perform() async throws -> some IntentResult {
        let (question, yes) = (question, yes)
        await MainActor.run { IslandHands.answer(question, yes) }
        return .result()
    }
}
