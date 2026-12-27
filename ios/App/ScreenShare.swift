import AVFAudio
import QuartzCore
import ScreenCaptureKit
import UIKit

/// What the assistant needs from a live picture, wherever it comes from.
protocol LivePicture: AnyObject, Sendable {
    /// The newest picture, or nil when there is none that can be trusted.
    var frame: LiveScreen.Frame? { get }
    /// When the screen last visibly changed.
    var lastMove: ContinuousClock.Instant { get }
    /// How far behind the newest picture was when it came.
    var late: Duration { get }
    var problem: String? { get }
    var pace: (units: Int, bytes: Int, decode: Double, look: Double) { get }
    /// Sends a picture only when something changed, so the newest is always what is on screen.
    var steady: Bool { get }
}
extension LivePicture {
    /// The newest picture shows what is on screen right now. A steady one that came late has been the newest for a while by then.
    var current: Bool {
        guard let frame else { return false }
        return late < LiveScreen.fresh || steady && .now - frame.at > .milliseconds(250)
    }
}
extension LiveScreen: LivePicture {
    static let fresh = Duration.milliseconds(150)
    var steady: Bool { false }
    var pace: (units: Int, bytes: Int, decode: Double, look: Double) { (counts.units, counts.bytes, counts.decode, counts.look) }
}

/// This iPhone's whole screen through Apple's own screen sharing. Unlike the developer picture it leaves the microphone alone, so the
/// owner can talk while Encore works. iOS asks the owner each time it starts, and shows for as long as it runs. The pictures stay on
/// the phone, except those the assistant sends during a task.
@MainActor final class ScreenShare: NSObject, ObservableObject, SCContentSharingPickerObserver {
    enum State: Equatable { case off, asking, starting, on, failed(String) }
    @Published private(set) var state = State.off
    private(set) var pictures: SharedPictures?
    /// For the test that compares the two ways to hear.
    var hears = false

    private let picker = SCContentSharingPicker.shared
    private var stream: SCStream?
    private var waiting: CheckedContinuation<Bool, Never>?

    /// Shows Apple's panel, unless the screen is already shared. True once pictures arrive. Only from the front.
    func begin() async -> Bool {
        if state == .on { return true }
        guard waiting == nil, UIApplication.shared.applicationState == .active else { return false }
        guard picker.isAvailable else { state = .failed("Something else is sharing the screen."); return false }
        state = .asking
        picker.add(self)
        var setup = SCContentSharingPickerConfiguration()
        setup.showsMicrophoneControl = hears
        picker.defaultConfiguration = setup
        picker.isActive = true
        return await withCheckedContinuation { waiting = $0; picker.present(using: .display) }
    }
    func end() { finish(.off) }

    private func finish(_ next: State) {
        state = next
        pictures?.close()
        pictures = nil
        picker.remove(self)
        picker.isActive = false
        if let stream { Task { try? await stream.stopCapture() } }
        stream = nil
        waiting?.resume(returning: next == .on)
        waiting = nil
    }

    private func start(_ filter: SCContentFilter) async {
        guard state == .asking else { return }
        guard filter.style == .display else { return finish(.failed("Encore needs the entire screen to work in other apps.")) }
        state = .starting
        let setup = SCStreamConfiguration(), size = UIScreen.main.nativeBounds.size
        setup.capturesAudio = false
        (setup.width, setup.height) = (Int(size.width), Int(size.height))   // Places Encore taps are measured in this picture.
        let pictures = SharedPictures { [weak self] in Task { @MainActor in if self?.state != .off { self?.finish(.off) } } }
        let stream = SCStream(filter: filter, configuration: setup, delegate: pictures)
        self.pictures = pictures
        self.stream = stream
        do {
            try stream.addStreamOutput(pictures, type: .screen, sampleHandlerQueue: pictures.queue)
            if hears, filter.isMicrophoneEnabled { try stream.addStreamOutput(pictures, type: .microphone, sampleHandlerQueue: pictures.queue) }
            try await stream.startCapture()
        } catch { return finish(.failed("iOS didn’t start sharing the screen. Try again.")) }
        let began = ContinuousClock.now
        while pictures.frame == nil, .now - began < .seconds(4), state == .starting { try? await Task.sleep(for: .milliseconds(20)) }
        guard state == .starting else { return }
        guard pictures.frame != nil else { return finish(.failed("No picture of the screen came. Try again.")) }
        state = .on
        waiting?.resume(returning: true)
        waiting = nil
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in await start(filter) }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in if state == .asking { finish(.off) } }
    }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor in if state == .asking { finish(.failed("iOS didn’t open its sharing panel. Try again.")) } }
    }
}

