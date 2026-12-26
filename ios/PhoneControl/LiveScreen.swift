// This phone's own screen as live video, from Apple's developer display service: the same pictures Xcode mirrors.
// Reading it needs no pause: the newest picture is always at hand, and it says when the screen last moved.
import Accelerate
import CoreMedia
import Foundation
import QuartzCore
import VideoToolbox

final class LiveScreen: @unchecked Sendable {
    /// One picture. The number grows by one each time, and `at` is when iOS made it, not when it was read.
    struct Frame: @unchecked Sendable { let pixels: CVPixelBuffer; let number: Int; let at: ContinuousClock.Instant }
    /// What went wrong, as a fixed word for the log.
    private(set) var problem: String?

    private let lock = NSLock()
    private var newest: Frame?
    private var moved = ContinuousClock.now
    private var thumb = [UInt8]()
    private var behind = Duration.zero
    private var stopped = false
    private var counted = (units: 0, pictures: 0, bytes: 0, wait: 0.0, decode: 0.0, look: 0.0)
    private let ended = DispatchSemaphore(value: 0)
    private var began = false

    // Only touched on the reader's thread.
    private var format: CMFormatDescription?
    private var session: VTDecompressionSession?
    private var sets = [Data]()
    private var software = false
    private var refused = 0
    private var clock = LateClock()
    private var ahead = SkipAhead()

    /// `device` has to stay open until `stop` has returned.
    func start(_ device: OpaquePointer) {
        guard !began else { return }
        began = true
        let address = UInt(bitPattern: device)
        let thread = Thread { [self] in read(OpaquePointer(bitPattern: address)!); ended.signal() }
        thread.stackSize = 8 << 20   // The library asks for this much.
        thread.qualityOfService = .userInitiated
        thread.start()
    }
    /// Waits for the reader, which is never away for much more than a second.
    func stop() {
        lock.withLock { stopped = true }
        guard began else { return }
        began = false
        ended.wait()
    }

    var frame: Frame? { lock.withLock { newest } }
    var counts: (units: Int, pictures: Int, bytes: Int, wait: Double, decode: Double, look: Double) { lock.withLock { counted } }
    /// How far the newest picture was behind when it came. The reader catches up by itself.
    var late: Duration { lock.withLock { behind } }
    /// When the screen last visibly changed.
    var lastMove: ContinuousClock.Instant { lock.withLock { moved } }
    private var done: Bool { lock.withLock { stopped } }

    // MARK: Reading

