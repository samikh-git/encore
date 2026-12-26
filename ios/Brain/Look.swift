import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox
import Vision

/// One look at the screen: what the model gets, and what the phone itself read in it.
struct Look: @unchecked Sendable {
    let process: Int32
    /// Nil when the app is private or iOS doesn't say which it is. Then there is no picture either.
    let app: String?
    var image: CGImage?
    var jpeg: Data?
    var words: Task<[ScreenWord]?, Never>?

    var size: CGSize { CGSize(width: image?.width ?? 0, height: image?.height ?? 0) }
    func place(_ p: CGPoint) -> CGPoint? {
        guard size.width > 0, p.x <= size.width, p.y <= size.height else { return nil }
        return CGPoint(x: p.x / size.width, y: p.y / size.height)
    }
    func scene() async -> Surface { Surface(app: app ?? "", words: await words?.value) }

    /// The same thing at the same place? Compares a small patch, so a clock or a video elsewhere doesn't matter.
    func matches(_ other: Look, at point: CGPoint?) -> Bool {
        guard process == other.process else { return false }
        guard let point else { return true }
        guard let a = patch(point), let b = other.patch(point), a.count == b.count else { return false }
        return zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } / a.count < 14
    }
    private func patch(_ p: CGPoint) -> [UInt8]? {
        let side = 72.0
        let box = CGRect(x: p.x * size.width - side / 2, y: p.y * size.height - side / 2, width: side, height: side)
        guard let cut = image?.cropping(to: box) else { return nil }
        return Self.draw(cut, 24, 24, CGColorSpaceCreateDeviceGray(), .init(rawValue: CGImageAlphaInfo.none.rawValue)) { context in
            context.data.map { Array(UnsafeBufferPointer(start: $0.assumingMemoryBound(to: UInt8.self), count: context.bytesPerRow * 24)) }
        }
    }
    private static func draw<T>(_ image: CGImage, _ w: Int, _ h: Int, _ space: CGColorSpace, _ info: CGBitmapInfo, _ use: (CGContext) -> T?) -> T? {
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return use(context)
    }

    /// The picture with a red ring where the tap would go, for the second check.
    func ringed(at p: CGPoint?) -> Data? {
        guard let image, let p else { return jpeg }
        let w = image.width, h = image.height, r = 26.0
        return Self.draw(image, w, h, CGColorSpaceCreateDeviceRGB(), .init(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)) { context in
            context.setStrokeColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.setLineWidth(5)
            context.strokeEllipse(in: CGRect(x: p.x * Double(w) - r, y: (1 - p.y) * Double(h) - r, width: r * 2, height: r * 2))
            return context.makeImage().flatMap(Self.pack)
        }
    }

    // MARK: Making one

    /// Made smaller for the model. The words are read from the full picture at the same time.
    static func develop(_ png: Data, process: Int32, app: String, reading: Bool = true) -> Look? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil), let full = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return develop(full, process, app, reading) { VNImageRequestHandler(cgImage: full) }
    }
    /// Video comes in blocks, so its picture is a little larger than the screen, with an empty edge at the right and bottom. Left on,
    /// it would move every place Encore taps.
    static func develop(_ live: CVPixelBuffer, screen: CGSize, process: Int32, app: String, reading: Bool = true) -> Look? {
        var full: CGImage?
        VTCreateCGImageFromCVPixelBuffer(live, options: nil, imageOut: &full)
        guard let full, let edge = VideoEdge.cut(CGSize(width: full.width, height: full.height), screen: screen), let cut = full.cropping(to: edge) else { return nil }
        return develop(cut, process, app, reading) { VNImageRequestHandler(cgImage: cut) }
    }
    private static func develop(_ full: CGImage, _ process: Int32, _ app: String, _ reading: Bool, _ handler: @escaping @Sendable () -> VNImageRequestHandler) -> Look? {
        let words = !reading ? nil : Task.detached(priority: .userInitiated) { () -> [ScreenWord]? in
            let first = read(handler())
            if let first, !ScreenWord.keypad(first), app != "com.apple.calculator" { return ScreenWord.merged(first, []) }
            let second = reversed(full).flatMap { read(VNImageRequestHandler(cgImage: $0)) }
            return first.map { ScreenWord.merged($0, second ?? []) } ?? second
        }
        let scale = min(1, 1280 / Double(max(full.width, full.height)))
        let small = draw(full, Int(Double(full.width) * scale), Int(Double(full.height) * scale), CGColorSpaceCreateDeviceRGB(),
                         .init(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)) { $0.makeImage() }
        guard let small, let jpeg = !reading ? Data() : pack(small) else { words?.cancel(); return nil }
        return Look(process: process, app: app, image: small, jpeg: jpeg, words: words)
    }
    /// The first reading starts the reader, which can take seconds. Done while connecting, on an empty picture.
    static func warmUp() {
        Task.detached(priority: .utility) {
            _ = bars(400, 800) { read(VNImageRequestHandler(cgImage: $0)) }
        }
    }
    private static func bars<T>(_ w: Int, _ h: Int, _ use: (CGImage) -> T?) -> T? {
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.setFillColor(gray: 0, alpha: 1)   // Bars like letters, so the reading part starts too.
        for i in 0..<8 { context.fill(CGRect(x: 60 + i * 24, y: 400, width: 8, height: 40)); context.fill(CGRect(x: 60 + i * 24, y: 416, width: 20, height: 7)) }
        return context.makeImage().flatMap(use)
    }
    private static func pack(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }
    /// Smaller, grey and with light and dark swapped. Reading this too finds single letters and digits the usual reading
    /// misses: 12 of Calculator's 19 lower keys instead of 4. Not made with Core Image, whose graphics chip is off limits here.
    private static func reversed(_ full: CGImage) -> CGImage? {
        let w = full.width * 3 / 4, h = full.height * 3 / 4
        return draw(full, w, h, CGColorSpaceCreateDeviceGray(), .init(rawValue: CGImageAlphaInfo.none.rawValue)) { context in
            context.setBlendMode(.difference)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            return context.makeImage()
        }
    }
    private static func read(_ picture: VNImageRequestHandler, fast: Bool = false) -> [ScreenWord]? {
        let ask = VNRecognizeTextRequest()
        ask.recognitionLevel = fast ? .fast : .accurate
        ask.usesLanguageCorrection = false
        ask.automaticallyDetectsLanguage = true
        // iOS refuses the graphics chip to an app that isn't in front, which is where Encore always is here.
        if let devices = try? ask.supportedComputeStageDevices {
            for (stage, options) in devices {
                let calm = options.first { if case .neuralEngine = $0 { true } else { false } } ?? options.first { if case .cpu = $0 { true } else { false } }
                if let calm { ask.setComputeDevice(calm, for: stage) }
            }
        }
        guard (try? picture.perform([ask])) != nil else { return nil }
        return (ask.results ?? []).compactMap { line in
            guard let text = line.topCandidates(1).first?.string else { return nil }
            let b = line.boundingBox   // From the bottom left.
            return ScreenWord(text: text, box: CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height))
        }
    }
    #if DEBUG
    /// Times each way of making and reading a picture.
    static func trial(_ pixels: CVPixelBuffer) async -> [String] {
        await Task.detached {
            var out = [String]()
            func time<T>(_ name: String, _ size: (T) -> Int, _ work: () -> T) { let t = ContinuousClock.now; let r = work(); out.append("\(name) \(Int((.now - t) / .milliseconds(1))) ms, \(size(r))") }
            var image: CGImage?
            time("convert", { (_: Void) in image?.width ?? 0 }) { VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image); return () }
            time("read video", { $0?.count ?? -1 }) { read(VNImageRequestHandler(cvPixelBuffer: pixels)) }
            time("read video fast", { $0?.count ?? -1 }) { read(VNImageRequestHandler(cvPixelBuffer: pixels), fast: true) }
            guard let image else { return out }
            time("jpeg", { $0?.count ?? 0 }) { draw(image, image.width / 2, image.height / 2, CGColorSpaceCreateDeviceRGB(), .init(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)) { $0.makeImage().flatMap(pack) } }
            return out
        }.value
    }
    #endif
}
