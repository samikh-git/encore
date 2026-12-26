// Part of the Encore project (2026-12-26): where on the screen the eyes point, tried on a simulated person in front of a simulated camera.
import Foundation
import Testing
@testable import MiniSkydiveKit

/// A head in space with two turning eyes, and a camera that sees it. All in millimetres, seen from the camera: right in its picture, up, away.
struct Sitter {
    var at = (x: 20.0, up: -60.0, away: 560.0)
    /// Where the face points, as sideways and up for each step towards the camera.
    var turned = (x: 0.0, up: 0.0)
    var ball = EyeRay.ballRadius, above = EyeRay.restsAbove, between = EyeRay.betweenEyes, lens = EyeRay.lens
    /// The line of sight is a few degrees off the middle of the iris, for everyone differently. In radians.
    var squint = (x: 0.0, up: 0.0)
    /// How far each measured place is off, in parts of the cut. A real camera trembles by about 0.0005.
    var trembles = 0.0
    /// How much of a look the head does.
    var follows = 0.1
    var seed: UInt64 = 7

    mutating func random() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double(seed >> 40) / Double(1 << 24) * 2 - 1
    }

    mutating func look(_ goal: ScreenPoint) -> EyeSample {
        let width = 1920.0, height = 1080.0, focal = lens * width, mm = at.away / focal
        // The way to the goal, less where the head already points, is what the eye turns.
        let across = atan((-goal.x - at.x) / at.away) - atan(turned.x) + squint.x, up = atan((-goal.y - at.up) / at.away) - atan(turned.up) + squint.up
        let shorter = 1 / hypot(1, turned.x), middle = (x: width / 2 + at.x / mm, y: height / 2 - at.up / mm)
        let cut = [middle.x - 300, middle.y - 280, 600, width, height]
        var numbers: [Double] = []
        for side in [-0.5, 0.5] {
            let iris = (x: middle.x + side * between * shorter / mm, y: middle.y)
            let corners = (x: iris.x - ball * sin(across) / mm, y: iris.y + (ball * sin(up) + above) / mm)
            for (x, y) in [(corners.x - 15 / mm, corners.y), (corners.x + 15 / mm, corners.y), iris] {
                numbers += [(x - cut[0]) / 600 + trembles * (random() + random()), (y - cut[1]) / 600 + trembles * (random() + random())]
            }
        }
        // The way the face points is measured about a degree off.
        let turned = (x: turned.x + trembles * 20 * (random() + random()), up: turned.up + trembles * 20 * (random() + random()))
        let long = (1 + turned.x * turned.x + turned.up * turned.up).squareRoot()
        numbers += [turned.x / long, turned.up / long, 1 / long]
        func wide(_ i: Int) -> Double { ((numbers[i] + numbers[i + 6]) - (numbers[i - 4] + numbers[i + 2] + numbers[i - 2] + numbers[i + 4]) / 2) / 2 * 600 * mm / 30 }
        // The model's own guess is rougher, and the lids close when you look down.
        let part = ball / EyeRay.ballRadius  // none for eyes that don't turn
        let guess = (x: -0.35 * across * part + trembles * 10 * (random() + random()), up: 0.35 * up * part + trembles * 10 * (random() + random()))
        return EyeSample(iris: [wide(4), -wide(5), guess.x, guess.up, 0.3 + 0.35 * up * part], marks: EyeMarks(numbers: numbers, cut: cut))
    }

    /// Someone else: other eyes, another camera, another seat.
    static func anyone(_ seed: UInt64, trembles: Double = 0.0005) -> Sitter {
        var s = Sitter(seed: seed * 7919)
        s.at = (s.random() * 60, -60 + s.random() * 50, 580 + s.random() * 120)
        s.turned = (s.random() * 0.1, s.random() * 0.15)
        s.ball += s.random(); s.above += s.random(); s.between += s.random() * 5; s.lens += s.random() * 0.1
        s.squint = (s.random() * 0.06, s.random() * 0.06)
        s.trembles = trembles
        return s
    }

    /// Looks at every dot, a quarter of a second late. The head goes along a little.
    mutating func take(_ test: inout DotTest) {
        var t = 0.0, goals: [ScreenPoint] = []
        let (still, middle) = (turned, ScreenPoint(x: 0, y: 100))
        test.begin(at: t)
        while test.isRunning, t < 120 {
            t += 1.0 / 18
            goals.append(test.target.map { ScreenPoint(x: ($0.x - 0.5) * test.width, y: $0.y * test.height + 5) } ?? middle)
            let goal = goals[max(0, goals.count - 5)]
            turned = (still.x - goal.x / 560 * follows, still.up - (goal.y - 100) / 560 * follows)
            test.feed(t.truncatingRemainder(dividingBy: 3.1) < 0.16 ? nil : look(goal), at: t)
        }
        turned = still
    }
}

