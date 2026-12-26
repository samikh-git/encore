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

/// Where the three places are on the screen: one choice along the top, one along the bottom, and "Neither" at the right edge.
/// Between them is room to read and rest. Up and down is what a camera sees best, so that tells the two choices apart.
public struct PickZones: Equatable, Sendable {
    public static let rowPart = 0.3, sidePart = 0.2, sideRows = 0.24
    /// How far towards the middle a look still counts: to begin, and once it has begun.
    /// Measured on two recordings of a real person: nearer the edge gives fewer picks while the eyes rest in the middle, and more misses.
    static let begins = 0.27, stays = 0.33, careful = 0.04, sideBegins = 0.24, sideStays = 0.17
    /// Millimetres, and how far the camera is above the picture's top edge.
    public let width: Double, height: Double
    static let cameraAbove = 5.0

    public init(width: Double, height: Double) { self.width = width; self.height = height }

    /// Where the eyes go when they look at a place, because its words are there.
    func middle(of place: Int) -> ScreenPoint {
        switch place {
        case 1: return ScreenPoint(x: 0, y: Self.cameraAbove + height * Self.rowPart / 2)
        case 2: return ScreenPoint(x: 0, y: Self.cameraAbove + height * (1 - Self.rowPart / 2))
        default: return ScreenPoint(x: width * (1 - Self.sidePart) / 2, y: Self.cameraAbove + height / 2)
        }
    }

    func isWellInside(_ place: Int, _ p: ScreenPoint) -> Bool {
        let m = middle(of: place)
        return abs(p.y - m.y) < height * 0.12 && (place != 3 || abs(p.x - m.x) < width * 0.12)
    }

    func place(at p: ScreenPoint, holding now: Int? = nil, runs: Int? = nil) -> Int? {
        let y = (p.y - Self.cameraAbove) / height, x = p.x / width
        if y < (now == 1 ? Self.stays : Self.begins) - (runs == 1 ? Self.careful : 0) { return 1 }
        if y > 1 - (now == 2 ? Self.stays : Self.begins) { return 2 }
        return x > (now == 3 ? Self.sideStays : Self.sideBegins) ? 3 : nil
    }
}

/// How far everything reads too low (or too high, below zero), in millimetres. It differs each time you sit down, by more than a place
/// has room for. But the words are at known heights, so where your looks gather tells it: at the top, at the bottom and in between.
struct Drift: Equatable, Sendable {
    /// How far off it may be at first, how far at most, and how much less sure each new screen makes it.
    static let usual = 30.0, most = 0.3, perScreen = 8.0
    /// How widely looks at one place spread, and how many of a hundred go somewhere else, like the keyboard.
    private static let spread = 16.0, elsewhere = 0.1, reach = 400.0
    /// Looks are counted in bands. A long stare says no more than a short look, and pictures right after each other say much the same.
    private static let band = 8.0, enough = 9, each = 0.25

    /// The heights where the words are. Each counts the same: if the choices counted more, a rest in the middle would be taken for a look at one.
    private let heights: [Double]
    private let limit: Double
    private var tries: [Double] = [], fits: [Double] = []
    private var seen: [Int: Int] = [:]
    private(set) var now = 0.0
    private var unsure = usual

    init(_ zones: PickZones) {
        heights = (1...PickScreen.neither).map { zones.middle(of: $0).y }
        limit = zones.height * Self.most
        tries = Array(stride(from: -limit, through: limit, by: 4))
        begin(at: 0, unsure: Self.usual)
    }

    /// What the last screen taught is where this one begins.
    mutating func newScreen() { begin(at: now, unsure: min(Self.usual, hypot(unsure, Self.perScreen))) }

    /// The reader corrected itself by this much. Looks from before that no longer compare.
    mutating func readerMoved(_ by: Double) { begin(at: max(-limit, min(limit, now + by)), unsure: unsure) }

