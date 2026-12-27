// Part of the Encore project (2026-12-26): the dot test. How well can Encore tell where on the screen you look?
import AppKit
import MiniSkydiveKit
import SwiftUI

/// Covers the screen under the camera, because the dots go to its edges. Esc closes it.
final class EyeTestWindow: NSPanel {
    private let close: () -> Void

    init(_ name: String, _ view: some View, close: @escaping () -> Void) {
        self.close = close
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = name
        level = .screenSaver
        backgroundColor = .white
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = NSHostingView(rootView: view)
    }
    override var canBecomeKey: Bool { true }

    func present(on screen: NSScreen) {
        setFrame(screen.frame, display: true)
        orderFrontRegardless()
        makeKey()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == MiniSkydiveConstants.escapeKeyCode { close(); return }
        super.sendEvent(event)
    }
}

struct DotTestView: View {
    @ObservedObject var eyes: EyeControl
    static let sheet: CGFloat = 640

    var body: some View {
        GeometryReader { area in
            ZStack {
                Ink.paper
                if let test = eyes.dots {
                    switch test.step {
                    case .intro: intro
                    case .learn, .test: if let at = test.target { DotMark(since: test.since).position(x: at.x * area.size.width, y: at.y * area.size.height) }
                    case .done: results(test, area.size)
                    case .failed(let why): message(why, start: "Try again") { eyes.startDots() }
                    }
                    if test.isRunning, !test.sees { Text("Can’t see your eyes").font(.body13).foregroundStyle(Ink.quiet) }
                }
            }
        }
        .ignoresSafeArea()
    }

    private var intro: some View {
        message("Look at the middle of each red dot until it goes.",
                "19 dots, about 40 seconds. Sit as you usually do, and move your eyes more than your head. The camera is on only during the test. Its picture stays on this Mac and is never saved. Esc closes it.",
                start: "Start") { eyes.beginDots() }
    }

    private func message(_ title: String, _ text: String? = nil, start: String, _ go: @escaping () -> Void) -> some View {
        EyeTestMessage(title: title, text: text, start: start, go: go) { eyes.closeDots() }
    }

    // MARK: Results

    /// Behind the table: each dot as a ring, and a line to where the version without a setup thought you looked, before it heard where the dot was.
    private func results(_ test: DotTest, _ size: CGSize) -> some View {
        ZStack {
            if let best = test.shown {
                Canvas { canvas, _ in
                    for shot in best.shots {
                        let (a, b) = (test.part(shot.dot), test.part(shot.seen))
                        let dot = CGPoint(x: a.x * size.width, y: a.y * size.height), seen = CGPoint(x: b.x * size.width, y: b.y * size.height)
                        canvas.stroke(Path { $0.move(to: dot); $0.addLine(to: seen) }, with: .color(Ink.red), lineWidth: 1)
                        canvas.stroke(Path(ellipseIn: CGRect(x: dot.x - 10, y: dot.y - 10, width: 20, height: 20)), with: .color(Ink.text), lineWidth: 2)
                        canvas.fill(Path(ellipseIn: CGRect(x: seen.x - 6, y: seen.y - 6, width: 12, height: 12)), with: .color(Ink.red))
                    }
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 16) {
                    Text("Usually \(Self.cm(best.off)) off. \(Self.areas(best))").font(.title).foregroundStyle(Ink.text)
                    Text("Without a setup, it corrected itself after each dot: \(Self.cm(test.early)) off in the first five\(test.knewYou ? ", starting from what it learned last time," : "") and \(Self.cm(test.late)) in the last five. Rings are the last ten dots, red is where it thought you looked.").font(.body13).foregroundStyle(Ink.text)
                    table(test)
                    HStack(spacing: 16) {
                        Button("Again") { eyes.startDots() }.buttonStyle(BlockButton())
                        Button("Close") { eyes.closeDots() }.buttonStyle(WordButton())
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(Grid8.barMargin)
                .frame(width: Self.sheet, alignment: .leading)
                .background(Ink.paper)
                .overlay(Rectangle().strokeBorder(Ink.rule, lineWidth: 1))
            }
        }
    }

    private func table(_ test: DotTest) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
            GridRow { Text("Off by"); Text("In all"); Text("Sideways"); Text("Up or down") }.font(.body13Bold)
            Rule()
            ForEach(test.results, id: \.method) { result in
                GridRow {
                    Text(result.method.name)
                    Text(Self.cm(result.off)); Text(Self.cm(result.across)); Text(Self.cm(result.down))
                }
                .font(result.method == .live ? .body13Bold : .body13)
            }
        }
        .foregroundStyle(Ink.text)
        .monospacedDigit()
    }

    static func cm(_ mm: Double) -> String { "\((mm / 10).formatted(.number.precision(.fractionLength(1)))) cm" }

    static func areas(_ r: DotTest.Result) -> String {
        let all = r.columns * r.rows
        return all == 1 ? "Not enough for two areas yet." : "Enough for \(all) areas\(r.rows == 1 ? " side by side" : ", \(r.columns) across and \(r.rows) down")."
    }
}

/// What a test says before it begins, or when it couldn't.
struct EyeTestMessage: View {
    var title: String, text: String?, start: String, go: () -> Void, close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title).foregroundStyle(Ink.text)
            if let text { Text(text).font(.body13).foregroundStyle(Ink.text) }
            HStack(spacing: 16) {
                Button(start, action: go).buttonStyle(BlockButton())
                Button("Close", action: close).buttonStyle(WordButton())
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: DotTestView.sheet, alignment: .leading)
    }
}

/// Shrinks to its middle, which draws the eyes there.
struct DotMark: View {
    var since: Double
    var body: some View {
        TimelineView(.animation) { _ in
            let part = min(1, max(0, (ProcessInfo.processInfo.systemUptime - since) / 0.8))
            ZStack {
                Circle().fill(Ink.redField).frame(width: 64 - 40 * part, height: 64 - 40 * part)
                Circle().fill(.white).frame(width: 6, height: 6)
            }
        }
        .frame(width: 64, height: 64)
    }
}
