import Foundation

/// What the owner wants, including what they added or changed on the way. The newest part always wins.
struct Wish: Equatable, Sendable {
    let first: String
    private(set) var later = [String]()
    init(_ first: String) { self.first = first }
    mutating func add(_ words: String) { later.append(words) }

    /// For the second safety check. The newest part comes first, so a length limit can never cut off a "don't send it".
    var forCheck: String {
        guard let newest = later.last else { return String(first.prefix(600)) }
        let before = ([first] + later.dropLast()).joined(separator: " / ")
        return "NEWEST, overrules what came before: \(newest.prefix(300))\nBEFORE: \(before.prefix(280))"
    }
    /// For the assistant, when the owner speaks up in the middle.
    static func changed(_ words: String) -> String {
        """
        The owner says now: \(words)
        This corrects, adds to or replaces the request, and it wins over everything said before. An earlier wish it contradicts no longer counts. \
        Undo a step only if they ask for that. If it clearly has nothing to do with you, such as people talking nearby, go on as before.
        """
    }
}

/// Requests so plain that no AI is needed: "open Gmail", "go home". Only what iOS itself confirms counts, so a name that isn't exactly
/// one app's goes to the AI as before.
enum Direct: Equatable {
    case home
    /// The ways the app may be called, best first, and what is still to do once it is open.
    case open([String], then: String?)

    private static let polite = #"^(?:(?:hey|ok|okay|please|now|and|then|can you|could you|would you|will you|just|quickly|no|nope|wait|actually|sorry|oops|i mean|i meant|hold on|never ?mind|instead)[ ,.!…]+)+"#
    private static let goHome = #"^(?:(?:go|take me|bring me|return|back|get)(?: back)?(?: to)? )?(?:the |my )?home(?: ?screen)?$"#
    private static let opening = #"^(?:open|launch|start|go to|switch to|bring up)(?: up)? (.+)$"#
    private static let joined = #"(?:,? and then |,? and |,? then |, )"#

    static func read(_ said: String) -> Direct? {
        var words = said.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        words = String(words.drop { !$0.isLetter && !$0.isNumber })
        while let last = words.last, ".!?, …".contains(last) { words.removeLast() }
        func cut(_ pattern: String) { if let found = words.range(of: pattern, options: [.regularExpression, .caseInsensitive]) { words.removeSubrange(found) } }
        cut(polite)
        cut(#"[ ,]+instead$"#)
        cut(#"[ ,]+(?:please|now|for me)$"#)
        func fits(_ pattern: String) -> Bool { words.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        guard words.count < 400 else { return nil }
        if fits(goHome) { return .home }
        guard fits(opening), let regex = try? NSRegularExpression(pattern: opening, options: .caseInsensitive),
              let match = regex.firstMatch(in: words, range: NSRange(words.startIndex..., in: words)), let range = Range(match.range(at: 1), in: words) else { return nil }
        let what = String(words[range])
        if let link = what.range(of: joined, options: [.regularExpression, .caseInsensitive]) {
            let rest = what[link.upperBound...].trimmingCharacters(in: .whitespaces)
            return .open(names(String(what[..<link.lowerBound])), then: rest)
        }
        return .open(names(what), then: nil)
    }

    private static let numbers = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
    /// "my Apple Music app" is called Music on the Home Screen, and "Formula One" Formula 1.
    static func names(_ said: String) -> [String] {
        var all = [String]()
        func add(_ name: String) { let name = name.trimmingCharacters(in: .whitespaces); if !name.isEmpty, name.count < 60, !all.contains(name) { all.append(name) } }
        func without(_ pattern: String, _ text: String) -> String { text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive]) }
        add(said)
        let bare = without(#" app(?:lication)?$"#, without(#"^(?:my|the) "#, said))
        add(bare)
        add(without(#"^(?:apple|google) "#, bare))
        for name in all {
            add(name.split(separator: " ").map { word in numbers.firstIndex(of: word.lowercased()).map(String.init) ?? String(word) }.joined(separator: " "))
        }
        return all
    }
}
