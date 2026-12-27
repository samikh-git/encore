import AVFoundation
import os
import Speech
import SwiftUI

/// Talking with Encore. The iPhone itself turns speech into text, so no sound leaves it. Once the owner turns
/// it on it stays on, in other apps too and the next time Encore opens, until the owner turns it off.
@MainActor final class Voice: NSObject, ObservableObject {
    enum State: Equatable { case off, preparing(String), on, failed(String) }
    @Published private(set) var state = State.off
    /// What is being said, while it is being said.
    @Published private(set) var words = ""
    /// Shown for as long as Encore listens, also between tasks.
    private(set) var island: Island?
    var listening: Bool { state == .on }

    private weak var assistant: Assistant?
    private let engine = AVAudioEngine()
    let speaker = Speaker()
    private var analyzer: SpeechAnalyzer?
    private var feed: AsyncStream<AnalyzerInput>.Continuation?
    private var reading: Task<Void, Never>?
    private var pausing: Task<Void, Never>?
    /// Asks whether something was meant for Encore.
    private var asking: Task<Void, Never>?
    private var waiting: Spoken?
    private var settled = "", loose = ""
    /// The same from the second reader, which knows the owner's names.
    private var settled2 = "", loose2 = ""
    /// Up to where the sound has been heard, and up to where it has been acted on.
    private var heardTo = CMTime.zero, used = CMTime.zero
    /// iOS gives silence instead of the microphone.
    @Published private(set) var deaf = false
    private var hearing = Deafness()
    /// The kind of sound the microphone was set up for.
    private var form: AVAudioFormat?
    let names = NameBook()
    /// On, or about to be: the sound belongs to the microphone.
    var active: Bool { reading != nil }
    /// The owner is saying something, or it isn't clear yet whether it was meant for Encore.
    var ownerTalks: Bool { !words.isEmpty || asking != nil }
    /// Someone began to say something, so Encore touches nothing until it is clear what.
    var holds: Bool {
        guard ownerTalks, let firstWord, !(overVoice && Heard.echoes(words, speaker.saying)) else { return false }
        return Heard.holds(words, for: Int((.now - firstWord) / .milliseconds(1)), nearby: nearby.map { .now - $0 < .seconds(30) } == true)
    }
    /// When what is being said now began, and when something was last said that wasn't meant for Encore.
    private var firstWord: ContinuousClock.Instant?, nearby: ContinuousClock.Instant?
    /// These words began while Encore was speaking.
    private var overVoice = false
    /// When the last new word came.
    private var lastWord: ContinuousClock.Instant?
    /// Asked for with Talk: once the microphone runs, the owner is asked to share the screen.
    private var wantsShare = false
    #if DEBUG
    var log: (String) -> Void = { _ in }
    /// How it is going, without a word of what was heard.
    var health: String {
        let (count, loudest) = Ear.meter.withLock { m in defer { m = (0, 0) }; return m }
        return "\(state), engine \(engine.isRunning ? "runs" : "STOPPED"), \(count) sounds, loudest \(String(format: "%.5f", loudest)), speaking \(speaker.speaking), session \(AVAudioSession.sharedInstance().category.rawValue), words \(words.count), deaf \(deaf)"
    }
    #endif
    private static let setting = "encore.listens"
    private(set) var wanted: Bool {
        get { UserDefaults.standard.bool(forKey: Self.setting) }
        set { UserDefaults.standard.set(newValue, forKey: Self.setting) }
    }

