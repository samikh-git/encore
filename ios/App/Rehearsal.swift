#if DEBUG
import AVFoundation
import CoreVideo
import Speech
import UIKit

/// Started from the Mac with ENCORE_SCRIPT: the real assistant on the real phone, with its answers written in advance, one a line.
/// Tests everything but the AI. With ENCORE_ASK instead, the real AI answers that request, using the key saved on the phone.
/// What happened is in Documents/script.txt.
@MainActor enum Rehearsal {
    static var wanted: Bool { ProcessInfo.processInfo.environment["ENCORE_SCRIPT"] != nil || ProcessInfo.processInfo.environment["ENCORE_ASK"] != nil
        || ProcessInfo.processInfo.environment["ENCORE_CODE"] != nil || ProcessInfo.processInfo.environment["ENCORE_WATCH"] != nil
        || ProcessInfo.processInfo.environment["ENCORE_HEAR"] != nil || ProcessInfo.processInfo.environment["ENCORE_SAY"] != nil
        || ProcessInfo.processInfo.environment["ENCORE_VOICES"] != nil
        || ProcessInfo.processInfo.environment["ENCORE_EAR"] != nil || ProcessInfo.processInfo.environment["ENCORE_SHARE"] != nil
        || ProcessInfo.processInfo.environment["ENCORE_PACE"] != nil }

    private actor Script: Mind {
        var lines: [String]
        let opinion: String
        init(_ text: String, opinion: String) { lines = text.split(separator: "\n").map(String.init); self.opinion = opinion }
        private func next() -> String { lines.isEmpty ? "done \"End of the script\"" : lines.removeFirst() }
        /// Several steps of one answer are joined with " ; ".
        nonisolated func answer(_ turns: [Turn]) -> AsyncThrowingStream<String, Error> {
            AsyncThrowingStream { out in Task { for line in await next().components(separatedBy: " ; ") { out.yield(line) }; out.finish() } }
        }
        func review(_ system: String, _ user: String) async throws -> String { "{}" }
        func quick(_ system: String, _ user: String) async throws -> String { "{}" }
        func judge(_ facts: String, picture: Data?) async throws -> String { opinion }
    }

