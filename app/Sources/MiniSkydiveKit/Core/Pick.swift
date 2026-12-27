// Part of the Encore project (2026-12-25): what Pick mode shows, and which keys pick.
import Foundation

/// One of the two places that change.
public struct PickOption: Equatable, Sendable {
    public var label: String
    public var detail: String
    /// Opens more choices instead of naming one request.
    public var isGroup: Bool

    public init(label: String, detail: String = "", isGroup: Bool = false) {
        self.label = label
        self.detail = detail
        self.isGroup = isGroup
    }
}

public struct PickScreen: Equatable, Sendable {
    /// Sent back with a pick, so a late one can't answer the next screen.
    public var id: Int
    public var view: String
    public var title: String
    public var options: [PickOption]
    /// What the last place says, "Neither" or a way back. Empty when it does nothing.
    public var none: String
    public var typed: String

    public init(id: Int, view: String, title: String, options: [PickOption], none: String = "", typed: String = "") {
        self.id = id
        self.view = view
        self.title = title
        self.options = options
        self.none = none
        self.typed = typed
    }

    /// The place that is always the way out.
    public static let neither = 3

    /// "Back" on the last screen: the pick before it was a mistake.
    public func takesBack(_ place: Int) -> Bool { view == "confirm" && place == 2 }

    /// Picking this place runs the request. Nothing else does.
    public func runs(_ place: Int) -> Bool { view == "confirm" && place == 1 }

    /// Past which edge to look for a place. "Do it" is on the right and "Back" on the left, as in a browser.
    public func look(for place: Int) -> FarLook { place == Self.neither ? .up : (place == 1) == (view != "confirm") ? .left : .right }
    public func place(at look: FarLook) -> Int? { (1...Self.neither).first { has($0) && self.look(for: $0) == look } }

    public func has(_ place: Int) -> Bool { place == Self.neither ? !none.isEmpty : place >= 1 && place <= options.count }
}

public enum PickEvent: Equatable, Sendable {
    case busy(String)
    case screen(PickScreen)
    case closed(String)
    case report(String)

    public init?(type: String, data d: [String: Any]) {
        switch type {
        case "pick.busy": self = .busy(d["text"] as? String ?? "")
        case "pick.closed": self = .closed(d["reason"] as? String ?? "")
        case "pick.report": self = .report(d["text"] as? String ?? "")
        case "pick.screen":
            guard let id = (d["screen"] as? NSNumber)?.intValue, let view = d["view"] as? String else { return nil }
            let options = (d["options"] as? [[String: Any]] ?? []).prefix(2).compactMap { o in
                (o["label"] as? String).map { PickOption(label: $0, detail: o["detail"] as? String ?? "", isGroup: o["group"] as? Bool ?? false) }
            }
            self = .screen(PickScreen(id: id, view: view, title: d["title"] as? String ?? "", options: options,
                                      none: d["none"] as? String ?? "", typed: d["typed"] as? String ?? ""))
        default: return nil
        }
    }
}

/// Keys by position, not by character, so 1 to 3 work on every keyboard layout.
public enum PickKeys {
    private static let places: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 83: 1, 84: 2, 85: 3]
    public static func place(forKeyCode code: UInt16) -> Int? { places[code] }
}
