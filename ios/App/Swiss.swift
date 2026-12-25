// The Mac app's design system, for iPhone. One typeface, one grid, one accent.
// Red means one thing: Encore is acting on this phone. Never decoration or errors.
import SwiftUI
import UIKit

enum Ink {
    private static func pair(_ light: UInt32, _ dark: UInt32) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? colour(dark) : colour(light) }
    }
    private static func colour(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    static let paper = Color(uiColor: pair(0xFFFFFF, 0x141414))
    static let text = Color(uiColor: pair(0x111111, 0xF5F5F5))
    static let quiet = Color(uiColor: pair(0x6B6B6B, 0xA0A0A0))
    static let rule = Color(uiColor: pair(0xDCDCDC, 0x363636))
    static let red = Color(uiColor: colour(0xE2001A))
}

extension Font {
    static let title = Font.custom("HelveticaNeue-Bold", size: 32, relativeTo: .largeTitle)
    static let lead = Font.custom("HelveticaNeue", size: 17, relativeTo: .body)
    static let leadBold = Font.custom("HelveticaNeue-Bold", size: 17, relativeTo: .body)
    static let small = Font.custom("HelveticaNeue", size: 15, relativeTo: .subheadline)
}

struct Rule: View {
    var body: some View { Rectangle().fill(Ink.rule).frame(height: 1) }
}

/// The repeat sign from sheet music: thick bar, thin bar, two dots.
struct RepeatMark: Shape {
    func path(in rect: CGRect) -> Path {
        let h = rect.height, thick = h * 0.27, thin = h * 0.10, gap = h * 0.13, dot = h * 0.21
        var path = Path(), x = rect.midX - (thick + thin + dot + gap * 2) / 2
        path.addRect(CGRect(x: x, y: rect.minY, width: thick, height: h))
        x += thick + gap
        path.addRect(CGRect(x: x, y: rect.minY, width: thin, height: h))
        x += thin + gap
        for y in [rect.midY - h * 0.17, rect.midY + h * 0.17] {
            path.addEllipse(in: CGRect(x: x, y: y - dot / 2, width: dot, height: dot))
        }
        return path
    }
}

struct MainButton: ButtonStyle {
    var field = Ink.text
    var label = Ink.paper
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.leadBold)
            .foregroundStyle(label)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .padding(.horizontal, 20)
            .background(field.opacity(configuration.isPressed ? 0.7 : 1))
            .contentShape(Rectangle())
    }
}
