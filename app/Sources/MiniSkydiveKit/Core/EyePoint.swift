// Part of the Encore project (2026-12-26): where on the screen the eyes point, and a test that says how well. Only numbers in: no camera here.
import Foundation

/// What Google's model measured in one picture, in the order of `iris.py`, and where that cut was taken.
public struct EyeMarks: Equatable, Codable, Sendable {
    /// Both eyes: corner, corner and middle of the iris, each across and down. Then the way the face points: across, up, towards the camera.
    public var numbers: [Double]
    /// The cut in the camera's picture: left, top, side. Then the picture's width and height.
    public var cut: [Double]
    public static let count = 15

    public init?(numbers: [Double], cut: [Double]) {
        guard numbers.count == Self.count, cut.count == 5, (numbers + cut).allSatisfy(\.isFinite), cut[2] > 0, cut[3] > 0 else { return nil }
        (self.numbers, self.cut) = (numbers, cut)
    }
}

/// A place on the screen in millimetres from the camera: to the right as you see it, and down.
public struct ScreenPoint: Equatable, Codable, Sendable {
    public var x: Double, y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// The eye as a ball that turns. The camera sits in the screen and looks straight out of it, so one line from the eye meets the screen in one place.
struct EyeRay: Equatable, Sendable {
    /// Sizes that hardly differ between adults, in millimetres.
    static let betweenEyes = 63.0, ballRadius = 10.5
    /// Millimetres the iris sits above the line between the corners when looking straight ahead.
    static let restsAbove = 1.5
    /// How long the lens is, in picture widths. A guess for a Mac's camera: macOS doesn't tell.
    static let lens = 0.8

    /// From the eyes to the screen, in millimetres.
    var distance: Double
    /// Where the head is, how far its direction moves the point from there, and how far the eyes move it further. Together they are the point.
    var place: ScreenPoint, head: ScreenPoint, eyes: ScreenPoint

    init?(_ m: EyeMarks) {
        let n = m.numbers, toPicture = m.cut[2], width = m.cut[3], height = m.cut[4], focal = Self.lens * width
        func at(_ i: Int) -> (x: Double, y: Double) { (m.cut[0] + n[i] * toPicture, m.cut[1] + n[i + 1] * toPicture) }
        let (ax, ay, forward) = (n[12], n[13], n[14])
        guard forward > 0.5 else { return nil }  // the face is turned away
        let turned = (across: ax / forward, up: ay / forward)
        let irises = [at(4), at(10)]
        let apart = hypot(irises[0].x - irises[1].x, irises[0].y - irises[1].y) * hypot(1, turned.across)
        guard apart > 20 else { return nil }
        distance = focal * Self.betweenEyes / apart
        let mm = distance / focal
        var across = 0.0, up = 0.0
        for i in [0, 6] {
            let (a, b, iris) = (at(i), at(i + 2), at(i + 4)), long = hypot(b.x - a.x, b.y - a.y)
            guard long > 5 else { return nil }
            let (ux, uy) = ((b.x - a.x) / long, (b.y - a.y) / long), dx = iris.x - (a.x + b.x) / 2, dy = iris.y - (a.y + b.y) / 2
            across += (dx * ux + dy * uy) * mm / 2
            up += (dx * uy - dy * ux) * mm / 2
        }
        /// The point moves by the whole turn less what the head alone does.
        func further(_ offset: Double, _ head: Double) -> Double {
            tan(max(-1.2, min(1.2, atan(head) + asin(max(-0.95, min(0.95, offset / Self.ballRadius)))))) - head
        }
        // The camera sees you from the front: its right is your left.
        place = ScreenPoint(x: -((irises[0].x + irises[1].x) / 2 - width / 2) * mm, y: ((irises[0].y + irises[1].y) / 2 - height / 2) * mm)
        head = ScreenPoint(x: -distance * turned.across, y: -distance * turned.up)
        eyes = ScreenPoint(x: -distance * further(across, turned.across), y: -distance * further(up - Self.restsAbove, turned.up))
    }

