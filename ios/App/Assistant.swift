import SwiftUI
import UIKit

/// One request at a time. The screen is live video, and each step is checked and carried out while the model writes the next one.
@MainActor final class Assistant: ObservableObject {
    struct Question: Equatable {
        enum Kind { case approve, reply, paused }
        let id: Int, kind: Kind, words: String
    }
    enum Ending: Equatable {
        case done(String), answer(String), stuck(String), stopped(String?)
        case problem(MindProblem), fault(FlightFault)
    }
    enum Phase: Equatable { case idle, working, asking(Question), over(Ending) }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var steps = [String]()
    @Published private(set) var request = ""
    let link = PhoneLink()
    let learner = Learner()
    /// Set while the owner talks with Encore.
    weak var voice: Voice?

    private var work: Task<Void, Never>?
    private var island: Island?
    private var hold: TaskHold?
    /// Encore has left the screen for this request, so being in front again means the owner opened it.
    private var away = false
    /// iOS's own panel has been closed since Encore last left the screen.
    private var uncovered = false
    /// Encore opened its island itself, so it has to close it too.
    private var revealed = false
    private var reason: String?
    private var pending: (id: Int, reply: CheckedContinuation<String?, Never>)?
    private var asked = 0
    private var live: LiveScreen? { didSet { if watching != (live != nil) { watching = live != nil } } }
    /// iOS gives the microphone only silence while Encore watches the screen.
    @Published private(set) var watching = false
    /// The app the last picture showed.
    private var shown: Int32?
    /// What the owner added while Encore works.
    private var heard = [String]()
    private var story = Story()
    private var failures = (try? JSONDecoder().decode([Failure].self, from: Data(contentsOf: failuresFile))) ?? []
    #if DEBUG
    var log: (String) -> Void = { _ in }
    #endif

    static let steps = 40, patience = 45