@Suite("Where the eyes point")
struct EyePointTests {
    @Test("For average eyes the angles alone find the place, wherever you sit and however the head is turned")
    func anglesAlone() throws {
        for away in [450.0, 600, 800] { for turn in [-0.15, 0, 0.15] { for goal in [ScreenPoint(x: -140, y: 10), .init(x: 0, y: 100), .init(x: 140, y: 190)] {
            var me = Sitter()
            me.at = (50, -40, away)
            me.turned = (turn, turn / 2)
            let marks = try #require(me.look(goal).marks), ray = try #require(EyeRay(marks))
            #expect(abs(ray.distance - away) < 1)
            #expect(abs(ray.point.x - goal.x) < 2 && abs(ray.point.y - goal.y) < 2, "\(ray.point) \(goal)")
        } } }
    }

    @Test("Everyone's eyes differ: nine dots bring the angles from far off to a few centimetres, for 60 people")
    func dotsHelp() throws {
        var alone: [Double] = [], fitted: [Double] = [], best: [Double] = [], areas: [Int] = []
        for seed in 1...60 as ClosedRange<UInt64> {
            var me = Sitter.anyone(seed), test = DotTest(width: 302, height: 196)
            me.take(&test)
            #expect(test.step == .done)
            func off(_ m: PointMethod) throws -> Double { try #require(test.results.first { $0.method == m }).off }
            alone.append(try off(.angles)); fitted.append(try off(.yourAngles))
            let one = try #require(test.results.min { $0.off < $1.off })
            best.append(one.off); areas.append(one.columns * one.rows)
        }
        let (a, f, b) = (median(alone), median(fitted), median(best))
        #expect(f < a / 1.5 && f < 25 && b <= f && best.max()! < 45, "alone \(a), fitted \(f), best \(b), worst \(best.max()!)")
        #expect(areas.sorted()[30] >= 4, "\(areas.sorted())")
    }

    @Test("Without a setup it starts within a few centimetres, gets better with every look, and does no worse next time in another seat, for 60 people")
    func learnsAsYouGo() throws {
        var plain: [Double] = [], early: [Double] = [], late: [Double] = [], again: [Double] = []
        for seed in 1...60 as ClosedRange<UInt64> {
            var me = Sitter.anyone(seed), test = DotTest(width: 302, height: 196)
            me.take(&test)
            #expect(!test.knewYou && test.live.looks == DotTest.teach + DotTest.checks)
            plain.append(try #require(test.results.first { $0.method == .angles }).off)
            early.append(test.early); late.append(test.late)
            me.at = (me.at.x + me.random() * 60, me.at.up + me.random() * 40, me.at.away + me.random() * 100)
            me.turned = (me.random() * 0.1, me.random() * 0.15)
            let saved = try JSONDecoder().decode(LiveReader.self, from: JSONEncoder().encode(test.live))
            #expect(saved == test.live)
            var next = DotTest(width: 302, height: 196, live: saved)
            me.take(&next)
            #expect(next.knewYou)
            again.append(next.early)
        }
        let (p, e, l, a) = (median(plain), median(early), median(late), median(again))
        #expect(l < p / 3 && l < 12 && e < 36 && a < 40 && late.max()! < 30, "plain \(p), early \(e), late \(l), next time \(a)")
    }

    @Test("From the very first look, right reads further right than left, for 60 people")
    func startsTheRightWay() throws {
        var apart: [Double] = []
        for seed in 1...60 as ClosedRange<UInt64> {
            var me = Sitter.anyone(seed)
            let live = LiveReader()
            let left = try #require(live.point(me.look(ScreenPoint(x: -140, y: 100)))), right = try #require(live.point(me.look(ScreenPoint(x: 140, y: 100))))
            apart.append(right.x - left.x)
        }
        // Really 280 apart. Both sideways numbers have to pull the same way to get near.
        #expect(median(apart) > 140 && apart.min()! > 80, "\(median(apart)) \(apart.min()!)")
    }

    @Test("One in six looks taught wrongly doesn't spoil it, for 60 people")
    func wronglyTaught() throws {
        var off: [Double] = []
        for seed in 1...60 as ClosedRange<UInt64> {
            var me = Sitter.anyone(seed), live = LiveReader()
            func place() -> ScreenPoint { ScreenPoint(x: me.random() * 140, y: 100 + me.random() * 90) }
            for i in 0..<60 {
                let goal = place(), wrong = place()
                live.learn(me.look(goal), at: i % 6 == 5 ? wrong : goal)
            }
            for _ in 0..<10 { let goal = place(), seen = try #require(live.point(me.look(goal))); off.append(hypot(seen.x - goal.x, seen.y - goal.y)) }
        }
        #expect(median(off) < 25 && off.sorted()[off.count * 9 / 10] < 50)
    }

    @Test("Broken saved numbers start afresh")
    func brokenSave() throws {
        let good = String(decoding: try JSONEncoder().encode(LiveReader()), as: UTF8.self)
        let odd = good.replacingOccurrences(of: #""parts":\[[^\]]*\]"#, with: #""parts":[1]"#, options: .regularExpression)
        #expect(odd != good)
        let test = DotTest(width: 302, height: 196, live: try JSONDecoder().decode(LiveReader.self, from: Data(odd.utf8)))
        #expect(!test.knewYou && test.live == LiveReader())
    }

    @Test("The worse the camera sees, the fewer areas it promises, and eyes that go nowhere give none")
    func honest() throws {
        func areas(_ trembles: Double, blind: Bool = false) throws -> Double {
            var all = 0
            for seed in 1...20 as ClosedRange<UInt64> {
                var me = Sitter.anyone(seed, trembles: trembles), test = DotTest(width: 302, height: 196)
                if blind { (me.ball, me.follows) = (0.01, 0) }
                me.take(&test)
                let best = try #require(test.shown)
                all += best.columns * best.rows
            }
            return Double(all) / 20
        }
        let (sharp, soft, poor, none) = (try areas(0.0002), try areas(0.002), try areas(0.006), try areas(0.0005, blind: true))
        #expect(sharp >= soft && soft > poor && none < 1.6, "\(sharp) \(soft) \(poor) \(none)")
    }

    @Test("The dots stay on the screen, and none of the test is where one taught")
    func places() {
        for _ in 0..<50 {
            let test = DotTest(width: 302, height: 196)
            #expect(test.dots.count == DotTest.teach + DotTest.checks)
            for dot in test.dots { let p = test.part(dot); #expect((0.03...0.97).contains(p.x) && (0.03...0.97).contains(p.y)) }
        }
    }

    @Test("Without eyes in view, or without Google's model, the test gives up and says why")
    func nobody() {
        for sample in [nil, EyeSample(iris: [0, 0, 0, 0, 0.3])] {
            var test = DotTest(width: 302, height: 196)
            test.begin(at: 0)
            for i in 0..<400 { test.feed(sample, at: Double(i) / 18) }
            guard case .failed = test.step else { Issue.record("still going"); return }
        }
    }

    @Test("Strange numbers give no place instead of a wrong one")
    func strange() {
        #expect(EyeMarks(numbers: [1, 2], cut: [0, 0, 1, 1, 1]) == nil)
        #expect(EyeMarks(numbers: Array(repeating: .nan, count: EyeMarks.count), cut: [0, 0, 500, 1920, 1080]) == nil)
        #expect(EyeMarks(numbers: Array(repeating: 0.5, count: EyeMarks.count), cut: [0, 0, 500, 1920, 1080]).flatMap(EyeRay.init) == nil)
    }
}
