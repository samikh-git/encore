// From Mobile Dive (Apache-2.0), ScreenPose.swift. Changed: shortened.
import CoreGraphics
import Foundation

/// The lit screen of this phone. An iPhone Duo has two, each with a touch panel
/// that keeps its own frame when the picture on it turns.
struct ScreenPose: Equatable, Sendable, Decodable {
    let id: Int
    /// The panel in pixels, in its own frame.
    let width: Int
    let height: Int
    /// Quarter turns clockwise that set the panel's own picture upright.
    let turn: Int
    /// The phone's own screens.
    let screens: Int

    var folds: Bool { screens > 1 }
    var panel: CGSize { CGSize(width: width, height: height) }
    /// The screen as its owner sees it.
    var upright: CGSize { turn % 2 == 0 ? panel : CGSize(width: height, height: width) }
    /// The upright screen with its longer side at most `limit`, in even pixels.
    func size(within limit: CGFloat) -> CGSize {
        let scale = min(1, limit / max(upright.width, upright.height))
        func even(_ side: CGFloat) -> CGFloat { max(2, (side * scale / 2).rounded() * 2) }
        return CGSize(width: even(upright.width), height: even(upright.height))
    }
    /// Where a point of the upright screen is on the panel, both as fractions.
    /// Measured on an iPhone Duo by DIYgod/pinky and pymobiledevice3.
    func touch(_ p: CGPoint) -> CGPoint {
        switch turn & 3 {
        case 1: return CGPoint(x: p.y, y: 1 - p.x)
        case 2: return CGPoint(x: 1 - p.x, y: 1 - p.y)
        case 3: return CGPoint(x: 1 - p.y, y: p.x)
        default: return p
        }
    }
    /// For the report: numbers and fixed words only.
    var note: String { "\(screens) · using \(id) · \(width)x\(height) turned \(turn)" }
}
