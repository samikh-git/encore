// Part of the Encore project (2026-12-25): reads where the eyes point. Pictures are looked at and dropped, never kept or sent.
import AVFoundation
import Vision

public final class EyeCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// On the main thread, up to 20 times a second. Nil when there is no face.
    public var onSample: ((EyeSample?, Double) -> Void)?
    public var onProblem: ((String) -> Void)?

    private let queue = DispatchQueue(label: "encore.eye-camera", qos: .userInitiated)
    private var session: AVCaptureSession?
    private var lastLook = 0.0
    private var watcher: NSObjectProtocol?
    private var iris: IrisReader?

    /// Google's iris model is there to be used.
    public static var hasIris: Bool { IrisReader.folder() != nil }

    /// The Mac's own camera, or one plugged in. Never an iPhone lying on the desk.
    static func camera() -> AVCaptureDevice? {
        var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera]
        if #available(macOS 14.0, *) { types.append(.external) } else { types.append(.externalUnknown) }
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
            .devices.first { !$0.isContinuityCamera && !$0.isSuspended }
    }

    public func start() {
        queue.async { [self] in
            if iris == nil { iris = IrisReader.folder().flatMap(IrisReader.init) }
            guard iris != nil else { return tell("Google’s iris model is missing") }
            guard session == nil else { return }
            guard let device = Self.camera(), let input = try? AVCaptureDeviceInput(device: device) else {
                return tell("No camera found")
            }
            let new = AVCaptureSession()
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            output.setSampleBufferDelegate(self, queue: queue)
            guard new.canAddInput(input), new.canAddOutput(output) else { return tell("The camera is not available") }
            new.addInput(input)
            new.addOutput(output)
            // An eye is small, so take the sharpest picture there is.
            for preset in [AVCaptureSession.Preset.hd1920x1080, .hd1280x720, .high] where new.canSetSessionPreset(preset) {
                new.sessionPreset = preset
                break
            }
            watcher = NotificationCenter.default.addObserver(forName: .AVCaptureSessionRuntimeError, object: new, queue: nil) { [weak self] _ in
                self?.tell("The camera stopped")
            }
            session = new
            new.startRunning()
        }
    }

    public func stop() {
        queue.async { [self] in
            if let watcher { NotificationCenter.default.removeObserver(watcher) }
            watcher = nil
            session?.stopRunning()
            session = nil
            iris?.stop()
            iris = nil
        }
    }

    private func tell(_ problem: String) { DispatchQueue.main.async { [weak self] in self?.onProblem?(problem) } }

    public func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastLook >= 0.045, let picture = CMSampleBufferGetImageBuffer(buffer) else { return }
        lastLook = now
        let sample = Self.sample(in: picture, iris: iris)
        DispatchQueue.main.async { [weak self] in self?.onSample?(sample, now) }
    }

    /// The nearest face counts, so someone behind you can't pick. Apple's face finder says where it is, Google's model measures its eyes.
    static func sample(in picture: CVPixelBuffer, iris: IrisReader?) -> EyeSample? {
        let finder = VNDetectFaceRectanglesRequest()
        finder.revision = VNDetectFaceRectanglesRequestRevision3
        try? VNImageRequestHandler(cvPixelBuffer: picture, options: [:]).perform([finder])
        let nearest = finder.results?.max { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }
        guard let nearest, let seen = iris?.read(picture, face: nearest.boundingBox) else { return nil }
        return EyeSample(iris: seen.iris, marks: seen.marks)
    }
}
