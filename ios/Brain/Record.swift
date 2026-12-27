import Foundation

/// One task from start to end, for Raindrop Workshop on the owner's Mac: what was asked, the steps with their results, the checks and how
/// long everything took. Only kept when the owner turned that on, and only on this iPhone, until Tools/runs.py on the Mac fetches it.
/// Never a picture, the words read on screen, an answer, or typed text that the request didn't say.
struct Record: Codable, Equatable {
    /// step: something Encore did. check: the second safety check. owner: a question to the owner or their words. time: only how long it took.
    enum Kind: String, Codable { case step, check, owner, time }
    struct Part: Codable, Equatable {
        /// When it began, in milliseconds since the start, and how long it lasted.
        let at: Int, took: Int, kind: Kind, what: String
        var on = "", result = "", failed = false
    }
    var id = UUID().uuidString
    /// The same for tasks that follow each other closely.
    var thread = UUID().uuidString
    var began = Date.now
    var request = "", spoken = false, model = ""
    private(set) var parts = [Part]()
    private(set) var ending = "", answers = 0, took = 0
    /// The code and title of a technical problem.
    var trouble = ""

    static let setting = "encore.keepsRuns", most = 100
    static let file = URL.applicationSupportDirectory.appending(path: "Encore/runs.json")

    /// It ends now and began `took` milliseconds ago.
    mutating func add(_ kind: Kind, _ what: String, on: String = "", result: String = "", failed: Bool = false, took: Int = 0, now: Date = .now) {
        guard parts.count < 600 else { return }
        parts.append(Part(at: max(0, Int(now.timeIntervalSince(began) * 1000) - took), took: took, kind: kind, what: what, on: String(on.prefix(300)), result: String(result.prefix(300)), failed: failed))
    }
    /// `step` as the log has it, such as `tap "Search"`, so without typed text that wasn't asked for.
    mutating func step(_ step: String, failed: String? = nil, took: Int, now: Date = .now) {
        let words = step.split(separator: " ", maxSplits: 1).map(String.init)
        add(.step, words.first ?? step, on: words.count > 1 ? words[1].trimmingCharacters(in: ["\""]) : "", result: failed ?? "Done", failed: failed != nil, took: took, now: now)
    }
    mutating func end(_ ending: String, answers: Int, now: Date = .now) {
        self.ending = ending
        self.answers = answers
        took = Int(now.timeIntervalSince(began) * 1000)
    }

    func keep(in file: URL = Record.file) {
        let old = (try? JSONDecoder().decode([Record].self, from: Data(contentsOf: file))) ?? []
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Array((old + [self]).suffix(Self.most))).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    static func erase(_ file: URL = Record.file) { try? FileManager.default.removeItem(at: file) }
}