    private mutating func begin(at drift: Double, unsure: Double) {
        (now, self.unsure, seen) = (drift, unsure, [:])
        fits = tries.map { -pow(($0 - drift) / unsure, 2) / 2 }
    }

    /// Tries every drift, and takes the middle of those that fit. While two fit equally well that lies in between, where nothing fills.
    mutating func see(_ y: Double) {
        guard y.isFinite, abs(y) < 1000 else { return }
        let band = Int((y / Self.band).rounded()), count = seen[band, default: 0]
        guard count < Self.enough else { return }
        seen[band] = count + 1
        let middle = Double(band) * Self.band
        for i in tries.indices {
            var near = 0.0
            for y in heights { let off = (middle - y - tries[i]) / Self.spread; near += exp(-off * off / 2) / Double(heights.count) }
            fits[i] += Self.each * log((1 - Self.elsewhere) * near / (Self.spread * 2.5066) + Self.elsewhere / Self.reach)
        }
        let best = fits.max()!
        var all = 0.0, sum = 0.0, squares = 0.0
        for i in tries.indices { let part = exp(fits[i] - best); all += part; sum += part * tries[i]; squares += part * tries[i] * tries[i] }
        now = sum / all
        unsure = max(2, sqrt(max(0, squares / all - now * now)))
    }