    var point: ScreenPoint { ScreenPoint(x: place.x + head.x + eyes.x, y: place.y + head.y + eyes.y) }
    var acrosses: [Double] { [eyes.x, head.x, place.x] }
    var downs: [Double] { [eyes.y, head.y, place.y] }
}

/// Needs no setup. It starts from what looks usually do to the numbers, and each time it learns where you really looked, it corrects
/// itself a little. How sure it is of each correction decides how much one look may change.
public struct LiveReader: Equatable, Codable, Sendable {
    /// How much each number counts, and a shift. For one direction.
    struct Line: Equatable, Codable, Sendable {
        var parts: [Double]
        /// How unsure each part was at first.
        let first: [Double]
        /// How unsure each part is now, and how they hang together.
        var doubt: [[Double]]

        init(_ parts: [Double], unsure: [Double]) {
            (self.parts, first) = (parts, unsure)
            doubt = unsure.indices.map { i in unsure.indices.map { $0 == i ? unsure[i] * unsure[i] : 0 } }
        }

        func place(_ row: [Double]) -> Double { zip(parts, row).reduce(0) { $0 + $1.0 * $1.1 } }

        mutating func learn(_ row: [Double], _ goal: Double, sure: Double) {
            let off = goal - place(row)
            let way = doubt.map { line in zip(line, row).reduce(0) { $0 + $1.0 * $1.1 } }
            let own = zip(way, row).reduce(0) { $0 + $1.0 * $1.1 }
            // Much further off than can be expected: probably you looked elsewhere, so it counts less.
            let strange = off * off / (own + sure * sure) / 4
            let all = own + sure * sure * max(1, strange * strange)
            for i in parts.indices { parts[i] += way[i] / all * off }
            for i in parts.indices { for j in parts.indices { doubt[i][j] -= way[i] * way[j] / all } }
        }

        /// Never less sure than at first.
        mutating func loosen(_ part: Double, shift: Double) {
            for i in parts.indices {
                let more = i == parts.count - 1 ? shift : first[i] * part
                doubt[i][i] += min(more * more, max(0, first[i] * first[i] - doubt[i][i]))
            }
        }

        var isUsable: Bool {
            parts.count == 6 && first.count == 6 && doubt.count == 6 && doubt.allSatisfy { $0.count == 6 }
                && (parts + first + doubt.flatMap { $0 }).allSatisfy(\.isFinite) && parts.indices.allSatisfy { doubt[$0][$0] >= 0 }
        }
    }
    // Millimetres for a move of one eye width. The first numbers are rough: they come from two recordings of one person.
    // The lids close when you look down and cover part of the iris, so each direction looks at all numbers.
    // Sideways the two numbers go opposite ways: the camera sees you mirrored, and `iris.py` already turned the model's own guess around.
    private var x = Line([-1200, 900, 0, 0, 0, -30], unsure: [700, 700, 500, 500, 300, 60])
    private var y = Line([-500, -1000, 0, 0, 0, 20], unsure: [600, 600, 500, 500, 300, 60])
    public private(set) var looks = 0
    /// Learned since you sat down.
    private var lately = 0
    /// It has seen how you sit now. Before that, "Do it" needs a key.
    public var isSettled: Bool { isTrusted && lately >= 2 }
    /// Where a look was read against where it really was, the latest last.
    private var checks: [Bool] = []
    private var known: Set<Int> = []
    /// Right often enough to pick with.
    public private(set) var isTrusted = false

    public init() {}

    public func point(_ sample: EyeSample) -> ScreenPoint? {
        rows(sample).map { ScreenPoint(x: x.place($0.x), y: y.place($0.y)) }
    }

    /// You looked here. `sure` is how far off that may be, in millimetres: small for a dot, bigger for a wide choice.
    public mutating func learn(_ sample: EyeSample, at goal: ScreenPoint, sureX: Double = 25, sureY: Double = 20) {
        guard let rows = rows(sample) else { return }
        x.loosen(0.05, shift: 5); y.loosen(0.05, shift: 5)  // people sink into their chair
        x.learn(rows.x, goal.x, sure: sureX)
        y.learn(rows.y, goal.y, sure: sureY)
        looks += 1; lately += 1
    }

