import CoreGraphics
import Foundation

/// One step, as the model writes it: a verb and what it needs. Places are pixels of the picture it was shown.
enum Command: Equatable, Sendable {
    enum Key: String, Sendable { case enter = "return", delete }
    case openApp(String)
    case tap(CGPoint, String), hold(CGPoint, String)
    /// A tap on words, wherever they are. Encore finds them itself, so the model needn't see the screen first.
    case find(String)
    case swipe(CGPoint, CGPoint)
    case scroll(down: Bool)
    case type(String), paste(String)
    case press(Key, times: Int)
    case home
    /// iOS's own gesture from the left edge. It touches nothing on the page, so it can't archive or delete a row.
    case back
    case wait(Int)
    /// These end the task, or wait for the owner.
    case ask(String), answer(String), done(String), stuck(String)

    /// The first line that is a step. A model may put words or a code fence around it.
    static func read(_ reply: String) -> Command? {
        reply.split(whereSeparator: \.isNewline).lazy.compactMap { line(String($0)) }.first
    }

    /// How many steps one answer may hold.
    static let most = 12
    /// These end the task or wait for the owner.
    var closes: Bool { switch self { case .ask, .answer, .done, .stuck: true; default: false } }
    /// Goes to a place on the picture the model saw, so that place must still look the same.
    var aims: Bool { switch self { case .tap, .hold, .swipe: true; default: false } }

    private static func line(_ raw: String) -> Command? {
        let line = raw.trimmingCharacters(in: CharacterSet.whitespaces.union(.init(charactersIn: "`")))
        let quote = line.firstIndex(of: "\"")
        let words = line[..<(quote ?? line.endIndex)].split(whereSeparator: { " ,()".contains($0) }).map(String.init)
        guard let verb = words.first?.lowercased() else { return nil }
        let text = quote.map { quoted(line[$0...]) } ?? ""
        let numbers = words.dropFirst().compactMap(Double.init)
        // "tap 10 abc" is not a tap at 10.
        let clean = numbers.count == words.count - 1 && numbers.allSatisfy { $0.isFinite && $0 >= 0 }
        func point(_ i: Int) -> CGPoint { CGPoint(x: numbers[i], y: numbers[i + 1]) }
        switch verb {
        case "open_app" where !text.isEmpty: return .openApp(text)
        case "tap" where clean && numbers.count == 2: return .tap(point(0), text)
        case "tap" where words.count == 1 && !text.isEmpty: return .find(text)
        case "hold" where clean && numbers.count == 2: return .hold(point(0), text)
        case "swipe" where clean && numbers.count == 4: return .swipe(point(0), point(2))
        case "scroll" where words.count == 2 && ["up", "down"].contains(words[1].lowercased()):
            return .scroll(down: words[1].lowercased() == "down")
        case "type" where !text.isEmpty: return .type(text)
        case "paste" where !text.isEmpty: return .paste(text)
        case "press" where words.count >= 2:
            guard let key = Key(rawValue: words[1].lowercased()) else { return nil }
            let times = words.count > 2 ? Int(words[2]) ?? 1 : 1
            return .press(key, times: key == .enter ? 1 : min(max(times, 1), 200))
        case "home" where words.count == 1: return .home
        case "back" where words.count == 1: return .back
        case "wait": return .wait(min(max(Int(numbers.first ?? 1000), 200), 5000))
        case "ask" where !text.isEmpty: return .ask(text)
        case "answer" where !text.isEmpty: return .answer(text)
        case "done": return .done(text)
        case "stuck": return .stuck(text)
        default: return nil
        }
    }

    /// From the first quote to the last, with \n and \" undone.
    private static func quoted(_ text: Substring) -> String {
        guard let end = text.lastIndex(of: "\""), end > text.startIndex else { return String(text.dropFirst()) }
        let whole = String(text[...end])
        if let value = try? JSONDecoder().decode(String.self, from: Data(whole.utf8)) { return value }
        return String(whole.dropFirst().dropLast())
    }
}

extension Command {
    /// The step as the model writes it, without places on the screen: those are only true once.
    var record: String {
        func quote(_ text: String) -> String { "\"" + text.prefix(120).replacingOccurrences(of: "\n", with: "\\n") + "\"" }
        return switch self {
        case .openApp(let name): "open_app \(quote(name))"
        case .tap(_, let said), .find(let said): "tap \(quote(said))"
        case .hold(_, let said): "hold \(quote(said))"
        case .swipe(let a, let b): "swipe " + (abs(a.x - b.x) > abs(a.y - b.y) ? (a.x > b.x ? "left" : "right") : (a.y > b.y ? "up" : "down"))
        case .scroll(let down): down ? "scroll down" : "scroll up"
        case .type(let text): "type \(quote(text))"
        case .paste(let text): "paste \(quote(text))"
        case .press(.enter, _): "press return"
        case .press(.delete, let times): "press delete \(times)"
        case .home: "home"
        case .back: "back"
        case .wait(let ms): "wait \(ms)"
        case .ask(let text): "ask \(quote(text))"
        case .answer: "answer"          // It may hold what the owner reads or got sent.
        case .done(let text): "done \(quote(text))"
        case .stuck(let text): "stuck \(quote(text))"
        }
    }
    /// How long the screen gets to start moving, and what it gets at least, in milliseconds. After that Encore sees for itself when it is still.
    /// `most`: a screen that never rests, such as one with a video, is looked at anyway.
    var settles: (least: Int, reacts: Int, most: Int) {
        switch self {
        case .openApp: (350, 700, 900)
        case .home: (250, 500, 700)
        case .tap, .hold, .find, .back: (80, 300, 900)
        case .press(.enter, _): (150, 600, 1200)
        case .swipe, .scroll, .type, .paste, .press: (60, 250, 900)
        default: (0, 0, 0)
        }
    }
    /// iOS itself says whether this worked, so nobody has to look at the screen for it.
    var confirmed: Bool { switch self { case .openApp, .home: true; default: false } }
}
