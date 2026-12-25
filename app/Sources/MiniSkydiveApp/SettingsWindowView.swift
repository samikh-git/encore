import AppKit
import MiniSkydiveKit
import SwiftUI

struct SettingsWindowView: View {
    enum Part: Hashable { case model, voice, control, access, keys }

    @ObservedObject var vm: MiniSkydiveViewModel
    @State var part: Part = .model

    var body: some View {
        Page(sections: [(.model, "Model"), (.voice, "Voice"), (.control, "Control"), (.access, "Permissions"), (.keys, "Shortcuts")], current: $part) {
            switch part {
            case .model: model
            case .voice: voice
            case .control: control
            case .access: access
            case .keys: keys
            }
        }
        .onAppear {
            vm.refreshPermissions()
            vm.refreshSpeech()
            vm.refreshPickReport()
            Task { await vm.syncConfigFromBackend() }
        }
        .onChange(of: part) { _ in vm.configBanner = nil }
    }

    // MARK: Model

    private static let connections = [("deepseek", "Standard"), ("openai_realtime", "OpenAI Realtime"), ("chatgpt", "ChatGPT plan")]

    private var connectionNote: String {
        let about: String
        switch vm.llmDialect {
        case "openai_realtime": about = "One open connection for voice and vision. Needs an OpenAI key and a Realtime model."
        case "chatgpt": about = "Uses the ChatGPT subscription you already pay for."
        default: about = "Works with OpenRouter, vLLM and most other services."
        }
        let used = vm.modelForm.saved.connection
        guard used != vm.llmDialect, let name = Self.connections.first(where: { $0.0 == used })?.1 else { return about }
        return "\(about) Encore keeps using \(name) until you save."
    }

    @ViewBuilder private var model: some View {
        PageRow(name: "Connection", note: connectionNote) {
            WordPicker(selection: Binding(get: { vm.llmDialect }, set: { vm.pickConnection($0) }), options: Self.connections)
        }
        if vm.llmDialect == "chatgpt" {
            ChatGPTRows(vm: vm)
        } else {
            PageRow(name: "Address") { LineField(prompt: ModelForm.usualAddress(vm.llmDialect), text: $vm.llmBaseURL) }
            PageRow(name: "Model") { LineField(prompt: "Must be able to read images", text: $vm.llmModel) }
            PageRow(name: "API key", note: "Kept on this Mac, in a file only your account can read.") {
                keyField(saved: vm.hasSavedLLMToken && vm.modelForm.keyFits(vm.llmBaseURL), text: $vm.llmTokenInput) { vm.applyConfig(clearLLMToken: true) }
            }
        }
        saveRow
    }