    /// Three right in a row, at the top and at the bottom, and it may pick. Two wrong of the last four, and it only watches again.
    mutating func note(place: Int, right: Bool) {
        checks = checks.suffix(3) + [right]
        if right { known.insert(place) }
        if !isTrusted, checks.count >= 3, checks.suffix(3).allSatisfy({ $0 }), known.isSuperset(of: [1, 2]) { isTrusted = true }
        if isTrusted, checks.filter({ !$0 }).count >= 2 { (isTrusted, checks) = (false, []) }
    }

    /// Later, perhaps in another seat or light: your eyes are the same, the rest may be a little different.
    public mutating func sitDownAgain() { lately = 0; x.loosen(0.15, shift: 25); y.loosen(0.15, shift: 25) }

    private func rows(_ s: EyeSample) -> (x: [Double], y: [Double])? {
        guard s.isOpen, let n = s.iris else { return nil }
        let open = n[4] - 0.23
        return ([n[0], n[2], n[3], n[1], open, 1], [n[1], n[3], n[0], n[2], open, 1])
    }

    /// Saved numbers that can't be right don't count.
    public var isUsable: Bool { x.isUsable && y.isUsable }
}

/// The ways to get from one picture to a place on the screen.
public enum PointMethod: String, Codable, CaseIterable, Sendable {
    /// The angles as measured, the same for everyone.
    case angles
    /// The angles, corrected for your eyes by the first dots.
    case yourAngles
    /// No angles: what the first dots taught about all numbers together.
    case learned
    /// No setup: corrects itself after every look, and remembers it.
    case live
    public var name: String {
        switch self {
        case .angles: return "Trigonometry alone"
        case .yourAngles: return "Trigonometry, fitted to you"
        case .learned: return "Learned from the dots"
        case .live: return "Learns as you go"
        }
    }
}

/// Finds the place on the screen for one person, after a few dots.
public struct PointReader: Equatable, Codable, Sendable {
    public private(set) var method: PointMethod
    private var x: [Double], y: [Double]
    private var usual: [Double] = [], spread: [Double] = []

    /// The least that a number has to change to teach anything.
    private static let floor = [0.01, 0.01, 0.01, 0.01, 0.02, 8, 8, 8, 8]

    /// One row for each dot: the middle of what was measured while it showed.
    init?(_ method: PointMethod, dots: [(EyeSample, ScreenPoint)]) {
        self.method = method
        (x, y) = ([], [])
        guard method != .angles else { return }
        guard method != .live else { return nil }  // see `LiveReader`
        let rows = dots.compactMap { s, p in Self.parts(s).map { ($0, p) } }
        guard rows.count >= 6 else { return nil }
        switch method {
        case .angles, .live: return
        case .yourAngles:
            // Starts from the plain angles, and moves away from them only as far as the dots ask for.
            func fit(_ rows: [[Double]], _ goals: [Double]) -> [Double]? {
                Self.solve(rows.map { $0 + [1] }, goals, from: [1, 1, 1, 0], loose: [0.6, 0.3, 0.3, 120], noise: 20)
            }
            guard let a = fit(rows.map(\.0.ray.acrosses), rows.map(\.1.x)), let b = fit(rows.map(\.0.ray.downs), rows.map(\.1.y)) else { return nil }
            (x, y) = (a, b)
        case .learned:
            let all = rows.map(\.0.all)
            usual = all[0].indices.map { j in all.reduce(0) { $0 + $1[j] } / Double(all.count) }
            spread = all[0].indices.map { j in max(Self.floor[j], sqrt(all.reduce(0) { $0 + pow($1[j] - usual[j], 2) } / Double(all.count))) }
            let even = all.map { row in row.indices.map { (row[$0] - usual[$0]) / spread[$0] } + [1] }
            let loose = Array(repeating: 60.0, count: all[0].count) + [400]
            guard let a = Self.solve(even, rows.map(\.1.x), from: loose.map { _ in 0 }, loose: loose, noise: 20),
                  let b = Self.solve(even, rows.map(\.1.y), from: loose.map { _ in 0 }, loose: loose, noise: 20) else { return nil }
            (x, y) = (a, b)
        }
    }