    /// The iPhone reads these lines to itself, without speaker or microphone: what do both speech readers make of the names?
    private static func names(_ lines: [String], _ names: [String], _ log: @escaping (String) -> Void) async {
        guard let place = await SpeechTranscriber.supportedLocale(equivalentTo: .current), let other = await DictationTranscriber.supportedLocale(equivalentTo: .current) else { return log("over no language") }
        log("language \(place.identifier)")
        let mouth = AVSpeechSynthesizer()
        for line in lines {
            let file = URL.temporaryDirectory.appending(path: "said.caf")
            try? FileManager.default.removeItem(at: file)
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                var out: AVAudioFile?, open = true
                let words = AVSpeechUtterance(string: line)
                words.voice = AVSpeechSynthesisVoice(language: place.identifier(.bcp47))
                mouth.write(words) { sound in
                    guard open, let sound = sound as? AVAudioPCMBuffer else { return }
                    if sound.frameLength == 0 { open = false; out = nil; done.resume(); return }
                    if out == nil { out = try? AVAudioFile(forWriting: file, settings: sound.format.settings, commonFormat: sound.format.commonFormat, interleaved: sound.format.isInterleaved) }
                    try? out?.write(from: sound)
                }
            }
            do {
                var heard = [String]()
                for list in [[], names] {
                    let first = SpeechTranscriber(locale: place, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
                    let second = DictationTranscriber(locale: other, contentHints: [], transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
                    guard await AssetInventory.status(forModules: [first, second]) == .installed else { return log("over a language isn't installed yet") }
                    let context = AnalysisContext()
                    context.contextualStrings[.general] = list
                    let analyzer = SpeechAnalyzer(modules: [first, second])
                    try await analyzer.setContext(context)
                    async let a = { var t = ""; for try await x in first.results { t += String(x.text.characters) }; return t }()
                    async let b = { var t = ""; for try await x in second.results { t += String(x.text.characters) }; return t }()
                    if let end = try await analyzer.analyzeSequence(from: AVAudioFile(forReading: file)) { try await analyzer.finalizeAndFinish(through: end) }
                    heard += try await [a, b]
                }
                log("said: \(line)\n    newer: \(heard[0])\n    dictation: \(heard[1])\n    dictation with names: \(heard[3])\n    sound alike: \(Names.heard(in: [heard[2], heard[3]], from: names))")
            } catch { log("failed: \(error)") }
        }
        log("over")
    }

    /// How fast the live picture is, with Encore in front and behind Settings. Keeps no picture.
    private static func watch(_ assistant: Assistant) async {
        let log = assistant.log
        func ms(_ from: ContinuousClock.Instant) -> Int { Int((.now - from) / .milliseconds(1)) }
        let hold = TaskHold(title: "Measuring the screen") {}
        defer { hold.end() }
        do {
            let driver = try await assistant.link.driver()
            var began = ContinuousClock.now
            guard let live = await driver.watch() else { return log("over no reader") }
            func pace(_ name: String, _ seconds: Int) async {
                for _ in 0..<seconds {
                    let a = live.counts
                    try? await Task.sleep(for: .seconds(1))
                    let b = live.counts
                    log("\(name): \(b.units - a.units) in, \(b.pictures - a.pictures) shown, \((b.bytes - a.bytes) / 1024) KB, read \(Int((b.wait - a.wait) * 1000)) ms with decoding \(Int((b.decode - a.decode) * 1000)) and looking \(Int((b.look - a.look) * 1000)), \(Int(live.late / .milliseconds(1))) ms late, still for \(ms(live.lastMove)) ms, problem \(live.problem ?? "none")")
                }
            }
            while live.frame == nil, ms(began) < 10_000 { try? await Task.sleep(for: .milliseconds(10)) }
            log("first picture after \(ms(began)) ms, \(live.frame.map { "\(CVPixelBufferGetWidth($0.pixels)) x \(CVPixelBufferGetHeight($0.pixels))" } ?? "none")")
            await pace("Encore in front", 2)
            guard let settings = await driver.activate("com.apple.Preferences") else { return log("over Settings didn't open") }
            /// Is the live picture what iOS shows right now?
            func same(_ name: String) async {
                for _ in 0..<2 {
                    guard let png = await driver.screenshot(), let frame = live.frame, let now = Look.develop(png, process: 1, app: "x", reading: true),
                          let then = Look.develop(frame.pixels, screen: UIScreen.main.nativeBounds.size, process: 1, app: "x", reading: true) else { return log("\(name): nothing to compare") }
                    let a = await now.words?.value ?? [], b = await then.words?.value ?? []
                    var pairs = [(CGRect, CGRect)]()
                    for word in a where a.filter({ $0.text == word.text }).count == 1 { if let other = b.first(where: { $0.text == word.text }) { pairs.append((word.box, other.box)) } }
                    let low = pairs.max { $0.0.midY < $1.0.midY }, right = pairs.max { $0.0.maxX < $1.0.maxX }
                    log("\(name): \(a.count) words in a screenshot, \(b.count) live, \(pairs.count) the same. Lowest at \(low.map { "\($0.0.midY) and \($0.1.midY)" } ?? "-"), rightmost \(right.map { "\($0.0.maxX) and \($0.1.maxX)" } ?? "-"), of \(now.size) and \(then.size)")
                    try? await Task.sleep(for: .milliseconds(700))
                }
            }
            await pace("Settings in front", 4)
            await same("Settings")
            for down in [true, false, true, false] {
                let before = live.frame?.number ?? 0
                began = .now
                let sent = await driver.send(.swipe(CGPoint(x: 0.5, y: down ? 0.7 : 0.35), CGPoint(x: 0.5, y: down ? 0.35 : 0.7), milliseconds: 250), in: settings)
                let done = ms(began)
                while ContinuousClock.now - live.lastMove < .milliseconds(150), ms(began) < 5000 { try? await Task.sleep(for: .milliseconds(10)) }
                log("scroll \(sent) in \(done) ms, still after \(ms(began)) ms, \((live.frame?.number ?? 0) - before) pictures")
                await same("scrolled")
            }
            if let frame = live.frame {
                for round in 1...3 { for line in await Look.trial(frame.pixels) { log("round \(round) \(line)") } }
            }
            await pace("still", 3)
            await driver.rest()
            log("over problem \(live.problem ?? "none")")
            _ = await driver.activate(Bundle.main.bundleIdentifier ?? "")
        } catch { log("over \(error)") }
    }

    /// Can Encore hear while it sees? Shares the screen, which the owner allows in Apple's panel, and measures the microphone in both
    /// ways while other apps are in front and get tapped. Logs levels and counts, never words or pictures.
    private static func share(_ assistant: Assistant) async {
        guard let voice = assistant.voice else { return }
        let log = assistant.log, share = ScreenShare(), before = voice.wanted
        func ms(_ from: ContinuousClock.Instant) -> Int { Int((.now - from) / .milliseconds(1)) }
        voice.log = log
        share.hears = true
        func watch(_ what: String, _ seconds: Int) async {
            for _ in 0..<seconds {
                let a = share.pictures?.pace
                _ = share.pictures?.takeSounds()
                try? await Task.sleep(for: .seconds(1))
                let b = share.pictures?.pace, sounds = share.pictures?.takeSounds()
                log("\(what): pictures \((b?.units ?? 0) - (a?.units ?? 0)), \(share.pictures.map { Int($0.late / .milliseconds(1)) } ?? -1) ms late, shared sound \(sounds?.heard ?? 0) of \(sounds?.count ?? 0), \(voice.health)")
            }
        }
        do {
            let driver = try await assistant.link.driver()
            voice.begin()
            await watch("microphone alone", 4)
            let shared = await share.begin()
            log("shared \(shared), \(share.state)")
            guard shared, let pictures = share.pictures else { return log("over not shared") }
            if let frame = pictures.frame { log("picture \(CVPixelBufferGetWidth(frame.pixels)) x \(CVPixelBufferGetHeight(frame.pixels)), kind \(CVPixelBufferGetPixelFormatType(frame.pixels))") }
            try? await Task.sleep(for: .milliseconds(1500))   // Apple's panel goes away.
            await watch("Encore in front", 3)
            for app in ["com.apple.Preferences", "com.apple.calculator"] {
                let began = ContinuousClock.now
                guard let process = await driver.activate(app) else { log("\(app) didn't open"); continue }
                let opened = ms(began)
                while pictures.lastMove < began, ms(began) < 3000 { try? await Task.sleep(for: .milliseconds(5)) }
                let first = ms(began)
                while ContinuousClock.now - pictures.lastMove < .milliseconds(130), ms(began) < 4000 { try? await Task.sleep(for: .milliseconds(5)) }
                log("\(app): opened \(opened) ms, first move seen \(first) ms, still \(ms(began)) ms")
                await watch(app, 3)
                for _ in 0..<3 {
                    let t = ContinuousClock.now, sent = await driver.send(.swipe(CGPoint(x: 0.5, y: 0.6), CGPoint(x: 0.5, y: 0.45), milliseconds: 150), in: process)
                    let done = ms(t)
                    while pictures.lastMove < t, ms(t) < 700 { try? await Task.sleep(for: .milliseconds(5)) }
                    log("   touch \(sent) \(done) ms, move seen \(pictures.lastMove >= t ? "\(ms(t)) ms" : "no")")
                }
                if let frame = pictures.frame {
                    let t = ContinuousClock.now, look = Look.develop(frame.pixels, screen: UIScreen.main.nativeBounds.size, process: process, app: app)
                    let made = ms(t), words = await look?.words?.value
                    log("   look \(made) ms, with \(words?.count ?? -1) words \(ms(t)) ms")
                }
                await watch(app + " after touches", 2)
            }
            _ = await driver.activate(Bundle.main.bundleIdentifier ?? "")
            await watch("back in Encore", 3)
        } catch { log("failed \(error)") }
        share.end()
        if !before { voice.end() }
        await assistant.link.close()
        log("over")
    }

    /// How fast do models answer a made-up screen? One "model|service tier|reasoning effort" a line. Costs money, and shows nothing private.
    private static func pace(_ lines: String, _ log: @escaping (String) -> Void) async {
        guard let saved = Choice.mind() as? OpenRouter else { return log("over no key saved") }
        log("chosen on this iPhone: \(saved.model), private \(saved.privately)")
        let size = CGSize(width: 1206, height: 2622)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let drawn = UIGraphicsImageRenderer(size: size, format: format).image { paper in
            UIColor.white.setFill(); paper.fill(CGRect(origin: .zero, size: size))
            for (i, row) in ["Settings", "Search", "Airplane Mode", "Wi-Fi", "Bluetooth", "Cellular", "Battery", "General", "Accessibility", "Camera", "Display", "Sounds", "Focus"].enumerated() {
                (row as NSString).draw(at: CGPoint(x: 90, y: 260 + i * 160), withAttributes: [.font: UIFont.systemFont(ofSize: 60)])
            }
        }
        guard let png = drawn.pngData(), let look = Look.develop(png, process: 1, app: "com.apple.Preferences", reading: true), let jpeg = look.jpeg else { return log("over no picture") }
        _ = await look.words?.value
        log("picture \(Int(look.size.width)) x \(Int(look.size.height)), \(jpeg.count / 1024) KB")
        let turns = [Turn(role: .system, text: Prompts.agent), Turn(role: .user, text: "REQUEST: Turn on Bluetooth\nScreenshot, \(Int(look.size.width)) x \(Int(look.size.height)) pixels:", picture: jpeg, words: await look.scene().listed(in: look.size))]
        let heard = [Turn(role: .system, text: Prompts.meant), Turn(role: .user, text: #"{"heard": "Play some jazz", "second hearing": "", "Encore on screen": "no"}"#)]
        let doubt = [Turn(role: .system, text: Prompts.judge), Turn(role: .user, text: #"USER REQUEST: "Turn on Bluetooth"\nACTION: {"app": "com.apple.Preferences", "action": "tap Bluetooth"}"#, picture: jpeg)]
        // "model|||6000": does a memory of that many characters slow the first word down? By turns, so a slow minute hits all alike.
        let sized = lines.split(separator: "\n").filter { $0.split(separator: "|", omittingEmptySubsequences: false).count > 3 }
        let rounds = sized.isEmpty ? 1 : 7
        for _ in 0..<rounds { for line in lines.split(separator: "\n") {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init), mind = OpenRouter(key: saved.key, model: parts[0], privately: saved.privately)
            func time(_ name: String, _ turns: [Turn], _ tokens: Int, _ own: [String: Any]) async {
                var extra = own.merging(["stream": true, "usage": ["include": true]]) { a, _ in a }
                if parts.count > 1, !parts[1].isEmpty { extra["service_tier"] = parts[1] }
                if parts.count > 2, !parts[2].isEmpty { extra["reasoning"] = ["effort": parts[2]] }
                var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!, timeoutInterval: 40)
                request.httpMethod = "POST"
                request.setValue("Bearer \(mind.key)", forHTTPHeaderField: "Authorization")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try? JSONSerialization.data(withJSONObject: mind.body(turns, tokens: tokens, extra: extra))
                let began = ContinuousClock.now
                func ms() -> Int { Int((.now - began) / .milliseconds(1)) }
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0, headers = ms()
                    var first = -1, text = "", host = "", usage = ""
                    for try await event in bytes.lines {
                        guard event.hasPrefix("data:"), let piece = try? JSONSerialization.jsonObject(with: Data(event.dropFirst(5).utf8)) as? [String: Any] else { if code != 200 { text += event }; continue }
                        host = piece["provider"] as? String ?? host
                        if let u = piece["usage"] as? [String: Any] { usage = "in \(u["prompt_tokens"] ?? 0), out \(u["completion_tokens"] ?? 0), thinking \((u["completion_tokens_details"] as? [String: Any])?["reasoning_tokens"] ?? 0), $\(u["cost"] ?? 0)" }
                        if let new = ((piece["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any])?["content"] as? String, !new.isEmpty { if first < 0 { first = ms() }; text += new }
                    }
                    log("\(line) \(name): \(code), headers \(headers), first word \(first), all \(ms()) ms, \(host), \(usage): \(text.prefix(90).replacingOccurrences(of: "\n", with: " / "))")
                } catch { log("\(line) \(name): failed after \(ms()) ms") }
            }
            if parts.count > 3 {
                var memory = "", i = 0
                while memory.count < Int(parts[3]) ?? 0 { i += 1; memory += "- Search in app \(i): open_app \"App \(i)\", tap \"Search\", type the words, press return\n" }
                var told = turns
                told[0].text += memory.isEmpty ? "" : Notes.rules + memory
                await time("step", told, 768, ["reasoning": ["enabled": false]])
                continue
            }
            for _ in 0..<3 { await time("step", turns, 768, ["reasoning": ["enabled": false]]) }
            for _ in 0..<2 { await time("meant", heard, 60, ["reasoning": ["enabled": false], "response_format": ["type": "json_object"]]) }
            await time("check", doubt, 1200, ["reasoning": ["effort": "low"], "response_format": ["type": "json_object"]])
        } }
        log("over")
    }

    static func run(_ assistant: Assistant) async {
        let environment = ProcessInfo.processInfo.environment, file = URL.documentsDirectory.appending(path: "script.txt")
        let began = ContinuousClock.now
        var lines = [String]()
        assistant.log = { line in
            lines.append("\(Int((.now - began) / .milliseconds(1))) \(line)")
            try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
        assistant.learner.log = assistant.log
        assistant.log("start")
        try? await StartGate.active(within: 10)
        // A code from the Mac without the camera. The made-up key goes to an entry of its own and is removed at once.
        if let text = environment["ENCORE_CODE"] {
            guard let code = KeyTransfer.Code(text) else { return assistant.log("over not a code") }
            let shelf = Vault(service: "encore.phone.rehearsal"), real = OpenRouter.vault.present
            do {
                let answer = try await KeyTransfer.fetch(code) { parcel in
                    assistant.log("got a key of \(parcel.key.count) characters, made up \(parcel.key.hasPrefix("sk-made-up-")), model \(parcel.model), private \(parcel.privately)")
                    guard parcel.key.hasPrefix("sk-made-up-") else { return .failed }
                    if environment["ENCORE_CHECK"] != nil {
                        do { try await OpenRouter.check(parcel.key); return .saved } catch { assistant.log("OpenRouter: \((error as? MindProblem)?.message ?? "problem")"); return .refused }
                    }
                    defer { shelf.remove() }
                    return shelf.save(Data(parcel.key.utf8)) && shelf.read() == Data(parcel.key.utf8) ? .saved : .failed
                }
                assistant.log("over \(answer), test entry gone \(!shelf.present), own key untouched \(OpenRouter.vault.present == real)")
            } catch { assistant.log("over \(error)") }
            return
        }
        if environment["ENCORE_WATCH"] != nil { return await watch(assistant) }
        if environment["ENCORE_SHARE"] != nil { return await share(assistant) }
        if let models = environment["ENCORE_PACE"] { return await pace(models, assistant.log) }
        // "2.5|no, the other one": the owner speaks up that many seconds after the start.
        if let changes = environment["ENCORE_CHANGE"] {
            for change in changes.split(separator: "\n") {
                let parts = change.split(separator: "|", maxSplits: 1).map(String.init)
                guard parts.count == 2, let after = Double(parts[0]) else { continue }
                Task {
                    try? await Task.sleep(for: .seconds(after))
                    assistant.log("OWNER: \(parts[1])")
                    if parts[1] == "stop" { assistant.stop() } else if parts[1].hasPrefix("say:") { await assistant.voice?.pretend(String(parts[1].dropFirst(4))) } else { assistant.add(parts[1]) }
                }
            }
        }
        // Does the microphone keep working around Encore's own voice? Nothing that is heard is written down.
        if environment["ENCORE_EAR"] != nil, let voice = assistant.voice {
            let before = voice.wanted, log = assistant.log
            voice.log = log
            voice.speaker.log = log
            voice.speaker.silent = true
            func watch(_ what: String, _ seconds: Int) async { for _ in 0..<seconds { try? await Task.sleep(for: .seconds(1)); log("\(what): \(voice.health)") } }
            // A whole task with a question, answered after a while: can the owner be heard before, at the question and afterwards?
            if environment["ENCORE_EAR"] == "task" {
                voice.begin()
                await watch("before", 4)
                assistant.start("Rehearsal", mind: Script("open_app \"Calculator\"\nwait 3\nask \"Which one?\"\nwait 3\ndone \"Fine\"", opinion: #"{"effect":"harmless"}"#))
                var asked = 0
                for _ in 0..<40 where assistant.busy {
                    try? await Task.sleep(for: .seconds(1))
                    if case .asking(let q) = assistant.phase { asked += 1; log("question: \(voice.health)"); if asked == 9 { assistant.reply("the first", to: q.id) } }
                    else { log("working, shared \(assistant.share.state == .on): \(voice.health)") }
                }
                await watch("after", 9)
                voice.end()
                await assistant.link.close()   // Cut off too often, iOS stops telling which app is in front until it is restarted.
                if before { voice.begin() }
                log("over"); return
            }
            voice.begin()
            await watch("listening", 4)
            voice.speaker.sample { voice.active }
            await watch("sample while listening", 7)
            voice.end()
            voice.speaker.sample { voice.active }
            try? await Task.sleep(for: .milliseconds(700))
            voice.begin()
            await watch("turned on during a sample", 8)
            voice.end()
            if before { voice.begin() }
            log("over, was \(before ? "on" : "off") before")
            return
        }
        // How fast is each voice? "model|voice", one a line. Played without sound. The owner's own choice is put back.
        if let lines = environment["ENCORE_VOICES"] {
            let speaker = Speaker(), saved = UserDefaults.standard, keys = [Speaker.cloud, Speaker.model, Speaker.voice, Speaker.speed, Speaker.style], old = keys.map { saved.object(forKey: $0) }
            speaker.log = assistant.log
            speaker.silent = true
            try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
            for line in lines.split(separator: "\n") {
                let parts = line.split(separator: "|").map(String.init)
                for key in keys { saved.removeObject(forKey: key) }
                saved.set(true, forKey: Speaker.cloud); saved.set(parts[0], forKey: Speaker.model); saved.set(parts.count > 1 ? parts[1] : "", forKey: Speaker.voice)
                let began = ContinuousClock.now
                await withCheckedContinuation { done in speaker.say("Bluetooth is on. Shall I send it to Anna?", keep: environment["ENCORE_KEEP"] != nil) { done.resume() } }
                assistant.log("   in all \(Int((.now - began) / .milliseconds(1))) ms \(speaker.problem ?? "")")
            }
            for (key, value) in zip(keys, old) { saved.set(value, forKey: key) }
            assistant.log("over")
            return
        }
        if let lines = environment["ENCORE_SAY"] { return await names(lines.components(separatedBy: "\n"), Names.list(environment["ENCORE_NAMES"] ?? ""), assistant.log) }
        // Which of these lines does the AI take as meant for Encore?
        if let lines = environment["ENCORE_HEAR"] {
            guard let mind = Choice.mind() else { assistant.log("over no key saved"); return }
            for line in lines.split(separator: "\n") {
                let began = ContinuousClock.now
                let data = (try? JSONSerialization.data(withJSONObject: ["heard": String(line), "second hearing": String(line), "Encore on screen": "no"])) ?? Data()
                var words = ""
                do { words = "\(isMeant(try await mind.quick(Prompts.meant, String(decoding: data, as: UTF8.self))))" } catch { words = "failed: \((error as? MindProblem)?.message ?? "\(error)")" }
                assistant.log("\(words) in \(Int((.now - began) / .milliseconds(1))) ms: \(line)")
            }
            assistant.log("over")
            return
        }
        if let request = environment["ENCORE_ASK"] {
            guard let mind = Choice.mind() else { assistant.log("over no key saved"); return }
            assistant.start(request, mind: mind)
            return
        }
        // Only this written script gets a fixed opinion. A real request always asks the AI.
        assistant.start("Rehearsal", mind: Script(environment["ENCORE_SCRIPT"] ?? "", opinion: environment["ENCORE_OPINION"] ?? #"{"effect":"harmless"}"#))
    }
}
#endif
