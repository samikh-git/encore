import Foundation

/// What was said, as heard by both of the iPhone's speech readers. Each gets different names wrong, so together they say more than either.
struct Spoken: Equatable, Sendable {
    var text: String, second = "", alike = [String]()
    /// For the AI.
    var hint: String {
        var out = "This was spoken, so names may be misspelled."
        if !second.isEmpty, plain(second).filter(\.isLetter) != plain(text).filter(\.isLetter) { out += " Another hearing of the same words: “\(second.prefix(300))”." }
        if !alike.isEmpty { out += " Names the owner uses that sound like parts of it: \(alike.joined(separator: ", "))." }
        return out
    }
    /// Two parts of one sentence, with a pause between them.
    func and(_ next: Spoken) -> Spoken {
        func join(_ a: String, _ b: String) -> String { [a, b].filter { !$0.isEmpty }.joined(separator: " ") }
        return Spoken(text: join(text, next.text), second: join(second.isEmpty ? text : second, next.second.isEmpty ? next.text : next.second), alike: alike + next.alike.filter { !alike.contains($0) })
    }
}

/// Finds the names that sound like something in a sentence, however they were spelled.
enum Names {
    /// Roughly how it sounds: letters that sound alike become one, and vowels only count at the start.
    static func sound(_ word: String) -> String {
        var s = plain(word).filter { $0.isLetter && $0.isASCII }
        for (a, b) in [("tsch", "x"), ("sch", "x"), ("ch", "x"), ("sh", "x"), ("ph", "f"), ("ck", "k"), ("qu", "k"), ("gh", "g"), ("kh", "k"), ("th", "t"), ("wh", "v"),
                       ("ce", "se"), ("ci", "si"), ("cy", "si"), ("c", "k"), ("q", "k"), ("z", "s"), ("w", "v"), ("j", "y"), ("dt", "t"), ("d", "t"), ("b", "p")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        var out = ""
        for (i, letter) in s.enumerated() {
            let kept: Character? = "aeiouy".contains(letter) ? (i == 0 ? "a" : nil) : letter == "h" && i > 0 ? nil : letter
            if let kept, kept != out.last { out.append(kept) }
        }
        return out
    }
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for i in a.indices {
            var corner = row[0]
            row[0] = i + 1
            for j in b.indices {
                let next = min(row[j + 1] + 1, row[j] + 1, corner + (a[i] == b[j] ? 0 : 1))
                corner = row[j + 1]
                row[j + 1] = next
            }
        }
        return row[b.count]
    }
    private static func alike(_ heard: String, _ name: String) -> Bool {
        let a = plain(heard).filter(\.isLetter), b = plain(name).filter(\.isLetter)
        guard a.count > 2, b.count > 2 else { return a == b && !a.isEmpty }
        if a == b { return true }
        let x = sound(a), y = sound(b), apart = distance(a, b)
        // Very short sounds fit too many words.
        if x == y { return x.count >= 2 && apart <= max(a.count, b.count) / 2 }
        return min(x.count, y.count) >= 4 && distance(x, y) == 1 && apart <= max(a.count, b.count) / 3
    }
    /// Names that fit one, two or three words in a row, since a strange name is often heard as several words.
    static func heard(in sentences: [String], from names: [String], most: Int = 8) -> [String] {
        var parts = [String]()
        for sentence in sentences {
            let words = sentence.split { !$0.isLetter && $0 != "'" && $0 != "’" }.map(String.init)
            for size in 1...3 where words.count >= size { for i in 0...(words.count - size) { parts.append(words[i..<(i + size)].joined()) } }
        }
        var out = [String]()
        for name in names where !out.contains(name) {
            let pieces = [name] + name.split(separator: " ").map(String.init).filter { $0.count > 2 }
            if pieces.contains(where: { piece in parts.contains { alike($0, piece) } }) { out.append(name) }
            if out.count == most { break }
        }
        return out
    }
    /// The owner's own list, as typed.
    static func list(_ typed: String) -> [String] {
        typed.split { $0 == "," || $0 == "\n" || $0 == ";" }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