    public func point(_ sample: EyeSample) -> ScreenPoint? {
        guard let parts = Self.parts(sample) else { return nil }
        func sum(_ w: [Double], _ v: [Double]) -> Double { zip(w, v + [1]).reduce(0) { $0 + $1.0 * $1.1 } }
        switch method {
        case .angles, .live: return parts.ray.point
        case .yourAngles: return ScreenPoint(x: sum(x, parts.ray.acrosses), y: sum(y, parts.ray.downs))
        case .learned:
            let even = parts.all.indices.map { (parts.all[$0] - usual[$0]) / spread[$0] }
            return ScreenPoint(x: sum(x, even), y: sum(y, even))
        }
    }

    private struct Parts { var ray: EyeRay, all: [Double] }
    private static func parts(_ s: EyeSample) -> Parts? {
        guard s.isOpen, let iris = s.iris, let ray = s.marks.flatMap(EyeRay.init) else { return nil }
        return Parts(ray: ray, all: iris + [ray.head.x, ray.head.y, ray.place.x, ray.place.y])
    }

    /// Least squares that stays near `from`: each number may move about `loose`, against `noise` in the goals.
    static func solve(_ rows: [[Double]], _ goals: [Double], from: [Double], loose: [Double], noise: Double) -> [Double]? {
        let n = from.count
        var a = Array(repeating: Array(repeating: 0.0, count: n), count: n), b = Array(repeating: 0.0, count: n)
        for i in 0..<n { a[i][i] = pow(noise / loose[i], 2) }
        for (row, goal) in zip(rows, goals) {
            var left = goal
            for i in 0..<n { left -= row[i] * from[i] }
            for i in 0..<n {
                b[i] += row[i] * left
                for j in 0..<n { a[i][j] += row[i] * row[j] }
            }
        }
        for i in 0..<n {
            guard let p = (i..<n).max(by: { abs(a[$0][i]) < abs(a[$1][i]) }), abs(a[p][i]) > 1e-12 else { return nil }
            a.swapAt(i, p); b.swapAt(i, p)
            for k in 0..<n where k != i {
                let f = a[k][i] / a[i][i]
                for j in i..<n { a[k][j] -= f * a[i][j] }
                b[k] -= f * b[i]
            }
        }
        let found = (0..<n).map { from[$0] + b[$0] / a[$0][$0] }
        return found.allSatisfy(\.isFinite) ? found : nil
    }
}

/// Dots at known places: nine to learn from, then others to measure with.
public struct DotTest: Equatable, Sendable {
    public enum Step: Equatable, Sendable { case intro, learn(Int), test(Int), done, failed(String) }
    /// Numbers only. `dot` counts all dots, the first nine teach.
    public struct Seen: Codable, Equatable, Sendable { var t: Double, dot: Int, iris: [Double]?, marks: EyeMarks? }
    /// One dot of the test: where it was, and where each method thought you looked.
    public struct Shot: Codable, Equatable, Sendable { public var dot: ScreenPoint, seen: ScreenPoint }
    public struct Result: Codable, Equatable, Sendable {
        public var method: PointMethod
        public var shots: [Shot]
        /// How far off a typical look is, in millimetres: across, down and in all.
        public var across: Double, down: Double, off: Double
        /// The most areas in which 9 of 10 looks at the middle of one end up inside it. 1 is none.
        public var columns: Int, rows: Int
    }

    public static let layouts = [(1, 1), (2, 1), (3, 1), (2, 2), (3, 2), (4, 2), (3, 3), (4, 3)]
    public static let teach = 9, checks = 10
    static let dotS = 2.0, settleS = 0.8, stuckS = 12.0, fewest = 8

    public private(set) var step: Step = .intro
    public private(set) var sees = false
    public private(set) var results: [Result] = []
    public private(set) var seen: [Seen] = []
    /// When this dot showed.
    public private(set) var since = 0.0
    /// Millimetres, and how far the camera is above the screen's top edge.
    public let width: Double, height: Double
    static let cameraAbove = 5.0