    init(_ assistant: Assistant) {
        self.assistant = assistant
        super.init()
        let center = NotificationCenter.default
        // A call or Siri takes the microphone. Encore listens again afterwards.
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let began = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
            MainActor.assumeIsolated { if began { self?.rest() } else { self?.resume() } }
        }
        // Headphones came or went.
        center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.engine.isRunning == false { self?.keepAlive() } }
        }
    }

    /// Listens again if the owner had it on: when Encore opens, and after a call.
    func resume() { if wanted, Choice.mind() != nil { begin() } }
    /// The microphone is needed elsewhere.
    private func rest() {
        guard wanted, reading != nil else { return }
        close(keepIsland: true)
        state = .preparing("Paused while the microphone is in use")
    }
    /// `sharing`: also ask for the screen, so Encore can see and hear at once. iOS asks each time, so only after a tap on Talk.
    func begin(sharing: Bool = false) {
        if sharing { wantsShare = true }
        if state == .on { askForScreen() }
        guard state != .on, reading == nil else { return }
        wanted = true
        speaker.stop()   // A sample playing without the microphone would take the sound away when it ends.
        state = .preparing("Getting ready")
        reading = Task {
            var worked = ContinuousClock.now, tries = 0
            while !Task.isCancelled {
                var trouble: String?
                do { try await listen() } catch let error as Trouble { wanted = false; trouble = error.words } catch {
                    #if DEBUG
                    log("listening ended: \(error)")
                    #endif
                }
                guard !Task.isCancelled else { return }
                // The speech reader can end by itself. It is started again, but not forever when it fails at once.
                if state == .on, .now - worked > .seconds(60) { tries = 0 }
                tries += 1
                worked = .now
                if trouble != nil || tries > 5 {
                    close()
                    state = .failed(trouble ?? "The microphone didn’t start. Try again.")
                    return
                }
                quiet()
                state = .preparing("Getting ready")
                try? await Task.sleep(for: .milliseconds(400 * tries))
            }
        }
    }
    func end() {
        wanted = false
        close()
        assistant?.share.end()
        state = .off
    }
    private func close(keepIsland: Bool = false) {
        [reading, asking].forEach { $0?.cancel() }
        (reading, asking, waiting) = (nil, nil, nil)
        quiet()
        speaker.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        guard !keepIsland else { return }
        // A running task keeps the island and closes it itself.
        if assistant?.busy != true, let island { Task { await island.end("Stopped listening", loud: false) } }
        island = nil
    }
    /// The microphone can stop without a word, when the sound is taken away or changes. Then everything starts afresh.
    private func keepAlive() {
        let sound = Ear.sounded.withLock { s in defer { s = false }; return s }
        // Encore's own sharing leaves the microphone alone.
        let captured = assistant?.share.pictures == nil && UIApplication.shared.connectedScenes.contains { ($0 as? UIWindowScene)?.traitCollection.sceneCaptureState == .active }
        let back = hearing.check(sound: sound, captured: captured)
        if deaf != hearing.deaf { deaf = hearing.deaf }
        guard listening, back || !engine.isRunning, let analyzer else { return }
        // From another app iOS lets nobody start a microphone, so one that runs is never stopped there.
        guard UIApplication.shared.applicationState == .active else { return }
        if engine.inputNode.outputFormat(forBus: 0) == form {
            engine.stop()
            let ran: Bool = (try? engine.start()) != nil
            #if DEBUG
            log("microphone restarted: \(ran)")
            #endif
            if ran { return }
        }
        self.analyzer = nil
        state = .preparing("Getting ready")
        Task { await analyzer.cancelAndFinishNow() }   // Ends the reading, which begins again.
    }
    /// Ends the microphone and both readers.
    private func quiet() {
        pausing?.cancel()
        pausing = nil
        feed?.finish()
        feed = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
        (settled, loose, settled2, loose2, words) = ("", "", "", "", "")
        (heardTo, used) = (.zero, .zero)
        (deaf, hearing) = (false, Deafness())
        (firstWord, lastWord) = (nil, nil)
    }

    private func askForScreen() {
        guard wantsShare else { return }
        wantsShare = false
        Task { [weak assistant] in _ = await assistant?.share.begin() }
    }

    private struct Trouble: Error { let words: String }

    private func listen() async throws {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw Trouble(words: "Encore may not use the microphone. Allow it in Settings › Apps › Encore.")
        }
        guard SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current) else {
            throw Trouble(words: "This iPhone can’t turn speech in your language into text by itself. Type your request instead.")
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        // Only Apple's dictation reader takes a list of names. The other one is better at everything else, so both listen.
        await names.load()
        var second: DictationTranscriber?
        if let place = await DictationTranscriber.supportedLocale(equivalentTo: .current) {
            second = DictationTranscriber(locale: place, contentHints: [], transcriptionOptions: [], reportingOptions: [.volatileResults, .frequentFinalization], attributeOptions: [])
        }
        let readers: [any SpeechModule] = [transcriber] + (second.map { [$0] } ?? [])
        if let missing = try await AssetInventory.assetInstallationRequest(supporting: readers) {
            state = .preparing("Getting your language from Apple")
            try await missing.downloadAndInstall()
        }
        try Task.checkCancellation()

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)   // Takes out what the iPhone itself plays, such as a video or Encore's voice.
        input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: true, duckingLevel: .min)
        let from = input.outputFormat(forBus: 0)
        guard from.sampleRate > 0, let to = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: readers, considering: from),
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: from.sampleRate, channels: 1, interleaved: false),
              let ear = Ear(from: mono, to: to) else { throw Trouble(words: "The microphone didn’t start. Try again.") }
        let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(200))
        let analyzer = SpeechAnalyzer(modules: readers, options: .init(priority: .userInitiated, modelRetention: .lingering))
        let context = AnalysisContext()
        context.contextualStrings[.general] = names.forReader
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: to)
        try Task.checkCancellation()
        // Headphones may have come or gone meanwhile. Then it starts over with the new kind of sound, where going on would crash.
        guard input.outputFormat(forBus: 0) == from else { throw CancellationError() }
        input.installTap(onBus: 0, bufferSize: 2048, format: from) { @Sendable buffer, _ in if let next = ear.take(buffer) { feed.yield(AnalyzerInput(buffer: next)) } }
        self.analyzer = analyzer
        self.feed = feed
        form = from
        engine.prepare()
        try engine.start()
        try await analyzer.start(inputSequence: stream)
        if island == nil { island = Island(); await island?.show("Listening", number: 0) }
        state = .on
        askForScreen()
        let other = Task { [weak self] in
            guard let second else { return }
            for try await result in second.results {
                guard let self, result.range.start >= used else { continue }   // Late words of what was already acted on.
                let text = String(result.text.characters)
                if result.isFinal { settled2 += text; loose2 = "" } else { loose2 = text }
            }
        }
        let watch = Task { [weak self] in while (try? await Task.sleep(for: .seconds(2))) != nil { self?.keepAlive() } }
        defer { other.cancel(); watch.cancel() }
        for try await result in transcriber.results {
            guard result.range.start >= used else { continue }
            heardTo = max(heardTo, result.range.end)
            let text = String(result.text.characters)
            if result.isFinal { settled += text; loose = "" } else { loose = text }
            hear()
        }
    }
    /// The words so far have changed.
    private func hear() {
        let now = Heard.tidy(settled + loose)
        if words.isEmpty, !now.isEmpty {
            firstWord = .now
            overVoice = speaker.speaking || speaker.ended.map { .now - $0 < .milliseconds(600) } == true
            Choice.mind()?.wake()
            assistant?.forgetAhead()
            if assistant?.busy != true { assistant?.link.warm() }
        }
        // The final version of the same words, with better commas, is no reason to wait again.
        func bare(_ text: String) -> String { plain(text).filter { $0.isLetter || $0.isNumber } }
        let new = bare(now) != bare(words), began = words.isEmpty
        words = now
        guard new else { return }
        lastWord = .now
        guard !now.isEmpty else { pausing?.cancel(); return }
        if began, holds { assistant?.ownerBegan() }
        // The owner cuts in: Encore stops talking at once, not when they have finished.
        if speaker.speaking { if now.contains(" "), !Heard.echoes(now, speaker.saying) { speaker.stop() } } else { assistant?.getAhead(now) }
        pause()
    }
    #if DEBUG
    /// As if the owner said this, word by word. Everything but the microphone and the speech reader is real.
    func pretend(_ said: String) async {
        let parts = said.split(separator: " ")
        for count in 1...max(1, parts.count) {
            loose = parts.prefix(count).joined(separator: " ")
            hear()
            try? await Task.sleep(for: .milliseconds(count < parts.count ? 250 : 0))
        }
        (settled, loose) = (said + ".", "")
        hear()
    }
    #endif

    /// The owner has finished once nothing new comes for a moment. How long depends on what was said: see `Heard.patience`.
    private func pause() {
        pausing?.cancel()
        guard !words.isEmpty else { return }
        pausing = Task {
            let short = meaning == .stop
            var answering = false
            if case .asking = assistant?.phase { answering = true }
            do { try await Task.sleep(for: .milliseconds(Heard.patience(words, busy: assistant?.busy == true, answering: answering))) } catch { return }
            if !short {
                try? await analyzer?.finalize(through: nil)   // Brings the last words of both readers, which can start this again.
                let limit = ContinuousClock.now + .milliseconds(300)
                while !loose.isEmpty || !loose2.isEmpty, .now < limit { do { try await Task.sleep(for: .milliseconds(20)) } catch { return } }
            }
            let now = meaning, second = Heard.tidy(settled2 + loose2), said = words
            used = heardTo
            (settled, loose, settled2, loose2, words) = ("", "", "", "", "")
            act(now, second, said)
        }
    }
    private var meaning: Heard { Heard.read(words, busy: assistant?.busy == true) }
    private func act(_ heard: Heard, _ second: String, _ said: String) {
        guard let assistant else { return }
        // What Encore says itself may slip through. Anything else is the owner cutting in.
        if overVoice, heard != .stop, Heard.echoes(said, speaker.saying) { return }
        if speaker.speaking { speaker.stop() }
        func spoken(_ words: String) -> Spoken { Spoken(text: words, second: second, alike: Names.heard(in: [words, second], from: names.all)) }
        switch heard {
        case .stop: forget(); assistant.stop()
        case .add(let words): change(spoken(words), sure: Heard.isChange(words) || Heard.read(said, busy: false) == .start(words, called: true))
        case .start(let words, let called): begin(spoken(words), called)
        case .nothing: break
        }
    }
    private func forget() { asking?.cancel(); (asking, waiting) = (nil, nil) }
    /// Something said while Encore works. A clear correction counts at once. For the rest the AI says whether it was meant for Encore,
    /// while the task goes on, so talk nearby doesn't disturb it. An answer to Encore's question needs no check.
    private func change(_ new: Spoken, sure: Bool) {
        guard let assistant, let mind = Choice.mind() else { return }
        asking?.cancel()
        var said = new
        if let first = waiting { said = first.and(new) }
        waiting = said
        let task = assistant.request
        var answering = false
        if case .asking(let question) = assistant.phase {
            answering = question.kind != .approve
            // Permission is only given by hand, since anyone nearby can say yes.
            if question.kind == .approve, Heard.agrees(said.text) { return forget() }
        }
        if sure || answering { forget(); return assistant.add(said.text, hint: said.hint, quietFor: quietFor) }
        asking = Task {
            // Without an answer it counts: the assistant itself ignores what has nothing to do with it.
            let reply = try? await mind.quick(Prompts.change, Self.json(["task": String(task.prefix(300)), "heard": String(said.text.prefix(600)), "second hearing": String(said.second.prefix(600))]))
            guard !Task.isCancelled else { return }
            forget()
            guard reply.map(isMeant) ?? true else { nearby = .now; return assistant.ignored() }
            nearby = nil
            if assistant.busy { assistant.add(said.text, hint: said.hint, quietFor: quietFor) } else { assistant.start(said.text, mind: mind, spoken: true, hint: said.hint) }
        }
    }
    /// How long ago the owner said the last word.
    private var quietFor: Int { lastWord.map { Int((.now - $0) / .milliseconds(1)) } ?? 0 }
    private static func json(_ facts: [String: String]) -> String { String(decoding: (try? JSONSerialization.data(withJSONObject: facts)) ?? Data(), as: UTF8.self) }
    /// The microphone is always on, so the AI first says whether this was meant for Encore. Meanwhile Encore already connects.
    private func begin(_ new: Spoken, _ called: Bool) {
        guard let assistant, let mind = Choice.mind() else { return }
        asking?.cancel()
        var said = new
        // A pause in the middle of a sentence: both parts belong together.
        if let first = waiting { said = first.and(new) }
        waiting = said
        assistant.link.warm()
        asking = Task {
            // "Open Gmail" is meant, and does no harm if it wasn't. "Open the window" isn't: there is no such app.
            // So is a correction right after a task.
            var meant = called || Heard.isChange(said.text) && assistant.before(within: 15) != nil
            switch Direct.read(said.text) {
            case .home: meant = true
            case .open(let names, then: nil): if !meant { meant = await assistant.has(names) }
            default: break
            }
            if !meant {
                var facts = ["heard": String(said.text.prefix(600)), "second hearing": String(said.second.prefix(600)),
                             "Encore on screen": UIApplication.shared.applicationState == .active ? "yes" : "no"]
                if let before = assistant.before(within: 30) { facts["just finished"] = String(before.request.prefix(300)) }
                meant = isMeant((try? await mind.quick(Prompts.meant, Self.json(facts))) ?? "")
            }
            guard !Task.isCancelled else { return }
            forget()
            guard meant else { nearby = .now; return assistant.ignored() }
            nearby = nil
            if assistant.busy { assistant.add(said.text, hint: said.hint, quietFor: quietFor) } else { assistant.start(said.text, mind: mind, spoken: true, hint: said.hint, quietFor: quietFor) }
        }
    }

    /// Encore speaks only if the owner turned that on, and only to an owner who is talking with it.
    var speaks: Bool { listening && Speaker.wanted }
    func say(_ text: String) { if speaks { speaker.say(TalkBack.short(text)) } }
    /// Nothing is said for a task that simply worked, unless the owner wants that too.
    func say(_ ending: Assistant.Ending) {
        switch ending {
        case .stopped: break
        case .done where !UserDefaults.standard.bool(forKey: Speaker.doneToo): break
        case .done: say("Done.")
        default: if let words = ending.said { say(words) }
        }
    }
}

