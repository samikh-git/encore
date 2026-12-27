// Part of the Encore project (2026-12-26): the test that finds the places the camera tells apart best, tried on simulated people.
import Foundation
import Testing
@testable import MiniSkydiveKit

/// The same numbers every run (SplitMix64), so that the order of the places is too.
private struct Luck: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private extension Sitter {
    static let far: [Spot: ScreenPoint] = [.farUp: .init(x: 0, y: -260), .farLeft: .init(x: -420, y: 110), .farRight: .init(x: 420, y: 110), .keyboard: .init(x: 0, y: 330)]

    /// Reads the name of a place first, as a real person did for about a second, then goes there. Comes back a quarter of a second late. `change` is what the camera makes of it.
    mutating func take(_ test: inout SpotTest, change: (Spot?, EyeSample) -> EyeSample? = { $1 }) {
        var t = 0.0, goals: [(Spot?, ScreenPoint)] = []
        test.begin(at: t)
        while test.isRunning, t < 300 {
            t += 1.0 / 16
            var goal: (Spot?, ScreenPoint) = (nil, ScreenPoint(x: 0, y: 100))
            if let spot = test.spot, t - test.since > 0.8 + 0.15 * random() {
                goal = (spot, Self.far[spot] ?? test.part(spot).map { ScreenPoint(x: ($0.x - 0.5) * test.width, y: $0.y * test.height + 5) }!)
            }
            goals.append(goal)
            let (spot, place) = goals[max(0, goals.count - 5)]
            test.feed(change(spot, look(ScreenPoint(x: place.x + random() * 8, y: place.y + random() * 8))), at: t)
        }
    }
}

@Suite("The places the camera tells apart best")
struct SpotTestTests {
    static func anyone(_ seed: UInt64) -> Sitter { Sitter.anyone(seed, trembles: 0.0015) }

    static func screen(_ seed: UInt64, before: SpotTest.Report? = nil) -> SpotTest {
        var luck = Luck(state: seed)
        return SpotTest(width: 344, height: 223, before: before, luck: &luck)
    }

    @Test("The same luck draws the same order, so a failing run can be repeated")
    func repeatable() {
        #expect(Self.screen(3).order == Self.screen(3).order)
        #expect(Self.screen(3).order != Self.screen(4).order)
    }

    @Test("Every spot comes three times, never twice in a row, and it takes under a minute and a half")
    func order() {
        for _ in 0..<50 {
            let order = SpotTest(width: 344, height: 223).order
            #expect(Spot.allCases.allSatisfy { s in order.filter { $0 == s }.count == SpotTest.rounds })
            #expect(zip(order, order.dropFirst()).allSatisfy { $0 != $1 })
            #expect(Double(order.count) * (SpotTest.middleS + SpotTest.lookS) < 90)
        }
    }

