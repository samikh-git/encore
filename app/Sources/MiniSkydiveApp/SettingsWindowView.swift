import AppKit
import MiniSkydiveKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsWindowView: View {
    enum Part: Hashable { case model, voice, control, privacy, access, keys, advanced }

    @ObservedObject var vm: MiniSkydiveViewModel
    @ObservedObject var eyes: EyeControl
    @State var part: Part = .model
    @State private var newSite = ""
    @State private var siteProblem: String?

    init(vm: MiniSkydiveViewModel, part: Part = .model) {
        self.vm = vm
        eyes = vm.eyes
        _part = State(initialValue: part)
    }

    var body: some View {
        Page(sections: [(.model, "Model"), (.voice, "Voice"), (.control, "Control"), (.privacy, "Privacy"), (.access, "Permissions"), (.keys, "Shortcuts"), (.advanced, "Advanced")], current: $part) {
            switch part {
            case .model: model
            case .voice: voice
            case .control: control
            case .privacy: privacy
            case .access: access
            case .keys: keys
            case .advanced: advanced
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

    private static let connectionInfo = """
        Standard works with OpenRouter, vLLM and most other services.

        OpenAI Realtime keeps one connection open for voice and vision. It needs an OpenAI key and a Realtime model.

        ChatGPT plan uses the subscription you already pay for.
        """

    /// Only while the choice isn’t saved yet.
    private var connectionNote: String? {
        let used = vm.modelForm.saved.connection
        guard used != vm.llmDialect, let name = Self.connections.first(where: { $0.0 == used })?.1 else { return nil }
        return "\(name) is used until you save."
    }

    @ViewBuilder private var model: some View {
        PageRow(name: "Connection", info: Self.connectionInfo, note: connectionNote) {
            WordPicker(selection: Binding(get: { vm.llmDialect }, set: { vm.pickConnection($0) }), options: Self.connections)
        }
        if vm.llmDialect == "chatgpt" {
            ChatGPTRows(vm: vm)
        } else {
            PageRow(name: "Address") { LineField(prompt: ModelForm.usualAddress(vm.llmDialect), text: $vm.llmBaseURL) }
            PageRow(name: "Model") { LineField(prompt: "Must be able to read images", text: $vm.llmModel) }
            PageRow(name: "API key", info: KeychainStore.usesKeychain ? "Kept in the Keychain of this Mac." : "Kept on this Mac, in a file only your account can read.") {
                keyField(saved: vm.hasSavedLLMToken && vm.modelForm.keyFits(vm.llmBaseURL), text: $vm.llmTokenInput) { vm.applyConfig(clearLLMToken: true) }
            }
            if vm.hasSavedLLMToken, ModelForm.isOpenRouter(vm.modelForm.saved) { SendKeyRow(vm: vm) }
        }
        if ModelForm.isOpenRouter(ModelChoice(connection: vm.llmDialect, address: vm.llmBaseURL, model: "")) {
            PageRow(name: "Private providers", info: "OpenRouter passes requests on to other companies. Some may keep your requests and pictures or train on them. Turn this on to use only those that don’t. Then fewer models may work.", note: vm.privacyProblem) {
                Toggle("Private providers", isOn: Binding(get: { vm.privateProviders }, set: { vm.setPrivateProviders($0) }))
                    .toggleStyle(BlockSwitch()).labelsHidden().disabled(vm.connection != .connected)
            }
        }
        saveRow
    }

    private func keyField(saved: Bool, text: Binding<String>, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 16) {
            LineField(prompt: saved ? "Saved. Paste to replace" : "Paste your key", text: text, secure: true)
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
        PageRow(name: "Speech to text", info: "On this Mac, your voice stays here. With an online service, your voice is sent to the address you enter.") {
            WordPicker(selection: $vm.asrMode, options: [("local", "On this Mac"), ("http", "Online service")])
        }
        if vm.asrMode == "local" {
            PageRow(name: "Speech model", info: vm.speech == "ready" ? nil : "Downloaded once, from Hugging Face.") {
                switch vm.speech {
                case "ready": value("Ready")
                case "downloading": value("Downloading, \(vm.speechPercent)%")
                default: Button(vm.speech == "failed" ? "Try again" : "Download 239 MB") { vm.downloadSpeech() }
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
            PageRow(name: "Live", info: "Listens and sends pictures of your screen to the model the whole time, not only when you ask.") {
                Toggle("Live", isOn: Binding(get: { vm.liveEnabled }, set: { vm.setLive($0) })).disabled(vm.connection != .connected)
            }
            PageRow(name: "Use this Mac", info: "Encore can click, type and open apps. It asks before anything risky.") {
                Toggle("Use this Mac", isOn: $vm.driveMode)
            }
            PageRow(name: "Show pointer", info: "A second pointer shows where Encore is clicking.") {
                Toggle("Show pointer", isOn: $vm.virtualCursorEnabled)
            }
            PageRow(name: "Captions", info: "Short replies appear at the bottom of the screen.") {
                Toggle("Captions", isOn: $vm.routeRepliesToCaptions)
            }
            PageRow(name: "Pick mode", info: "Choose what to ask with the keys 1 to 3. ⌥P opens it.\n\nTo suggest things, Encore sends your model the name of the app in front, its button names, your notes and past requests that fit the moment.") {
                HStack(spacing: 16) {
                    Toggle("Pick mode", isOn: $vm.pickMode)
                    if vm.pickMode {
                        Button("Open") { vm.openPick() }.buttonStyle(WordButton()).disabled(vm.connection != .connected)
                    }
                }
            }
            if vm.pickMode {
                PageRow(name: "Eye movements", info: "Look well past the left, right or top edge of the screen. That choice fills up, and a sound says when it is picked. Looking back before that cancels. Move your eyes, not your head. The keys 1 to 3 still work.\n\nThe camera is on only while the Pick panel is open. Its picture stays on this Mac and is never saved.", note: eyes.problem) {
                    HStack(spacing: 16) {
                        Toggle("Eye movements", isOn: Binding(get: { eyes.isOn }, set: { eyes.setOn($0) }))
                        if eyes.isOn { Button("Forget my eyes") { eyes.forget() }.buttonStyle(WordButton()).help("Starts afresh, for example for someone else.") }
                        if eyes.canTestDots { Button("Dot test") { eyes.startDots() }.buttonStyle(WordButton()).help("Only a measurement: how well Encore can tell where on the screen you look.") }
                        if eyes.canTestDots { Button("Spot test") { eyes.startSpots() }.buttonStyle(WordButton()).help("Finds the places on and around the screen that Encore tells apart best when you look there.") }
                    }
                }
                if let short = vm.pickReport.components(separatedBy: ". ").first, !short.isEmpty {
                    PageRow(name: "Pick results", info: short == vm.pickReport ? nil : vm.pickReport) { value(short) }
                }
            }
        }
        .toggleStyle(BlockSwitch())
        .labelsHidden()
    }

    // MARK: Advanced

    @ViewBuilder private var advanced: some View {
        PageRow(name: "See own windows", info: "Encore’s windows are included in the pictures it takes while Live is on.") {
            Toggle("See own windows", isOn: $vm.letModelSeeOwnWindow).toggleStyle(BlockSwitch()).labelsHidden()
        }
        PageRow(name: "Device", info: "To use an Android phone, connect it with USB debugging on.",
                note: vm.deviceTarget != "android" ? nil : vm.adbDevices.isEmpty ? "No phone found." : "Found: \(vm.adbDevices.joined(separator: ", "))") {
            WordPicker(selection: Binding(get: { vm.deviceTarget }, set: { vm.applyDeviceTarget(target: $0) }),
                       options: [("auto", "This Mac"), ("android", "Android phone")])
        }
        if vm.deviceTarget == "android" {
            PageRow(name: "Phone serial", info: "Leave it empty to use the first phone found.") {
                HStack(spacing: 16) {
                    LineField(prompt: "First phone", text: $vm.adbSerial).onSubmit { vm.applyDeviceTarget() }
                    Button("Look again") { Task { await vm.syncDeviceFromBackend(scanADB: true) } }.buttonStyle(WordButton())
                    Button("Show phone") { vm.openPhoneConsole() }.buttonStyle(WordButton())
                }
            }
        }
        PageRow(name: "Agent address", info: "Where the part that does the work runs. Change it only if you moved it.") {
            HStack(spacing: 16) {
                LineField(prompt: MiniSkydiveConstants.defaultBrainWSURL, text: $vm.brainWSURL)
                Button("Reconnect") { vm.bootAndConnect() }.buttonStyle(WordButton())
            }
        }
    }

    private func value(_ text: String) -> some View { Text(text).font(.body13).foregroundStyle(Ink.text) }

    // MARK: Privacy

    @ViewBuilder private var privacy: some View {
        PageRow(name: "Private apps", info: "Left out of the pictures Encore takes. It doesn’t read, click or type in them either. Making something private also deletes recent screenshots.") {
            Button("Add an app") { chooseApp() }.buttonStyle(BlockButton())
        }
        // Only those on this Mac. The others are on the list in case you install them.
        ForEach(vm.privateLists[.apps]!.all.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
            .sorted { Self.appName($0).localizedStandardCompare(Self.appName($1)) == .orderedAscending }, id: \.self) { id in
            privateRow(.apps, id, Self.appName(id))
        }
        PageRow(name: "Private websites", info: "While a browser shows one of these, the whole browser is left out, with all its windows. So is a browser that doesn’t say which site it shows.\n\nCovers the site and everything under it, not pages inside other apps. The name of a tab in the background can still be seen.", note: siteProblem) {
            HStack(spacing: 16) {
                LineField(prompt: "example.com", text: $newSite).onSubmit(addSite)
                Button("Add", action: addSite).buttonStyle(BlockButton()).disabled(newSite.isEmpty)
            }
        }
        ForEach(vm.privateLists[.sites]!.all.sorted(), id: \.self) { privateRow(.sites, $0, $0) }
        if let problem = vm.privacyProblem {
            PageRow(name: "") { Text(problem).font(.body13).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func privateRow(_ kind: PrivateKind, _ id: String, _ name: String) -> some View {
        PageRow(name: name) {
            HStack(spacing: 16) {
                Toggle(name, isOn: Binding(get: { vm.privateLists[kind]!.on.contains(id) }, set: { vm.setPrivate(kind, id, $0) }))
                    .toggleStyle(BlockSwitch()).labelsHidden()
                Button("Remove") { vm.removePrivate(kind, id) }.buttonStyle(WordButton()).accessibilityLabel("Remove \(name)")
            }
        }
    }

    private func addSite() {
        guard !newSite.isEmpty else { return }
        if vm.addPrivateSite(newSite) { newSite = ""; siteProblem = nil } else { siteProblem = "Not added. Enter an address such as example.com." }
    }

    private static func appName(_ bundleId: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return bundleId }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for id in panel.urls.compactMap({ Bundle(url: $0)?.bundleIdentifier }) { vm.setPrivate(.apps, id, true) }
    }

    // MARK: Permissions

    @ViewBuilder private var access: some View {
        permission("Screen Recording", "To see what is on screen while it works.", vm.hasScreenPermission) { vm.requestScreenPermission() }
        permission("Accessibility", "To click, type and read the names of buttons.", vm.hasAccessibilityPermission) { vm.requestAccessibilityPermission() }
        permission("Microphone", "Only for Live.", vm.hasMicPermission) { vm.requestMicPermission() }
        PageRow(name: "Not working?", info: "If a switch is on in System Settings but Encore still asks, remove Encore there with the minus button, add it again, then reopen Encore.") {
            HStack(spacing: 16) {
                Button("Reopen Encore") { vm.relaunchApp() }.buttonStyle(BlockButton(kind: .outline))
                Button("Check again") { vm.refreshPermissions() }.buttonStyle(WordButton())
            }
        }
    }

    private func permission(_ name: String, _ info: String, _ allowed: Bool, _ ask: @escaping () -> Void) -> some View {
        PageRow(name: name, info: info) {
            if allowed {
                value("Allowed")
            } else {
                Button("Allow", action: ask).buttonStyle(BlockButton())
            }
        }
    }

    // MARK: Shortcuts

    @ViewBuilder private var keys: some View {
        shortcut("⌥ Space", "Show or hide Encore")
        shortcut("Esc", "Stop the task", info: "Also clears drawings and captions.")
        shortcut("Esc Esc", "Stop everything", info: "Also turns Live off.")
        shortcut("⌃ Space", "Turn Live on or off")
        shortcut("⌥ D", "Draw on the screen")
        if vm.pickMode { shortcut("⌥ P", "Open Pick mode") }
    }

    private func shortcut(_ key: String, _ what: String, info: String? = nil) -> some View {
        PageRow(name: key, info: info) { value(what) }
    }
}
