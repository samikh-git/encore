import SwiftUI
import UIKit

/// One request at a time. The screen is live video, and each step is checked and carried out while the model writes the next one.
/// The owner can speak up at any moment: that ends what Encore is doing, not the task.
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
    /// The screen as the owner shares it while they talk with Encore. It leaves the microphone alone.
    let share = ScreenShare()
    /// The developer picture, for typed requests only: iOS silences the microphone for as long as it runs.
    private var own: LiveScreen?
    private var live: (any LivePicture)? { share.pictures ?? own }
    /// Ends the current round, when the owner says something new.
    private var cut: (() -> Void)?
    /// What the current round has done so far.
    private var doing = Row(), did = 0
    /// Encore opened itself to ask something, so the owner didn't.
    private var fronting = false
    /// When the app in front came there.
    private var arrival: (process: Int32, at: ContinuousClock.Instant)?
    private var last: (request: String, ending: String, at: ContinuousClock.Instant)?
    private var trace = Trace()
    /// The same task with its steps, for the owner's Mac, if they want that.
    private var record = Record()
    /// How often something was heard since the last task that wasn't meant for Encore.
    private var passed = 0
    /// The app opened while the owner was still speaking.
    private var ahead: String?
    /// The app before was private, so no older picture may pass for this one.
    private var hidden = false
    /// The app the last picture showed.
    private var shown: Int32?
    /// What the owner added while Encore works.
    private var heard = [String]()
    private var wish = Wish("")
    private var story = Story()
    private var failures = (try? JSONDecoder().decode([Failure].self, from: Data(contentsOf: failuresFile))) ?? []
    #if DEBUG
    var log: (String) -> Void = { _ in }
    #endif

    static let steps = 40, patience = 45

    init() {
        #if DEBUG
        if let keeps = ProcessInfo.processInfo.environment["ENCORE_KEEP_RUNS"] { UserDefaults.standard.set(keeps == "on", forKey: Record.setting) }
        #endif
        IslandHands.stop = { [weak self] in if self?.busy == true { self?.stop() } else { self?.voice?.end() } }
        IslandHands.answer = { [weak self] id, yes in self?.reply(yes ? "yes" : nil, to: id) }
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop("Your iPhone locked, so Encore stopped.") }
        }
        // The owner opened Encore in the middle: it pauses at once.
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.busy, self.away, !self.fronting, self.phase == .working { self.cut?() } }
        }
    }

    // MARK: Starting and stopping

    var busy: Bool { work != nil }

    /// False when it didn't start, so the words aren't lost.
    /// `quietFor`: how long ago the owner said the last word.
    @discardableResult func start(_ words: String, mind: Mind, spoken: Bool = false, hint: String = "", quietFor: Int? = nil) -> Bool {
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
        (arrival, fronting, ahead, hidden) = (nil, false, nil, true)
        story = Story(request: goal, spoken: spoken)
        trace = Trace(spoken: spoken, model: (mind as? OpenRouter)?.model ?? "script")
        let thread = before(within: 30) == nil ? UUID().uuidString : record.thread
        record = Record(thread: thread, request: String(goal.prefix(600)), spoken: spoken, model: trace.model)
        if let quietFor { trace.add("speech ended", quietFor) }
        if passed > 0 { trace.add("heard before, not meant", passed); passed = 0 }
        // "and write to Anna", said right after "open Gmail", belongs to it.
        // Only the assistant gets this. For the safety check, what was asked before is no permission.
        var context = ""
        if let last = before(within: 30) {
            context = "\nJust before this, the owner asked: \(last.request.prefix(200)). That ended: \(last.ending.prefix(80)). If the new words go on from there, take both together."
        }
        let island = voice?.island ?? Island()
        self.island = island
        // iOS grants more time only to an app in front. Started by voice from another app, listening keeps Encore running.
        // With the microphone or the shared screen on, iOS lets Encore run on anyway, and its panel would only be in the way.
        // Opening an app is over before iOS would pause Encore.
        switch Direct.read(goal) { case .home, .open(_, then: nil): break; default: keepRunning() }
        work = Task {
            var ending: Ending
            do { ending = try await run(goal, hint, context, mind) } catch is CancellationError { ending = .stopped(reason) }
            catch let problem as MindProblem { ending = .problem(problem) }
            catch { ending = .fault(FlightFault.from(error)) }
            if Task.isCancelled { ending = .stopped(reason) }
            phase = .over(ending)
            mark("over", 0)
            note("over \(ending)")
            share.pictures?.watched = false
            if own != nil { own = nil; if let driver = link.ready { Task { await driver.rest() } } }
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
            trace.save()
            record.end(ending.record, answers: story.replies)
            if UserDefaults.standard.bool(forKey: Record.setting) { record.keep() }
            last = (([goal] + wish.later).joined(separator: ". Then: "), ending.record, .now)
            hold?.end()
            hold = nil
            self.island = nil
            work = nil
            // Said while the last task was ending.
            if !heard.isEmpty, !ending.isStopped { let words = heard.joined(separator: "\n"); heard = []; start(words, mind: mind, spoken: spoken) }
        }
        return true
    }
    private func keepRunning() {
        guard hold == nil, !away, voice?.active != true, share.state != .on, UIApplication.shared.applicationState == .active else { return }
        hold = TaskHold(title: "Working on your request") { [weak self] in self?.stop() }
    }
    func stop(_ why: String? = nil) {
        guard busy else { return }
        reason = why
        work?.cancel()
        link.cancel()
        reply(nil)
    }
    func reset() { if !busy { phase = .idle } }

    /// The owner adds or corrects something while Encore works. Whatever Encore is doing ends at once: waiting, thinking, a step it is
    /// checking, or a message it is about to send. A question about the old wish counts as answered with no.
    func add(_ words: String, hint: String = "", quietFor: Int = 0) {
        if case .asking(let question) = phase, question.kind == .reply { return reply(words, to: question.id) }
        guard busy else { return }
        heard.append(hint.isEmpty ? words : words + "\n" + hint)
        steps.append("You: \(words)")
        mark("owner spoke up", quietFor)
        if case .asking(let question) = phase, question.kind == .paused { return reply("yes", to: question.id) }
        cut?()
        reply(nil)
    }
    /// The first word of something the owner says while Encore works.
    func ownerBegan() {
        guard busy else { return }
        mark("owner began to speak", 0)
        if phase == .working { Task { [island] in await island?.show("Listening") } }
    }
    /// What was heard wasn't meant for Encore.
    func ignored() { if busy { mark("heard, not meant", 0) } else { passed += 1 } }
    /// The task that ended a moment ago.
    func before(within seconds: Int) -> (request: String, ending: String, at: ContinuousClock.Instant)? {
        last.flatMap { .now - $0.at < .seconds(seconds) ? $0 : nil }
    }
    /// Keeps still while the owner is saying something. What they say then ends the round, or it goes on. True when it had to wait.
    @discardableResult private func listen() async throws -> Bool {
        guard voice?.holds == true else { return false }
        let began = ContinuousClock.now
        defer { mark("held still", ms(since: began)) }
        while voice?.holds == true { try await Task.sleep(for: .milliseconds(20)) }
        try Task.checkCancellation()
        return true
    }
    /// "Open Gmail and…": the app can already open while the owner goes on speaking. Only that, since it harms nothing.
    func getAhead(_ said: String) {
        guard !busy, ahead == nil, case .open(let names, then: .some) = Direct.read(said), let driver = link.ready else { return }
        ahead = names.first
        Task {
            guard let app = await resolve(names, driver)?.app, !busy else { return }
            _ = await driver.activate(app)
        }
    }
    func forgetAhead() { ahead = nil }
    /// Whether this iPhone has an app of that name.
    func has(_ names: [String]) async -> Bool {
        guard let driver = try? await link.driver() else { return false }
        return await resolve(names, driver) != nil
    }
    private func resolve(_ names: [String], _ driver: FlightDriver) async -> (name: String, app: String)? {
        for name in names {
            if let app = await driver.app(named: name), !Safety.isPrivate(app), app != Bundle.main.bundleIdentifier { return (name, app) }
        }
        return nil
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
        phase = .working
        try Task.checkCancellation()
        return answer
    }
    private func approve(_ verdict: Verdict, _ driver: FlightDriver) async throws -> Bool {
        let words = "Encore wants to \(verdict.reason)"
        note("asks: \(verdict.reason)")
        await island?.show(words, question: asked + 1)
        if try await !reveal("allow once", driver) { await front(driver) }
        let began = ContinuousClock.now, allowed = try await ask(.approve, words, within: Self.patience) != nil
        record.add(.owner, "asked to allow", on: verdict.reason, result: allowed ? "Allowed" : "Not allowed", took: ms(since: began))
        return allowed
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
        fronting = true
        if let me = Bundle.main.bundleIdentifier { _ = await driver.activate(me) }
    }

    // MARK: The loop

    private func run(_ request: String, _ hint: String, _ context: String, _ mind: Mind) async throws -> Ending {
        wish = Wish(hint.isEmpty ? request : request + "\n" + hint)
        var turns = [Turn(role: .system, text: Prompts.agent + learner.notes.forPrompt(request)),
                     Turn(role: .user, text: "REQUEST: \(wish.first)\(context)\n\nEncore itself is in front, so there is no screenshot yet. Start with open_app or home, unless you can answer straight away.")]
        let plainly = Direct.read(request)
        // The model starts thinking while Encore connects.
        var early = away || plainly != nil ? nil : mind.answer(turns)
        let began = ContinuousClock.now
        let driver = try await link.driver()
        try Task.checkCancellation()
        share.pictures?.watched = true
        mark("connected", ms(since: began))
        note("connected, heat \(ProcessInfo.processInfo.thermalState.rawValue) of 3, saving power \(ProcessInfo.processInfo.isLowPowerModeEnabled), shared \(share.state == .on)")
        var look: Look?, last = [String](), same = 0, lost = 0, anew = false
        // Opening an app is over before a picture would come.
        switch plainly { case .home, .open(_, then: nil): break; default: await picture(driver) }
        if let plainly {
            switch try await round({ try await self.plainly(plainly, driver) }) {
            case .some(.some(let done)) where !done.isEmpty:
                try await listen()
                if heard.isEmpty { return .done(done) }
            case .some(.some): turns[1].text = "REQUEST: \(wish.first)\(context)\n\nEncore has already opened the app."
            case .some(.none): keepRunning(); early = away ? nil : mind.answer(turns)   // No app has that name, so it isn't that plain.
            case .none: anew = true
            }
        }
        await picture(driver)
        if away, !anew {
            if turns[1].text.contains("no screenshot yet") { turns[1].text = "REQUEST: \(wish.first)\(context)" }
            if let first = try await round({ try await self.after(nil, driver) }) { look = first; turns[1] = await turn(turns[1].text, first) } else { anew = true }
        }
        for number in 1...Self.steps {
            // The owner spoke up, or opened Encore. What was under way has ended, so everything starts from what is on screen now.
            if anew || !heard.isEmpty {
                let before = look
                var opened = ""
                // "No, open Calculator": it opens at once, and the AI goes on from there.
                if heard.count == 1, let line = heard[0].split(separator: "\n").first.map(String.init), Heard.isChange(line), let quick = Direct.read(line),
                   let worked = try await round({ try await self.plainly(quick, driver) }), worked != nil {
                    opened = "\nEncore has already \(quick == .home ? "gone home" : "opened the app"). If that was all they want now, use done."
                }
                if away {
                    guard let fresh = try await round({ try await self.after(before, driver) }) else { anew = true; continue }
                    look = fresh
                }
                anew = false
                var words = "You were interrupted. Look again before you go on."
                if !heard.isEmpty {
                    let said = heard.joined(separator: "\n")
                    heard = []
                    wish.add(said)
                    story.lines.append("USER: \(said.prefix { $0 != "\n" })")
                    record.add(.owner, "owner said", on: String(said.prefix { $0 != "\n" }))
                    words = Wish.changed(said) + opened
                }
                forget(&turns)
                if away, let look { turns.append(await turn(words, look)) } else { turns.append(Turn(role: .user, text: words)) }
                early = nil
            }
            doing = Row()
            did = 0
            let stream = early, now = look, talk = turns
            early = nil
            guard let row = try await round({ try await self.carryOut(stream ?? mind.answer(talk), number, now, self.wish.forCheck, mind, driver) }) else {
                anew = true
                mark("interrupted", 0)
                if !doing.lines.isEmpty {
                    turns.append(Turn(role: .assistant, text: doing.lines.joined(separator: "\n")))
                    turns.append(Turn(role: .user, text: "You were interrupted. \(did) of these steps were done\(doing.lines.count > did ? ", and the last one may or may not have been" : "")."))
                }
                continue
            }
            if let ending = row.ending {
                try await listen()   // "…no, the other one": the task isn't over while they say that.
                if heard.isEmpty { return ending }
            }
            if row.lines.isEmpty {
                if !heard.isEmpty { continue }
                lost += 1
                guard lost < 3 else { return .stuck("The AI’s answers made no sense. Try another model in Settings.") }
                turns.append(Turn(role: .user, text: "That wasn't a step in the format described. Answer with steps only, one per line."))
                continue
            }
            lost = 0
            turns.append(Turn(role: .assistant, text: row.lines.joined(separator: "\n")))
            if !heard.isEmpty { continue }
            same = row.lines == last ? same + 1 : 1
            last = row.lines
            if same > 12 { return .stuck("Encore kept repeating the same step, so it stopped.") }
            guard away else {   // Still in Encore: nothing to look at yet.
                turns.append(Turn(role: .user, text: row.result))
                continue
            }
            guard let next = try await round({ try await self.after(now, driver) }) else {
                turns.append(Turn(role: .user, text: row.result))
                anew = true
                continue
            }
            look = next
            var result = row.result
            if row.lines.count > 1, same > 1 {
                result += "\nYou have now given exactly these steps \(same) times. If the result is still wrong, at least one position is wrong: find which one, and look for its target elsewhere in the screenshot."
            }
            forget(&turns)
            turns.append(await turn(result, next))
        }
        return .stuck("This took more than \(Self.steps) steps, so Encore stopped.")
    }
    /// The model gets the last two pictures.
    private func forget(_ turns: inout [Turn]) { for i in turns.indices.dropLast(3) { turns[i].picture = nil; turns[i].words = "" } }
    /// Part of a task that the owner can end by speaking up. Nil when they did. Stop still ends everything.
    private func round<T>(_ body: @escaping @MainActor () async throws -> T) async throws -> T? {
        let part = Task { try await body() }
        cut = { part.cancel() }
        defer { cut = nil }
        do { return try await withTaskCancellationHandler { try await part.value } onCancel: { part.cancel() } }
        catch { try Task.checkCancellation(); if part.isCancelled || error is CancellationError { return nil }; throw error }
    }
    /// What is on screen once a step is done.
    private func after(_ look: Look?, _ driver: FlightDriver) async throws -> Look {
        try await comeBack(look, driver)
        try await uncover(driver)
        return try await see(driver)
    }
    /// Opens an app or goes home without asking the AI. What it returns ends the task, unless it is empty. Nil when no app has that name.
    private func plainly(_ wanted: Direct, _ driver: FlightDriver) async throws -> String? {
        let began = ContinuousClock.now
        var command = Command.home, rest: String?
        if case .open(let names, let then) = wanted {
            guard let found = await resolve(names, driver) else { return nil }
            (command, rest) = (.openApp(found.name), then)
        }
        try Task.checkCancellation()
        tell(command, 1)
        guard case .did = try await carry(command, nil, "", NoMind(), driver) else { return nil }
        logStep(command, since: began)
        mark("plain " + command.kind, ms(since: began))
        note("   plain \(command.record) \(ms(since: began)) ms")
        guard rest == nil else { return "" }
        if case .openApp(let name) = command { return "Opened \(name)." }
        return "Home."
    }
    /// For steps that need no check.
    private struct NoMind: Mind {
        func answer(_ turns: [Turn]) -> AsyncThrowingStream<String, Error> { AsyncThrowingStream { $0.finish() } }
        func review(_ system: String, _ user: String) async throws -> String { "" }
        func quick(_ system: String, _ user: String) async throws -> String { "" }
        func judge(_ facts: String, picture: Data?) async throws -> String { "" }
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
        var row = Row() { didSet { doing = row } }
        var now = model, acted = ContinuousClock.now, before: Command?, seen = false, timed = false
        func ended(_ why: String) { row.result = did == 0 ? why : "The first \(did) of your steps were done. Then: \(why) Nothing after that was done." }
        do {
            for try await line in answer {
                try Task.checkCancellation()
                if !timed { timed = true; mark("AI first line", ms(since: began)) }
                guard let command = Command.read(line) else { continue }
                note("\(number) \(ms(since: began)) ms: \(line.prefix(200))")
                // iOS confirmed that the app opened. Everything else has to be seen first.
                if command.closes, seen { ended("Look at the result first."); break }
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
                let from = ContinuousClock.now, carried = try await carry(command, command.aims ? model : now, goal, mind, driver)
                switch carried {
                case .over(let ending):
                    record.step(story.kept(command), failed: "Not done, and the task ended here.", took: ms(since: from))
                    row.ending = ending
                    return row
                case .told(let words):
                    seen = true
                    note("   \(words)")
                    logStep(command, failed: words, since: from)
                    ended(words)
                case .did(let words, let new):
                    if !command.confirmed { seen = true }
                    note("   \(words)")
                    logStep(command, since: from)
                    did += 1
                    acted = .now
                    before = command
                    if case .openApp = command { now = nil } else if case .home = command { now = nil } else if let new { now = new }
                    row.result = did == 1 ? words : "All \(did) steps were done. Check the result."
                    continue
                }
                break
            }
        } catch let problem as MindProblem where did > 0 {   // What was done stays done. The next answer goes on from there.
            note("   \(problem.message)")
        }
        try Task.checkCancellation()
        story.replies += 1
        if let before { try await settle(before, since: acted) }
        return row
    }
    /// The developer picture, only when nobody is talking with Encore and the screen isn't shared. Beside a microphone it would make
    /// Encore deaf, so then it looks at single pictures instead.
    private func picture(_ driver: FlightDriver) async {
        guard share.pictures == nil, own == nil, voice?.active != true else { return }
        #if DEBUG
        if ProcessInfo.processInfo.environment["ENCORE_STILL"] != nil { return }
        #endif
        own = await driver.watch()
    }
    private func question(_ words: String, _ look: Look?, _ row: Row, _ driver: FlightDriver) async throws -> Row {
        var row = row
        if voice?.speaks == true { voice?.say(words) } else if away, UIApplication.shared.applicationState != .active { await front(driver) }
        let began = ContinuousClock.now, said = try await ask(.reply, words, within: 180)
        record.add(.owner, "asked the owner", on: words, result: said ?? "No answer", took: ms(since: began))
        guard let answer = said else { row.ending = .stopped("No answer came, so Encore stopped."); return row }
        row.result = "The owner answered: \(answer)"
        story.lines.append("USER: \(answer)")
        if let look, away, UIApplication.shared.applicationState == .active { _ = await driver.bringBack(look.process); fronting = false }
        return row
    }

    /// Waits until the screen has done what a step made it do. With the live picture that is seen, not guessed.
    private func settle(_ command: Command, since: ContinuousClock.Instant) async throws {
        let (least, reacts, most) = command.settles
        guard reacts > 0 else { return }
        let began = ContinuousClock.now
        defer { mark("settle " + command.kind, ms(since: began)) }
        while ms(since: since) < most {
            try Task.checkCancellation()
            guard let live, live.frame != nil else { return try await Task.sleep(for: .milliseconds(max(0, 650 - ms(since: since)))) }
            let moved = live.lastMove
            if live.current, ms(since: since) >= least, moved > since ? ms(since: moved) >= Self.quiet : ms(since: since) >= reacts {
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
        if !fronting, try await ask(.paused, "Paused because you opened Encore.", within: 600) == nil { work?.cancel(); throw CancellationError() }
        fronting = false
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
        defer { if reading { mark(live == nil ? "look, screenshot" : "look", ms(since: start)) } }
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
                hidden = true
                return Look(process: process, app: nil)
            }
            let frame = process == shown ? try await newest() : try await arrived(process)
            shown = process
            hidden = false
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
    /// The picture of right now. Nil when the video doesn't keep up.
    private func newest() async throws -> LiveScreen.Frame? {
        let began = ContinuousClock.now
        while let live, let frame = live.frame, ms(since: began) < 700 {
            if live.current { return frame }
            try await Task.sleep(for: .milliseconds(15))
        }
        return nil
    }
    /// Another app has come to the front. The video runs a moment behind, so its picture may still be the app before, which
    /// could be a private one. Nil when no surely newer picture comes: then iOS is asked for one.
    private func arrived(_ process: Int32) async throws -> LiveScreen.Frame? {
        guard let live, let old = live.frame else { return nil }
        let noticed = arrival?.process == process ? arrival!.at : ContinuousClock.now
        if live.steady {
            // A shared screen sends a picture only when something changes, so the newest one is the screen. But after Encore opened an app,
            // or after a private one, only a picture made since then will do.
            let mustBeNew = hidden || arrival?.process == process
            while ms(since: noticed) < 900 {
                if ms(since: noticed) >= 250, ms(since: live.lastMove) >= Self.quiet, live.current, !mustBeNew || live.frame.map({ $0.at >= noticed }) == true { break }
                try await Task.sleep(for: .milliseconds(15))
            }
            guard let frame = live.frame, live.current, !mustBeNew || frame.at >= noticed else { return nil }
            return frame
        }
        while ms(since: noticed) < 1500 {
            try await Task.sleep(for: .milliseconds(20))
            guard let frame = live.frame else { return nil }
            // Made by iOS after the app came to the front, however late it was read.
            if frame.number > old.number, frame.at >= noticed + .milliseconds(200), live.late < LiveScreen.fresh, ms(since: live.lastMove) >= Self.quiet { return frame }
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
            try await listen()
            guard let process = await driver.activate(app) else { return .told("iOS didn't open it.") }
            away = true
            for _ in 0..<35 {
                try Task.checkCancellation()
                if await driver.front() == process { arrival = (process, .now); return .did("Opened.", nil) }
                try await Task.sleep(for: .milliseconds(60))
            }
            return .told("It was opened but isn't in front yet.")
        case .home:
            try await listen()
            let process = await driver.front() ?? 0
            guard await driver.send(.home, in: process) == .tapped else { return .told("That didn't work.") }
            away = true
            return .did("Went home.", nil)
        case .wait(let time):
            // Ends early once something new has come and is still.
            let began = ContinuousClock.now
            while ms(since: began) < time {
                try await Task.sleep(for: .milliseconds(30))
                // Also when the change came before the wait began, right after the step.
                if let live, live.frame != nil, ms(since: began) >= 500, live.lastMove > began - .milliseconds(1200), ms(since: live.lastMove) >= 400 { break }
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
        case .back: inputs = [.swipe(CGPoint(x: 0.006, y: 0.5), CGPoint(x: 0.7, y: 0.5), milliseconds: 180)]
        case .scroll(let down): inputs = [.swipe(CGPoint(x: 0.5, y: down ? 0.7 : 0.35), CGPoint(x: 0.5, y: down ? 0.35 : 0.7), milliseconds: 400)]
        case .type(let text) where FlightDriver.Input.typeable(text):
            // In short pieces, so Stop and a switch to another app end it early.
            inputs = stride(from: 0, to: text.count, by: 40).map { .type(String(text.dropFirst($0).prefix(40))) }
        case .type(let text), .paste(let text): inputs = [.paste(text)]
        case .press(.enter, _): inputs = [.type("\n")]
        case .press(.delete, let times): inputs = [.type(String(repeating: "\u{8}", count: times))]
        default: break
        }
        let began = ContinuousClock.now
        defer { mark("touch " + command.kind, ms(since: began)) }
        for input in inputs {
            try Task.checkCancellation()
            if try await listen(), command.aims, let at, !(try await still(look, at, driver)) { return "Not done: the screen changed, so look again." }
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
        mark("safety check", ms(since: began))
        record.add(.check, "safety check", on: story.kept(command), result: "\(opinion.effect), \(opinion.requested ? "requested" : "not requested")\(opinion.onTarget ? "" : ", wrong target")", took: ms(since: began))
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
            // Nothing is sent while the owner is saying something: it may be "don't".
            let since = ContinuousClock.now
            while voice?.ownerTalks == true, ms(since: since) < 8000 { try await Task.sleep(for: .milliseconds(50)) }
            guard voice?.ownerTalks != true else { return try await owner(next) }
            return .allow
        default: return next
        }
    }

    /// Still what was checked? An open question or the island can cover it for a moment.
    private func unchanged(_ before: Look, _ at: CGPoint?, _ driver: FlightDriver) async throws -> Bool {
        if await driver.front() != before.process {
            _ = await driver.bringBack(before.process)
            fronting = false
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
        record.trouble = [failure.title, failure.cause].filter { !$0.isEmpty }.joined(separator: " · ")
        failures = (failures + [failure]).suffix(Failure.most)
        try? FileManager.default.createDirectory(at: Self.failuresFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(failures).write(to: Self.failuresFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func ms(since: ContinuousClock.Instant) -> Int { Int((.now - since) / .milliseconds(1)) }
    /// Only fixed words and numbers, so nothing about what was on screen or typed.
    private func mark(_ what: String, _ took: Int) {
        trace.add(what, took)
        if what != "safety check" { record.add(.time, what, took: took) }
    }
    private func logStep(_ command: Command, failed: String? = nil, since: ContinuousClock.Instant) {
        story.add(command, failed: failed)
        record.step(story.kept(command), failed: failed, took: ms(since: since))
    }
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
        case .back: "Going back"
        case .wait: "Waiting"
        case .ask, .answer, .done, .stuck: "Finishing"
        }
    }
    /// For the timings, without what it was about.
    var kind: String { String(record.prefix { $0 != " " }) }
    /// Where it starts, in pixels, and the words the model gave with it.
    var start: CGPoint? { switch self { case .tap(let p, _), .hold(let p, _), .swipe(let p, _): p; default: nil } }
    var said: String { switch self { case .tap(_, let said), .hold(_, let said), .find(let said): said; default: "" } }
    /// Is judged by what is on screen right before it.
    var needsLook: Bool { switch self { case .type, .paste, .press, .scroll: true; default: false } }
}

extension Assistant.Ending {
    var isStopped: Bool { if case .stopped = self { true } else { false } }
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
