// Part of the Encore project (2026-12-26): which places can the camera tell apart best, on the screen and past its edges? Only numbers in: no camera here.
import Foundation

/// A place to look at. The far ones lie well past the screen's edge.
public enum Spot: String, Codable, CaseIterable, Sendable {
    case top, bottom, left, right, farUp, farLeft, farRight
    /// Never a choice: you look there to press a key, so it must not be taken for one.
    case keyboard

    public static let choices = allCases.filter { $0 != .keyboard }
    public var isFar: Bool { [.farUp, .farLeft, .farRight, .keyboard].contains(self) }
    public var name: String {
        switch self {
        case .top: return "Top"
        case .bottom: return "Bottom"
        case .left: return "Left edge"
        case .right: return "Right edge"
        case .farUp: return "Far up"
        case .farLeft: return "Far left"
        case .farRight: return "Far right"
        case .keyboard: return "Keyboard"
        }
    }
}

/// Every spot a few times, each time from the middle. What counts is how much the eyes changed since the look at the middle just before,
/// because the numbers themselves shift each time you sit down.
public struct SpotTest: Equatable, Sendable {
    public enum Step: Equatable, Sendable { case intro, middle(Int), look(Int), done, failed(String) }
    /// Numbers only. `look` counts all looks.
    public struct Seen: Codable, Equatable, Sendable { var t: Double, look: Int, isMiddle: Bool, iris: [Double]?, marks: EyeMarks? }

    public static let rounds = 3
    static let middleS = 1.3, restS = 0.6     // the way back takes time, so only the end of it counts
    static let lookS = 2.4, settleS = 1.4    // reading the name takes about a second
    static let stuckS = 12.0, fewest = 5

    public private(set) var step: Step = .intro
    public private(set) var sees = false
    public private(set) var since = 0.0
    public private(set) var result: SpotResult?
    public private(set) var seen: [Seen] = []
    public let order: [Spot]
    /// Of the screen, in millimetres.
    public let width: Double, height: Double
    /// The test before this one, to see what still holds after sitting down again.
    private let before: Report?

    public init(width: Double, height: Double, before: Report? = nil) {
        var luck = SystemRandomNumberGenerator()
        self.init(width: width, height: height, before: before, luck: &luck)
    }

    /// `luck` draws the order. A test brings its own, so that a run can be repeated.
    init(width: Double, height: Double, before: Report? = nil, luck: inout some RandomNumberGenerator) {
        (self.width, self.height) = (width, height)
        self.before = before
        var all: [Spot] = []
        for _ in 0..<Self.rounds {
            var round = Spot.allCases.shuffled(using: &luck)
            if round.first == all.last { round.swapAt(0, 1) }
            all += round
        }
        order = all
    }

    public var isRunning: Bool { switch step { case .middle, .look: return true; default: return false } }
    /// The spot to look at now. Not told while the middle is measured: once you know it, your eyes are on their way.
    public var spot: Spot? { if case .look(let i) = step { return order[i] }; return nil }

    /// Where a spot on the screen is, as a part of its width and height.
    public func part(_ spot: Spot) -> (x: Double, y: Double)? {
        switch spot {
        case .top: return (0.5, 0.15)
        case .bottom: return (0.5, 0.85)
        case .left: return (0.1, 0.5)
        case .right: return (0.9, 0.5)
        default: return nil
        }
    }

    public mutating func begin(at t: Double) {
        guard step == .intro else { return }
        (step, since) = (.middle(0), t)
    }

    public mutating func feed(_ sample: EyeSample?, at t: Double) {
        sees = sample?.isOpen ?? false
        switch step {
        case .middle(let i):
            keep(sample, t, i, true)
            if t - since > Self.stuckS { step = .failed("The camera couldn’t see your eyes well enough. More light on your face may help."); return }
            guard t - since >= Self.middleS, SpotScore.open(seen, i, middle: true).count >= Self.fewest else { return }
            (step, since) = (.look(i), t)
        case .look(let i):
            keep(sample, t, i, false)
            // Never waits: eyes that can't be seen there are an answer too.
            guard t - since >= Self.lookS else { return }
            (step, since) = (i + 1 < order.count ? .middle(i + 1) : .done, t)
            if step == .done { result = SpotScore.result(report, before: before) }
        default: return
        }
    }

    private mutating func keep(_ sample: EyeSample?, _ t: Double, _ i: Int, _ isMiddle: Bool) {
        seen.append(Seen(t: t - since, look: i, isMiddle: isMiddle, iris: sample?.iris, marks: sample?.marks))
    }

