// The parts of the live picture that need no phone.
import Foundation

enum ScreenChange {
    /// Squares the brightness is compared in.
    static let grid = (w: 48, h: 104)
    /// A blinking cursor or the clock is not a move. The top rows hold the clock and Encore's own island.
    static func seen(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return true }
        var count = 0
        for i in (grid.w * 7)..<max(grid.w * 7, a.count) where abs(Int(a[i]) - Int(b[i])) > 10 { count += 1; if count > 6 { return true } }
        return false
    }
}

/// When to stop decoding every picture and jump to the newest. Pictures build on each other, so after a jump the next one has to
/// be whole, which the phone sends when asked.
struct SkipAhead {
    static let tooLate = Duration.milliseconds(400)
    private(set) var skipping = false
    /// True: leave this one out.
    mutating func leaves(_ late: Duration, whole: Bool) -> Bool {
        if late > Self.tooLate { skipping = true } else if skipping, whole { skipping = false }
        return skipping
    }
}

enum VideoEdge {
    /// The part of a video picture that is screen. Nil when it doesn't fit this screen: then a screenshot has to do.
    static func cut(_ video: CGSize, screen: CGSize) -> CGRect? {
        let turned = (video.width > video.height) != (screen.width > screen.height)
        let real = turned ? CGSize(width: screen.height, height: screen.width) : screen
        guard (0..<64).contains(video.width - real.width), (0..<64).contains(video.height - real.height) else { return nil }
        return CGRect(origin: .zero, size: real)
    }
}

/// How late a picture is read, by the video's own clock. Apple's screen video counts 24,000 ticks a second,
/// measured on iOS 27.2.1, not RTP's usual 90,000. The quickest one so far
/// counts as on time.
struct LateClock {
    private var first: (stamp: UInt32, at: ContinuousClock.Instant)?
    private var least = Duration.zero
    mutating func late(_ stamp: UInt32, now: ContinuousClock.Instant = .now) -> Duration {
        guard let first else { self.first = (stamp, now); return .zero }
        let video = Duration.milliseconds(Int(stamp &- first.stamp) / 24)   // Starts again at zero after 49 hours.
        let late = (now - first.at) - video
        least = min(least, late)
        return late - least
    }
}

/// Cuts one picture's HEVC (Annex B) into its parameter sets and its slices.
enum HevcParts {
    static func split(_ bytes: UnsafeBufferPointer<UInt8>) -> (sets: [Data], slices: [Data]) {
        var starts = [Int](), i = 0
        while i + 3 <= bytes.count {
            if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 { starts.append(i + 3); i += 3 } else { i += 1 }
        }
        var sets = [Int: Data](), slices = [Data]()
        for (n, from) in starts.enumerated() {
            var to = n + 1 < starts.count ? starts[n + 1] - 3 : bytes.count
            if n + 1 < starts.count, to > from, bytes[to - 1] == 0 { to -= 1 }   // A four-byte start code.
            guard to - from >= 2 else { continue }
            let kind = Int(bytes[from] >> 1) & 0x3f, part = Data(bytes[from..<to])
            switch kind {
            case 32...34: sets[kind] = part
            case 0...31: slices.append(part)
            default: break
            }
        }
        return ([32, 33, 34].compactMap { sets[$0] }, slices)
    }
    /// Can a decoder start here?
    static func isWhole(_ slices: [Data]) -> Bool { slices.contains { (16...23).contains(Int($0[$0.startIndex] >> 1) & 0x3f) } }
}
