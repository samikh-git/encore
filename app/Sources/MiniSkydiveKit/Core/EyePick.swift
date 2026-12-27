// Part of the Encore project (2026-12-25): picking with the eyes. Only numbers in, only a place out: no camera here.
import Foundation

/// What one picture says about the eyes, as Google's model sees them.
public struct EyeSample: Equatable, Codable, Sendable {
    /// Iris across and up from the middle between the corners, the model's own guess at both, and how open the eye is.
    /// Measured in eye widths, so the distance to the screen hardly matters.
    public var iris: [Double]?
    /// Where the model saw the eyes and the face.
    public var marks: EyeMarks?
    public static let count = 5
    /// Eyes that look at the bottom of the screen are at 0.12 to 0.17.
    public static let closed = 0.07

    public init(iris: [Double]? = nil, marks: EyeMarks? = nil) { self.iris = iris; self.marks = marks }

    var isOpen: Bool { iris.map { $0.count == Self.count && $0[4] > Self.closed && $0.allSatisfy(\.isFinite) } ?? false }
}

func median(_ all: [Double]) -> Double { all.sorted()[all.count / 2] }

/// Looking well past an edge of the screen picks. On the screen the camera can hardly tell two places apart, but this far out it can.
public enum FarLook: Int, CaseIterable, Sendable { case left, right, up }

/// What is worth knowing the next time: where your eyes rest, and how far they go when you look past each edge.
public struct EyeHabits: Equatable, Codable, Sendable {
    /// Sideways and up. Nil until it has seen you.
    var rest: [Double]?
    /// In the order of `FarLook`. The first numbers come from two recordings of one person.
    var reach = [0.11, 0.11, 0.142]
    /// A short look never makes it so careless that reading would pick.
    static let least = [0.1, 0.1, 0.133], most = 0.3

    public init() {}

    mutating func learn(_ look: FarLook, _ far: Double) {
        guard far.isFinite else { return }
        let i = look.rawValue
        reach[i] = min(Self.most, max(Self.least[i], reach[i] + (far - reach[i]) / 4))
    }

    /// Saved numbers that can't be right don't count.
    public var isUsable: Bool {
        reach.count == FarLook.allCases.count && zip(reach, Self.least).allSatisfy { $0 >= $1 && $0 <= Self.most }
            && (rest.map { $0.count == 2 && $0.allSatisfy { abs($0) < 1 } } ?? true)
    }
}

public enum GazeState: Equatable, Sendable {
    case noEyes
    /// Watching. Nothing fills yet.
    case ready
    case holding(Int, progress: Double)
    case picked(Int)

    /// How far a place has filled.
    public func progress(_ place: Int) -> Double {
        if case .holding(place, let part) = self { return part }
        return 0
    }
}

/// You look past the edge a choice points to, it fills up, and then it is picked. There is no setup: what counts is how far your eyes are from
/// where they rest, and that is followed all the time, because it differs each time you sit down.
public struct GazePicker: Equatable, Sendable {
    static let holdS = 1.2
    static let runHoldS = 1.8    // "Do it" takes longer, because it can't be taken back
    static let dipS = 0.25       // a look that has begun survives a shaky moment
    static let blinkS = 0.35
    static let smoothN = 5
    static let backS = 0.4       // each screen begins with the eyes back on it, so one long look never answers two
    /// Where the eyes rest is the middle of this much looking. What last time taught counts for the first two seconds.
    static let restS = 10.0, fewest = 15, fromLastTime = 30
    /// How much of your usual reach begins a look, and how much of that keeps it going.
    static let begins = 0.6, stays = 0.75
    /// Eyes that roam widely while reading have to go this much further than that, but never nearly all the way.
    static let beyondReading = 2.0, atMost = 0.8
    /// With the head turned as well, you look at something else. In degrees; picking moved a real head by 3, a whole test by 10.
    static let turned = 12.0, elsewhereS = 4.0

    /// `at` is sideways and up, `face` where the head points.
    private struct Row: Equatable { var t: Double, at: [Double], face: [Double]? }
    /// The middle of the calm rows, and how far reading goes to either side of it.
    private struct Rest: Equatable { var t: Double, at: [Double], room: [Double], face: [Double]? }
    private struct Look: Equatable { var way: FarLook, since: Double, good: Double }
    private struct Pick: Equatable { var way: FarLook, far: Double }

    private var known: EyeHabits
    private var screen: PickScreen?
    private var recent: [Row] = []
    /// The last seconds in which you looked at the screen. Their middle is where your eyes rest.
    private var calm: [Row] = []
    private var calmSince: Double?
    /// The middle of those, for the eyes and the face. Taken a few times a second.
    private var usual: Rest?
    private var backSince: Double?, isBack = false
    private var elsewhereSince: Double?
    private var isFar = false
    private var look: Look?
    private var lastSeen: Double?
    /// The pick by eye that is just happening, and the one before it. Only what comes next says whether that was right.
    private var waiting: Pick?, before: Pick?
    private var state = GazeState.ready

    public init(_ known: EyeHabits = EyeHabits()) { self.known = known }

    /// What to remember for the next time.
    public var habits: EyeHabits {
        var all = known
        if let since = calmSince, let last = calm.last, last.t - since > 3 { all.rest = Self.rest(calm).at }  // seen long enough
        return all
    }

    /// Nil while there is nothing to answer.
    public mutating func show(_ screen: PickScreen?) {
        self.screen = screen
        (backSince, isBack, look, state) = (nil, false, nil, .ready)
    }