    /// What is kept of a test. Numbers only.
    public struct Report: Codable, Equatable, Sendable {
        /// The first version told the spot too early, so its middles can't be used. It had no number and isn't read.
        var version = 2
        var width: Double, height: Double, order: [Spot], samples: [Seen]
        public var result: SpotResult?
    }
    public var report: Report { Report(width: width, height: height, order: order, samples: seen, result: result) }
}

public struct SpotResult: Codable, Equatable, Sendable {
    public struct Line: Codable, Equatable, Sendable {
        public var spot: Spot
        /// In how many of all moments it was told apart from the middle and the keyboard, 0 to 1.
        public var right: Double
        /// The same, going only by what the test before taught.
        public var later: Double?
        /// How far the eyes go there, against how much they tremble.
        public var clear: Double
    }
    /// Several spots that would be used together.
    public struct Group: Codable, Equatable, Sendable {
        public var spots: [Spot]
        /// Of the spot told apart worst.
        public var right: Double
        public var clear: Double
        public var isReliable: Bool { clear >= SpotResult.chance }
    }
    /// Clearness that comes about by chance. Of 40 simulated people whose camera missed sideways looks, the clearest had 4.6, and of those it did see, nearly all had over 15.
    static let chance = 5.0
    /// The best first.
    public var lines: [Line]
    public var pair: Group, three: Group
}

enum SpotScore {
    /// The least each number trembles, so a lucky quiet moment doesn't count as certainty.
    private static let floor = [0.004, 0.004, 0.004, 0.004, 0.008]
    private static let window = 5

    /// One look: how the numbers differ from the middle just before, a third of a second at a time.
    struct Look {
        let spot: Spot?
        let round: Int, moments: [[Double]], missed: Int
    }

    /// The part of a look that counts, with open eyes.
    static func open(_ seen: [SpotTest.Seen], _ i: Int, middle: Bool) -> [[Double]] {
        let from = middle ? SpotTest.middleS - SpotTest.restS : SpotTest.settleS
        return seen.filter { $0.look == i && $0.isMiddle == middle && $0.t >= from }.compactMap { EyeSample(iris: $0.iris).isOpen ? $0.iris : nil }
    }

    private static func middle(_ rows: [[Double]]) -> [Double]? {
        rows.isEmpty ? nil : rows[0].indices.map { j in median(rows.map { $0[j] }) }
    }

    /// Nil is the middle itself: how far the eyes stray from one look at it to the next.
    static func looks(_ r: SpotTest.Report) -> [Look] {
        let perRound = Spot.allCases.count
        var all: [Look] = [], last: [Double]?
        for (i, spot) in r.order.enumerated() {
            let rest = open(r.samples, i, middle: true)
            guard let base = middle(rest) else { continue }
            func moments(_ rows: [[Double]], from: [Double]) -> [[Double]] {
                stride(from: 0, to: rows.count - window + 1, by: window).compactMap { k in middle(Array(rows[k..<k + window])).map { zip($0, from).map { $0 - $1 } } }
            }
            if let last { all.append(Look(spot: nil, round: i / perRound, moments: moments(rest, from: last), missed: 0)) }
            last = base
            let there = r.samples.filter { $0.look == i && !$0.isMiddle && $0.t >= SpotTest.settleS }.count
            let good = moments(open(r.samples, i, middle: false), from: base)
            // Moments without eyes, as when the lids shut, can't be recognised.
            all.append(Look(spot: spot, round: i / perRound, moments: good, missed: max(good.isEmpty ? 1 : 0, there / window - good.count)))
        }
        return all
    }

    /// What some looks teach: the usual change for each place, and the tremble.
    private struct Known {
        private struct Place { let spot: Spot?, at: [Double], squares: [Double], count: Double }
        private var places: [Place], tremble: [Double] = []

        init(_ looks: [Look]) {
            places = (Spot.allCases + [nil]).compactMap { spot in
                let mine = looks.filter { $0.spot == spot }.flatMap(\.moments)
                guard let at = SpotScore.middle(mine) else { return nil }
                return Place(spot: spot, at: at, squares: at.indices.map { j in mine.reduce(0) { $0 + pow($1[j] - at[j], 2) } }, count: Double(mine.count))
            }
        }

