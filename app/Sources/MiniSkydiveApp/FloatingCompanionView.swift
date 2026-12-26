// Modified by the Encore project (2026-12-25): Encore's own window, and the notice before something is sent.
import AppKit
import MiniSkydiveKit
import SwiftUI

/// The panel: one sheet, one grid. The input line never moves; anything Encore has to say is stacked above it.
struct FloatingCompanionView: View {
    @ObservedObject var vm: MiniSkydiveViewModel
    var openSettings: () -> Void
    var openTasks: () -> Void
    var onHeightChange: (CGFloat) -> Void

    @FocusState private var typing: Bool
    @State private var askingAboutLive = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            notices
            inputLine
        }
        .frame(width: Grid8.barWidth, alignment: .leading)
        .background(alignment: .leading) {
            RepeatEdge(active: acting, moving: working)
        }
        .background(Ink.paper)
        .overlay(Rectangle().strokeBorder(Ink.text.opacity(0.18), lineWidth: 1))
        .compositingGroup()
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 20)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { onHeightChange(geo.size.height) }
                .onChange(of: geo.size.height) { onHeightChange($0) }
        })
    }

    // MARK: State in words

    private var connected: Bool { vm.connection == .connected }
    private var working: Bool { connected && (vm.activeTask != nil || vm.phase == .working) }
    private var acting: Bool { working || (connected && vm.liveEnabled) }
    private var hasText: Bool { !vm.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var status: String {
        switch vm.connection {
        case .connecting: return "Starting"
        case .offline, .unreachable: return "Offline"
        case .connected:
            if working { return "Working" }
            if vm.liveEnabled { return vm.isSpeaking ? "Hearing you" : "Live" }
            return vm.missingAccess ? "Not ready" : "Ready"
        }
    }

    // MARK: Input line

    private var inputLine: some View {
        HStack(alignment: .center, spacing: 0) {
            Text(status)
                .font(.body13Bold)
                .foregroundStyle(acting ? Ink.red : Ink.text)
                .frame(width: Grid8.barTextX - Grid8.barLabelX, alignment: .leading)
                .padding(.leading, Grid8.barLabelX)

            if working {
                progress
            } else {
                TextField("", text: $vm.draftText, prompt: Text(vm.connection == .connecting ? "One moment" : "Ask Encore to do something").foregroundColor(Ink.quiet))
                    .textFieldStyle(.plain)
                    .font(.lead)
                    .foregroundStyle(Ink.text)
                    .focused($typing)
                    .onSubmit { if hasText { vm.submitDraft() } }
                    .accessibilityLabel("Request")
            }
            Spacer(minLength: 16)
            trailing
        }
        .padding(.trailing, Grid8.barMargin)
        .frame(height: Grid8.barHeight)
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(vm.activeTask?.title ?? "Looking at the screen")
                .font(.body13)
                .foregroundStyle(Ink.quiet)
            Text(vm.safetyNotice.isEmpty ? vm.activeTask?.steps.last?.text ?? "Looking at the screen" : vm.safetyNotice)
                .font(.leadBold)
                .foregroundStyle(vm.safetyNotice.isEmpty ? Ink.text : Ink.red)
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var trailing: some View {
        if working {
            HStack(spacing: 16) {
                if let start = vm.activeTask?.startedAt {
                    TimelineView(.periodic(from: start, by: 0.1)) { clock in
                        Text(seconds(max(0, clock.date.timeIntervalSince(start))))
                            .font(.lead)
                            .monospacedDigit()
                            .foregroundStyle(Ink.text)
                    }
                }
                Button("Stop") { vm.stopCurrentTask() }
                    .buttonStyle(BlockButton(kind: .stop))
                    .help("Stop (Esc)")
            }
        } else if hasText {
            Button("Run") { vm.submitDraft() }
                .buttonStyle(BlockButton())
                .help("Run (Return)")
        } else {
            HStack(spacing: 16) {
                Button(vm.liveEnabled ? "Turn off Live" : "Live") {
                    if vm.liveEnabled {
                        vm.setLive(false)
                    } else {
                        askingAboutLive.toggle()
                    }
                }
                .buttonStyle(WordButton(color: vm.liveEnabled ? Ink.red : Ink.quiet))
                .help("Listen and watch the screen all the time (⌃Space)")
                Button("Tasks", action: openTasks).buttonStyle(WordButton())
                Button("Settings", action: openSettings).buttonStyle(WordButton())
            }
        }
    }

    // MARK: Above the line

    @ViewBuilder private var notices: some View {
        if !connected {
            if let note = vm.connectionNote {
                if vm.connection != .connecting {
                    notice("Not connected", note) {
                        Button("Try again") { vm.bootAndConnect() }.buttonStyle(BlockButton())
                    }
                }
            }
        } else if let need = access, !vm.permissionBannerDismissed, !working {
            notice("Needs access", need.message) {
                ForEach(need.actions, id: \.name) { action in
                    Button(action.name, action: action.run).buttonStyle(BlockButton(kind: action.main ? .solid : .outline))
                }
                Button("Later") { vm.dismissPermissionBanner() }.buttonStyle(WordButton())
            }
        }

        if connected && vm.liveEnabled && !working && vm.speech != "ready" {
            notice("Voice", speechNote) {
                if vm.speech != "downloading" {
                    Button(vm.speech == "failed" ? "Try again" : "Download") { vm.downloadSpeech() }.buttonStyle(BlockButton())
                }
            }
        }

        if askingAboutLive && connected && !vm.liveEnabled && !working {
            notice("Live", "Encore listens and sends pictures of your screen to the model the whole time, not only when you ask.") {
                Button("Turn on") {
                    askingAboutLive = false
                    vm.setLive(true)
                }
                .buttonStyle(BlockButton())
                Button("Cancel") { askingAboutLive = false }.buttonStyle(WordButton())
            }
        }

        if connected && vm.shouldTellAboutProviders && !working {
            notice("Your data", "OpenRouter may send your requests and pictures of your screen to companies that keep them or train on them. "
                   + "Encore can use only those that don’t. Then fewer models may work. You can change this in Settings, Model.") {
                Button("Use only those") { vm.setPrivateProviders(true) }.buttonStyle(BlockButton())
                Button("Keep as it is") { vm.dismissProviderNotice() }.buttonStyle(WordButton())
            }
        }

        if let task = vm.endedTask, !working {
            ended(task)
        } else if let bubble = vm.bubble, !bubble.usesScreenCaption {
            notice(bubble.isTranscript ? "You said" : "Encore", bubble.text) {
                Button("Close") { vm.dismissBubble() }.buttonStyle(WordButton())
            }
        }
    }

    private var speechNote: String {
        switch vm.speech {
        case "downloading": return "Downloading, \(vm.speechPercent)%. You can keep typing requests meanwhile."
        case "failed": return "The download did not finish. Check the internet connection."
        default: return "To understand what you say, Encore needs a one-time 239 MB download from Hugging Face. Your voice then stays on this Mac."
        }
    }

    private func notice<Actions: View>(_ label: String, _ text: String, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(label)
                    .font(.body13Bold)
                    .foregroundStyle(Ink.text)
                    .frame(width: Grid8.barTextX - Grid8.barLabelX, alignment: .leading)
                    .padding(.leading, Grid8.barLabelX)
                VStack(alignment: .leading, spacing: 12) {
                    reading(text)
                    HStack(spacing: 12) { actions() }
                }
            }
            .padding(.trailing, Grid8.barMargin)
            .padding(.vertical, 20)
            Rule().padding(.leading, Grid8.barLabelX)
        }
    }

    /// The result: what you asked, what happened, how long it took, and whether the model was needed.
    private func ended(_ task: TaskRecord) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(task.state == "done" ? "Done" : "Stopped")
                    .font(.body13Bold)
                    .foregroundStyle(Ink.text)
                    .frame(width: Grid8.barTextX - Grid8.barLabelX, alignment: .leading)
                    .padding(.leading, Grid8.barLabelX)
                VStack(alignment: .leading, spacing: 8) {
                    Text(task.title)
                        .font(.head)
                        .kerning(-0.3)
                        .foregroundStyle(Ink.text)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let bubble = vm.bubble, !bubble.isTranscript, !bubble.usesScreenCaption {
                        reading(bubble.text)
                    }
                    if !task.steps.isEmpty {
                        Text(stepLine(task.steps))
                            .font(.body13)
                            .lineSpacing(2)
                            .foregroundStyle(Ink.quiet)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 24)
                VStack(alignment: .leading, spacing: 8) {
                    if let time = task.seconds {
                        Text(seconds(time)).font(.head).kerning(-0.3).foregroundStyle(Ink.text)
                    }
                    if let origin = origin(task) {
                        Text(origin)
                            .font(.body13)
                            .lineSpacing(2)
                            .foregroundStyle(Ink.quiet)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(width: 104, alignment: .leading)
            }
            .padding(.trailing, Grid8.barMargin)
            .padding(.vertical, 20)
            .contentShape(Rectangle())
            .onTapGesture { vm.dismissEndedTask() }
            .help("Click to close")
            Rule().padding(.leading, Grid8.barLabelX)
        }
    }

    private func origin(_ task: TaskRecord) -> String? {
        if task.fromMemory {
            guard let first = task.firstSeconds, first > 0 else { return "From memory" }
            return "From memory. First time: \(seconds(first))"
        }
        return task.learned ? "Learned for next time" : nil
    }

    @ViewBuilder private func reading(_ text: String) -> some View {
        let words = Text(text)
            .font(.lead)
            .lineSpacing(3)
            .foregroundStyle(Ink.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        if text.count > 420 {
            ScrollView { words }.frame(height: 200)
        } else {
            words.fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Missing permissions

    private struct Need {
        struct Action { let name: String; var main = true; let run: () -> Void }
        let message: String
        let actions: [Action]
    }

    private var access: Need? {
        if vm.screenCaptureBlocked && vm.accessibilityBlocked {
            return Need(message: "Allow Screen Recording and Accessibility for Encore, then reopen it. If they are already on, remove Encore from both lists with the minus button and add it again.", actions: [
                .init(name: "Screen Recording", main: false) { vm.requestScreenPermission() },
                .init(name: "Accessibility", main: false) { vm.requestAccessibilityPermission() },
                .init(name: "Reopen") { vm.relaunchApp() },
            ])
        }
        if vm.screenCaptureBlocked {
            return Need(message: "Allow Screen Recording for Encore, then reopen it. If it is already allowed, remove Encore there with the minus button and add it again.", actions: [
                .init(name: "Open Settings", main: false) { vm.requestScreenPermission() },
                .init(name: "Reopen") { vm.relaunchApp() },
            ])
        }
        if vm.micCaptureBlocked {
            if vm.micAuthStatus == .notDetermined {
                return Need(message: "Allow the microphone so Encore can hear you.", actions: [.init(name: "Allow") { vm.requestMicPermission() }])
            }
            return Need(message: "Allow the microphone for Encore, then reopen it.", actions: [
                .init(name: "Open Settings", main: false) { vm.requestMicPermission() },
                .init(name: "Reopen") { vm.relaunchApp() },
            ])
        }
        if vm.micSilentWarning {
            return Need(message: "The microphone is silent. Check which one is selected.", actions: [
                .init(name: "Sound settings", main: false) { vm.openSoundInputSettings() },
                .init(name: "Try again") { vm.retryMicCapture() },
            ])
        }
        if vm.accessibilityBlocked {
            return Need(message: "Allow Accessibility so Encore can click and type for you.", actions: [
                .init(name: "Open Settings") { vm.requestAccessibilityPermission() },
            ])
        }
        return nil
    }
}

/// "Open Finder, press ⇧⌘G, click Downloads"
func stepLine(_ steps: [TaskStep]) -> String {
    steps.enumerated().map { i, step in
        i == 0 ? step.text : step.text.prefix(1).lowercased() + step.text.dropFirst()
    }.joined(separator: ", ")
}
