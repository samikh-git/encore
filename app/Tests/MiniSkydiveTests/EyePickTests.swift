// Part of the Encore project (2026-12-26): picking by looking past the edges of the screen, tried on simulated people.
import CoreImage
import Foundation
import Testing
@testable import MiniSkydiveKit

/// Someone in front of Pick mode. Looks never land in quite the same spot.
private struct Looker {
    static let width = 344.0, height = 223.0, perSecond = 15.0
    static let pair = PickScreen(id: 1, view: "suggest", title: "", options: [.init(label: "a"), .init(label: "b")], none: "Neither")
    static let confirm = PickScreen(id: 2, view: "confirm", title: "", options: [.init(label: "Do it"), .init(label: "Back")])
    static let heading = ScreenPoint(x: 0, y: 95), keyboard = ScreenPoint(x: 0, y: 330)
    /// Where the panel draws the words of each place.
    static let words = [ScreenPoint(x: -62, y: 145), .init(x: 62, y: 145), .init(x: 0, y: 65)]
    static func past(_ look: FarLook) -> ScreenPoint { [ScreenPoint(x: -270, y: 100), .init(x: 270, y: 100), .init(x: 0, y: -190)][look.rawValue] }
    var me: Sitter, picker: GazePicker, t = 0.0

    init(_ seed: UInt64, _ habits: EyeHabits = EyeHabits()) { me = Sitter.anyone(seed, trembles: 0.0015); picker = GazePicker(habits) }

    mutating func look(_ goal: ScreenPoint, _ seconds: Double) -> Int? {
        let spot = ScreenPoint(x: goal.x + me.random() * 15, y: goal.y + me.random() * 8), end = t + seconds
        while t < end {
            t += 1 / Self.perSecond
            if case .picked(let n) = picker.feed(me.look(spot), at: t) { return n }
        }
        return nil
    }
    mutating func look(_ way: FarLook, _ seconds: Double = 2.6) -> Int? { look(Self.past(way), seconds) }
    /// Reads the screen: the heading, then every place.
    mutating func reads(_ screen: PickScreen) -> Int? {
        picker.show(screen)
        for spot in [Self.heading] + Self.words { if let n = look(spot, 0.6) { return n } }
        return nil
    }
    /// Reads, then looks past the edge for this place. Presses the key if nothing happens.
    mutating func choose(_ want: Int, on screen: PickScreen) -> (got: Int?, byEye: Bool) {
        let got = reads(screen) ?? look(screen.look(for: want)), n = got ?? want
        picker.picked(byEye: got != nil, takesBack: screen.takesBack(n), runs: screen.runs(n))
        return (got, got != nil)
    }
}

@Suite("Picking with the eyes")
struct EyePickTests {
    @Test("Nobody needs a setup: the very first looks pick right, also Do it and Back, for 100 people")
    func noSetup() {
        var right = 0, wrong = 0, all = 0
        for seed in 1...100 as ClosedRange<UInt64> {
            var me = Looker(seed)
            for (want, screen) in [(1, Looker.pair), (2, Looker.confirm), (2, Looker.pair), (3, Looker.pair), (1, Looker.pair), (1, Looker.confirm)] {
                let got = me.choose(want, on: screen).got
                all += 1; right += got == want ? 1 : 0; wrong += got != nil && got != want ? 1 : 0
            }
        }
        #expect(Double(right) >= 0.95 * Double(all) && wrong == 0, "\(right) right, \(wrong) wrong of \(all)")
    }

    @Test("Reading the choices, resting and looking at the keyboard for a minute pick nothing, for 99 of 100 people")
    func reading() {
        var picks = 0
        for seed in 1...100 as ClosedRange<UInt64> {
            var me = Looker(seed)
            #expect(me.look(Looker.heading, 1.5) == nil)
            me.picker.show(Looker.pair)
            for i in 0..<30 where me.look(([Looker.heading, Looker.keyboard] + Looker.words)[(i * 7 + Int(seed)) % 5], 2) != nil { picks += 1; break }
        }
        #expect(picks <= 1, "\(picks)")
    }