        /// Only these to choose from, next to the middle and the keyboard.
        func among(_ spots: [Spot]) -> Known {
            var some = self
            some.places = places.filter { p in p.spot.map { $0 == .keyboard || spots.contains($0) } ?? true }
            let count = some.places.reduce(0) { $0 + $1.count }
            some.tremble = SpotScore.floor.indices.map { j in max(SpotScore.floor[j], (some.places.reduce(0) { $0 + $1.squares[j] } / max(1, count)).squareRoot()) }
            return some
        }

        func knows(_ spot: Spot) -> Bool { places.contains { $0.spot == spot } }
        private func apart(_ a: [Double], _ b: [Double]) -> Double {
            var sum = 0.0
            for j in a.indices { let off = (a[j] - b[j]) / tremble[j]; sum += off * off }
            return sum.squareRoot()
        }
        func nearest(_ moment: [Double]) -> Spot? {
            var best = (far: Double.infinity, spot: Spot?.none)
            for p in places { let far = apart(p.at, moment); if far < best.far { best = (far, p.spot) } }
            return best.spot
        }
        /// Between the two that are hardest to tell apart. A choice always counts, the middle against the keyboard doesn't.
        var clear: Double {
            var least = Double.infinity
            for (i, a) in places.enumerated() { for b in places[..<i] where [a.spot, b.spot].contains(where: { $0 != nil && $0 != .keyboard }) { least = min(least, apart(a.at, b.at)) } }
            return least.isFinite ? least : 0
        }
    }

    /// How often each of these is recognised, also against the middle and the keyboard. `known` is what each round is judged by.
    private static func right(_ spots: [Spot], _ looks: [Look], _ known: [Known]) -> [Double] {
        let some = known.map { $0.among(spots) }
        var hits = [Double](repeating: 0, count: spots.count), count = hits
        for look in looks {
            let known = some[look.round]
            if let i = spots.firstIndex(where: { $0 == look.spot }) {
                count[i] += Double(look.moments.count + look.missed)
                if known.knows(spots[i]) { hits[i] += Double(look.moments.filter { known.nearest($0) == look.spot }.count) }
            } else if look.spot == nil || look.spot == .keyboard {
                // Taking a rest or the keyboard for a choice is as bad as missing it.
                for moment in look.moments { if let taken = known.nearest(moment), let i = spots.firstIndex(of: taken) { count[i] += 1 } }
            }
        }
        return zip(hits, count).map { $1 > 0 ? $0 / $1 : 0 }
    }

    static func result(_ report: SpotTest.Report, before: SpotTest.Report?) -> SpotResult {
        let now = looks(report), all = Known(now)
        // Judged only by looks it did not learn from: the other rounds, or the test before.
        let others = (0..<SpotTest.rounds).map { round in Known(now.filter { $0.round != round }) }
        let old = before.map { b in [Known](repeating: Known(looks(b)), count: SpotTest.rounds) }
        func clear(_ spots: [Spot]) -> Double { spots.allSatisfy(all.knows) ? all.among(spots).clear : 0 }
        /// What may be chance comes last. Rounded, so that one lucky moment doesn't beat a clearly bigger move.
        func better(_ a: (Double, Double), _ b: (Double, Double)) -> Bool {
            if (a.1 >= SpotResult.chance) != (b.1 >= SpotResult.chance) { return a.1 > b.1 }
            let (x, y) = ((a.0 * 20).rounded(), (b.0 * 20).rounded())
            return x == y ? a.1 > b.1 : x > y
        }
        let lines = Spot.choices.map { s in
            SpotResult.Line(spot: s, right: right([s], now, others)[0], later: old.map { right([s], now, $0)[0] }, clear: clear([s]))
        }.sorted { better((min($0.right, $0.later ?? 1), $0.clear), (min($1.right, $1.later ?? 1), $1.clear)) }
        func best(_ n: Int) -> SpotResult.Group {
            groups(Spot.choices, n).map { g in
                let r = right(g, now, others) + (old.map { right(g, now, $0) } ?? [])
                return SpotResult.Group(spots: g, right: r.min()!, clear: clear(g))
            }.sorted { better(($0.right, $0.clear), ($1.right, $1.clear)) }[0]
        }
        return SpotResult(lines: lines, pair: best(2), three: best(3))
    }

    static func groups(_ all: [Spot], _ n: Int) -> [[Spot]] {
        guard n > 0 else { return [[]] }
        return all.indices.flatMap { i in groups(Array(all[(i + 1)...]), n - 1).map { [all[i]] + $0 } }
    }
}