    public mutating func feed(_ sample: EyeSample?, at t: Double) -> GazeState {
        state = next(sample, at: t)
        return state
    }

    private mutating func next(_ sample: EyeSample?, at t: Double) -> GazeState {
        let gap = lastSeen.map { t - $0 } ?? .infinity
        guard let sample, sample.isOpen, let row = Self.row(sample, t) else {
            if gap < Self.blinkS { if case .picked = state { return .ready }; return state }
            (look, backSince) = (nil, nil)
            return .noEyes
        }
        if gap > Self.blinkS { (look, recent) = (nil, []) }
        lastSeen = t
        recent = recent.suffix(Self.smoothN - 1) + [row]
        if calm.isEmpty, let rest = known.rest { calm = Array(repeating: Row(t: t, at: rest, face: nil), count: Self.fromLastTime) }  // begins where you sat last time
        guard recent.count == Self.smoothN else { return .ready }
        guard calm.count >= Self.fewest else { rest(row); return .ready }

        if usual == nil || t - usual!.t > 0.3 {
            usual = Self.rest(calm)
            usual!.t = t
        }
        let here = Self.middle(recent.map(\.at)), off = [here[0] - usual!.at[0], here[1] - usual!.at[1]]
        // The keys are elsewhere too.
        if isTurned || off[1] < -limit(.up) {
            (look, backSince, isFar) = (nil, nil, true)
            elsewhereSince = elsewhereSince ?? t
            if t - elsewhereSince! > Self.elsewhereS { startOver() }  // it stays that way: you or the Mac moved
            return .ready
        }
        elsewhereSince = nil
        let near = way(off, Self.stays), begun = way(off, 1)
        isFar = begun != nil
        if isFar { backSince = nil } else {
            if near == nil { rest(row) }
            backSince = backSince ?? t
            if t - backSince! >= Self.backS { isBack = true }
        }
        guard let screen, isBack else { return .ready }

        if var going = look {
            if near == going.way { going.good = t; look = going }
            if t - going.good > Self.dipS { look = nil }
        }
        guard let going = look, let place = screen.place(at: going.way) else {
            look = nil
            guard let begun, let place = screen.place(at: begun) else { return .ready }
            look = Look(way: begun, since: t, good: t)
            return .holding(place, progress: 0)
        }
        let held = t - going.since, needed = screen.runs(place) ? Self.runHoldS : Self.holdS
        guard held >= needed, going.good == t else { return .holding(place, progress: min(1, held / needed)) }
        look = nil
        waiting = Pick(way: going.way, far: Self.far(off)[going.way.rawValue])
        return .picked(place)
    }

    /// Something was picked, by eye or by hand. The pick by eye before it was right, unless this takes it back.
    public mutating func picked(byEye: Bool, takesBack: Bool, runs: Bool) {
        let mine = byEye ? waiting : nil
        if let before, !takesBack { known.learn(before.way, before.far) }
        before = runs ? nil : mine
        if runs, let mine { known.learn(mine.way, mine.far) }
        waiting = nil
        // A hand on the keys means you see the screen. If that reads as looking away, the middle is wrong.
        if !byEye, isFar { startOver() }
    }

    private mutating func rest(_ row: Row) {
        calmSince = calmSince ?? row.t
        calm.removeFirst(calm.prefix { row.t - $0.t >= Self.restS }.count)
        calm.append(row)
    }

    private mutating func startOver() { (calm, calmSince, usual, elsewhereSince, isFar, look, known.rest) = ([], nil, nil, nil, false, nil, nil) }

    /// The one it goes furthest towards, against what it takes to begin.
    private func way(_ off: [Double], _ part: Double) -> FarLook? {
        let far = Self.far(off), best = FarLook.allCases.max { far[$0.rawValue] / limit($0) < far[$1.rawValue] / limit($1) }!
        return far[best.rawValue] > limit(best) * part ? best : nil
    }
    private func limit(_ look: FarLook) -> Double {
        let reach = known.reach[look.rawValue], room = usual?.room[look == .up ? 1 : 0] ?? 0
        return min(reach * Self.atMost, max(reach * Self.begins, room * Self.beyondReading))
    }
    private static func far(_ off: [Double]) -> [Double] { [-off[0], off[0], off[1]] }

    private var isTurned: Bool {
        let now = recent.compactMap(\.face)
        guard now.count >= 3, let b = usual?.face else { return false }
        let a = Self.middle(now)
        func dot(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }
        let long = (dot(a, a) * dot(b, b)).squareRoot()
        return long > 0 && dot(a, b) / long < cos(Self.turned * .pi / 180)
    }

    /// The place of the iris and the model's own guess say the same in different ways. Together they tremble less.
    private static func row(_ s: EyeSample, _ t: Double) -> Row? {
        s.iris.map { n in Row(t: t, at: [(n[2] - n[0]) / 2, (n[3] + 1.6 * n[1]) / 2], face: s.marks.map { Array($0.numbers.suffix(3)) }) }
    }
    private static func rest(_ calm: [Row]) -> Rest {
        var at: [Double] = [], room: [Double] = []
        for j in [0, 1] {
            let all = calm.map { $0.at[j] }.sorted(), middle = all[all.count / 2]
            at.append(middle)
            room.append(max(middle - all[all.count * 15 / 100], all[all.count * 85 / 100] - middle))
        }
        let faces = calm.compactMap(\.face)
        return Rest(t: 0, at: at, room: room, face: faces.count >= fewest ? middle(faces) : nil)
    }
    private static func middle(_ rows: [[Double]]) -> [Double] { rows[0].indices.map { j in median(rows.map { $0[j] }) } }
}
