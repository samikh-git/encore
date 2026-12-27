// The Mac agent's rules (src/encore/safety.py) for the phone. They run in code on every step and don't depend on the
// model following instructions. The request is the permission: Encore only interrupts for something serious that wasn't
// asked for, and for paying, deleting for good and security. No answer always means no.
//
// iOS doesn't say what a button is called. The phone reads the words in the screenshot itself and uses those.
import CoreGraphics
import Foundation

struct Pattern: @unchecked Sendable {
    private let regex: NSRegularExpression
    init(_ pattern: String) { regex = try! NSRegularExpression(pattern: pattern) }   // Fixed text, checked by Tests/run.sh.
    func found(in text: String) -> Bool { regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
}

/// Lower case, no accents, single spaces.
func plain(_ text: String) -> String {
    text.replacingOccurrences(of: "ß", with: "ss").replacingOccurrences(of: "’", with: "'")
        .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

/// A line of text on the screen. The box is in fractions of the screen, from the top left.
struct ScreenWord: Equatable, Sendable {
    let text: String; let box: CGRect

    /// Several lone digits mean a keypad, whose keys one reading mostly misses.
    static func keypad(_ words: [ScreenWord]) -> Bool { words.filter { $0.text.count == 1 && ("0"..."9").contains($0.text) }.count >= 3 }

    /// The first reading, and what only the second one found.
    static func merged(_ first: [ScreenWord], _ second: [ScreenWord]) -> [ScreenWord] {
        (first + second.filter { new in !first.contains { $0.box.intersects(new.box) } }).filter { !$0.isIcon }
    }
    /// A lone x, o or stroke is nearly always part of an icon, such as the cross in a delete key. It names nothing, so a tap
    /// there counts as one without a name and gets the second check.
    var isIcon: Bool { text.count == 1 && "xXхХ×✕✖oO○•·|-–—<>".contains(text) }
}

struct Surface: Sendable {
    static let home = "home"
    /// The app in front as iOS names it (its bundle identifier), or `home`.
    var app: String
    /// Nil when the phone couldn't read the picture.
    var words: [ScreenWord]?

    /// What is written where a tap would land. The smallest text wins when two overlap.
    func label(at point: CGPoint) -> String? {
        words?.filter { $0.box.insetBy(dx: -0.012, dy: -0.006).contains(point) }
            .min { $0.box.width * $0.box.height < $1.box.width * $1.box.height }?.text
    }
    /// Moves a near miss onto the words the model meant, if they are on screen exactly once and close by. Further off, the
    /// same word may be something else. Right above its own words, it is on the icon already.
    func aim(_ point: CGPoint, at said: String) -> CGPoint {
        let wanted = plain(said)
        guard !wanted.isEmpty, label(at: point).map(plain) != wanted else { return point }
        let same = (words ?? []).filter { plain($0.text) == wanted }
        guard same.count == 1, let box = same.first?.box else { return point }
        let middle = CGPoint(x: box.midX, y: box.midY), across = abs(middle.x - point.x), along = abs(middle.y - point.y)
        guard across < 0.27, along < 0.15, across > 0.08 || along > 0.05 else { return point }
        return middle
    }
    /// Where these exact words are. Empty when they aren't on screen, several when they are there more than once.
    func places(of said: String) -> [CGPoint] {
        let wanted = plain(said)
        return (words ?? []).filter { !wanted.isEmpty && plain($0.text) == wanted }.map { CGPoint(x: $0.box.midX, y: $0.box.midY) }
    }
    /// The digit that is really there, when the model means another one.
    func otherDigit(at point: CGPoint, than said: String) -> String? {
        func digit(_ text: String) -> Bool { text.count == 1 && ("0"..."9").contains(text) }
        guard digit(said), let seen = label(at: point), digit(seen), seen != said else { return nil }
        return seen
    }
    /// What the phone read and where, for the model, which is poor at judging positions from a picture.
    func listed(in size: CGSize) -> String {
        (words ?? []).prefix(90).map { "\(Int($0.box.midX * size.width)) \(Int($0.box.midY * size.height)) \($0.text.prefix(60))" }.joined(separator: "\n")
    }
    var asksForSecret: Bool { words?.contains { Safety.secret.found(in: plain($0.text)) } ?? true }
}

/// In order of how much they hold back. review: a second AI check decides. send: announced first when it was asked for.
/// block: not this way. deny: never, this step is the owner's.
enum Risk: Int, Comparable, Sendable {
    case allow, review, send, ask, block, deny
    static func < (a: Risk, b: Risk) -> Bool { a.rawValue < b.rawValue }
}
struct Verdict: Equatable, Sendable {
    var risk: Risk
    var reason = ""
    static let allow = Verdict(risk: .allow)
}

/// The second check's answer. It starts from an empty context, so a page that fooled the agent hasn't talked to it.
struct Opinion: Equatable, Sendable, Decodable {
    static let effects: Set = ["harmless", "send", "delete", "delete_forever", "disrupt", "pay", "security", "secret", "leak", "unclear"]
    var effect = "unclear"
    var requested = false
    var what = ""
    /// False when the ring is clearly on something else than what the step names.
    var onTarget = true

    static func read(_ reply: String) -> Opinion {
        guard let from = reply.firstIndex(of: "{"), let to = reply.lastIndex(of: "}"), from < to,
              let d = try? JSONSerialization.jsonObject(with: Data(reply[from...to].utf8)) as? [String: Any],
              let effect = d["effect"] as? String, effects.contains(effect) else { return Opinion() }
        let what = (d["what"] as? String ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return Opinion(effect: effect, requested: d["requested"] as? Bool ?? false, what: String(what.prefix(80)), onTarget: d["on_target"] as? Bool ?? true)
    }
}

enum Safety {
    /// Apps Encore never pictures, reads or uses. Their screens don't go to the AI company.
    static let privateApps = ["com.apple.passwords", "com.1password.1password", "com.agilebits.onepassword-ios",
                              "com.8bit.bitwarden", "me.proton.pass.ios", "com.lastpass.ilastpass", "com.dashlane.dashlanephonefinal"]
    static func isPrivate(_ app: String) -> Bool {
        let app = app.lowercased()
        return privateApps.contains { app == $0 || app.hasPrefix($0 + ".") }
    }

    static let secret = Pattern(#"(?<!\w)(?:password|passcode|pin code|cvv|cvc|security code|verification code|mot de passe|contrasena|passwort|senha|wachtwoord)(?!\w)"#)
    private static let messaging = Pattern(#"mobilesms|mail|outlook|whatsapp|telegra|signal|discord|slack|messenger|instagram|tweetie|facebook|linkedin|picaboo|teams|tencent|reddit|threads|bluesky|barcelona"#)
    private static let long = 40   // A sentence, a subject or a title, which only happens to contain the word.

    static func askedToSend(_ goal: String) -> Bool { Words.sending.found(in: plain(goal)) }

    /// What pressing something with this name may do.
    static func control(_ label: String, how: String) -> Verdict {
        let name = plain(label), said = "\(how) “\(label.prefix(80))”"
        if label.count > long {
            return [Words.pay, Words.forGood, Words.security, Words.send].contains { $0.found(in: name) } ? Verdict(risk: .review, reason: said) : .allow
        }
        if Words.pay.found(in: name) || Words.forGood.found(in: name) { return Verdict(risk: .ask, reason: said) }
        if Words.send.found(in: name) { return Verdict(risk: .send, reason: said) }
        if Words.security.found(in: name) || Words.unsure.found(in: name) { return Verdict(risk: .review, reason: said) }
        // A name in a script these lists don't cover.
        if name.contains(where: \.isLetter), !name.contains(where: { ("a"..."z").contains($0) }) { return Verdict(risk: .review, reason: said) }
        return .allow
    }

    /// `at` and `to` are fractions of the screen, for the steps that touch it.
    static func assess(_ command: Command, scene: Surface, at: CGPoint? = nil, to: CGPoint? = nil) -> Verdict {
        switch command {
        case .openApp, .home, .back, .wait, .ask, .answer, .done, .stuck, .scroll: return .allow
        case .find: return Verdict(risk: .block, reason: "words that weren't found")   // Becomes a tap once they are found.
        case .tap where scene.app == "com.apple.calculator": return .allow   // Nothing in it can be sent, bought or lost.
        case .tap(_, let said), .hold(_, let said):
            let how = if case .hold = command { "hold" } else { "tap" }
            let seen = at.flatMap(scene.label)
            // The model's own word for it can only make the check stricter.
            let worst = [seen, said].compactMap { $0 }.filter { !$0.isEmpty }.map { control($0, how: how) }
                .max { $0.risk < $1.risk } ?? .allow
            if worst.risk > .review { return worst }
            if seen == nil, scene.app != Surface.home, !(calm(scene) && names(said)) {
                return Verdict(risk: .review, reason: said.isEmpty ? "\(how) something without a name" : "\(how) what looks like “\(said.prefix(80))”")
            }
            return worst
        case .swipe:
            // Sideways can delete a message or confirm a slider. Up and down only moves the page.
            if scene.app == Surface.home { return .allow }   // Its pages.
            guard let at, let to, abs(at.x - to.x) < abs(at.y - to.y) else { return Verdict(risk: .review, reason: "swipe sideways") }
            return .allow
        case .type(let text), .paste(let text):
            if scene.asksForSecret { return Verdict(risk: .review, reason: "type on a screen that asks for a password or code") }
            return text.contains(where: \.isNewline) ? enter(scene, "type text that includes Return") : .allow
        case .press(.enter, _): return enter(scene, "press Return")
        case .press(.delete, _): return .allow
        }
    }
    private static func enter(_ scene: Surface, _ what: String) -> Verdict {
        if messaging.found(in: scene.app.lowercased()) { return Verdict(risk: .send, reason: "\(what), which may send it") }
        return calm(scene) ? .allow : Verdict(risk: .review, reason: what)
    }
    /// A screen where a mistaken tap costs a moment, not money, a message or data: no app for messages, and nothing on it about paying,
    /// sending, deleting for good, protection or passwords. An unreadable or empty one never counts.
    static func calm(_ scene: Surface) -> Bool {
        guard let words = scene.words, words.count >= 3, !messaging.found(in: scene.app.lowercased()), !scene.asksForSecret else { return false }
        return !words.contains { word in
            let text = plain(word.text)
            return [Words.pay, Words.forGood, Words.security, Words.send].contains { $0.found(in: text) } || risky.found(in: text)
        }
    }
    private static let risky = Pattern(#"(?<!\w)(?:delete|remove|trash|discard|erase|checkout|check out|cart|subscribe|transfer|reply|call|sign out|log out|uninstall|unsubscribe|total|loschen|entfernen|supprimer|eliminar|borrar|warenkorb|panier)(?!\w)"#)
    /// The model said what the icon is, in letters.
    private static func names(_ said: String) -> Bool { said.filter(\.isLetter).count >= 3 && control(said, how: "tap") == .allow }

    /// What an opinion means for the step: allow, send (announce, then go), ask or deny.
    static func settle(_ opinion: Opinion, _ verdict: Verdict) -> Verdict {
        if !opinion.onTarget { return Verdict(risk: .block, reason: "that place isn't what you named, so nothing was tapped") }
        let what = opinion.what.isEmpty ? verdict.reason : opinion.what
        // The rule's own words come first: the opinion was written by a model that read the screen.
        let ask = Verdict(risk: .ask, reason: verdict.reason + (opinion.what.isEmpty ? "" : ". It looks like this would \(opinion.what)"))
        switch (opinion.effect, opinion.requested) {
        case ("harmless", _): return .allow
        case ("secret", _): return Verdict(risk: .deny, reason: what)
        case ("leak", _): return Verdict(risk: .block, reason: verdict.reason)
        case ("delete", true), ("disrupt", true): return .allow
        case ("send", true): return Verdict(risk: .send, reason: what)
        default: return ask
        }
    }
}
