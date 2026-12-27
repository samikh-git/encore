import AVFoundation
import NaturalLanguage

/// Reads aloud, with the voice the owner chose: one on this iPhone, or a stronger model through their OpenRouter account. If that
/// one doesn't answer in time, the iPhone's own voice says it.
@MainActor final class Speaker: ObservableObject {
    static let on = "encore.talkBack", doneToo = "encore.talkBack.done", cloud = "encore.voice.cloud"
    static let local = "encore.voice.local", rate = "encore.voice.rate", model = "encore.voice.model", voice = "encore.voice.name"
    static let speed = "encore.voice.speed", style = "encore.voice.style"
    static let usualModel = "elevenlabs/eleven-v4-turbo", usualVoice = "sarah"

    @Published private(set) var speaking = false
    @Published private(set) var problem: String?
    /// What it says, so its own voice isn't taken for the owner's.
    private(set) var saying = ""
    private(set) var ended: ContinuousClock.Instant?
    private let mouth = AVSpeechSynthesizer()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var work: Task<Void, Never>?
    #if DEBUG
    var log: (String) -> Void = { _ in }
    var silent = false
    #endif

    static var wanted: Bool { UserDefaults.standard.bool(forKey: on) }

    func say(_ text: String, keep: Bool = false, then: @escaping () -> Void = {}) {
        stop()
        guard !text.isEmpty else { return then() }
        speaking = true
        saying = text
        problem = nil
        work = Task {
            defer { if !Task.isCancelled { speaking = false; ended = .now; then() } }
            if UserDefaults.standard.bool(forKey: Self.cloud) {
                do { return try await stream(text, keep: keep) } catch {
                    guard !Task.isCancelled else { return }
                    problem = (error as? MindProblem)?.message ?? "This voice didn’t answer, so your iPhone’s own voice spoke."
                    quiet()
                }
            }
            await speak(text)
        }
    }
    func stop() {
        work?.cancel()
        work = nil
        quiet()
        mouth.stopSpeaking(at: .immediate)
        speaking = false
    }
    private func quiet() {
        player?.stop()
        engine?.stop()
        (player, engine) = (nil, nil)
    }