    @Test("The place isn't told until the middle has been measured, or the eyes leave too early")
    func notTooEarly() {
        var me = Self.anyone(1), test = Self.screen(1), t = 0.0, told = 0
        test.begin(at: t)
        while test.isRunning {
            if case .middle = test.step { #expect(test.spot == nil) } else { told += 1 }
            t += 1.0 / 16; test.feed(me.look(ScreenPoint(x: 0, y: 100)), at: t)
        }
        #expect(told > 0)
    }

    @Test("A recording of the first version, which told it too early, isn't used as the test before")
    func oldRecording() throws {
        var me = Self.anyone(2), test = Self.screen(2)
        me.take(&test)
        var old = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(test.report)) as? [String: Any])
        #expect(old.removeValue(forKey: "version") != nil)
        let data = try JSONSerialization.data(withJSONObject: old)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(SpotTest.Report.self, from: data) }
    }

    @Test("The best pair and the best three are told apart nearly always, for 40 people")
    func finds() throws {
        for seed in 1...40 as ClosedRange<UInt64> {
            var me = Self.anyone(seed), test = Self.screen(seed)
            me.take(&test)
            let found = try #require(test.result)
            #expect(found.pair.right >= 0.95 && found.three.right >= 0.9 && found.pair.isReliable && found.three.isReliable, "person \(seed): \(found.pair) \(found.three)")
            #expect(Set(found.lines.map(\.spot)) == Set(Spot.choices))
        }
    }

    @Test("When the camera can't see sideways looks, none is recommended, for 40 people")
    func blindSideways() throws {
        for seed in 1...40 as ClosedRange<UInt64> {
            var me = Self.anyone(seed), other = Self.anyone(seed + 100), test = Self.screen(seed)
            me.take(&test) { _, s in
                var s = s
                s.iris![0] = 0.01 + other.random() * 0.01; s.iris![2] = 0.01 + other.random() * 0.01
                return s
            }
            let found = try #require(test.result)
            #expect(Set(found.pair.spots).isSubset(of: [.top, .bottom, .farUp]), "person \(seed): \(found.pair)")
            let sideways = found.lines.filter { [.left, .right, .farLeft, .farRight].contains($0.spot) }
            #expect(sideways.allSatisfy { $0.clear < SpotResult.chance }, "person \(seed): \(sideways)")
        }
    }

    @Test("A spot where the eyes can't be seen counts as missed, and the test goes on")
    func shutEyes() throws {
        var me = Self.anyone(5), test = Self.screen(5)
        me.take(&test) { spot, s in spot == .farUp ? nil : s }
        let found = try #require(test.result), up = try #require(found.lines.first { $0.spot == .farUp })
        #expect(up.right == 0 && up.clear == 0 && found.lines.last?.spot == .farUp)
        #expect(!found.pair.spots.contains(.farUp) && !found.three.spots.contains(.farUp))
    }

    @Test("Eyes that hardly move recommend nothing with confidence, for 40 people")
    func stillEyes() throws {
        for seed in 1...40 as ClosedRange<UInt64> {
            var me = Self.anyone(seed), still = Self.anyone(seed), test = Self.screen(seed)
            me.take(&test) { _, _ in still.look(ScreenPoint(x: 0, y: 100)) }
            let found = try #require(test.result)
            #expect(found.pair.right < 0.8 && !found.pair.isReliable && !found.three.isReliable, "person \(seed): \(found.pair)")
        }
    }

    @Test("After sitting down again, the test before still tells the best pair apart, for 40 people")
    func laterSitting() throws {
        var right = 0
        for seed in 1...40 as ClosedRange<UInt64> {
            var me = Self.anyone(seed), first = Self.screen(seed)
            me.take(&first)
            let saved = try JSONDecoder().decode(SpotTest.Report.self, from: JSONEncoder().encode(first.report))
            #expect(saved == first.report)
            me.at = (me.at.x + me.random() * 30, me.at.up + me.random() * 25, me.at.away + me.random() * 60)
            me.squint.up += me.random() * 0.06
            var second = Self.screen(seed + 1000, before: saved)
            me.take(&second)
            let found = try #require(second.result)
            #expect(found.lines.allSatisfy { $0.later != nil })
            right += found.pair.right >= 0.9 ? 1 : 0
        }
        #expect(right >= 36, "\(right) of 40")
    }

    @Test("Without a face it stops and says so")
    func nobody() {
        var test = Self.screen(1), t = 0.0
        test.begin(at: t)
        while test.isRunning, t < 60 { t += 0.05; test.feed(nil, at: t) }
        guard case .failed = test.step else { Issue.record("\(test.step)"); return }
        #expect(t < 13 && test.result == nil)
    }

    @Test("Spots on the screen lie on it, the far ones don't")
    func places() throws {
        let test = SpotTest(width: 344, height: 223)
        for spot in [Spot.top, .bottom, .left, .right] {
            let at = try #require(test.part(spot))
            #expect((0.05...0.95).contains(at.x) && (0.05...0.95).contains(at.y))
        }
        #expect(Spot.allCases.filter(\.isFar).allSatisfy { test.part($0) == nil })
    }
}