/// Receives the shared screen. Keeps the newest picture only.
final class SharedPictures: NSObject, LivePicture, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "Encore • shared screen", qos: .userInitiated)
    private let lock = NSLock()
    private var newest: LiveScreen.Frame?
    private var moved = ContinuousClock.now
    private var behind = Duration.zero
    private var trouble: String?
    private var counted = (units: 0, bytes: 0, decode: 0.0, look: 0.0)
    private var sounds = (count: 0, heard: 0)
    private var open = true, inUse = true
    private var thumb = [UInt8]()   // Only on `queue`.
    private let ended: @Sendable () -> Void

    init(ended: @escaping @Sendable () -> Void) { self.ended = ended }

    var frame: LiveScreen.Frame? { lock.withLock { newest } }
    var lastMove: ContinuousClock.Instant { lock.withLock { moved } }
    var late: Duration { lock.withLock { behind } }
    var problem: String? { lock.withLock { trouble } }
    var pace: (units: Int, bytes: Int, decode: Double, look: Double) { lock.withLock { counted } }
    /// Pieces of sound since it was last asked, and how many of them weren't pure silence.
    func takeSounds() -> (count: Int, heard: Int) { lock.withLock { defer { sounds = (0, 0) }; return sounds } }

    let steady = true
    /// Between tasks only the newest picture is kept, without looking at it, to save power.
    var watched: Bool {
        get { lock.withLock { inUse } }
        set { lock.withLock { if newValue, !inUse { moved = .now }; inUse = newValue } }
    }

    func close() { lock.withLock { open = false; newest = nil } }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        lock.withLock { newest = nil; trouble = "ended \((error as NSError).code)" }
        ended()
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sample.isValid, lock.withLock({ open }) else { return }
        if type == .microphone { return hear(sample) }
        guard type == .screen else { return }
        let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
        switch (info?[.status] as? Int).flatMap(SCFrameStatus.init) {
        case .idle: return
        case .blank, .suspended, .stopped: return lock.withLock { newest = nil }   // An old picture must never pass for a new one.
        default: break
        }
        guard let pixels = sample.imageBuffer else { return }
        let began = CACurrentMediaTime(), age = max(0, CMClockGetTime(CMClockGetHostTimeClock()).seconds - sample.presentationTimeStamp.seconds)
        // Another clock would give nonsense. Then the picture counts as just made.
        let late = Duration.milliseconds(age < 10 ? Int(age * 1000) : 0), made = ContinuousClock.now - late
        guard watched else {
            thumb = []
            return lock.withLock { counted.units += 1; behind = late; newest = .init(pixels: pixels, number: counted.units, at: made) }
        }
        let small = LiveScreen.shrink(pixels)
        lock.withLock {
            if ScreenChange.seen(thumb, small) { moved = made }
            behind = late
            counted.units += 1
            counted.look += CACurrentMediaTime() - began
            newest = .init(pixels: pixels, number: counted.units, at: made)
        }
        thumb = small
    }
    private func hear(_ sample: CMSampleBuffer) {
        var loud = false
        try? sample.withAudioBufferList { list, _ in
            for part in list { if let data = part.mData, UnsafeRawBufferPointer(start: data, count: Int(part.mDataByteSize)).contains(where: { $0 != 0 }) { loud = true } }
        }
        lock.withLock { sounds = (sounds.count + 1, sounds.heard + (loud ? 1 : 0)) }
    }
}