    static func == (a: Drift, b: Drift) -> Bool {
        (a.now, a.unsure, a.limit) == (b.now, b.unsure, b.limit) && a.seen == b.seen && a.fits == b.fits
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

/// You look at a choice, it fills up, and then it is picked. There is no setup: every pick, also by key or mouse, corrects the reader a little.
/// Until it has been right often enough, it only watches and learns.
public struct GazePicker: Equatable, Sendable {
    static let holdS = 1.2
    static let runHoldS = 1.8    // "Do it" takes longer, because it can't be taken back
    static let dipS = 0.25       // a look that has begun survives a shaky moment
    static let blinkS = 0.35
    static let smoothN = 5
    static let readS = 3.0       // you want to see both choices before one fills up, but not wait for ever
    static let lookBackS = 1.0, reactS = 0.1  // a hand follows what the eyes just looked at

    private struct Look: Equatable { var place: Int, since: Double, good: Double }
    private struct Row: Equatable { var t: Double, sample: EyeSample }
    /// A pick that may still turn out to be a mistake.
    private struct Pick: Equatable { var place: Int, sample: EyeSample, read: Int?, byEye: Bool }

    public private(set) var reader: LiveReader
    public let zones: PickZones
    private var drift: Drift
    private var places: Set<Int> = []
    private var runsAt: Int?
    private var shownAt: Double?
    /// The place you were looking at when this screen came. It has to be left first, so one long look never answers two screens.
    private var stale: Int?
    private var staleGood = 0.0
    private var lastPlace: Int?
    private var isNew = true
    private var visited: Set<Int> = []
    private var recent: [Row] = []
    private var look: Look?
    private var lastSeen: Double?
    private var waiting: Pick?
    private var state = GazeState.ready

    public init(reader: LiveReader, zones: PickZones) { self.reader = reader; self.zones = zones; drift = Drift(zones) }

    /// Nil while there is nothing to answer.
    public mutating func show(_ screen: PickScreen?) {
        places = Set((1...PickScreen.neither).filter { screen?.has($0) ?? false })
        runsAt = screen.flatMap { s in places.first(where: s.runs) }
        (shownAt, stale, isNew, visited, look, state) = (nil, nil, true, [], nil, .ready)
        drift.newScreen()
    }

    public mutating func feed(_ sample: EyeSample?, at t: Double) -> GazeState {
        state = next(sample, at: t)
        return state
    }

    private mutating func next(_ sample: EyeSample?, at t: Double) -> GazeState {
        let gap = lastSeen.map { t - $0 } ?? .infinity
        guard let sample, sample.isOpen else {
            if gap < Self.blinkS { if case .picked = state { return .ready }; return state }
            look = nil
            return .noEyes
        }
        if gap > Self.blinkS { look = nil; recent = [] }
        lastSeen = t
        recent = recent.filter { t - $0.t < Self.lookBackS } + [Row(t: t, sample: sample)]
        guard !places.isEmpty, recent.count >= Self.smoothN, let read = Self.point(recent.suffix(Self.smoothN).map(\.sample), reader) else { return .ready }
        drift.see(read.y)
        let point = steady(read)
        shownAt = shownAt ?? t
        let at = zones.place(at: point, holding: look?.place, runs: runsAt)
        // Judged with the widest limits, and only a clear moment elsewhere counts as having left.
        if isNew { (stale, staleGood, isNew) = (zones.place(at: point, holding: lastPlace), t, false) }
        if stale != nil, zones.place(at: point, holding: stale) == stale { staleGood = t }
        if t - staleGood > Self.dipS { stale = nil }
        if let at { visited.insert(at) }
        guard reader.isTrusted else { return .ready }

        if var going = look {
            if at == going.place { going.good = t; look = going }
            if t - going.good > Self.dipS { look = nil }
        }
        guard let going = look else {
            guard let at, places.contains(at), at != stale, at != runsAt || reader.isSettled else { return .ready }
            // Two choices to compare: first see both.
            guard runsAt != nil || !places.isSuperset(of: [1, 2]) || visited.isSuperset(of: [1, 2]) || t - shownAt! >= Self.readS else { return .ready }
            look = Look(place: at, since: t, good: t)
            return .holding(at, progress: 0)
        }
        let held = t - going.since, needed = going.place == runsAt ? Self.runHoldS : Self.holdS
        guard held >= needed, going.good == t else { return .holding(going.place, progress: min(1, held / needed)) }
        look = nil
        return .picked(going.place)
    }

    /// Where that is once the drift is taken out.
    private func steady(_ p: ScreenPoint) -> ScreenPoint { ScreenPoint(x: p.x, y: p.y - drift.now) }

    private static func point(_ rows: [EyeSample], _ reader: LiveReader) -> ScreenPoint? {
        let all = rows.compactMap(reader.point)
        return all.isEmpty ? nil : ScreenPoint(x: median(all.map(\.x)), y: median(all.map(\.y)))
    }

    /// Something was picked, by eye or by hand. The pick before it was right, unless this takes it back.
    public mutating func picked(_ place: Int, byEye: Bool, takesBack: Bool, runs: Bool, at t: Double) {
        lastPlace = place
        if takesBack { undo() } else { learnFromLast() }
        // Eyes on their way to the keys say nothing about the screen, so the very last moment is left out.
        let rows = recent.filter { t - $0.t < Self.lookBackS && (byEye || t - $0.t > Self.reactS) }.map(\.sample)
        guard rows.count >= Self.smoothN else { return }
        let read = Self.point(rows, reader).flatMap { zones.place(at: steady($0)) }
        waiting = Pick(place: place, sample: EyeSample.middle(rows), read: read, byEye: byEye)
        if runs { learnFromLast() }
    }

    private mutating func learnFromLast() {
        guard let pick = waiting else { return }
        waiting = nil
        // Reading nothing costs you a key press, reading another place would pick the wrong thing. Only that costs trust.
        if pick.byEye || pick.read != nil || !reader.isTrusted { reader.note(place: pick.place, right: pick.byEye || pick.read == pick.place) }
        // The words of a choice are wide, those of "Neither" are not. A hand may act while the eyes are elsewhere.
        let side = pick.place == PickScreen.neither, more = pick.byEye ? 1.0 : 1.5
        let before = reader.point(pick.sample)
        reader.learn(pick.sample, at: zones.middle(of: pick.place), sureX: (side ? 25 : 60) * more, sureY: (side ? 30 : 20) * more)
        if let before, let after = reader.point(pick.sample) { drift.readerMoved(after.y - before.y) }
    }

    private mutating func undo() {
        if let pick = waiting, pick.byEye { reader.note(place: pick.place, right: false) }
        waiting = nil
    }
}