    private func keyField(saved: Bool, text: Binding<String>, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 16) {
            LineField(prompt: saved ? "Saved. Type a new key to replace it" : "Paste your key", text: text, secure: true)
            if saved { Button("Remove", action: remove).buttonStyle(WordButton()) }
        }
    }

    private var saveRow: some View {
        PageRow(name: "") {
            HStack(spacing: 16) {
                Button(vm.isSavingConfig ? "Saving" : "Save") { vm.applyConfig() }
                    .buttonStyle(BlockButton())
                    .disabled(vm.isSavingConfig)
                    .keyboardShortcut("s", modifiers: .command)
                if let banner = vm.configBanner {
                    Text(banner).font(.body13).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: Voice

    @ViewBuilder private var voice: some View {
        PageRow(name: "Speech to text", note: vm.asrMode == "local"
            ? "Your voice stays on this Mac."
            : "Your voice is sent to the service below.") {
            WordPicker(selection: $vm.asrMode, options: [("local", "On this Mac"), ("http", "Online service")])
        }
        if vm.asrMode == "local" {
            PageRow(name: "Speech model", note: vm.speech == "ready" ? nil : "A one-time 239 MB download from Hugging Face.") {
                switch vm.speech {
                case "ready": Text("Ready").font(.body13).foregroundStyle(Ink.text)
                case "downloading": Text("Downloading, \(vm.speechPercent)%").font(.body13).foregroundStyle(Ink.text)
                default: Button(vm.speech == "failed" ? "Try again" : "Download") { vm.downloadSpeech() }
                    .buttonStyle(BlockButton()).disabled(vm.connection != .connected)
                }
            }
        }
        if vm.asrMode != "local" {
            PageRow(name: "Address") { LineField(prompt: "https://", text: $vm.asrEndpoint) }
            PageRow(name: "Model") { LineField(prompt: "Model name", text: $vm.asrModel) }
            PageRow(name: "API key") {
                keyField(saved: vm.hasSavedASRToken, text: $vm.asrTokenInput) { vm.applyConfig(clearASRToken: true) }
            }
        }
        saveRow
    }

    // MARK: Control

    @ViewBuilder private var control: some View {
        Group {
            PageRow(name: "Live", note: "Listens and sends pictures of your screen to the model the whole time, not only when you ask.") {
                Toggle("Live", isOn: Binding(get: { vm.liveEnabled }, set: { vm.setLive($0) })).disabled(vm.connection != .connected)
            }
            PageRow(name: "Use this Mac", note: "Encore can click, type and open apps. It asks before anything risky.") {
                Toggle("Use this Mac", isOn: $vm.driveMode)
            }
            PageRow(name: "Show pointer", note: "A second pointer shows where Encore is clicking.") {
                Toggle("Show pointer", isOn: $vm.virtualCursorEnabled)
            }
            PageRow(name: "Captions", note: "Short replies appear as captions at the bottom of the screen.") {
                Toggle("Captions", isOn: $vm.routeRepliesToCaptions)
            }
            PageRow(name: "Pick mode", note: "Choose what to ask with the keys 1 to 4. ⌥P opens it. To suggest things, Encore sends your model the name of the app in front, its button names, your notes and past requests that fit the moment.") {
                HStack(spacing: 16) {
                    Toggle("Pick mode", isOn: $vm.pickMode)
                    if vm.pickMode {
                        Button("Open") { vm.openPick() }.buttonStyle(WordButton()).disabled(vm.connection != .connected)
                    }
                }
            }
            if vm.pickMode, !vm.pickReport.isEmpty {
                PageRow(name: "Pick results") { Text(vm.pickReport).font(.body13).foregroundStyle(Ink.text).padding(.top, 6) }
            }
            PageRow(name: "See own windows", note: "Encore’s windows are included in the pictures it takes while Live is on.") {
                Toggle("See own windows", isOn: $vm.letModelSeeOwnWindow)
            }
        }
        .toggleStyle(BlockSwitch())
        .labelsHidden()

        PageRow(name: "Device", note: vm.deviceTarget == "android"
            ? (vm.adbDevices.isEmpty ? "No phone found. Connect an Android phone with USB debugging on." : "Found: \(vm.adbDevices.joined(separator: ", "))")
            : nil) {
            WordPicker(selection: Binding(get: { vm.deviceTarget }, set: { vm.applyDeviceTarget(target: $0) }),
                       options: [("auto", "This Mac"), ("android", "Android phone")])
        }
        if vm.deviceTarget == "android" {
            PageRow(name: "Phone serial") {
                HStack(spacing: 16) {
                    LineField(prompt: "Leave empty for the first phone", text: $vm.adbSerial).onSubmit { vm.applyDeviceTarget() }
                    Button("Look again") { Task { await vm.syncDeviceFromBackend(scanADB: true) } }.buttonStyle(WordButton())
                    Button("Show phone") { vm.openPhoneConsole() }.buttonStyle(WordButton())
                }
            }
        }
        PageRow(name: "Agent address", note: "Where the part that does the work runs. Change it only if you moved it.") {
            HStack(spacing: 16) {
                LineField(prompt: MiniSkydiveConstants.defaultBrainWSURL, text: $vm.brainWSURL)
                Button("Reconnect") { vm.bootAndConnect() }.buttonStyle(WordButton())
            }
        }
    }

    // MARK: Permissions

    @ViewBuilder private var access: some View {
        permission("Screen Recording", "To see what is on screen while it works.", vm.hasScreenPermission) { vm.requestScreenPermission() }
        permission("Accessibility", "To click, type and read the names of buttons.", vm.hasAccessibilityPermission) { vm.requestAccessibilityPermission() }
        permission("Microphone", "Only for Live.", vm.hasMicPermission) { vm.requestMicPermission() }
        PageRow(name: "Not working?", note: "If a switch is on in System Settings but Encore still asks, remove Encore there with the minus button, add it again, then reopen Encore.") {
            HStack(spacing: 16) {
                Button("Reopen Encore") { vm.relaunchApp() }.buttonStyle(BlockButton(kind: .outline))
                Button("Check again") { vm.refreshPermissions() }.buttonStyle(WordButton())
            }
        }
    }

    private func permission(_ name: String, _ note: String, _ allowed: Bool, _ ask: @escaping () -> Void) -> some View {
        PageRow(name: name, note: note) {
            if allowed {
                Text("Allowed").font(.body13).foregroundStyle(Ink.text)
            } else {
                Button("Allow", action: ask).buttonStyle(BlockButton())
            }
        }
    }

    // MARK: Shortcuts

    @ViewBuilder private var keys: some View {
        shortcut("⌥ Space", "Show or hide Encore")
        shortcut("Esc", "Stop the task, or clear drawings and captions")
        shortcut("Esc Esc", "Stop everything and turn Live off")
        shortcut("⌃ Space", "Turn Live on or off")
        shortcut("⌥ D", "Draw on the screen")
        if vm.pickMode { shortcut("⌥ P", "Choose what to ask with the keys 1 to 4") }
    }

    private func shortcut(_ key: String, _ what: String) -> some View {
        PageRow(name: key) { Text(what).font(.body13).foregroundStyle(Ink.text) }
    }
}