    private func read(_ device: OpaquePointer) {
        for attempt in 0..<6 where !done {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.3) }
            clock = LateClock()
            ahead = SkipAhead()
            guard let watch = sky_watch_open(device) else { problem = "not opened"; continue }
            let me = Unmanaged.passUnretained(self).toOpaque()
            while !done {
                let t = CACurrentMediaTime()
                let answer = sky_watch_read(watch, me) { context, bytes, count, stamp in
                    guard let context, let bytes else { return false }
                    return Unmanaged<LiveScreen>.fromOpaque(context).takeUnretainedValue().take(UnsafeBufferPointer(start: bytes, count: count), stamp)
                }
                lock.withLock { counted.wait += CACurrentMediaTime() - t }
                if answer < 0 { problem = "ended"; break }
            }
            lock.withLock { newest = nil }   // An old picture must never pass for a new one.
            sky_watch_close(watch)
        }
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
    }

    /// One picture's worth of HEVC. False asks the phone for a whole picture.
    private func take(_ bytes: UnsafeBufferPointer<UInt8>, _ stamp: UInt32) -> Bool {
        let late = clock.late(stamp)
        let t0 = CACurrentMediaTime()
        lock.withLock { counted.units += 1; counted.bytes += bytes.count }
        let (found, slices) = HevcParts.split(bytes)
        if found.count == 3, found != sets || format == nil {
            sets = found
            format = Self.describe(found)
            if let session { VTDecompressionSessionInvalidate(session) }
            session = nil
        }
        guard let format else { return false }
        guard !slices.isEmpty else { return true }
        if ahead.leaves(late, whole: HevcParts.isWhole(slices)) {
            lock.withLock { behind = max(late, .milliseconds(1) + SkipAhead.tooLate) }   // What is shown is old until the jump is done.
            return false
        }
        if session == nil {
            session = Self.decoder(format, software: software)
            guard session != nil else { problem = "no decoder"; return false }
            guard HevcParts.isWhole(slices) else { return false }
        }
        guard let session, let sample = Self.sample(slices, format) else { return false }
        var picture: CVPixelBuffer?
        var inner: OSStatus = noErr
        let outer = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            inner = status
            picture = image
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        let t1 = CACurrentMediaTime()
        guard outer == noErr, inner == noErr, let picture else {
            problem = "decoding \(outer != noErr ? outer : inner)"
            VTDecompressionSessionInvalidate(session)
            self.session = nil
            refused += 1
            // iOS may keep the video chip from an app that isn't in front.
            if refused >= 3 { software.toggle(); refused = 0 }
            return false
        }
        refused = 0
        // Far behind, only catching up counts. The comparison after that covers everything in between.
        let made = ContinuousClock.now - late, small = late > .milliseconds(100) ? nil : Self.shrink(picture)
        lock.withLock {
            counted.pictures += 1; counted.decode += t1 - t0; counted.look += CACurrentMediaTime() - t1
            if let small {
                if ScreenChange.seen(thumb, small) { moved = made }
                thumb = small
            }
            behind = late
            newest = Frame(pixels: picture, number: counted.pictures, at: made)
        }
        return true
    }

    // MARK: Decoding

    private static func describe(_ sets: [Data]) -> CMFormatDescription? {
        var format: CMFormatDescription?
        let copies = sets.map { [UInt8]($0) }
        copies[0].withUnsafeBufferPointer { a in copies[1].withUnsafeBufferPointer { b in copies[2].withUnsafeBufferPointer { c in
            _ = CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: 3,
                parameterSetPointers: [a.baseAddress!, b.baseAddress!, c.baseAddress!], parameterSetSizes: copies.map(\.count),
                nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format)
        } } }
        return format
    }
    private static func decoder(_ format: CMFormatDescription, software: Bool) -> VTDecompressionSession? {
        var session: VTDecompressionSession?
        let wish = software ? [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: false] as CFDictionary : nil
        VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: wish,
            imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                                    kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            outputCallback: nil, decompressionSessionOut: &session)
        if let session { VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue) }
        return session
    }
    private static func sample(_ slices: [Data], _ format: CMFormatDescription) -> CMSampleBuffer? {
        var bytes = Data(capacity: slices.reduce(0) { $0 + $1.count + 4 })
        for slice in slices {
            withUnsafeBytes(of: UInt32(slice.count).bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(slice)
        }
        var block: CMBlockBuffer?, sample: CMSampleBuffer?, size = bytes.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil,
                  offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              bytes.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: size) }) == noErr
        else { return nil }
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
            sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        return sample
    }

    // MARK: Has it moved?

    /// The brightness of a few thousand squares, with Apple's own scaler. It has to stay cheap: behind another app Encore gets
    /// little time, and a reader that falls behind shows the past.
    private static func shrink(_ picture: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let grid = ScreenChange.grid
        // Every eighth row is enough, and much less to read.
        let skip = 8
        var from = vImage_Buffer(data: CVPixelBufferGetBaseAddressOfPlane(picture, 0), height: vImagePixelCount(CVPixelBufferGetHeightOfPlane(picture, 0) / skip),
                                 width: vImagePixelCount(CVPixelBufferGetWidthOfPlane(picture, 0)), rowBytes: CVPixelBufferGetBytesPerRowOfPlane(picture, 0) * skip)
        guard from.data != nil else { return [] }
        var out = [UInt8](repeating: 0, count: grid.w * grid.h)
        let answer = out.withUnsafeMutableBytes {
            var to = vImage_Buffer(data: $0.baseAddress, height: vImagePixelCount(grid.h), width: vImagePixelCount(grid.w), rowBytes: grid.w)
            return vImageScale_Planar8(&from, &to, nil, vImage_Flags(kvImageDoNotTile))
        }
        return answer == kvImageNoError ? out : []
    }
}
