import SwiftUI

@main struct EncoreApp: App {
    @StateObject private var test = PhoneTest()
    @StateObject private var assistant: Assistant
    @StateObject private var voice: Voice
    @Environment(\.scenePhase) private var scene
    private enum Page { case ask, test, settings, memory, voice }
    @State private var page: Page = !PairStore.present ? .test : OpenRouter.vault.present ? .ask : .settings

    init() {
        let assistant = Assistant(), voice = Voice(assistant)
        assistant.voice = voice
        _assistant = StateObject(wrappedValue: assistant)
        _voice = StateObject(wrappedValue: voice)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                switch page {
                case .ask: AskScreen(assistant: assistant, voice: voice, link: assistant.link, share: assistant.share, mind: Choice.mind, setUp: setUp, openSettings: { page = .settings })
                case .settings: SettingsScreen(testTap: { setUp(false) }, memory: { page = .memory }, names: voice.names, talkBack: { page = .voice }, close: { page = .ask })
                case .memory: MemoryScreen(learner: assistant.learner) { page = .settings }
                case .voice: VoiceScreen(voice: voice, speaker: voice.speaker) { page = .settings }
                case .test: TestScreen(test: test, leave: { page = OpenRouter.vault.present ? .ask : .settings })
                }
            }
            #if DEBUG
            .task {
                if ProcessInfo.processInfo.environment["ENCORE_PAGE"] == "settings" { page = .settings }
                else if ProcessInfo.processInfo.environment["ENCORE_PAGE"] == "memory" { page = .memory }
                else if ProcessInfo.processInfo.environment["ENCORE_PAGE"] == "voice" { page = .voice }
                else if Rehearsal.wanted { page = .ask; await Rehearsal.run(assistant) }
                else if ProcessInfo.processInfo.environment["ENCORE_RUNS"] != nil { page = .test; await test.rehearse() }
            }
            #endif
            .onChange(of: scene) { _, now in
                if now == .background { test.leftScreen(); if !assistant.busy { Task { await assistant.link.lookAway() } } }
                if now == .active { warm(); if !testing { voice.resume() } }
            }
            .onChange(of: page) { warm() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
                // iOS waits a few seconds at most for this.
                let done = DispatchSemaphore(value: 0), driver = assistant.link.ready
                Task.detached { await driver?.close(); done.signal() }
                _ = done.wait(timeout: .now() + 2)
            }
        }
    }
    private var testing: Bool {
        #if DEBUG
        Rehearsal.wanted
        #else
        false
        #endif
    }
    /// Connects while the request is still being typed.
    private func warm() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["ENCORE_EAR"] != nil { return }   // The microphone is measured before anything connects.
        #endif
        if page == .ask, !assistant.busy { assistant.link.warm() }
    }

    /// Pairing, installing and the tap test share one screen, which opens its own connection.
    private func setUp(_ install: Bool) {
        assistant.reset()
        Task {
            await assistant.link.close()
            page = .test
            if install { test.offerInstall() }
        }
    }
}