/// Turns the microphone's sound into what the speech reader wants. Used only on the microphone's own thread.
private final class Ear: @unchecked Sendable {
    /// Whether anything but pure silence has come since it was last asked.
    static let sounded = OSAllocatedUnfairLock(initialState: false)
    #if DEBUG
    static let meter = OSAllocatedUnfairLock(initialState: (0, Float(0)))
    #endif
    private let from: AVAudioFormat, to: AVAudioFormat, converter: AVAudioConverter
    init?(from: AVAudioFormat, to: AVAudioFormat) {
        guard let converter = AVAudioConverter(from: from, to: to) else { return nil }
        converter.primeMethod = .none
        (self.from, self.to, self.converter) = (from, to, converter)
    }
    func take(_ sound: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        // With voice processing on there can be several channels. The first is the cleaned voice.
        guard let source = sound.floatChannelData, let one = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: sound.frameLength), let target = one.floatChannelData,
              let out = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(Double(sound.frameLength) * to.sampleRate / from.sampleRate) + 32) else { return nil }
        one.frameLength = sound.frameLength
        target[0].update(from: source[0], count: Int(sound.frameLength))
        var top = Float(0)
        for i in 0..<Int(sound.frameLength) { top = max(top, abs(source[0][i])) }
        if top > 0 { Self.sounded.withLock { $0 = true } }
        #if DEBUG
        Self.meter.withLock { [top] m in m = (m.0 + 1, max(m.1, top)) }
        #endif
        var given = false, problem: NSError?
        converter.convert(to: out, error: &problem) { _, status in
            defer { given = true }
            status.pointee = given ? .noDataNow : .haveData
            return given ? nil : one
        }
        return problem == nil && out.frameLength > 0 ? out : nil
    }
}