    @Test("One long look never answers two screens, and Do it takes longer")
    func newScreen() {
        for seed in 1...40 as ClosedRange<UInt64> {
            var me = Looker(seed)
            #expect(me.choose(2, on: Looker.pair).got == 2)
            me.picker.show(Looker.confirm)
            #expect(me.look(.right, 5) == nil, "still the same look, person \(seed)")
            _ = me.look(Looker.heading, 1)
            #expect(me.look(.right, GazePicker.holdS + 0.3) == nil)
            #expect(me.look(.right, 1.2) == 1)
        }
    }

    @Test("Looking back before it is full cancels")
    func glance() {
        var me = Looker(7)
        #expect(me.reads(Looker.pair) == nil)
        for way in [FarLook.left, .right, .up, .left] { #expect(me.look(way, 1) == nil && me.look(Looker.heading, 0.6) == nil) }
        #expect(me.look(.up) == 3)
    }

    @Test("Past an edge without a choice nothing fills")
    func nothingThere() {
        var me = Looker(12)
        #expect(me.reads(Looker.confirm) == nil)
        #expect(me.look(.up, 5) == nil)
        me.picker.show(nil)
        _ = me.look(Looker.heading, 1)
        #expect(me.look(.left, 5) == nil)
    }

    @Test("Another day, another seat: what it learned is saved and never in the way, for 60 people")
    func anotherSeat() throws {
        var right = 0, wrong = 0, all = 0
        for seed in 1...60 as ClosedRange<UInt64> {
            var before = Looker(seed)
            for want in [1, 2, 3] { _ = before.choose(want, on: Looker.pair) }
            let saved = try JSONDecoder().decode(EyeHabits.self, from: JSONEncoder().encode(before.picker.habits))
            #expect(saved == before.picker.habits && saved.isUsable && saved.rest != nil)
            var me = Looker(seed, saved)
            me.me.at = (before.me.at.x + me.me.random() * 40, before.me.at.up + me.me.random() * 25, before.me.at.away + me.me.random() * 80)
            // Four recordings of one person rested up to 0.08 apart in height.
            me.me.squint.up += me.me.random() * 0.12
            for want in [1, 2, 3] {
                let got = me.choose(want, on: Looker.pair).got
                all += 1; right += got == want ? 1 : 0; wrong += got != nil && got != want ? 1 : 0
            }
        }
        #expect(Double(right) >= 0.95 * Double(all) && wrong <= 1, "\(right) right, \(wrong) wrong of \(all)")
    }

    @Test("It starts right even when you don't look at the middle first, for 60 people")
    func startsAside() {
        var wrong = 0, right = 0
        for seed in 1...60 as ClosedRange<UInt64> {
            var before = Looker(seed)
            for want in [1, 2] { _ = before.choose(want, on: Looker.pair) }
            var me = Looker(seed, before.picker.habits)
            me.picker.show(Looker.pair)
            var got = me.look(Looker.words[0], 1.5) ?? me.look(Looker.words[1], 3)
            wrong += got == nil ? 0 : 1
            got = got ?? me.look(.right)
            right += got == 2 ? 1 : 0
        }
        // These eyes move about twice as far while reading as the one real person's did, so a three second stare at a choice may count.
        #expect(wrong <= 5 && right >= 57, "\(wrong) wrong, \(right) right of 60")
    }

    @Test("Turning your head to someone picks nothing, and coming back works at once")
    func turnsAway() {
        for seed in 1...40 as ClosedRange<UInt64> {
            var me = Looker(seed)
            #expect(me.reads(Looker.pair) == nil)
            let still = me.me.turned
            for way in [-1.0, 1] {
                me.me.turned.x = still.x + way * 0.45
                #expect(me.look(way < 0 ? .right : .left, 3) == nil && me.look(ScreenPoint(x: -way * 600, y: 100), 0.5) == nil)
                me.me.turned = still
                #expect(me.look(Looker.heading, 0.8) == nil)
            }
            #expect(me.look(.left) == 1)
        }
    }

    @Test("When you or the Mac moved for good, it finds the new middle by itself")
    func moved() {
        for seed in 1...20 as ClosedRange<UInt64> {
            var me = Looker(seed)
            #expect(me.reads(Looker.pair) == nil)
            me.me.turned.x += 0.35
            #expect(me.look(Looker.heading, 7) == nil)
            #expect(me.look(.right) == 2)
        }
    }

    @Test("A wrong middle is noticed when you use the keys")
    func wrongMiddle() throws {
        var habits = EyeHabits()
        habits.rest = [0.35, 0.3]
        var me = Looker(5, habits)
        _ = me.reads(Looker.pair)
        me.picker.picked(byEye: false, takesBack: false, runs: false)
        #expect(me.choose(2, on: Looker.pair).got == 2)
    }

    @Test("Back means the pick was wrong: nothing is learned from it")
    func back() {
        var me = Looker(8), fresh = EyeHabits()
        #expect(me.choose(1, on: Looker.pair).got == 1)
        #expect(me.picker.habits.reach == fresh.reach, "not before the next pick")
        var wrong = me
        wrong.picker.picked(byEye: false, takesBack: true, runs: false)
        #expect(wrong.picker.habits.reach == fresh.reach)
        me.picker.picked(byEye: false, takesBack: false, runs: true)
        #expect(me.picker.habits.reach[0] != fresh.reach[0] && me.picker.habits.reach[1] == fresh.reach[1])
        for _ in 0..<50 { fresh.learn(.left, 0.01); fresh.learn(.up, 9) }
        #expect(fresh.isUsable && fresh.reach == [EyeHabits.least[0], 0.11, EyeHabits.most])
    }

    @Test("Broken saved numbers don't count")
    func brokenSave() throws {
        for odd in [#"{"reach":[1]}"#, #"{"reach":[0,0,0]}"#, #"{"reach":[0.11,0.11,0.142],"rest":[1]}"#, #"{"reach":[0.11,0.11,0.142],"rest":[0,40]}"#] {
            #expect(try !JSONDecoder().decode(EyeHabits.self, from: Data(odd.utf8)).isUsable)
        }
        #expect(EyeHabits().isUsable)
    }

    @Test("Closed eyes, a blink and nobody there")
    func eyesGone() {
        var me = Looker(9)
        #expect(me.reads(Looker.pair) == nil && me.look(.left, 1.1) == nil)
        guard case .holding(1, let before) = me.picker.feed(nil, at: me.t + 0.1) else { Issue.record("a blink ended the look"); return }
        #expect(before > 0.2)
        #expect(me.picker.feed(nil, at: me.t + 0.6) == .noEyes)
        #expect(me.picker.feed(EyeSample(iris: [0, 0, 0, 0, 0.02]), at: me.t + 0.7) == .noEyes)
        #expect(me.picker.feed(EyeSample(iris: [.nan, 0, 0, 0, 0.3]), at: me.t + 0.8) == .noEyes)
    }

    @Test("Every place has its own edge: Neither is up, Do it is right and Back is left")
    func edges() {
        #expect((1...3).map(Looker.pair.look) == [.left, .right, .up] && FarLook.allCases.map(Looker.pair.place) == [1, 2, 3])
        #expect(Looker.confirm.look(for: 1) == .right && Looker.confirm.look(for: 2) == .left && Looker.confirm.place(at: .up) == nil)
    }

    @Test("A dot test done before counts for the next one")
    func earlierTest() throws {
        var me = Sitter.anyone(4), test = DotTest(width: 302, height: 196), live = LiveReader()
        me.take(&test)
        DotTest.replay(try JSONDecoder().decode(DotTest.Report.self, from: JSONEncoder().encode(test.report)), into: &live)
        #expect(live.looks == test.dots.count)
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
