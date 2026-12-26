// Part of the Encore project (2026-12-26): picking by looking at the choices, tried on simulated people.
import CoreImage
import Foundation
import Testing
@testable import MiniSkydiveKit

/// Someone in front of Pick mode. Looks land in the words of a place, not always in the same spot.
private struct Looker {
    static let width = 302.0, height = 196.0, perSecond = 18.0
    static let pair = PickScreen(id: 1, view: "suggest", title: "", options: [.init(label: "a"), .init(label: "b")], none: "Neither")
    static let confirm = PickScreen(id: 2, view: "confirm", title: "", options: [.init(label: "Do it"), .init(label: "Back")])
    var me: Sitter, picker: GazePicker, t = 0.0

    init(_ seed: UInt64, reader: LiveReader = LiveReader(), trembles: Double = 0.0015) {
        me = Sitter.anyone(seed, trembles: trembles)
        picker = GazePicker(reader: reader, zones: PickZones(width: Self.width, height: Self.height))
    }

    /// Nil is the middle, where the heading is.
    mutating func look(_ place: Int?, _ seconds: Double) -> Int? {
        var goal = place.map(picker.zones.middle) ?? ScreenPoint(x: 0, y: 103)
        goal.x += me.random() * (place == 3 ? 15 : 40); goal.y += me.random() * 10
        let end = t + seconds
        while t < end {
            t += 1 / Self.perSecond
            if case .picked(let n) = picker.feed(me.look(goal), at: t) { return n }
        }
        return nil
    }
    /// Reads both, then settles on one. Presses the key if nothing happens.
    mutating func choose(_ want: Int) -> (got: Int, byEye: Bool) {
        picker.show(Self.pair)
        let got = look(1, 0.6) ?? look(2, 0.6) ?? look(want, picker.reader.isTrusted ? 3 : 1)
        picker.picked(got ?? want, byEye: got != nil, takesBack: false, runs: false, at: t)
        return (got ?? want, got != nil)
    }
    mutating func answer(_ place: Int) -> Int? {
        picker.show(Self.confirm)
        _ = look(nil, 0.4)
        let got = look(place, 3), n = got ?? place
        picker.picked(n, byEye: got != nil, takesBack: n == 2, runs: n == 1, at: t)
        return got
    }
    /// A few rounds with the keys, until the eyes take over.
    mutating func getsKnown() -> Int {
        var rounds = 0
        while !picker.reader.isTrusted || rounds < 6, rounds < 40 { _ = choose([1, 2, 3][rounds % 3]); rounds += 1 }
        return rounds
    }
}

@Suite("Picking with the eyes")
struct EyePickTests {
    @Test("Nobody needs a setup: the first picks are by hand, then the eyes pick right, for 60 people")
    func noSetup() {
        var rounds: [Int] = [], right = 0, all = 0
        for seed in 1...60 as ClosedRange<UInt64> {
            var me = Looker(seed)
            _ = me.look(1, 3)
            #expect(!me.picker.reader.isTrusted)
            rounds.append(me.getsKnown())
            for i in 0..<12 {
                let want = [1, 2, 3][i % 3], (got, _) = me.choose(want)
                right += got == want ? 1 : 0; all += 1
                if got != 3 { _ = me.answer(got == want ? 1 : 2) }
            }
        }
        #expect(rounds.sorted()[30] <= 9 && rounds.max()! < 40, "\(rounds.sorted())")
        #expect(Double(right) >= 0.95 * Double(all), "\(right) of \(all)")
    }

