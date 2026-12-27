// Part of the Encore project (2026-12-26): the spot test. Which places on and around the screen does Encore tell apart best?
import MiniSkydiveKit
import SwiftUI

struct SpotTestView: View {
    @ObservedObject var eyes: EyeControl

    var body: some View {
        GeometryReader { area in
            ZStack {
                Ink.paper
                if let test = eyes.spots {
                    switch test.step {
                    case .intro: intro
                    case .middle: DotMark(since: test.since)
                    case .look: if let spot = test.spot { target(spot, test, area.size); name(spot) }
                    case .done: if let found = test.result { results(found) }
                    case .failed(let why): message(why, start: "Try again") { eyes.startSpots() }
                    }
                }
            }
        }
        .ignoresSafeArea()
    }

    private var intro: some View {
        message("Look at the dot. When a place shows, look there until the sound.",
                "24 looks, about 90 seconds, with sound on. Sit as you usually do, and move your eyes more than your head. For the far ones, look well past the edge of the screen, as far as is comfortable. The camera is on only during the test. Its picture stays on this Mac and is never saved. Esc closes it.",
                start: "Start") { eyes.beginSpots() }
    }

    private func message(_ title: String, _ text: String? = nil, start: String, _ go: @escaping () -> Void) -> some View {
        EyeTestMessage(title: title, text: text, start: start, go: go) { eyes.closeSpots() }
    }

    private func name(_ spot: Spot) -> some View {
        VStack(spacing: 16) {
            Image(systemName: Self.arrow(spot)).font(.title)
            Text(spot.name).font(.title)
        }
        .foregroundStyle(Ink.text)
    }

    /// A dot on the screen, or a red edge to look past.
    @ViewBuilder private func target(_ spot: Spot, _ test: SpotTest, _ size: CGSize) -> some View {
        if let at = test.part(spot) {
            DotMark(since: test.since).position(x: at.x * size.width, y: at.y * size.height)
        } else {
            let isTall = spot == .farLeft || spot == .farRight
            Rectangle().fill(Ink.redField)
                .frame(width: isTall ? 16 : nil, height: isTall ? nil : 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: Self.edge(spot))
        }
    }

    private static func edge(_ spot: Spot) -> Alignment {
        switch spot {
        case .farUp: return .top
        case .farLeft: return .leading
        case .farRight: return .trailing
        default: return .bottom
        }
    }

    private static func arrow(_ spot: Spot) -> String {
        switch spot {
        case .top, .farUp: return "arrow.up"
        case .bottom, .keyboard: return "arrow.down"
        case .left, .farLeft: return "arrow.left"
        case .right, .farRight: return "arrow.right"
        }
    }

    // MARK: Results

    private func results(_ found: SpotResult) -> some View {
        let again = found.lines.contains { $0.later != nil }
        return VStack(alignment: .leading, spacing: 16) {
            Text(found.pair.isReliable ? "Best two: \(Self.names(found.pair)). Told apart \(Self.part(found.pair.right)) of the time" : "No two places are clear enough yet").font(.title).foregroundStyle(Ink.text)
            Text("\(found.three.isReliable ? "Best three: \(Self.names(found.three)), \(Self.part(found.three.right)). " : "")The table shows how often each place was told apart from the middle and the keyboard\(again ? ", also going only by your test before this one" : ""), and how far your eyes go there compared with how much they tremble. Below 5 it may be chance.").font(.body13).foregroundStyle(Ink.text)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                GridRow { Text("Place"); Text("Told apart"); if again { Text("By the last test") }; Text("Clearness") }.font(.body13Bold)
                Rule()
                ForEach(found.lines, id: \.spot) { line in
                    GridRow {
                        Text(line.spot.name); Text(Self.part(line.right))
                        if again { Text(line.later.map(Self.part) ?? "") }
                        Text(line.clear.formatted(.number.precision(.fractionLength(1))))
                    }
                    .font(found.pair.isReliable && found.pair.spots.contains(line.spot) ? .body13Bold : .body13)
                }
            }
            .foregroundStyle(Ink.text)
            .monospacedDigit()
            HStack(spacing: 16) {
                Button("Again") { eyes.startSpots() }.buttonStyle(BlockButton())
                Button("Close") { eyes.closeSpots() }.buttonStyle(WordButton())
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: DotTestView.sheet, alignment: .leading)
    }

    static func names(_ group: SpotResult.Group) -> String { group.spots.map { $0.name.lowercased() }.formatted(.list(type: .and).locale(Locale(identifier: "en"))) }
    static func part(_ p: Double) -> String { p.formatted(.percent.precision(.fractionLength(0)).locale(Locale(identifier: "en"))) }
}
