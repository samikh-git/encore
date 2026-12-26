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

// MARK: Settings

/// An explanation for whoever wants one, out of the way for everyone else.
struct Info: View {
    let words: String
    @State private var open = false
    init(_ words: String) { self.words = words }
    var body: some View {
        Button { open = true } label: {
            Text("i").font(.custom("HelveticaNeue-Bold", size: 13)).foregroundStyle(Ink.quiet)
                .frame(width: 20, height: 20).overlay(Circle().stroke(Ink.quiet, lineWidth: 1))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("More information").accessibilityHint(words)
        .popover(isPresented: $open) {
            Text(words).font(.small).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true)
                .padding(20).frame(width: 300, alignment: .leading).presentationCompactAdaptation(.popover)
        }
        #if DEBUG
        .task { if ProcessInfo.processInfo.environment["ENCORE_INFO"] != nil { try? await Task.sleep(for: .seconds(1)); open = true } }
        #endif
    }
}
/// A name, what it is set to, and somewhere to go.
struct SettingRow: View {
    let name: String
    var value = ""
    let action: () -> Void
    init(_ name: String, _ value: String = "", action: @escaping () -> Void) { (self.name, self.value, self.action) = (name, value, action) }
    var body: some View {
        VStack(spacing: 0) {
            Button(action: action) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(name).font(.leadBold).layoutPriority(1)
                    Spacer(minLength: 0)
                    Text(value).font(.lead).foregroundStyle(Ink.quiet).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, minHeight: 56).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Rule()
        }
    }
}
struct SettingToggle: View {
    let name: String
    var info: String?
    @Binding var on: Bool
    init(_ name: String, _ on: Binding<Bool>, info: String? = nil) { self.name = name; _on = on; self.info = info }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(name).font(.leadBold).accessibilityHidden(true)
                if let info { Info(info) }
                Spacer(minLength: 8)
                Toggle(name, isOn: $on).labelsHidden().tint(Ink.text)
            }
            .frame(minHeight: 56).padding(.trailing, 4)
            Rule()
        }
    }
}
/// A page of settings: its name, what is in it, and Done.
struct SettingPage<Content: View>: View {
    let title: String
    let close: () -> Void
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.title).padding(.top, 28).padding(.bottom, 24).accessibilityAddTraits(.isHeader)
                    Rule()
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize).scrollDismissesKeyboard(.interactively)
            Button("Done", action: close).buttonStyle(MainButton()).padding(.top, 16)
        }
        .foregroundStyle(Ink.text)
        .padding(EdgeInsets(top: 0, leading: 24, bottom: 16, trailing: 24))
        .background(Ink.paper.ignoresSafeArea())
    }
}