    @Test("Until it knows your eyes, nothing fills and nothing is picked, however long you look")
    func onlyWatches() {
        var me = Looker(3)
        me.picker.show(Looker.pair)
        for place in [1, 2, 3] { #expect(me.look(place, 5) == nil) }
    }

    @Test("Resting at the heading picks nothing: at most 1 minute in 20")
    func resting() {
        var picks = 0
        for seed in 1...40 as ClosedRange<UInt64> {
            var me = Looker(seed)
            _ = me.getsKnown()
            me.picker.show(Looker.pair)
            _ = me.look(1, 0.6); _ = me.look(2, 0.6)
            for _ in 0..<20 where me.look(nil, 3) != nil { picks += 1; break }
        }
        #expect(picks <= 2, "\(picks)")
    }

    @Test("One long look never answers two screens, for 100 people, and Do it takes longer")
    func newScreen() {
        var early = 0, done = 0
        for seed in 1...100 as ClosedRange<UInt64> {
            var me = Looker(seed)
            _ = me.getsKnown()
            guard me.choose(1).got == 1, me.picker.reader.isSettled else { continue }
            me.picker.show(Looker.confirm)
            #expect(me.look(1, 5) == nil, "still the same look, person \(seed)")
            _ = me.look(nil, 0.7)
            early += me.look(1, GazePicker.holdS + 0.2) == nil ? 0 : 1
            done += me.look(1, 1.5) == 1 ? 1 : 0
        }
        #expect(early == 0 && done >= 80, "\(early) \(done)")
    }

    @Test("After sitting down again, Do it needs a key until two looks taught how you sit")
    func settles() {
        var me = Looker(10)
        _ = me.getsKnown()
        var reader = me.picker.reader
        reader.sitDownAgain()
        me = Looker(10, reader: reader)
        me.picker.show(Looker.confirm)
        _ = me.look(nil, 0.4)
        #expect(me.look(1, 5) == nil && me.picker.reader.isTrusted)
        for want in [1, 2, 1] { _ = me.choose(want) }
        #expect(me.answer(1) == 1)
    }

    @Test("With two choices, neither fills before you have seen both")
    func seesBoth() {
        var me = Looker(6)
        _ = me.getsKnown()
        me.picker.show(Looker.pair)
        _ = me.look(nil, 0.3)
        #expect(me.look(1, 2.5) == nil)
        #expect(me.look(2, 0.5) == nil)
        #expect(me.look(1, 2) == 1)
    }

    @Test("Looking away before it is full cancels")
    func glance() {
        var me = Looker(7)
        _ = me.getsKnown()
        me.picker.show(Looker.pair)
        _ = me.look(1, 0.6); _ = me.look(2, 0.6)
        for _ in 0..<5 { #expect(me.look(1, 0.9) == nil && me.look(nil, 0.6) == nil) }
    }

    @Test("Back means the pick was wrong: nothing is learned from it, and after two in a row the eyes only watch")
    func back() {
        var me = Looker(8)
        _ = me.getsKnown()
        func wrong(_ me: inout Looker) {
            me.picker.show(Looker.pair)
            _ = me.look(1, 0.6); _ = me.look(2, 0.6); _ = me.look(1, 0.8)
            me.picker.picked(1, byEye: true, takesBack: false, runs: false, at: me.t)
        }
        func isBack(_ me: inout Looker) { me.picker.show(Looker.confirm); me.picker.picked(2, byEye: false, takesBack: true, runs: false, at: me.t - 5) }
        let clean = { var c = me; c.picker.picked(3, byEye: false, takesBack: false, runs: false, at: c.t + 9); return c.picker.reader.looks }()
        wrong(&me); isBack(&me)
        #expect(me.picker.reader.looks <= clean + 1)
        let looks = me.picker.reader.looks
        wrong(&me); isBack(&me)
        #expect(me.picker.reader.looks == looks && !me.picker.reader.isTrusted)
    }

    @Test("Another seat: it carries on, and what it learned is saved")
    func anotherSeat() throws {
        var right = 0, all = 0
        for seed in 1...40 as ClosedRange<UInt64> {
            var me = Looker(seed)
            _ = me.getsKnown()
            var saved = try JSONDecoder().decode(LiveReader.self, from: JSONEncoder().encode(me.picker.reader))
            #expect(saved == me.picker.reader && saved.isTrusted)
            saved.sitDownAgain()
            var next = Looker(seed, reader: saved)
            next.me.at = (next.me.at.x + next.me.random() * 40, next.me.at.up + next.me.random() * 25, next.me.at.away + next.me.random() * 80)
            for i in 0..<9 {
                let want = [1, 2, 3][i % 3], (got, _) = next.choose(want)
                right += got == want ? 1 : 0; all += 1
                if got != 3 { _ = next.answer(got == want ? 1 : 2) }
            }
        }
        #expect(Double(right) >= 0.9 * Double(all), "\(right) of \(all)")
    }

    @Test("When everything reads too high or too low, as after sitting down again, the eyes still pick right, for 40 people")
    func shiftedReading() {
        var right = 0, wrong = 0, all = 0
        for seed in 1...40 as ClosedRange<UInt64> {
            var known = Looker(seed)
            _ = known.getsKnown()
            for way in [-1.0, 1] {
                // About 32 mm on the screen, what two recordings of one person a minute apart differed by.
                var me = Looker(seed, reader: known.picker.reader)
                me.me = known.me
                me.me.squint.up += way * 32 / me.me.at.away
                for want in [1, 2] {
                    me.picker.show(Looker.pair)
                    let got = me.look(1, 0.6) ?? me.look(2, 0.6) ?? me.look(want, 3)
                    all += 1; right += got == want ? 1 : 0; wrong += got != nil && got != want ? 1 : 0
                }
            }
        }
        #expect(Double(right) >= 0.95 * Double(all) && wrong <= all / 50, "\(right) right, \(wrong) wrong of \(all)")
    }

    @Test("Resting at the heading picks nothing either when everything reads too high or too low: at most 1 minute in 20")
    func shiftedResting() {
        var picks = 0, all = 0
        for seed in 1...40 as ClosedRange<UInt64> {
            var known = Looker(seed)
            _ = known.getsKnown()
            for shift in [-30.0, -15, 15, 30] {
                var me = Looker(seed, reader: known.picker.reader)
                me.me = known.me
                me.me.squint.up += shift / me.me.at.away
                me.picker.show(Looker.pair)
                all += 1
                guard me.look(1, 0.5) == nil, me.look(2, 0.5) == nil else { continue }
                for _ in 0..<10 where me.look(nil, 3) != nil { picks += 1; break }
            }
        }
        #expect(picks <= all / 40, "\(picks) of \(all)")
    }

    @Test("Looks at the keyboard don't move the places, for 40 people")
    func keyboard() {
        var right = 0, all = 0
        for seed in 1...40 as ClosedRange<UInt64> {
            var me = Looker(seed)
            _ = me.getsKnown()
            me.picker.show(Looker.pair)
            let end = me.t + 6
            while me.t < end { me.t += 1 / Looker.perSecond; _ = me.picker.feed(me.me.look(ScreenPoint(x: 0, y: 330)), at: me.t) }
            for want in [1, 2] {
                me.picker.show(Looker.pair)
                all += 1; right += (me.look(1, 0.6) ?? me.look(2, 0.6) ?? me.look(want, 3)) == want ? 1 : 0
            }
        }
        #expect(Double(right) >= 0.95 * Double(all), "\(right) of \(all)")
    }

    @Test("Many rounds of sitting down again never make it less sure than at first")
    func neverLost() {
        var reader = LiveReader()
        for _ in 0..<500 { reader.sitDownAgain() }
        #expect(reader == LiveReader())
    }

    @Test("Closed eyes, a blink and nobody there")
    func eyesGone() {
        var me = Looker(9)
        _ = me.getsKnown()
        me.picker.show(Looker.pair)
        _ = me.look(1, 0.6); _ = me.look(2, 0.6); _ = me.look(1, 0.8)
        guard case .holding(1, let before) = me.picker.feed(nil, at: me.t + 0.1) else { Issue.record("a blink ended the look"); return }
        #expect(before > 0.2)
        #expect(me.picker.feed(nil, at: me.t + 0.6) == .noEyes)
        #expect(me.picker.feed(EyeSample(iris: [0, 0, 0, 0, 0.02]), at: me.t + 0.7) == .noEyes)
        #expect(me.picker.feed(EyeSample(iris: [.nan, 0, 0, 0, 0.3]), at: me.t + 0.8) == .noEyes)
    }

    @Test("The places on the screen lie where the panel draws them")
    func zones() {
        let zones = PickZones(width: 344, height: 223)
        for place in 1...3 { #expect(zones.place(at: zones.middle(of: place)) == place) }
        #expect(zones.place(at: ScreenPoint(x: 0, y: 116)) == nil)
        #expect(PickZones.begins <= PickZones.rowPart && 2 * PickZones.rowPart + PickZones.sideRows < 1)
    }

    @Test("A dot test done before counts, so nobody repeats it")
    func earlierTest() throws {
        var me = Sitter.anyone(4), test = DotTest(width: 302, height: 196), live = LiveReader()
        me.take(&test)
        DotTest.replay(try JSONDecoder().decode(DotTest.Report.self, from: JSONEncoder().encode(test.report)), into: &live)
        #expect(live.looks == test.dots.count && live.isTrusted)
    }

    @Test("Google's model follows drawn eyes, through the app's own reader", .enabled(if: EyeCamera.hasIris))
    func drawnEyes() throws {
        let reader = try #require(IrisReader.folder().flatMap(IrisReader.init))
        defer { reader.stop() }
        func see(_ x: Double, _ y: Double) -> EyeSample? {
            let picture = drawnFace(x, y)
            var last: EyeSample?
            for _ in 0..<8 { last = EyeCamera.sample(in: picture, iris: reader) }
            return last
        }
        let started = Date()
        while see(0, 0) == nil, Date().timeIntervalSince(started) < 15 { usleep(50_000) }
        let middle = try #require(see(0, 0)?.iris), left = try #require(see(-1, 0)?.iris), right = try #require(see(1, 0)?.iris)
        #expect(left[0] < middle[0] - 0.03 && right[0] > middle[0] + 0.03, "\(left[0]) \(middle[0]) \(right[0])")
        // A look to the left of the picture is one to your right.
        let rays = try [(-1.0, 0.0), (1, 0), (0, 1), (0, -1)].map { x, y in try #require(see(x, y)?.marks.flatMap(EyeRay.init)) }
        #expect(rays[0].eyes.x > rays[1].eyes.x + 30 && rays[2].eyes.y < rays[3].eyes.y - 10 && (200...2000).contains(rays[0].distance), "\(rays)")
        let picture = drawnFace(0, 0), t = Date()
        for _ in 0..<20 { #expect(EyeCamera.sample(in: picture, iris: reader)?.iris != nil) }
        #expect(Date().timeIntervalSince(t) / 20 < 0.045, "slower than the camera")
        reader.stop()
        #expect(EyeCamera.sample(in: picture, iris: reader) == nil)
    }

    @Test("A folder without the model gives no reader")
    func noModel() { #expect(IrisReader.folder(root: NSTemporaryDirectory()) == nil && IrisReader.folder(root: nil) == nil) }

}

/// A plain face with pupils that move. x and y are 1 at the edges of the eye.
private func drawnFace(_ gx: Double, _ gy: Double) -> CVPixelBuffer {
    let w = 1280, h = 720, space = CGColorSpaceCreateDeviceRGB()
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    func col(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(red: r, green: g, blue: b, alpha: a) }
    func oval(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ k: CGColor) { c.setFillColor(k); c.fillEllipse(in: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)) }
    c.setFillColor(col(0.75, 0.78, 0.8)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    c.setFillColor(col(0.3, 0.35, 0.5)); c.fill(CGRect(x: 380, y: 0, width: 520, height: 120)); oval(640, 110, 180, 200, col(0.8, 0.62, 0.52))
    oval(640, 420, 420, 520, col(0.2, 0.13, 0.1)); oval(640, 370, 350, 460, col(0.87, 0.69, 0.58)); oval(640, 520, 300, 120, col(0.87, 0.69, 0.58))
    let shade = CGGradient(colorsSpace: space, colors: [col(0.6, 0.4, 0.33, 0), col(0.5, 0.33, 0.27, 0.6)] as CFArray, locations: [0.55, 1])!
    c.saveGState(); c.addEllipse(in: CGRect(x: 465, y: 140, width: 350, height: 460)); c.clip()
    c.drawRadialGradient(shade, startCenter: CGPoint(x: 640, y: 380), startRadius: 0, endCenter: CGPoint(x: 640, y: 380), endRadius: 230, options: []); c.restoreGState()
    for side in [-1.0, 1.0] {
        let x = 640 + side * 75, y = 405.0, eye = CGMutablePath()
        oval(x, y, 96, 50, col(0.72, 0.52, 0.44))
        eye.move(to: CGPoint(x: x - 36, y: y)); eye.addQuadCurve(to: CGPoint(x: x + 36, y: y), control: CGPoint(x: x, y: y + 30)); eye.addQuadCurve(to: CGPoint(x: x - 36, y: y), control: CGPoint(x: x, y: y - 26))
        c.saveGState(); c.addPath(eye); c.clip(); oval(x, y, 90, 60, col(0.95, 0.94, 0.92))
        oval(x + gx * 9, y + gy * 6, 30, 30, col(0.25, 0.17, 0.1)); oval(x + gx * 9, y + gy * 6, 13, 13, col(0.03, 0.03, 0.03)); c.restoreGState()
        c.setStrokeColor(col(0.15, 0.1, 0.08)); c.setLineWidth(3); c.addPath(eye); c.strokePath()
        c.setLineWidth(11); c.move(to: CGPoint(x: x - 42, y: y + 40)); c.addQuadCurve(to: CGPoint(x: x + 42, y: y + 40), control: CGPoint(x: x, y: y + 62)); c.strokePath()
    }
    c.setStrokeColor(col(0.6, 0.42, 0.35)); c.setLineWidth(5); c.move(to: CGPoint(x: 622, y: 400)); c.addLine(to: CGPoint(x: 612, y: 320)); c.addQuadCurve(to: CGPoint(x: 668, y: 320), control: CGPoint(x: 640, y: 300)); c.strokePath()
    for x in [628.0, 652] { oval(x, 318, 12, 7, col(0.3, 0.15, 0.12)) }
    oval(640, 245, 110, 34, col(0.72, 0.35, 0.33))
    c.setLineWidth(3); c.setStrokeColor(col(0.4, 0.15, 0.15)); c.move(to: CGPoint(x: 587, y: 245)); c.addLine(to: CGPoint(x: 693, y: 245)); c.strokePath()
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
    CIContext().render(CIImage(cgImage: c.makeImage()!), to: buffer!)
    return buffer!
}