    public private(set) var dots: [ScreenPoint]
    private var rows: [EyeSample] = []
    private var looks: [[EyeSample]] = []
    /// Goes along with every dot: first it says where you look, and only then hears where the dot was.
    public private(set) var live: LiveReader
    private var said: [[ScreenPoint]] = []
    /// It had learned from you before this test.
    public let knewYou: Bool

    public init(width: Double, height: Double, live known: LiveReader? = nil, teach: [ScreenPoint]? = nil, checks: [ScreenPoint]? = nil) {
        (self.width, self.height) = (width, height)
        knewYou = known.map { $0.isUsable && $0.looks > 0 } ?? false
        live = knewYou ? known! : LiveReader()
        if knewYou { live.sitDownAgain() }
        func place(_ x: Double, _ y: Double) -> ScreenPoint { ScreenPoint(x: (x - 0.5) * width, y: y * height + Self.cameraAbove) }
        let grid = [0.06, 0.5, 0.94].flatMap { y in [0.05, 0.5, 0.95].map { place($0, y) } }.shuffled()
        // Two rows of five with some chance in them, so no dot is where one taught.
        let others = (0..<Self.checks).map { i in place((Double(i % 5) + .random(in: 0.2...0.8)) / 5, (Double(i / 5) + .random(in: 0.15...0.85)) / 2) }.shuffled()
        dots = (teach ?? grid) + (checks ?? others)
    }

    public var isRunning: Bool { switch step { case .learn, .test: return true; default: return false } }
    private var index: Int? { switch step { case .learn(let i): return i; case .test(let i): return Self.teach + i; default: return nil } }

    /// The dot to look at, as a part of the screen's width and height.
    public var target: (x: Double, y: Double)? {
        index.map { (dots[$0].x / width + 0.5, (dots[$0].y - Self.cameraAbove) / height) }
    }
    /// The same for any place, to draw the results.
    public func part(_ p: ScreenPoint) -> (x: Double, y: Double) { (p.x / width + 0.5, (p.y - Self.cameraAbove) / height) }

    /// The one that needs no setup.
    public var shown: Result? { results.first { $0.method == .live } }
    /// How far off it was in the first dots and in the last, in millimetres.
    public private(set) var early = 0.0
    public private(set) var late = 0.0

    public mutating func begin(at t: Double) {
        guard step == .intro else { return }
        (step, since) = (.learn(0), t)
    }

    public mutating func feed(_ sample: EyeSample?, at t: Double) {
        let good = sample.flatMap { s in s.isOpen && s.marks != nil ? s : nil }
        sees = good != nil
        guard let now = index else { return }
        if let sample { seen.append(Seen(t: t, dot: now, iris: sample.iris, marks: sample.marks)) }
        if let good, t - since >= Self.settleS { rows.append(good) }
        if t - since > Self.stuckS { step = .failed("The camera couldn’t see your eyes well enough. More light on your face may help."); return }
        guard t - since >= Self.dotS, rows.count >= Self.fewest else { return }
        looks.append(rows)
        said.append(rows.compactMap(live.point))
        Self.teach(&live, rows, at: dots[now], on: PickZones(width: width, height: height))
        rows = []
        since = t
        if now + 1 < dots.count { step = now + 1 < Self.teach ? .learn(now + 1) : .test(now + 1 - Self.teach); return }
        finish()
    }

    private mutating func finish() {
        let taught = zip(looks, dots).prefix(Self.teach).map { (EyeSample.middle($0), $1) }
        results = PointMethod.allCases.compactMap { method in
            PointReader(method, dots: Array(taught)).flatMap { reader in
                measure(method, zip(looks, dots).dropFirst(Self.teach).map { look, dot in (dot, look.compactMap(reader.point)) })
            }
        }
        if let own = measure(.live, zip(dots, said).dropFirst(Self.teach).map { ($0, $1) }) { results.insert(own, at: 0) }
        func off(_ some: Range<Int>) -> Double {
            let all = some.filter { !said[$0].isEmpty }.map { i in
                hypot(median(said[i].map(\.x)) - dots[i].x, median(said[i].map(\.y)) - dots[i].y)
            }
            return all.isEmpty ? 0 : median(all)
        }
        (early, late) = (off(0..<5), off(dots.count - 5..<dots.count))
        step = shown == nil ? .failed("The camera couldn’t follow your eyes. Try again.") : .done
    }

