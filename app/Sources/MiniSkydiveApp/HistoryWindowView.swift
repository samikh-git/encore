import MiniSkydiveKit
import SwiftUI

/// What Encore remembers, and what it has done since it was opened.
struct TasksWindowView: View {
    enum Part: Hashable { case memory, recent }

    @ObservedObject var vm: MiniSkydiveViewModel
    @State var part: Part = .memory
    @State private var draft = ""

    private let timeColumn: CGFloat = 92
    private let actionColumn: CGFloat = 72

    var body: some View {
        Page(sections: [(.memory, "Memory"), (.recent, "Recent")], current: $part) {
            switch part {
            case .memory: memoryPage
            case .recent: recentList
            }
        }
        .onAppear { vm.refreshMemory() }
    }

    // MARK: Memory

    @ViewBuilder private var memoryPage: some View {
        HStack(alignment: .top, spacing: 24) {
            Text(status)
                .font(.body13)
                .lineSpacing(2)
                .foregroundStyle(Ink.quiet)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            Button("Review all activity") { vm.reviewEverything() }
                .buttonStyle(BlockButton())
                .disabled(!vm.memory.review.isEmpty || vm.connection != .connected)
        }
        .padding(.vertical, 12)
        Rule()

        ForEach(sections, id: \.self) { section in
            HStack(alignment: .top, spacing: 0) {
                Text(section.isEmpty ? "Notes" : section)
                    .font(.body13Bold)
                    .foregroundStyle(Ink.text)
                    .frame(width: 104, alignment: .leading)
                    .padding(.top, 12)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(vm.memory.notes.filter { $0.section == section }) { note in
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(plain(note.text)).font(.lead).lineSpacing(2).foregroundStyle(Ink.text)
                                if !note.origin.isEmpty {
                                    Text(note.origin).font(.body13).foregroundStyle(Ink.quiet)
                                }
                            }
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.trailing, 16)
                            Button("Forget") { vm.forget(note) }.buttonStyle(WordButton())
                        }
                        .padding(.vertical, 6)
                    }
                    if section == Self.yours { addRow }
                }
                .padding(.vertical, 4)
            }
            Rule()
        }

        if !vm.memory.notes.isEmpty {
            Button("Open MEMORY.md") { vm.openMemoryFile() }.buttonStyle(WordButton()).padding(.top, 12)
        }
    }

    private static let yours = "From you"

    private var addRow: some View {
        HStack(alignment: .center, spacing: 16) {
            LineField(prompt: "Tell Encore something to remember", text: $draft).onSubmit(add)
            Button("Add", action: add)
                .buttonStyle(WordButton())
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.vertical, 6)
    }

    private func add() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        vm.remember(text)
        draft = ""
    }

    /// Your own notes first, then the rest in the order of the file.
    private var sections: [String] {
        vm.memory.notes.reduce(into: [Self.yours]) { if !$0.contains($1.section) { $0.append($1.section) } }
    }

    private var status: String {
        if vm.memory.review == "reading" { return "Reviewing all activity. This can take a few minutes. A new request pauses it, and it starts again afterwards." }
        if vm.memory.review == "waiting" { return "The review starts as soon as Encore is free." }
        if vm.memory.busy { return "Learning from your last task. You can keep using Encore." }
        if !vm.memory.problem.isEmpty { return "The last review didn’t finish: \(vm.memory.problem). Encore tries again later." }
        let about = "Encore reads these notes before every task and updates them after. It never changes the ones from you."
        return vm.memory.lastReview.isEmpty ? about : "\(about)\n\(vm.memory.lastReview)"
    }

    private func plain(_ note: String) -> String { note.replacingOccurrences(of: "`", with: "") }

    // MARK: Recent

    @ViewBuilder private var recentList: some View {
        if vm.tasks.isEmpty {
            PageNote(text: "Nothing yet. Requests you make while Encore is open are listed here.")
        } else {
            ForEach(vm.tasks) { task in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.title).font(.leadBold).foregroundStyle(Ink.text).lineLimit(3)
                        if !task.steps.isEmpty {
                            Text(stepLine(task.steps)).font(.body13).lineSpacing(2).foregroundStyle(Ink.quiet)
                        }
                    }
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 16)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(state(task)).font(.lead).foregroundStyle(task.isActive ? Ink.red : Ink.text)
                        if task.fromMemory { Text("From memory").font(.body13).foregroundStyle(Ink.quiet) }
                    }
                    .frame(width: timeColumn, alignment: .leading)
                    Text(task.seconds.map(seconds) ?? "").font(.lead).foregroundStyle(Ink.text).frame(width: 60, alignment: .leading)
                    Group {
                        if task.isActive {
                            Button("Stop") { vm.stopCurrentTask() }.buttonStyle(WordButton(color: Ink.red))
                        } else {
                            Button("Run again") { vm.rerunTask(task) }.buttonStyle(WordButton())
                        }
                    }
                    .frame(width: actionColumn, alignment: .trailing)
                }
                .padding(.vertical, 12)
                Rule()
            }
            if vm.tasks.contains(where: { !$0.isActive }) {
                Button("Clear list") { vm.clearCompletedTasks() }.buttonStyle(WordButton()).padding(.top, 12)
            }
        }
    }

    private func state(_ task: TaskRecord) -> String {
        switch task.state {
        case "active": return "Working"
        case "done": return "Done"
        default: return "Stopped"
        }
    }
}