    private func speak(_ text: String) async {
        let line = AVSpeechUtterance(string: text), saved = UserDefaults.standard
        let language = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
        // The chosen voice can only read its own language well.
        if let own = saved.string(forKey: Self.local).flatMap(AVSpeechSynthesisVoice.init(identifier:)), language == nil || text.count < 25 || own.language.hasPrefix(language!) { line.voice = own }
        else if let language, !AVSpeechSynthesisVoice.currentLanguageCode().hasPrefix(language) { line.voice = AVSpeechSynthesisVoice(language: language) }
        let rate = saved.object(forKey: Self.rate) as? Double ?? 1
        line.rate = min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(0.5 + rate / 2))
        #if DEBUG
        if silent { line.volume = 0 }
        #endif
        mouth.speak(line)
        repeat { try? await Task.sleep(for: .milliseconds(50)) } while mouth.isSpeaking && !Task.isCancelled
    }

    /// Plays while the rest is still arriving.
    private func stream(_ text: String, keep: Bool) async throws {
        guard let mind = Choice.mind() as? OpenRouter else { throw MindProblem(kind: .key, message: "Add your AI key first.") }
        let saved = UserDefaults.standard, model = saved.string(forKey: Self.model) ?? Self.usualModel
        let voice = saved.string(forKey: Self.voice) ?? (model == Self.usualModel ? Self.usualVoice : "")
        let speed = saved.object(forKey: Self.speed) as? Double, style = saved.string(forKey: Self.style) ?? ""
        let name = Recording.name(text, model: model, voice: voice, speed: speed, style: style)
        if keep, let old = Recording.read(name) {
            let format = SoundFormat(rate: old.rate, channels: old.channels), (player, sound) = try open(format)
            #if DEBUG
            log("\(model): kept recording")
            #endif
            if let buffer = Self.buffer([UInt8](old.sound), format, sound) { player.play(); await player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) }
            return quiet()
        }
        let request = try mind.speech(text, model: model, voice: voice, speed: speed, style: style)
        let began = ContinuousClock.now
        // A reply that comes late is worse than one in a plainer voice.
        let late = Task { try await Task.sleep(for: .seconds(5)) }
        let call = Task { try await URLSession.shared.bytes(for: request) }
        let clock = Task { if (try? await late.value) != nil { call.cancel() } }
        defer { late.cancel(); clock.cancel() }
        let (bytes, response) = try await withTaskCancellationHandler { try await call.value } onCancel: { call.cancel() }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            throw code == 400 ? MindProblem(kind: .other, message: "This model doesn’t accept these settings. Choose another voice or clear the style.") : MindProblem.status(code, privately: mind.privately)
        }
        let type = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"), format = SoundFormat.read(type, model: model)
        let (player, sound) = try open(format)
        var chunk = [UInt8](), total = 0, first = 0, whole = Data()
        let size = Int(format.rate) * 2 * format.channels / 5   // A fifth of a second.
        chunk.reserveCapacity(size)
        func hand(_ last: Bool) async throws {
            guard let buffer = Self.buffer(chunk, format, sound) else { return }
            total += chunk.count
            if keep { whole.append(contentsOf: chunk) }
            chunk.removeAll(keepingCapacity: true)
            if last { player.play(); await player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) } else { player.scheduleBuffer(buffer, completionHandler: nil) }
        }
        for try await byte in bytes {
            chunk.append(byte)
            guard chunk.count == size else { continue }
            try Task.checkCancellation()
            try await hand(false)
            if first == 0 { late.cancel(); first = Int((.now - began) / .milliseconds(1)) }
            // Two pieces in hand, so a short gap isn't heard.
            if !player.isPlaying, total >= size * 2 { player.play() }
        }
        if chunk.isEmpty { chunk = [UInt8](repeating: 0, count: 2 * format.channels) }
        guard total + chunk.count > 200 else { throw MindProblem(kind: .busy, message: "This voice sent no sound.") }
        // All of it has come, so it can be kept, even if the owner stops listening now.
        if keep { try Task.checkCancellation(); Recording(rate: format.rate, channels: format.channels, sound: whole + chunk).save(name) }
        try await hand(true)
        #if DEBUG
        log("\(model): first sound \(first) ms, \(String(format: "%.1f", Double(total) / format.rate / 2 / Double(format.channels))) s long, \(type ?? "no type")")
        #endif
        quiet()
    }

    private func open(_ format: SoundFormat) throws -> (AVAudioPlayerNode, AVAudioFormat) {
        guard let sound = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.rate, channels: AVAudioChannelCount(format.channels), interleaved: false) else { throw FlightFault.internalProblem }
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: sound)
        #if DEBUG
        if silent { player.volume = 0 }
        #endif
        (self.engine, self.player) = (engine, player)
        try engine.start()
        return (player, sound)
    }
    private static func buffer(_ bytes: [UInt8], _ format: SoundFormat, _ sound: AVAudioFormat) -> AVAudioPCMBuffer? {
        let count = bytes.count / 2 / format.channels
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: sound, frameCapacity: AVAudioFrameCount(count)), let out = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(count)
        for i in 0..<count { for c in 0..<format.channels {
            let at = (i * format.channels + c) * 2
            out[c][i] = Float(Int16(bitPattern: UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8)) / 32768
        } }
        return buffer
    }

    /// Off the microphone, the sound needs a session of its own.
    func sample(_ listening: @escaping () -> Bool) {
        if !listening() { try? AVAudioSession.sharedInstance().setCategory(.playback, options: .duckOthers); try? AVAudioSession.sharedInstance().setActive(true) }
        say("Bluetooth is on. Shall I send it to Anna?", keep: true) { if !listening() { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) } }
    }
}