    init() {
        IslandHands.stop = { [weak self] in if self?.busy == true { self?.stop() } else { self?.voice?.end() } }
        IslandHands.answer = { [weak self] id, yes in self?.reply(yes ? "yes" : nil, to: id) }
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop("Your iPhone locked, so Encore stopped.") }
        }
    }

    // MARK: Starting and stopping

    var busy: Bool { work != nil }

    /// False when it didn't start, so the words aren't lost.
    @discardableResult func start(_ words: String, mind: Mind, spoken: Bool = false, hint: String = "") -> Bool {
        let goal = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !goal.isEmpty else { return false }
        request = goal
        steps = []
        phase = .working
        away = UIApplication.shared.applicationState != .active   // By voice, from another app.
        uncovered = away
        reason = nil
        heard = []
        shown = nil
        story = Story(request: goal, spoken: spoken)
        let island = voice?.island ?? Island()
        self.island = island
        // iOS grants more time only to an app in front. Started by voice from another app, listening keeps Encore running.
        hold = away ? nil : TaskHold(title: "Working on your request") { [weak self] in self?.stop() }
        work = Task {
            var ending: Ending
            do { ending = try await run(hint.isEmpty ? goal : goal + "\n" + hint, mind) } catch is CancellationError { ending = .stopped(reason) }
            catch let problem as MindProblem { ending = .problem(problem) }
            catch { ending = .fault(FlightFault.from(error)) }
            if Task.isCancelled { ending = .stopped(reason) }
            live = nil
            if let driver = link.ready {
                await driver.rest()   // First of all: until then Encore can't hear the owner.
                await hearAgain(driver, stay: ending.hasToBeRead && voice?.speaks != true)
            }
            phase = .over(ending)
            note("over \(ending)")
            let talking = voice?.listening == true
            voice?.say(ending)
            // What was opened stays open. Anything the owner has to read brings Encore back, unless they hear it.
            switch ending {
            case _ where talking:
                await island.show(ending.said ?? "Listening", number: 0)
                if away, voice?.speaks != true, ending.hasToBeRead, let driver = link.ready, let me = Bundle.main.bundleIdentifier { _ = await driver.activate(me) }
            case .done(let words): await island.end(words.isEmpty ? "Done" : words, loud: away)
            case .stopped: await island.end("Stopped", loud: false)
            default:
                await island.end("See Encore", loud: false)
                if away, let driver = link.ready, let me = Bundle.main.bundleIdentifier { _ = await driver.activate(me) }
            }
            story.end(ending.record)
            keepFailure(ending)
            learner.keep(story, mind)
            hold?.end()
            hold = nil
            self.island = nil
            work = nil
        }
        return true
    }
    func stop(_ why: String? = nil) {
        guard busy else { return }
        reason = why
        work?.cancel()
        link.cancel()
        reply(nil)
    }
    func reset() { if !busy { phase = .idle } }

    /// The owner adds or corrects something while Encore works.
    func add(_ words: String, hint: String = "") {
        if case .asking(let question) = phase, question.kind == .reply { return reply(words, to: question.id) }
        guard busy else { return }
        heard.append(hint.isEmpty ? words : words + "\n" + hint)
        steps.append("You: \(words)")
    }

    // MARK: Asking the owner

    /// Nil means no. `id` is nil only for Encore's own cancelling.
    func reply(_ words: String?, to id: Int? = nil) {
        guard let open = pending, id == nil || id == open.id else { return }
        pending = nil
        open.reply.resume(returning: words)
    }
    private func ask(_ kind: Question.Kind, _ words: String, within seconds: Int) async throws -> String? {
        try Task.checkCancellation()
        asked += 1
        let question = Question(id: asked, kind: kind, words: words)
        phase = .asking(question)
        let limit = Task { try await Task.sleep(for: .seconds(seconds)); reply(nil, to: question.id) }
        let answer = await withCheckedContinuation { pending = (question.id, $0) }
        limit.cancel()
        try Task.checkCancellation()
        phase = .working
        return answer
    }
    private func approve(_ verdict: Verdict, _ driver: FlightDriver) async throws -> Bool {
        let words = "Encore wants to \(verdict.reason)"
        note("asks: \(verdict.reason)")
        await island?.show(words, question: asked + 1)
        if try await !reveal("allow once", driver) { await front(driver) }
        return try await ask(.approve, words, within: Self.patience) != nil
    }
    /// Opens Encore's island as a long press does, and reads the screen to be sure. iOS keeps it closed during a Focus.
    private func reveal(_ words: String, _ driver: FlightDriver) async throws -> Bool {
        guard away, island?.shows == true else { return false }
        // iOS shows its own panel's icon and Encore's island side by side, in either order: a small circle and a wide pill.
        for x in [0.72, 0.4] {
            try await Task.sleep(for: .milliseconds(300))
            guard let process = await driver.front(), await driver.send(.hold(CGPoint(x: x, y: 0.037)), in: process) == .tapped else { return false }
            uncovered = false
            revealed = true
            try await Task.sleep(for: .milliseconds(500))
            let seen = try await see(driver).words?.value?.contains { plain($0.text).contains(words) } ?? false
            note("   island \(seen ? "open" : "not seen") at \(x)")
            if seen { return true }
            try await uncover(driver)
        }
        return false
    }
    private func front(_ driver: FlightDriver) async {
        uncovered = false
        if let me = Bundle.main.bundleIdentifier { _ = await driver.activate(me) }
    }

    // MARK: The loop

    private func run(_ request: String, _ mind: Mind) async throws -> Ending {
        var goal = request
        var turns = [Turn(role: .system, text: Prompts.agent + learner.notes.forPrompt(goal)),
                     Turn(role: .user, text: "REQUEST: \(goal)\n\nEncore itself is in front, so there is no screenshot yet. Start with open_app or home, unless you can answer straight away.")]
        // The model starts thinking while Encore connects.
        var early = away ? nil : mind.answer(turns)
        let driver = try await link.driver()
        try Task.checkCancellation()
        #if DEBUG
        if ProcessInfo.processInfo.environment["ENCORE_STILL"] == nil { live = await picture(driver) }
        #else
        live = await picture(driver)
        #endif
        note("connected, heat \(ProcessInfo.processInfo.thermalState.rawValue) of 3, saving power \(ProcessInfo.processInfo.isLowPowerModeEnabled)")
        #if DEBUG
        let ticker = Task { [weak self] in
            var old = live?.counts
            while !Task.isCancelled, let now = self?.live?.counts, let late = self?.live?.late {
                if let old { self?.note("      .. \(now.units - old.units) in, \((now.bytes - old.bytes) / 1024) KB, \(Int(late / .milliseconds(1))) late, decode \(Int((now.decode - old.decode) * 1000)), look \(Int((now.look - old.look) * 1000)), \(self?.live?.problem ?? "")") }
                old = now
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        defer { ticker.cancel() }
        #endif
        var look: Look?, last = [String](), same = 0, lost = 0
        if away {
            let first = try await see(driver)
            look = first
            turns[1] = await turn("REQUEST: \(goal)", first)
        }
        for number in 1...Self.steps {
            if !heard.isEmpty {
                let words = heard.joined(separator: "\n")
                heard = []
                goal += "\nLater the owner added: " + words
                story.lines.append("USER: \(words.prefix { $0 != "\n" })")
                turns.append(Turn(role: .user, text: "The owner says now: \(words)\nThis adds to the request or corrects it. If it clearly has nothing to do with it, such as people talking nearby, go on as before."))
            }
            let row = try await carryOut(early ?? mind.answer(turns), number, look, goal, mind, driver)
            early = nil
            if let ending = row.ending { return ending }
            if row.lines.isEmpty {
                if !heard.isEmpty { continue }
                lost += 1
                guard lost < 3 else { return .stuck("The AI’s answers made no sense. Try another model in Settings.") }
                turns.append(Turn(role: .user, text: "That wasn't a step in the format described. Answer with steps only, one per line."))
                continue
            }
            lost = 0
            turns.append(Turn(role: .assistant, text: row.lines.joined(separator: "\n")))
            same = row.lines == last ? same + 1 : 1
            last = row.lines
            if same > 12 { return .stuck("Encore kept repeating the same step, so it stopped.") }
            guard away else {   // Still in Encore: nothing to look at yet.
                turns.append(Turn(role: .user, text: row.result))
                continue
            }
            try await comeBack(look, driver)
            try await uncover(driver)
            let next = try await see(driver)
            look = next
            var result = row.result
            if row.lines.count > 1, same > 1 {
                result += "\nYou have now given exactly these steps \(same) times. If the result is still wrong, at least one position is wrong: find which one, and look for its target elsewhere in the screenshot."
            }
            for i in turns.indices.dropLast(3) { turns[i].picture = nil; turns[i].words = "" }   // The model gets the last two pictures.
            turns.append(await turn(result, next))
        }
        return .stuck("This took more than \(Self.steps) steps, so Encore stopped.")
    }
    private func turn(_ words: String, _ look: Look) async -> Turn {
        Turn(role: .user, text: words + "\n" + (look.jpeg == nil
            ? "The app in front is private or unknown, so its screen isn't shown and you can't use it. Go home or open another app."
            : "Screenshot, \(Int(look.size.width)) x \(Int(look.size.height)) pixels:"), picture: look.jpeg,
             words: look.jpeg == nil ? "" : await look.scene().listed(in: look.size))
    }

    private static let fine = "Done. Check the result."
    private struct Row { var lines = [String](), result = "", ending: Ending? }

    /// One answer: each line is checked and carried out as soon as the model has written it, while the rest is still coming.
    private func carryOut(_ answer: AsyncThrowingStream<String, Error>, _ number: Int, _ model: Look?, _ goal: String, _ mind: Mind, _ driver: FlightDriver) async throws -> Row {
        let began = ContinuousClock.now
        var row = Row(), now = model, did = 0, acted = ContinuousClock.now, before: Command?
        func ended(_ why: String) { row.result = did == 0 ? why : "The first \(did) of your steps were done. Then: \(why) Nothing after that was done." }
        do {
            for try await line in answer {
                try Task.checkCancellation()
                guard heard.isEmpty else { ended("The owner said something."); break }
                guard let command = Command.read(line) else { continue }
                note("\(number) \(ms(since: began)) ms: \(line.prefix(200))")
                if command.closes, did > 0 { ended("Look at the result first."); break }
                row.lines.append(String(line.prefix(600)))
                switch command {
                case .done(let words): row.ending = .done(words); return row
                case .answer(let words): row.ending = .answer(words); return row
                case .stuck(let words): row.ending = .stuck(words); return row
                case .ask(let words): return try await question(words, model, row, driver)
                default: break
                }
                guard did < Command.most else { ended("That is enough for one answer."); break }
                if let before {
                    guard !(away && UIApplication.shared.applicationState == .active) else { ended("The owner opened Encore."); break }
                    if command.aims {
                        guard let model, let raw = command.start.flatMap(model.place), try await still(model, await model.scene().aim(raw, at: command.said), driver) else {
                            ended("The screen changed, so look again."); break
                        }
                    } else if command.needsLook {
                        try await settle(before, since: acted)
                        try await uncover(driver)
                        let fresh = try await see(driver)
                        if let now, now.process != fresh.process { ended("Another app came to the front."); break }
                        now = fresh
                    }
                }
                tell(command, number)
                let carried = try await carry(command, command.aims ? model : now, goal, mind, driver)
                switch carried {
                case .over(let ending): row.ending = ending; return row
                case .told(let words):
                    note("   \(words)")
                    story.add(command, failed: words)
                    ended(words)
                case .did(let words, let seen):
                    note("   \(words)")
                    story.add(command)
                    did += 1
                    acted = .now
                    before = command
                    if case .openApp = command { now = nil } else if case .home = command { now = nil } else if let seen { now = seen }
                    row.result = did == 1 ? words : "All \(did) steps were done. Check the result."
                    continue
                }
                break
            }
        } catch let problem as MindProblem where did > 0 {   // What was done stays done. The next answer goes on from there.
            note("   \(problem.message)")
        }
        story.replies += 1
        if let before { try await settle(before, since: acted) }
        return row
    }
    /// The picture has silenced the microphone. It stays so until the microphone starts again, which iOS allows only in front.
    private var hushed = false
    private func hearAgain(_ driver: FlightDriver, stay: Bool) async {
        guard hushed, let voice, voice.active else { hushed = false; return }
        hushed = false
        var before: Int32?
        if UIApplication.shared.applicationState != .active {
            before = await driver.front()
            await front(driver)
            let began = ContinuousClock.now
            while UIApplication.shared.applicationState != .active, .now - began < .seconds(2) { try? await Task.sleep(for: .milliseconds(20)) }
        }
        voice.stepAside()
        voice.comeBack()
        if !stay, let before, before != ProcessInfo.processInfo.processIdentifier { _ = await driver.bringBack(before) }
    }
    /// The live picture. iOS refuses it while the microphone hears something, but lets a silenced microphone run on beside it. So the
    /// picture comes first and the microphone second, and both while Encore is in front: from another app no microphone can be started.
    /// There a talking owner stays heard, and Encore looks at single pictures.
    private func picture(_ driver: FlightDriver) async -> LiveScreen? {
        guard let voice, voice.active else { return await driver.watch() }
        guard UIApplication.shared.applicationState == .active else { return nil }
        voice.stepAside()
        let live = await driver.watch(), began = ContinuousClock.now
        while live?.frame == nil, .now - began < .seconds(3), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) }
        voice.comeBack()
        hushed = true
        note("picture before microphone: \(live?.frame != nil) after \(ms(since: began)) ms")
        guard live?.frame != nil else { await driver.rest(); return nil }
        return live
    }
    private func question(_ words: String, _ look: Look?, _ row: Row, _ driver: FlightDriver) async throws -> Row {
        var row = row
        // Someone who talks with Encore has to be heard now, so it looks away until the answer has come.
        let looked = live != nil && voice?.active == true
        if looked { live = nil; await driver.rest(); await hearAgain(driver, stay: true) }
        if voice?.speaks == true { voice?.say(words) } else if away, UIApplication.shared.applicationState != .active { await front(driver) }
        let reply = try await ask(.reply, words, within: 180)
        if looked, reply != nil { live = await picture(driver) }
        guard let answer = reply else { row.ending = .stopped("No answer came, so Encore stopped."); return row }
        row.result = "The owner answered: \(answer)"
        story.lines.append("USER: \(answer)")
        if let look, away, UIApplication.shared.applicationState == .active { _ = await driver.bringBack(look.process) }
        return row
    }

    /// Waits until the screen has done what a step made it do. With the live picture that is seen, not guessed.
    private func settle(_ command: Command, since: ContinuousClock.Instant) async throws {
        let (least, reacts) = command.settles
        guard reacts > 0 else { return }
        while ms(since: since) < 2500 {
            try Task.checkCancellation()
            guard let live, live.frame != nil else { return try await Task.sleep(for: .milliseconds(max(0, 650 - ms(since: since)))) }
            let moved = live.lastMove
            if live.late < Self.fresh, ms(since: since) >= least, moved > since ? ms(since: moved) >= Self.quiet : ms(since: since) >= reacts {
                note("   settled \(ms(since: since)) ms, \(moved > since ? "moved" : "no move")")
                return
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }
    /// The screen counts as still after this long without a visible change.
    private static let quiet = 130

    /// Before the next tap of a row: is its target still there? A key that was just pressed needs a moment to look normal again.
    private func still(_ look: Look, _ at: CGPoint, _ driver: FlightDriver) async throws -> Bool {
        let began = ContinuousClock.now
        while ms(since: began) < 1200 {
            if try await see(driver, reading: false).matches(look, at: at) { return true }
            try await Task.sleep(for: .milliseconds(60))
        }
        return false
    }

    private func tell(_ command: Command, _ number: Int) {
        steps.append(command.words)
        Task { [island] in await island?.show(command.words, number: number) }
    }

    /// The owner opened Encore while it worked elsewhere. Nothing goes on until they say so.
    private func comeBack(_ look: Look?, _ driver: FlightDriver) async throws {
        guard UIApplication.shared.applicationState == .active else { return }
        try await Task.sleep(for: .milliseconds(500))
        guard UIApplication.shared.applicationState == .active else { return }
        guard try await ask(.paused, "Paused because you opened Encore.", within: 600) != nil else { throw CancellationError() }
        uncovered = false
        shown = nil
        if let look { _ = await driver.bringBack(look.process) } else { _ = await driver.send(.home, in: ProcessInfo.processInfo.processIdentifier) }
        try await Task.sleep(for: .milliseconds(700))
    }

    /// When Encore leaves the screen, iOS opens a panel about its continued task over the top of the next app, and keeps it
    /// open. A flick up puts it away and leaves Encore's own island. Measured on iOS 27.2.1.
    private func uncover(_ driver: FlightDriver) async throws {
        guard !uncovered, revealed || hold?.granted == true, let process = await driver.front(),
              process != ProcessInfo.processInfo.processIdentifier else { return }
        let began = ContinuousClock.now
        uncovered = await driver.send(.swipe(CGPoint(x: 0.5, y: 0.074), CGPoint(x: 0.5, y: 0.01), milliseconds: 250), in: process) == .tapped
        revealed = false
        try await settle(.scroll(down: true), since: began)
    }

    /// A picture that surely shows the app it is said to show: the same one in front before and after.
    private func see(_ driver: FlightDriver, reading: Bool = true) async throws -> Look {
        let start = ContinuousClock.now
        while ms(since: start) < 5000 {
            try Task.checkCancellation()
            let began = ContinuousClock.now
            // iOS can go on naming Encore for a moment after it has left the screen.
            guard let process = await driver.front(), process != ProcessInfo.processInfo.processIdentifier else {
                shown = nil
                try await Task.sleep(for: .milliseconds(80))
                continue
            }
            guard let app = await link.app(process, driver), !Safety.isPrivate(app) else {
                shown = process
                return Look(process: process, app: nil)
            }
            let frame = process == shown ? try await newest() : try await arrived()
            shown = process
            let png = frame == nil ? await driver.screenshot() : nil
            guard frame != nil || png != nil else { continue }
            guard await driver.front() == process else { shown = nil; continue }
            let shot = ms(since: began), screen = UIScreen.main.nativeBounds.size
            guard let look = await Task.detached(priority: .userInitiated, operation: {
                if let frame { return Look.develop(frame.pixels, screen: screen, process: process, app: app, reading: reading) }
                return png.flatMap { Look.develop($0, process: process, app: app, reading: reading) }
            }).value else { continue }
            #if DEBUG
            if reading {
                Task { let words = await look.words?.value; note("   \(frame == nil ? "screenshot" : "live") \(shot) ms, picture \(ms(since: began)) ms, words \(words.map { "\($0.count)" } ?? "unreadable"), \(app)") }
            }
            #endif
            return look
        }
        throw FlightFault.screen
    }
    private static let fresh = Duration.milliseconds(150)
    /// The picture of right now. Nil when the video doesn't keep up.
    private func newest() async throws -> LiveScreen.Frame? {
        let began = ContinuousClock.now
        while let live, let frame = live.frame, ms(since: began) < 700 {
            if live.late < Self.fresh { return frame }
            try await Task.sleep(for: .milliseconds(15))
        }
        return nil
    }
    /// Another app has come to the front. The video runs a moment behind, so its picture may still be the app before, which
    /// could be a private one. Nil when no surely newer picture comes: then iOS is asked for one.
    private func arrived() async throws -> LiveScreen.Frame? {
        guard let live, let old = live.frame else { return nil }
        let noticed = ContinuousClock.now
        while ms(since: noticed) < 1500 {
            try await Task.sleep(for: .milliseconds(20))
            guard let frame = live.frame else { return nil }
            // Made by iOS after the app came to the front, however late it was read.
            if frame.number > old.number, frame.at >= noticed + .milliseconds(200), live.late < Self.fresh, ms(since: live.lastMove) >= Self.quiet { return frame }
        }
        return nil
    }

    // MARK: One step

    /// did: carried out, with the picture it went by if that is a new one. told: not carried out.
    private enum Carried { case did(String, Look?), told(String), over(Ending) }

    private func carry(_ command: Command, _ look: Look?, _ goal: String, _ mind: Mind, _ driver: FlightDriver) async throws -> Carried {
        switch command {
        case .openApp(let name):
            guard let app = await driver.app(named: name) else { return .told("There is no app named exactly \"\(name)\". Use its name on the Home Screen, or go home and look for it.") }
            guard !Safety.isPrivate(app) else { return .told("Blocked: Encore never opens that app. This step is the owner's.") }
            guard app != Bundle.main.bundleIdentifier else { return .told("That is Encore itself.") }
            guard let process = await driver.activate(app) else { return .told("iOS didn't open it.") }
            away = true
            for _ in 0..<35 {
                try Task.checkCancellation()
                if await driver.front() == process { return .did("Opened.", nil) }
                try await Task.sleep(for: .milliseconds(60))
            }
            return .told("It was opened but isn't in front yet.")
        case .home:
            let process = await driver.front() ?? 0
            guard await driver.send(.home, in: process) == .tapped else { return .told("That didn't work.") }
            away = true
            return .did("Went home.", nil)
        case .wait(let time):
            // Ends early once something new has come and is still.
            let began = ContinuousClock.now
            while ms(since: began) < time {
                try await Task.sleep(for: .milliseconds(30))
                if let live, live.frame != nil, live.lastMove > began, ms(since: live.lastMove) >= 400 { break }
            }
            return .did("Waited.", nil)
        case .find(let said):
            return try await find(said, look, goal, mind, driver)
        default: break
        }
        guard let look, look.jpeg != nil, let app = look.app else { return .told("Nothing was done: first use open_app or home.") }

        // Where it touches, as fractions of the screen.
        var at: CGPoint?, to: CGPoint?
        switch command {
        case .tap(let p, _), .hold(let p, _): at = look.place(p); guard at != nil else { return .told("That is outside the screenshot.") }
        case .swipe(let a, let b): at = look.place(a); to = look.place(b); guard at != nil, to != nil else { return .told("That is outside the screenshot.") }
        default: break
        }
        let scene = await look.scene()
        if case .tap(_, let said) = command, let near = at, scene.aim(near, at: said) != near {
            at = scene.aim(near, at: said)
            note("   moved onto “\(said.prefix(40))”")
        }
        if case .tap(_, let said) = command, let at, let other = scene.otherDigit(at: at, than: said) {
            return .told("Not tapped: that place says \(other), not \(said). Work out the position of \(said) from the digits around it.")
        }
        var verdict = Safety.assess(command, scene: scene, at: at, to: to)
        note("   \(app): \(verdict.risk) \(verdict.reason)\(at.flatMap(scene.label).map { " · reads “\($0.prefix(30))”" } ?? "")")
        if verdict.risk != .allow {
            verdict = try await clear(verdict, command, look, at, goal, mind, driver)
            switch verdict.risk {
            case .allow: break
            case .deny: return .over(.stuck("Encore never does this itself, so it is your step: \(verdict.reason)."))
            case .ask: return .over(.stopped("You didn’t allow this: \(verdict.reason)."))
            default: return .told("Blocked: \(verdict.reason). Find another way, or say what you can't do.")
            }
            // A yes covers what was on screen then.
            guard try await unchanged(look, at, driver) else { return .told("The screen changed while this was being checked. Look again.") }
        }
        let result = try await perform(command, at, to, look, driver)
        return result == Self.fine ? .did(result, nil) : .told(result)
    }

    /// Taps words that the model hasn't seen yet. Once they are found it is a tap like any other, with the same checks.
    private func find(_ said: String, _ from: Look?, _ goal: String, _ mind: Mind, _ driver: FlightDriver) async throws -> Carried {
        guard away else { return .told("Nothing was done: first use open_app or home.") }
        let began = ContinuousClock.now
        var count = 0
        repeat {
            try await uncover(driver)
            let look = try await see(driver)
            guard look.jpeg != nil else { return .told("The app in front is private or unknown.") }
            let places = await look.scene().places(of: said)
            count = places.count
            if count == 1 {
                let point = CGPoint(x: places[0].x * look.size.width, y: places[0].y * look.size.height)
                let carried = try await carry(.tap(point, said), look, goal, mind, driver)
                if case .did(let words, _) = carried { return .did(words, look) }
                return carried
            }
            if count > 1 { break }
            try await Task.sleep(for: .milliseconds(150))
        } while ms(since: began) < 3000
        return .told(count > 1 ? "“\(said)” is on screen \(count) times, so nothing was tapped. Use X Y." : "“\(said)” isn't on screen, so nothing was tapped.")
    }

    private func perform(_ command: Command, _ at: CGPoint?, _ to: CGPoint?, _ look: Look, _ driver: FlightDriver) async throws -> String {
        var inputs = [FlightDriver.Input]()
        switch command {
        case .tap: inputs = [.tap(at!)]
        case .hold: inputs = [.hold(at!)]
        case .swipe: inputs = [.swipe(at!, to!, milliseconds: 350)]
        case .scroll(let down): inputs = [.swipe(CGPoint(x: 0.5, y: down ? 0.7 : 0.35), CGPoint(x: 0.5, y: down ? 0.35 : 0.7), milliseconds: 400)]
        case .type(let text) where FlightDriver.Input.typeable(text):
            // In short pieces, so Stop and a switch to another app end it early.
            inputs = stride(from: 0, to: text.count, by: 40).map { .type(String(text.dropFirst($0).prefix(40))) }
        case .type(let text), .paste(let text): inputs = [.paste(text)]
        case .press(.enter, _): inputs = [.type("\n")]
        case .press(.delete, let times): inputs = [.type(String(repeating: "\u{8}", count: times))]
        default: break
        }
        for input in inputs {
            try Task.checkCancellation()
            switch await driver.send(input, in: look.process) {
            case .tapped: continue
            case .wrongApp: return "Not done: another app came to the front. Look again."
            case .failed: return "iOS may not have taken that step. Check the screen before trying it again."
            }
        }
        return Self.fine
    }

    // MARK: Unsure steps

    private func clear(_ verdict: Verdict, _ command: Command, _ look: Look, _ at: CGPoint?, _ goal: String,
                       _ mind: Mind, _ driver: FlightDriver) async throws -> Verdict {
        func owner(_ verdict: Verdict) async throws -> Verdict { try await approve(verdict, driver) ? Verdict.allow : Verdict(risk: .ask, reason: verdict.reason) }
        guard verdict.risk == .review || verdict.risk == .send else { return verdict.risk == .ask ? try await owner(verdict) : verdict }
        let began = ContinuousClock.now
        var facts: [String: Any] = ["app": look.app ?? "", "action": verdict.reason]
        if case .type(let text) = command { facts["text"] = String(text.prefix(300)) }
        if case .paste(let text) = command { facts["text"] = String(text.prefix(300)) }
        func json(_ value: Any) -> String {
            (try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        let opinion: Opinion
        do { opinion = Opinion.read(try await mind.judge("USER REQUEST: \(json(String(goal.prefix(600))))\nACTION: \(json(facts))", picture: look.ringed(at: at))) }
        catch is CancellationError { throw CancellationError() }
        catch { opinion = Opinion() }   // No second opinion: the owner decides.
        try Task.checkCancellation()
        note("   check \(ms(since: began)) ms: \(opinion.effect), requested \(opinion.requested), on target \(opinion.onTarget)")
        let next = Safety.settle(opinion, verdict)
        switch next.risk {
        case .ask: return try await owner(next)
        case .send:
            // It was asked for, so say it and leave time to stop it. Without the island nobody would see that, so ask.
            let words = "About to \(next.reason)"
            await island?.show(words)
            guard try await reveal(plain(String(words.prefix(18))), driver) else { return try await owner(next) }
            try await Task.sleep(for: .seconds(3))
            return .allow
        default: return next
        }
    }

    /// Still what was checked? An open question or the island can cover it for a moment.
    private func unchanged(_ before: Look, _ at: CGPoint?, _ driver: FlightDriver) async throws -> Bool {
        if await driver.front() != before.process {
            _ = await driver.bringBack(before.process)
            try await Task.sleep(for: .milliseconds(700))
        }
        try await uncover(driver)
        for _ in 0..<5 {
            if try await see(driver).matches(before, at: at) { return true }
            try await Task.sleep(for: .milliseconds(400))
        }
        return false
    }

    /// Everything someone needs to find out why the last task failed. The owner copies it; nothing is sent.
    var details: String {
        guard case .over(let ending) = phase else { return "" }
        if case .fault(let fault) = ending { return Failure.report(failures, about: link.report(fault)) }
        return Failure.report(failures, about: link.report(nil))
    }
    private static let failuresFile = URL.applicationSupportDirectory.appending(path: "Encore/failures.json")
    private func keepFailure(_ ending: Ending) {
        var failure = Failure(steps: steps.count, replies: story.replies, seconds: story.seconds)
        switch ending {
        case .fault(let fault): failure.title = "\(fault.label) \(fault.title)"; failure.cause = fault.trace ?? ""
        case .problem(let problem): failure.title = "AI: \(problem.kind)"; failure.cause = problem.message
        default: return
        }
        failures = (failures + [failure]).suffix(Failure.most)
        try? FileManager.default.createDirectory(at: Self.failuresFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(failures).write(to: Self.failuresFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func ms(since: ContinuousClock.Instant) -> Int { Int((.now - since) / .milliseconds(1)) }
    private func note(_ line: String) {
        #if DEBUG
        log(line)
        #endif
    }
}

extension Command {
    /// For the owner, while it happens.
    var words: String {
        func named(_ verb: String, _ name: String) -> String { name.isEmpty ? verb : "\(verb) “\(name.prefix(40))”" }
        return switch self {
        case .openApp(let name): "Opening \(name)"
        case .tap(_, let name), .find(let name): named("Tapping", name)
        case .hold(_, let name): named("Holding", name)
        case .swipe: "Swiping"
        case .scroll(let down): down ? "Scrolling down" : "Scrolling up"
        case .type, .paste: "Typing"
        case .press(.enter, _): "Pressing Return"
        case .press(.delete, _): "Deleting text"
        case .home: "Going home"
        case .wait: "Waiting"
        case .ask, .answer, .done, .stuck: "Finishing"
        }
    }
    /// Where it starts, in pixels, and the words the model gave with it.
    var start: CGPoint? { switch self { case .tap(let p, _), .hold(let p, _), .swipe(let p, _): p; default: nil } }
    var said: String { switch self { case .tap(_, let said), .hold(_, let said), .find(let said): said; default: "" } }
    /// Is judged by what is on screen right before it.
    var needsLook: Bool { switch self { case .type, .paste, .press, .scroll: true; default: false } }
}

extension Assistant.Ending {
    var hasToBeRead: Bool { switch self { case .done, .stopped: false; default: true } }
    /// For the owner's ear.
    var said: String? {
        switch self {
        case .done(let words): words.isEmpty ? "Done" : words
        case .answer(let words), .stuck(let words): words
        case .stopped(let why): why ?? "Stopped"
        case .problem(let problem): problem.message
        case .fault(let fault): fault.title
        }
    }
    /// For the log. An answer may hold what the owner reads, so only that there was one.
    var record: String {
        switch self {
        case .done(let words): "DONE: \(words)"
        case .answer: "ANSWERED"
        case .stuck(let words): "STUCK: \(words)"
        case .stopped(let why): "STOPPED BY THE OWNER OR A LIMIT: \(why ?? "")"
        case .problem, .fault: "FAILED FOR A TECHNICAL REASON"
        }
    }
}
