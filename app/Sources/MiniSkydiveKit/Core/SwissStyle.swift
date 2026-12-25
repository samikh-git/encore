// Encore's design system. One typeface, one grid, one accent.
//
// Red means one thing: Encore is acting on this Mac or watching the screen.
// It is never used for decoration, for links, or for errors.
import AppKit

public enum Swiss {
    public static let redHex: UInt32 = 0xE2001A
    public static let red = NSColor(hex: redHex)

    public enum Weight: String { case regular = "HelveticaNeue", medium = "HelveticaNeue-Medium", bold = "HelveticaNeue-Bold" }

    public static func font(_ size: CGFloat, _ weight: Weight = .regular) -> NSFont {
        NSFont(name: weight.rawValue, size: size) ?? .systemFont(ofSize: size, weight: weight == .bold ? .bold : .regular)
    }

    /// The repeat sign from sheet music: thick bar, thin bar, two dots. "Play it again."
    /// Unflipped coordinates. Proportions follow the height so it holds at 16 px and at 1024 px.
    public static func mark(in rect: CGRect) -> CGPath {
        let h = rect.height, path = CGMutablePath()
        let thick = h * 0.27, thin = h * 0.10, gap = h * 0.13, dot = h * 0.21
        var x = rect.midX - (thick + thin + dot + gap * 2) / 2
        path.addRect(CGRect(x: x, y: rect.minY, width: thick, height: h))
        x += thick + gap
        path.addRect(CGRect(x: x, y: rect.minY, width: thin, height: h))
        x += thin + gap
        for y in [rect.midY - h * 0.17, rect.midY + h * 0.17] {
            path.addEllipse(in: CGRect(x: x, y: y - dot / 2, width: dot, height: dot))
        }
        return path
    }

    /// For the menu bar. macOS tints it to suit the wallpaper.
    public static func menuBarMark() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.addPath(mark(in: rect.insetBy(dx: 0, dy: 2)))
            ctx.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Encore"
        return image
    }
}
