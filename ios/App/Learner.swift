import SwiftUI

/// Encore's notes on this iPhone, and the review that keeps them up to date after a task. It runs beside the next task and never holds one up.
@MainActor final class Learner: ObservableObject {
    static let setting = "encore.learns"
    static var on: Bool { UserDefaults.standard.object(forKey: setting) as? Bool ?? true }
    @Published private(set) var notes = Notes()
    @Published private(set) var reviewing = false
    /// The last review that didn't work, in a few words. It is tried again after the next task.
    @Published private(set) var problem: String?
    #if DEBUG
    var log: (String) -> Void = { _ in }
    #endif

    private struct Log: Codable { var stories = [Story](), unread = 0 }
    private var past = Log()
    private let folder = URL.applicationSupportDirectory.appending(path: "Encore")
    private var file: URL { folder.appending(path: "MEMORY.md") }
    private var journal: URL { folder.appending(path: "log.json") }

    init() {
        if let text = try? String(contentsOf: file, encoding: .utf8) { notes.text = text }
        if let data = try? Data(contentsOf: journal), let saved = try? JSONDecoder().decode(Log.self, from: data) { past = saved }
    }
    /// The owner's own edit.
    func write(_ text: String) { notes.text = text; save() }
    func forget() { past = Log(); notes = Notes(); save(); Record.erase() }
    private func save() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(notes.text.utf8).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? JSONEncoder().encode(past).write(to: journal, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func keep(_ story: Story, _ mind: Mind) {
        // Written test answers teach nothing.
        guard Self.on, mind is OpenRouter, story.replies > 0 else { return }
        past.stories = (past.stories + [story]).suffix(60)
        past.unread = min(past.unread + 1, past.stories.count)
        save()
        review(mind)
    }

    private func review(_ mind: Mind) {
        guard !reviewing else { return }   // The one at work looks for new tasks before it ends.
        reviewing = true
        // Encore is often behind another app by now, and iOS would pause it.
        var time = UIBackgroundTaskIdentifier.invalid
        let work = Task {
            while Self.on, past.unread > 0, !Task.isCancelled {
                let count = past.unread, fresh = past.stories.suffix(count), before = past.stories.dropLast(count).suffix(3)
                let ids = notes.numbered
                let list = notes.all.enumerated().map { "n\($0.offset + 1) [\($0.element.section)]\($0.element.section == Notes.yours ? " (owner)" : "") \($0.element.text)" }
                let user = "Current notes:\n\(list.isEmpty ? "(none yet)" : list.joined(separator: "\n"))\n\n"
                    + (before.isEmpty ? "" : "Already read earlier, for context only:\n\(before.map(\.text).joined(separator: "\n\n"))\n\n")
                    + "Log:\n" + fresh.map(\.text).joined(separator: "\n\n").prefix(14_000)
                do {
                    let reply = try await mind.review(Prompts.review, user)
                    guard let changed = notes.apply(reply, ids) else { throw MindProblem(kind: .other, message: "The review’s answer made no sense.") }
                    past.unread = max(0, past.unread - count)
                    problem = nil
                    save()
                    #if DEBUG
                    log("learned: \(changed) notes changed, \(notes.all.count) in all")
                    #endif
                } catch {
                    problem = (error as? MindProblem)?.message ?? "The review was cut short."
                    #if DEBUG
                    log("learning failed: \(problem ?? "")")
                    #endif
                    break
                }
            }
            reviewing = false
            UIApplication.shared.endBackgroundTask(time)
        }
        time = UIApplication.shared.beginBackgroundTask(withName: "Encore notes") { work.cancel() }
    }
}

/// The notes as plain text. Everything can be changed here.
struct MemoryScreen: View {
    @ObservedObject var learner: Learner
    let close: () -> Void
    @AppStorage(Learner.setting) private var on = true
    @State private var text = ""
    @State private var before = ""
    @State private var erasing = false
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Memory").font(.title).padding(.top, 28).accessibilityAddTraits(.isHeader)
            Rule().padding(.top, 24)
            SettingToggle("Learn from tasks", $on, info: "After a task, the AI reviews what Encore did and updates these notes. You can change them here. It never changes what is under “From you”.")
            TextEditor(text: $text).font(.small).scrollContentBackground(.hidden).focused($typing).padding(.horizontal, -5).padding(.vertical, 8)
                .accessibilityLabel("Notes")
            Rule()
            if let state { Text(state).font(.small).foregroundStyle(Ink.quiet).padding(.top, 12) }
            Button(changed ? "Save" : "Done") { if changed { learner.write(text); before = text; typing = false } else { close() } }
                .buttonStyle(MainButton()).padding(.top, 16)
            Button("Erase memory") { erasing = true }.font(.small).underline().frame(maxWidth: .infinity, minHeight: 44)
        }
        .foregroundStyle(Ink.text)
        .padding(EdgeInsets(top: 0, leading: 24, bottom: 8, trailing: 24))
        .background(Ink.paper.ignoresSafeArea())
        .onAppear(perform: load)
        // A review that ends while nothing was typed shows its result.
        .onChange(of: learner.notes) { if !changed { load() } }
        .confirmationDialog("Erase everything Encore has learned on this iPhone? This can’t be undone.", isPresented: $erasing, titleVisibility: .visible) {
            Button("Erase memory", role: .destructive) { learner.forget(); load() }
        }
    }
    private var changed: Bool { text != before }
    private var state: String? { learner.reviewing ? "Reviewing the last task" : learner.problem }
    private func load() { text = learner.notes.text; before = text }
}
