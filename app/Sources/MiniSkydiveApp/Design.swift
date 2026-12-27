import AppKit
import MiniSkydiveKit
import SwiftUI

// MARK: - Colour

enum Ink {
    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { look in
            NSColor(hex: look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
    }

    static let paper = pair(0xFFFFFF, 0x141414)
    static let text = pair(0x111111, 0xF5F5F5)
    static let quiet = pair(0x6B6B6B, 0xA0A0A0)
    static let rule = pair(0xDCDCDC, 0x363636)
    /// Encore is acting or watching. Nothing else.
    static let red = pair(Swiss.redHex, 0xFF4A4D)
    /// Behind white text the red stays dark enough to read in both appearances.
    static let redField = Color(nsColor: Swiss.red)
}

// MARK: - Type. Four sizes, two weights.

extension Font {
    private static func swiss(_ size: CGFloat, _ weight: Swiss.Weight) -> Font { .custom(weight.rawValue, fixedSize: size) }
    static let title = swiss(32, .bold)
    static let head = swiss(20, .bold)
    static let lead = swiss(15, .regular)
    static let leadBold = swiss(15, .bold)
    static let body13 = swiss(13, .regular)
    static let body13Bold = swiss(13, .bold)
}

// MARK: - Grid. Every screen hangs its text from the same kind of column.

enum Grid8 {
    static let barWidth: CGFloat = 640
    static let barHeight: CGFloat = 56
    static let barLabelX: CGFloat = 44     // after the repeat sign
    static let barTextX: CGFloat = 152
    static let barMargin: CGFloat = 20

    static let window = CGSize(width: 760, height: 560)
    static let pageNavX: CGFloat = 32
    static let pageTextX: CGFloat = 208
    static let pageLabelWidth: CGFloat = 144
    static let pageInfoWidth: CGFloat = 28
    static let pageMargin: CGFloat = 40
}

struct Rule: View {
    var body: some View { Rectangle().fill(Ink.rule).frame(height: 1) }
}

// MARK: - The repeat sign as the panel's leading edge

/// Thick bar and thin bar run the full height; the dots sit on the input line and take turns while Encore works.
struct RepeatEdge: View {
    var active: Bool
    var moving: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let ink = active ? Ink.red : Ink.text
        HStack(alignment: .bottom, spacing: 4) {
            Rectangle().fill(ink).frame(width: 8)
            Rectangle().fill(ink).frame(width: 2)
            Group {
                if moving && !reduceMotion {
                    TimelineView(.periodic(from: .now, by: 0.4)) { clock in
                        dots(ink, up: Int(clock.date.timeIntervalSinceReferenceDate / 0.4) % 2 == 0)
                    }
                } else {
                    dots(ink, up: nil)
                }
            }
            .frame(height: Grid8.barHeight)
            .padding(.leading, 2)
        }
        .accessibilityHidden(true)
    }

    private func dots(_ ink: Color, up: Bool?) -> some View {
        VStack(spacing: 6) {
            Circle().fill(ink).frame(width: 6, height: 6).opacity(up == false ? 0.25 : 1)
            Circle().fill(ink).frame(width: 6, height: 6).opacity(up == true ? 0.25 : 1)
        }
    }
}

// MARK: - Controls