    private static func teach(_ live: inout LiveReader, _ rows: [EyeSample], at dot: ScreenPoint, on zones: PickZones) {
        let said = rows.compactMap(live.point)
        // A dot near the edge of a place says little about reading that place.
        if let place = (1...3).first(where: { zones.isWellInside($0, dot) }), !said.isEmpty {
            live.note(place: place, right: zones.place(at: ScreenPoint(x: median(said.map(\.x)), y: median(said.map(\.y)))) == place)
        }
        live.learn(EyeSample.middle(rows), at: dot)
    }

    /// What is kept of a test. Numbers only.
    public struct Report: Codable, Sendable {
        public var width: Double, height: Double, dots: [ScreenPoint], samples: [Seen]
        public var knewYou: Bool?, early: Double?, late: Double?, results: [Result]?
    }
    public var report: Report { Report(width: width, height: height, dots: dots, samples: seen, knewYou: knewYou, early: early, late: late, results: results) }

    /// Learns from a test done before, so nobody has to do it again.
    public static func replay(_ report: Report, into live: inout LiveReader) {
        live.sitDownAgain()
        for (i, dot) in report.dots.enumerated() {
            let all = report.samples.filter { $0.dot == i }
            guard let start = all.first?.t else { continue }
            let rows = all.filter { $0.t - start >= settleS }.map { EyeSample(iris: $0.iris, marks: $0.marks) }.filter { $0.isOpen && $0.marks != nil }
            if rows.count >= fewest { teach(&live, rows, at: dot, on: PickZones(width: report.width, height: report.height)) }
        }
    }

    private func measure(_ method: PointMethod, _ looks: [(ScreenPoint, [ScreenPoint])]) -> Result? {
        // What picking would use: the median of a third of a second.
        let windows = looks.map { dot, points in
            (dot, stride(from: 0, through: max(0, points.count - 6), by: 3).map { i in
                let part = points[i..<min(points.count, i + 6)]
                return ScreenPoint(x: median(part.map(\.x)), y: median(part.map(\.y)))
            })
        }
        guard looks.allSatisfy({ !$0.1.isEmpty }) else { return nil }
        let off = windows.flatMap { dot, points in points.map { (abs($0.x - dot.x), abs($0.y - dot.y)) } }
        let layout = Self.layouts.last { columns, rows in
            let inside = off.filter { $0.0 < width / Double(2 * columns) && $0.1 < height / Double(2 * rows) }.count
            return columns * rows == 1 || Double(inside) >= 0.9 * Double(off.count)
        }!
        return Result(method: method,
                      shots: looks.map { Shot(dot: $0.0, seen: ScreenPoint(x: median($0.1.map(\.x)), y: median($0.1.map(\.y)))) },
                      across: median(off.map(\.0)), down: median(off.map(\.1)), off: median(off.map { hypot($0.0, $0.1) }),
                      columns: layout.0, rows: layout.1)
    }
}

extension EyeSample {
    /// The median of each number.
    static func middle(_ rows: [EyeSample]) -> EyeSample {
        func medians(_ all: [[Double]]) -> [Double] { all[0].indices.map { j in median(all.map { $0[j] }) } }
        var s = rows[0]
        s.iris = medians(rows.compactMap(\.iris))
        let marks = rows.compactMap(\.marks)
        guard !marks.isEmpty else { return s }
        s.marks = EyeMarks(numbers: medians(marks.map(\.numbers)), cut: marks[marks.count / 2].cut)
        // The cut moves now and then. Places are inside it, so only rows with the same cut go together.
        if let cut = s.marks?.cut {
            let same = marks.filter { $0.cut == cut }
            s.marks = EyeMarks(numbers: medians(same.map(\.numbers)), cut: cut)
        }
        return s
    }
}
