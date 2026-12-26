// Part of the Encore project (2026-12-26): asks Google's iris model, which runs beside Encore with all networking blocked.
import CoreImage
import Foundation

/// Use from one queue. Every step has a time limit, so a stuck model never holds up the camera.
final class IrisReader {
    static let side = 512
    /// No network, so MediaPipe can't report anything, and no files, so no picture can be kept.
    static let rules = "(version 1)(allow default)(deny network*)(deny file-write*)"

    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private var text = Data()
    private var isReady = false, waiting = false, broken = false
    private var area = CGRect.null
    private let drawing = CIContext(options: [.cacheIntermediates: false])
    private var pixels = [UInt8](repeating: 0, count: side * side * 4)

    /// The `eyes` folder of Encore, if the model is there.
    static func folder(root: String? = BrainLauncher.resolvePlan()?.workingDirectory) -> URL? {
        guard let root else { return nil }
        let folder = URL(fileURLWithPath: root).appendingPathComponent("eyes")
        let needed = [".venv/bin/python", "iris.py", "models/face_landmarker.task"]
        return needed.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) } ? folder : nil
    }

    init?(folder: URL) {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", Self.rules, folder.appendingPathComponent(".venv/bin/python").path, "-I",
                             folder.appendingPathComponent("iris.py").path, folder.appendingPathComponent("models/face_landmarker.task").path]
        process.currentDirectoryURL = folder
        process.environment = ["PATH": "/usr/bin:/bin"]  // Encore's keys are none of its business
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let into = input.fileHandleForWriting.fileDescriptor
        _ = fcntl(into, F_SETNOSIGPIPE, 1)
        _ = fcntl(into, F_SETFL, fcntl(into, F_GETFL) | O_NONBLOCK)
        do { try process.run() } catch { return nil }
    }

    deinit { stop() }

    func stop() {
        broken = true
        if process.isRunning { process.terminate() }
    }

    /// The numbers of `iris.py`, or nil: still starting, no face, or too late.
    func read(_ picture: CVPixelBuffer, face: CGRect, within limit: Double = 0.12) -> (iris: [Double], marks: EyeMarks?)? {
        guard !broken else { return nil }
        if !isReady || waiting {  // an answer that came too late belongs to an older picture
            guard let late = line(within: 0) else { return nil }
            if !isReady { guard late == "ready" else { stop(); return nil }; isReady = true }
            waiting = false
        }
        draw(picture, face)
        guard send() else { stop(); return nil }
        waiting = true
        guard let answer = line(within: limit) else { return nil }
        waiting = false
        guard let all = try? JSONDecoder().decode([Double].self, from: Data(answer.utf8)), all.count >= EyeSample.count else { return nil }
        let h = Double(CVPixelBufferGetHeight(picture))
        return (Array(all.prefix(EyeSample.count)), EyeMarks(numbers: Array(all.dropFirst(EyeSample.count)),
                                                             cut: [area.minX, h - area.maxY, area.width, Double(CVPixelBufferGetWidth(picture)), h]))
    }

    /// The face with room around it. The cut moves only when the face does, so it adds no trembling.
    private func draw(_ picture: CVPixelBuffer, _ face: CGRect) {
        let w = Double(CVPixelBufferGetWidth(picture)), h = Double(CVPixelBufferGetHeight(picture))
        let size = max(face.width * w, face.height * h) * 1.8
        let new = CGRect(x: face.midX * w - size / 2, y: face.midY * h - size / 2, width: size, height: size)
        if area.isNull || hypot(new.midX - area.midX, new.midY - area.midY) > area.width * 0.06 || abs(new.width / area.width - 1) > 0.12 { area = new }
        let scale = Double(Self.side) / area.width, frame = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        let cut = CIImage(cvPixelBuffer: picture)
            .transformed(by: CGAffineTransform(translationX: -area.minX, y: -area.minY).concatenating(CGAffineTransform(scaleX: scale, y: scale)))
            .composited(over: CIImage(color: .black)).cropped(to: frame)
        drawing.render(cut, toBitmap: &pixels, rowBytes: Self.side * 4, bounds: frame, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    private func send() -> Bool {
        let into = input.fileHandleForWriting.fileDescriptor, end = ProcessInfo.processInfo.systemUptime + 0.5
        var sent = 0
        while sent < pixels.count {
            let n = pixels.withUnsafeBytes { write(into, $0.baseAddress! + sent, $0.count - sent) }
            if n > 0 { sent += n; continue }
            guard errno == EAGAIN || errno == EINTR, wait(into, POLLOUT, until: end) else { return false }
        }
        return true
    }

    private func line(within limit: Double) -> String? {
        let from = output.fileHandleForReading.fileDescriptor, end = ProcessInfo.processInfo.systemUptime + limit
        var part = [UInt8](repeating: 0, count: 4096)
        while true {
            if let stop = text.firstIndex(of: 10) {
                let found = String(decoding: text[text.startIndex..<stop], as: UTF8.self)
                text = Data(text[text.index(after: stop)...])
                return found
            }
            guard wait(from, POLLIN, until: end) else { return nil }
            let n = Darwin.read(from, &part, part.count)
            guard n > 0 else { stop(); return nil }  // it ended
            text.append(contentsOf: part[0..<n])
        }
    }

    private func wait(_ fd: Int32, _ what: Int32, until end: Double) -> Bool {
        var one = pollfd(fd: fd, events: Int16(what), revents: 0)
        return poll(&one, 1, Int32(max(0, (end - ProcessInfo.processInfo.systemUptime) * 1000))) > 0
    }
}