struct BlockButton: ButtonStyle {
    enum Kind { case solid, stop, outline }
    var kind: Kind = .solid
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body13Bold)
            .foregroundStyle(kind == .outline ? Ink.text : kind == .stop ? .white : Ink.paper)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(kind == .outline ? Color.clear : kind == .stop ? Ink.redField : Ink.text)
            .overlay(Rectangle().strokeBorder(kind == .outline ? Ink.text : .clear, lineWidth: 1))
            .opacity(!enabled ? 0.35 : configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

/// A word you can click. Underlined on hover, so it reads as an action without a box.
struct WordButton: ButtonStyle {
    var color: Color = Ink.quiet
    func makeBody(configuration: Configuration) -> some View { Word(configuration: configuration, color: color) }

    private struct Word: View {
        let configuration: Configuration
        let color: Color
        @State private var hovering = false
        var body: some View {
            configuration.label
                .font(.body13)
                .foregroundStyle(hovering ? Ink.text : color)
                .underline(hovering)
                .lineLimit(1)
                .fixedSize()
                .padding(.vertical, 6)
                .opacity(configuration.isPressed ? 0.6 : 1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

struct BlockSwitch: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Rectangle().fill(configuration.isOn ? Ink.text : Ink.paper)
                Rectangle().strokeBorder(Ink.text, lineWidth: 1)
                Rectangle().fill(configuration.isOn ? Ink.paper : Ink.text).frame(width: 14, height: 12).padding(4)
            }
            .frame(width: 40, height: 20)
            .animation(.easeOut(duration: 0.12), value: configuration.isOn)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.35)
        // The row already shows the name; VoiceOver still gets a real, named switch.
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// Choices as words on one line. The chosen one is bold and underlined.
struct WordPicker<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]

    var body: some View {
        HStack(spacing: 20) {
            ForEach(options, id: \.0) { value, name in
                let on = value == selection
                Button { selection = value } label: {
                    // The hidden bold copy keeps the words from moving when the choice changes.
                    ZStack(alignment: .leading) {
                        Text(name).font(.body13Bold).hidden()
                        Text(name).font(on ? .body13Bold : .body13).foregroundStyle(on ? Ink.text : Ink.quiet)
                    }
                    .padding(.vertical, 5)
                    .overlay(alignment: .bottom) { Rectangle().fill(on ? Ink.text : .clear).frame(height: 2) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// Text on a line. The line thickens where you are typing.
struct LineField: View {
    let prompt: String
    @Binding var text: String
    var secure = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if secure { SecureField("", text: $text, prompt: hint) } else { TextField("", text: $text, prompt: hint) }
        }
        .textFieldStyle(.plain)
        .font(.body13)
        .foregroundStyle(Ink.text)
        .focused($focused)
        .padding(.vertical, 5)
        .overlay(alignment: .bottom) {
            Rectangle().fill(focused ? Ink.text : Ink.rule).frame(height: focused ? 2 : 1)
        }
        .accessibilityLabel(prompt)
    }

    private var hint: Text { Text(prompt).foregroundColor(Ink.quiet) }
}

// MARK: - Window page: names of sections on the left, one section on the right

struct Page<Section: Hashable, Content: View>: View {
    let sections: [(Section, String)]
    @Binding var current: Section
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(sections, id: \.0) { id, name in
                    let on = id == current
                    Button { current = id } label: {
                        Text(name)
                            .font(on ? .leadBold : .lead)
                            .foregroundStyle(on ? Ink.text : Ink.quiet)
                            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.leading, Grid8.pageNavX)
            .padding(.trailing, 16)
            .padding(.top, 62)
            .frame(width: Grid8.pageTextX, alignment: .leading)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(sections.first { $0.0 == current }?.1 ?? "")
                        .font(.title)
                        .kerning(-0.8)
                        .foregroundStyle(Ink.text)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.bottom, 26)
                    Rectangle().fill(Ink.text).frame(height: 1)
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 54)
                .padding(.trailing, Grid8.pageMargin)
                .padding(.bottom, 40)
            }
        }
        .frame(minWidth: Grid8.window.width, maxWidth: .infinity, minHeight: Grid8.window.height, maxHeight: .infinity, alignment: .topLeading)
        .background(Ink.paper)
        .ignoresSafeArea()
    }
}

/// An explanation for whoever wants one, out of the way for everyone else.
struct Info: View {
    let name: String
    let words: String
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            Text("i")
                .font(.body13Bold)
                .foregroundStyle(open ? Ink.text : Ink.quiet)
                .frame(width: 18, height: 18)
                .overlay(Circle().strokeBorder(open ? Ink.text : Ink.quiet, lineWidth: 1))
                .frame(width: Grid8.pageInfoWidth, height: 28, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name.isEmpty ? "More information" : "About \(name)")
        .accessibilityHint(words)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            Text(words)
                .font(.body13)
                .lineSpacing(2)
                .foregroundStyle(Ink.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading)
                .padding(16)
        }
    }
}

/// One setting on one line: its name in the first column, the control in the second, and a rule.
/// `info` explains it behind the "i" in the last column. `note` is only for what is going on right now, such as a problem.
struct PageRow<Control: View>: View {
    let name: String
    var info: String? = nil
    var note: String? = nil
    @ViewBuilder var control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                Text(name)
                    .font(.body13Bold)
                    .foregroundStyle(Ink.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: Grid8.pageLabelWidth - 16, alignment: .leading)
                    .padding(.trailing, 16)
                    .padding(.top, 6)
                VStack(alignment: .leading, spacing: 6) {
                    control.frame(minHeight: 28, alignment: .leading)
                    if let note {
                        Text(note)
                            .font(.body13)
                            .lineSpacing(2)
                            .foregroundStyle(Ink.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // The column is there on every row, so that all lines end in the same place.
                Group { if let info { Info(name: name, words: info) } else { Color.clear } }
                    .frame(width: Grid8.pageInfoWidth, height: 28)
                    .padding(.leading, 8)
            }
            .padding(.vertical, 10)
            Rule()
        }
    }
}

/// An empty page says what will be here and how to get it.
struct PageNote: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.lead)
            .lineSpacing(3)
            .foregroundStyle(Ink.text)
            .frame(maxWidth: 400, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 16)
    }
}

func seconds(_ value: Double) -> String { String(format: value < 9.95 ? "%.1f s" : "%.0f s", value) }
