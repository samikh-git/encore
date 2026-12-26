// Modified by the Encore project (2026-12-25): Live mode starts off; shows memory, steps and times.
import AppKit
import ApplicationServices
import AVFoundation
import Combine
import CoreGraphics
import Foundation
import MiniSkydiveKit
import SwiftUI

/// Central `@MainActor` state store driving the Floating Bar, Menu Bar, Settings, History,
/// OverlayController, BrainLauncher, and SkydiveSessionClient.
@MainActor
final class MiniSkydiveViewModel: ObservableObject {
    private let defaults = UserDefaults.standard
    let llmKeyAccount = "vision_llm_api_key"
    private let asrKeyAccount = "remote_asr_api_key"

    let brainLauncher = BrainLauncher()
    let session: SkydiveSessionClient
    let overlay = OverlayController()
    let hotkeys = GlobalHotkeyMonitor()

    // Connection & live runtime state
    @Published var connection: ConnectionStatus = .offline
    @Published var connectionNote: String? = nil
    @Published var phase: AgentPhase = .idle
    @Published var phaseLabel: String = "Listening"
    @Published var phaseDetail: String? = nil
    /// "Send the message to Mom. Stop or Esc cancels."
    @Published var safetyNotice = ""
    // Off until you turn it on: Live sends your screen to the model provider continuously.
    @Published var liveEnabled: Bool = false
    @Published var isSpeaking: Bool = false
    @Published var micLevel: Float = 0
    @Published var draftText: String = ""
    @Published var bubble: LiveBubble? = nil
    @Published var tasks: [TaskRecord] = []
    @Published var activeTask: TaskRecord? = nil
    /// The task that just ended, shown for a moment above the bar.
    @Published var endedTask: TaskRecord? = nil
    @Published var memory = AgentMemory()
    /// Whether spoken words can be turned into text: ready, missing, downloading or failed.
    @Published var speech = "ready"
    @Published var speechPercent = 0

    // Persisted configuration
    @Published var brainWSURL: String {
        didSet { defaults.set(brainWSURL, forKey: "ms.brainWSURL") }
    }
    @Published var driveMode: Bool {
        didSet {
            defaults.set(driveMode, forKey: "ms.driveMode")
            session.setDriveMode(driveMode)
            refreshPermissions()
        }
    }
    @Published var letModelSeeOwnWindow: Bool {
        didSet {
            defaults.set(letModelSeeOwnWindow, forKey: "ms.seeOwnWindow")
            session.setIncludeOwnWindows(letModelSeeOwnWindow)
            overlay.setVisibleToCapture(letModelSeeOwnWindow)
        }
    }
    @Published var routeRepliesToCaptions: Bool {
        didSet {
            defaults.set(routeRepliesToCaptions, forKey: "ms.routeCaptions")
            overlay.model.routeRepliesToCaptions = routeRepliesToCaptions
        }
    }
    @Published var virtualCursorEnabled: Bool {
        didSet {
            defaults.set(virtualCursorEnabled, forKey: "ms.virtualCursor")
            overlay.virtualCursorEnabled = virtualCursorEnabled
            if !virtualCursorEnabled {
                overlay.hideVirtualCursor()
            }
        }
    }

    // Privacy
    @Published private(set) var privateLists: [PrivateKind: PrivateList]
    @Published private(set) var privateProviders: Bool
    @Published private(set) var privacyProblem: String?
    @Published private var toldAboutProviders: Bool

    /// Said once: OpenRouter's usual companies may keep or train on what they get.
    var shouldTellAboutProviders: Bool { ModelForm.isOpenRouter(modelForm.saved) && !privateProviders && !toldAboutProviders }

    func dismissProviderNotice() {
        toldAboutProviders = true
        defaults.set(true, forKey: "ms.toldAboutProviders")
    }

    func setPrivateProviders(_ on: Bool) {
        privacyProblem = nil
        Task {
            guard await SkydiveSessionClient.tellAgent(wsURL: parsedWSURL, "v1/config", method: "POST",
                                                       ["llm": ["private_providers": on]]) else {
                privacyProblem = "Not changed. Encore’s agent didn’t answer. Try again."
                return
            }
            privateProviders = on
            defaults.set(on, forKey: "ms.privateProviders")
            dismissProviderNotice()
        }
    }

    /// Everything on a list has a switch. Only what is on goes to the capture and the agent.
    func setPrivate(_ kind: PrivateKind, _ name: String, _ on: Bool) {
        change(kind) { list in
            list.on.removeAll { $0 == name }
            list.off.removeAll { $0 == name }
            if on { list.on.append(name) } else { list.off.append(name) }
        }
    }

    func removePrivate(_ kind: PrivateKind, _ name: String) {
        change(kind) { list in
            list.on.removeAll { $0 == name }
            list.off.removeAll { $0 == name }
        }
    }

    /// False if this isn't the address of a website.
    func addPrivateSite(_ typed: String) -> Bool {
        guard let site = PrivateSites.clean(typed) else { return false }
        setPrivate(.sites, site, true)
        return true
    }

    private func change(_ kind: PrivateKind, _ edit: (inout PrivateList) -> Void) {
        let before = privateLists[kind]!
        var list = before
        edit(&list)
        privateLists[kind] = list
        defaults.set(list.on, forKey: kind.key)
        defaults.set(list.off, forKey: kind.key + "Off")
        privacyProblem = nil
        let more = !Set(list.on).isSubset(of: before.on)
        Task {
            await applyPrivacy()
            guard more, connection == .connected else { return }
            // Pictures from before may still show it.
            if !(await SkydiveSessionClient.tellAgent(wsURL: parsedWSURL, "v1/pictures", method: "DELETE")) {
                privacyProblem = "It is private from now on, but recent screenshots could not be deleted. They go within an hour."
            }
        }
    }

    private func applyPrivacy() async {
        await session.screenCapture.setPrivate(apps: privateLists[.apps]!.on, sites: privateLists[.sites]!.on)
    }

    // Pick mode. Off until you turn it on; then the shortcut, the panel and the suggestions exist.
    @Published var pickMode: Bool {
        didSet {
            defaults.set(pickMode, forKey: "ms.pickMode")
            hotkeys.setPickShortcut(pickMode)
            if !pickMode { closePick() }
            session.setPickMode(pickMode)
            if pickMode { session.requestPickReport() }
        }
    }
    @Published private(set) var pickOpen = false
    @Published private(set) var pickScreen: PickScreen?
    /// What Encore is working out, while no pick is possible.
    @Published private(set) var pickBusy: String?
    @Published private(set) var pickReport = ""
    var onPickPanel: ((Bool) -> Void)?
    let eyes = EyeControl()

    // Vision LLM / Realtime API + ASR API config
    @Published var llmDialect: String = "deepseek" // "deepseek" (HTTP VLM) | "openai_realtime"
    @Published var llmBaseURL: String = ""
    @Published var llmModel: String = ""
    @Published var llmTokenInput: String = ""
    /// What the agent uses now, and what was typed for the other connections.
    @Published private(set) var modelForm = ModelForm(saved: ModelChoice(connection: "deepseek", address: "", model: ""))
    @Published var hasSavedLLMToken: Bool = false

    @Published var asrMode: String = "local" // "local" | "http"
    @Published var asrEndpoint: String = "https://api.siliconflow.cn/v1/audio/transcriptions"
    @Published var asrModel: String = "FunAudioLLM/SenseVoiceSmall"
    @Published var asrTokenInput: String = ""
    @Published var hasSavedASRToken: Bool = false

    @Published var configBanner: String? = nil
    @Published var isSavingConfig: Bool = false

    // Multi-device target (macOS Desktop vs Android Phone via ADB)
    @Published var deviceTarget: String = "auto"
    @Published var adbSerial: String = ""
    @Published var adbDevices: [String] = []

    // macOS Permissions snapshot
    @Published var hasScreenPermission: Bool = false
    @Published var hasAccessibilityPermission: Bool = false
    @Published var hasMicPermission: Bool = false
    @Published var micAuthStatus: AVAuthorizationStatus = .notDetermined
    @Published var screenCaptureBlocked: Bool = false
    @Published var micCaptureBlocked: Bool = false
    @Published var micSilentWarning: Bool = false
    @Published var accessibilityBlocked: Bool = false
    @Published var permissionBannerDismissed: Bool = false

    private var bubbleDismissWork: DispatchWorkItem?
    private var endedTaskWork: DispatchWorkItem?
    private var permissionTimer: Timer?
    private var lastScreenRetryAt: Date = .distantPast
    private var cancellables = Set<AnyCancellable>()
    var onToggleBarRequested: (() -> Void)?
    /// Runs before a request is sent, so keys and clicks reach the app you were using.
    var onWillRunTask: (() -> Void)?

    init() {
        let savedWS = defaults.string(forKey: "ms.brainWSURL") ?? MiniSkydiveConstants.defaultBrainWSURL
        self.brainWSURL = savedWS
        self.driveMode = defaults.object(forKey: "ms.driveMode") == nil ? true : defaults.bool(forKey: "ms.driveMode")
        self.letModelSeeOwnWindow = defaults.bool(forKey: "ms.seeOwnWindow")
        self.routeRepliesToCaptions = defaults.bool(forKey: "ms.routeCaptions")
        self.virtualCursorEnabled = defaults.object(forKey: "ms.virtualCursor") == nil ? true : defaults.bool(forKey: "ms.virtualCursor")
        self.pickMode = defaults.bool(forKey: "ms.pickMode")
        self.privateLists = Dictionary(uniqueKeysWithValues: PrivateKind.allCases.map { [defaults] kind in
            (kind, PrivateList(on: defaults.stringArray(forKey: kind.key) ?? kind.usual, off: defaults.stringArray(forKey: kind.key + "Off") ?? []))
        })
        self.privateProviders = defaults.bool(forKey: "ms.privateProviders")
        self.toldAboutProviders = defaults.bool(forKey: "ms.toldAboutProviders")
        self.llmDialect = defaults.string(forKey: "ms.saved.llmDialect") ?? "deepseek"
        self.llmBaseURL = defaults.string(forKey: "ms.saved.llmBaseURL") ?? ""
        self.llmModel = defaults.string(forKey: "ms.saved.llmModel") ?? ""
        self.asrMode = defaults.string(forKey: "ms.saved.asrMode") ?? "local"
        self.asrEndpoint = defaults.string(forKey: "ms.saved.asrEndpoint") ?? "https://api.siliconflow.cn/v1/audio/transcriptions"
        self.asrModel = defaults.string(forKey: "ms.saved.asrModel") ?? "FunAudioLLM/SenseVoiceSmall"
        self.hasSavedLLMToken = KeychainStore.load(account: llmKeyAccount) != nil
        self.hasSavedASRToken = KeychainStore.load(account: asrKeyAccount) != nil

        let url = URL(string: savedWS) ?? URL(string: MiniSkydiveConstants.defaultBrainWSURL)!
        self.session = SkydiveSessionClient(wsURL: url)
        self.session.delegate = self

        overlay.model.routeRepliesToCaptions = routeRepliesToCaptions
        overlay.virtualCursorEnabled = virtualCursorEnabled
        overlay.model.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification))
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.pollPermissionsAndRecover()
                }
            }
            .store(in: &cancellables)

        wireHotkeys()
        refreshPermissions()
    }

    /// The addresses the saved keys belong to.
    private var appliedASREndpoint = ""

    var parsedWSURL: URL {
        URL(string: brainWSURL.trimmingCharacters(in: .whitespacesAndNewlines))
            ?? URL(string: MiniSkydiveConstants.defaultBrainWSURL)!
    }

    func startApp() {
        overlay.install()
        overlay.setVisibleToCapture(letModelSeeOwnWindow)
        hotkeys.start()
        hotkeys.setPickShortcut(pickMode)
        refreshPermissions()
        proactivelyRequestMicIfNeeded()
        proactivelyRequestAccessibilityIfNeeded()
        startPermissionWatchdog()
        bootAndConnect()
    }

    private func proactivelyRequestAccessibilityIfNeeded() {
        guard driveMode, !AXIsProcessTrusted(), !defaults.bool(forKey: "ms.promptedAccessibilityOnce") else { return }
        defaults.set(true, forKey: "ms.promptedAccessibilityOnce")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, self.driveMode, !AXIsProcessTrusted() else { return }
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            self.refreshPermissions()
        }
    }

    /// On fresh macOS installs, proactively activate and trigger the native
    /// Microphone TCC prompt immediately instead of waiting for backend WebSocket handshake.
    private func proactivelyRequestMicIfNeeded() {
        guard liveEnabled, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else {
                self.refreshPermissions()
                return
            }
            NSApp.activate(ignoringOtherApps: true)
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.refreshPermissions()
                    if granted && self.liveEnabled && self.connection == .connected && !self.session.micCapture.isRunning {
                        self.session.micCapture.start()
                    }
                }
            }
        }
    }

    func shutdown() {
        permissionTimer?.invalidate()
        permissionTimer = nil
        hotkeys.stop()
        session.disconnect()
        brainLauncher.stopIfOwned()
    }

    func bootAndConnect() {
        let wsURL = parsedWSURL
        session.updateEndpoint(wsURL)
        connection = .connecting
        connectionNote = "Starting Encore"

        var env: [String: String] = [:]
        var keys: [String: String] = [:]
        if let savedDialect = defaults.string(forKey: "ms.saved.llmDialect"), !savedDialect.isEmpty {
            env["SKYDIVE_DS_DIALECT"] = savedDialect
        }
        if let savedURL = defaults.string(forKey: "ms.saved.llmBaseURL"), !savedURL.isEmpty {
            env["SKYDIVE_API_BASE_URL"] = savedURL
        }
        if let savedModel = defaults.string(forKey: "ms.saved.llmModel"), !savedModel.isEmpty {
            env["SKYDIVE_MODEL"] = savedModel
        }
        if let savedASRMode = defaults.string(forKey: "ms.saved.asrMode"), !savedASRMode.isEmpty {
            env["SKYDIVE_ASR_MODE"] = savedASRMode
        }
        if let savedASREndpoint = defaults.string(forKey: "ms.saved.asrEndpoint"), !savedASREndpoint.isEmpty {
            env["SKYDIVE_ASR_URL"] = savedASREndpoint
        }
        if let savedASRModel = defaults.string(forKey: "ms.saved.asrModel"), !savedASRModel.isEmpty {
            env["SKYDIVE_ASR_MODEL"] = savedASRModel
        }
        env["ENCORE_PRIVATE_PROVIDERS"] = privateProviders ? "1" : "0"
        if let llmTok = KeychainStore.load(account: llmKeyAccount) {
            let cleanTok = Self.sanitizeASCIIIdentifier(llmTok)
            if !cleanTok.isEmpty {
                keys["SKYDIVE_API_TOKEN"] = cleanTok
            }
        }
        if let asrTok = KeychainStore.load(account: asrKeyAccount) {
            let cleanAsrTok = Self.sanitizeASCIIIdentifier(asrTok)
            if !cleanAsrTok.isEmpty {
                keys["SKYDIVE_ASR_TOKEN"] = cleanAsrTok
            }
        }

        Task {
            let outcome = await brainLauncher.ensureRunning(
                wsURL: wsURL,
                extraEnv: env,
                keys: keys,
                onProgress: { [weak self] msg in
                    Task { @MainActor [weak self] in self?.connectionNote = msg }
                }
            )
            switch outcome {
            case .alreadyRunning, .started:
                self.connectionNote = nil
                await self.syncConfigFromBackend()
                await self.applyPrivacy()
                self.session.connect(
                    liveOn: self.liveEnabled,
                    driveMode: self.driveMode,
                    includeOwnWindows: self.letModelSeeOwnWindow
                )
            case .failed(let msg):
                self.connection = .unreachable
                self.connectionNote = msg
            }
        }
    }

    func syncConfigFromBackend() async {
        Task { await syncDeviceFromBackend(scanADB: false) }
        guard let cfg = await SkydiveSessionClient.fetchRuntimeConfig(wsURL: parsedWSURL) else { return }
        llmDialect = cfg.llmDialect
        llmBaseURL = cfg.llmBaseURL
        modelForm = ModelForm(saved: ModelChoice(connection: cfg.llmDialect, address: cfg.llmBaseURL, model: cfg.llmModel))
        appliedASREndpoint = cfg.asrEndpoint
        llmModel = cfg.llmModel
        hasSavedLLMToken = cfg.llmHasToken || (KeychainStore.load(account: llmKeyAccount) != nil)
        virtualCursorEnabled = cfg.virtualCursor
        asrMode = cfg.asrMode
        asrEndpoint = cfg.asrEndpoint
        asrModel = cfg.asrModel
        hasSavedASRToken = cfg.asrHasToken || (KeychainStore.load(account: asrKeyAccount) != nil)
        session.screenCapture.updateCaptureQuality(maxEdge: cfg.captureMaxEdge, jpegQuality: cfg.captureJpegQuality)
    }

    var agentURL: URL { parsedWSURL }

    private var backendHTTPBase: URL {
        var comps = URLComponents(url: parsedWSURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        comps.scheme = (comps.scheme == "wss") ? "https" : "http"
        comps.path = ""
        comps.query = nil
        return comps.url ?? URL(string: "http://127.0.0.1:8790")!
    }

    func syncDeviceFromBackend(scanADB: Bool = false) async {
        var comps = URLComponents(url: backendHTTPBase.appendingPathComponent("v1/device"), resolvingAgainstBaseURL: false)
        if scanADB {
            comps?.queryItems = [URLQueryItem(name: "scan_adb", value: "1")]
        }
        guard let url = comps?.url,
              let (data, resp) = try? await URLSession.shared.data(for: AgentAccess.request(url)),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let rawTarget = (obj["configured_target"] as? String) ?? "auto"
        self.deviceTarget = (rawTarget == "android") ? "android" : "auto"
        self.adbSerial = (obj["adb_serial"] as? String) ?? ""
        if let devs = obj["adb_devices"] as? [[String: Any]] {
            self.adbDevices = devs.compactMap { $0["serial"] as? String }
        }
    }

    func applyDeviceTarget(target: String? = nil, serial: String? = nil) {
        let chosenTarget = target ?? deviceTarget
        let chosenSerial = serial ?? adbSerial
        deviceTarget = chosenTarget
        adbSerial = chosenSerial
        let url = backendHTTPBase.appendingPathComponent("v1/device")
        Task {
            var req = AgentAccess.request(url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: [String: Any] = ["device_target": chosenTarget, "adb_serial": chosenSerial]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            _ = try? await URLSession.shared.data(for: req)
            await syncDeviceFromBackend(scanADB: chosenTarget == "android")
        }
    }

    func openPhoneConsole() {
        // The browser gets a link that works once, for a minute, instead of the secret.
        let base = backendHTTPBase
        Task {
            var req = AgentAccess.request(base.appendingPathComponent("v1/console-code"))
            req.httpMethod = "POST"
            guard let (data, _) = try? await URLSession.shared.data(for: req),
                  let code = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["code"] as? String,
                  var link = URLComponents(url: base.appendingPathComponent("console/open"), resolvingAgainstBaseURL: false) else { return }
            link.queryItems = [URLQueryItem(name: "code", value: code)]
            if let url = link.url { NSWorkspace.shared.open(url) }
        }
    }

    private static func sanitizeASCIIIdentifier(_ raw: String) -> String {
        let dashChars: Set<Character> = ["\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2015}", "\u{2212}", "\u{FE58}", "\u{FE63}", "\u{FF0D}"]
        var normalized = String(raw.map { dashChars.contains($0) ? "-" : $0 })
        normalized = normalized.replacingOccurrences(of: "：", with: ":").replacingOccurrences(of: "／", with: "/")
        // Strip whitespace, zero-width chars, and stray macOS Option-key characters (e.g. Option+S -> 'ß' \xdf)
        let scalars = normalized.unicodeScalars.filter { $0.value >= 0x21 && $0.value <= 0x7E }
        return String(String.UnicodeScalarView(scalars))
    }

    func pickConnection(_ connection: String) {
        guard connection != llmDialect else { return }
        let next = modelForm.pick(connection, leaving: ModelChoice(connection: llmDialect, address: llmBaseURL, model: llmModel))
        llmDialect = next.connection
        llmBaseURL = next.address
        llmModel = next.model
        llmTokenInput = "" // a key typed for one service must not go to another
        configBanner = nil
    }

    func applyConfig(clearLLMToken: Bool = false, clearASRToken: Bool = false) {
        llmBaseURL = Self.sanitizeASCIIIdentifier(llmBaseURL)
        llmModel = Self.sanitizeASCIIIdentifier(llmModel)
        asrEndpoint = Self.sanitizeASCIIIdentifier(asrEndpoint)
        asrModel = Self.sanitizeASCIIIdentifier(asrModel)
        let newLLMTok = Self.sanitizeASCIIIdentifier(llmTokenInput)
        let newASRTok = Self.sanitizeASCIIIdentifier(asrTokenInput)

        // A key belongs to the address it was entered for, so it is never sent to a new one.
        if llmBaseURL.isEmpty { llmBaseURL = ModelForm.usualAddress(llmDialect) }
        if llmModel.isEmpty, !clearLLMToken {
            configBanner = llmDialect == "chatgpt" ? "Not saved. Sign in to ChatGPT first." : "Not saved. Enter a model first."
            return
        }
        let oldASR = defaults.string(forKey: "ms.saved.asrEndpoint") ?? appliedASREndpoint
        if hasSavedLLMToken, !clearLLMToken, newLLMTok.isEmpty, !modelForm.keyFits(llmBaseURL) {
            configBanner = "Not saved. This is a new address, so enter its API key too."
            return
        }
        if hasSavedASRToken, !clearASRToken, newASRTok.isEmpty, asrMode != "local", !ModelForm.sameServer(oldASR, asrEndpoint) {
            configBanner = "Not saved. This is a new speech address, so enter its API key too."
            return
        }

        if clearLLMToken {
            KeychainStore.delete(account: llmKeyAccount)
            llmTokenInput = ""
            hasSavedLLMToken = false
        } else if !newLLMTok.isEmpty {
            KeychainStore.save(account: llmKeyAccount, secret: newLLMTok)
            llmTokenInput = ""
            hasSavedLLMToken = true
        }

        if clearASRToken {
            KeychainStore.delete(account: asrKeyAccount)
            asrTokenInput = ""
            hasSavedASRToken = false
        } else if !newASRTok.isEmpty {
            KeychainStore.save(account: asrKeyAccount, secret: newASRTok)
            asrTokenInput = ""
            hasSavedASRToken = true
        }

        isSavingConfig = true
        configBanner = nil

        let effectiveLLMTok: String? = clearLLMToken ? nil : (newLLMTok.isEmpty ? nil : newLLMTok)
        let effectiveASRTok: String? = clearASRToken ? nil : (newASRTok.isEmpty ? nil : newASRTok)

        Task {
            let result = await SkydiveSessionClient.postRuntimeConfig(
                wsURL: parsedWSURL,
                llmDialect: llmDialect,
                llmBaseURL: llmBaseURL,
                llmModel: llmModel,
                llmToken: effectiveLLMTok,
                clearLLMToken: clearLLMToken,
                virtualCursor: virtualCursorEnabled,
                asrMode: asrMode,
                asrEndpoint: asrEndpoint,
                asrModel: asrModel,
                asrToken: effectiveASRTok,
                clearASRToken: clearASRToken
            )
            self.isSavingConfig = false
            switch result {
            case .success(let updated):
                self.llmDialect = updated.llmDialect
                self.llmBaseURL = updated.llmBaseURL
                self.llmModel = updated.llmModel
                self.modelForm = ModelForm(saved: ModelChoice(connection: updated.llmDialect, address: updated.llmBaseURL, model: updated.llmModel))
                self.virtualCursorEnabled = updated.virtualCursor
                self.asrMode = updated.asrMode
                self.asrEndpoint = updated.asrEndpoint
                self.asrModel = updated.asrModel
                self.hasSavedLLMToken = updated.llmHasToken
                self.hasSavedASRToken = updated.asrHasToken
                self.defaults.set(updated.llmDialect, forKey: "ms.saved.llmDialect")
                self.defaults.set(updated.llmBaseURL, forKey: "ms.saved.llmBaseURL")
                self.defaults.set(updated.llmModel, forKey: "ms.saved.llmModel")
                self.defaults.set(updated.asrMode, forKey: "ms.saved.asrMode")
                self.defaults.set(updated.asrEndpoint, forKey: "ms.saved.asrEndpoint")
                self.defaults.set(updated.asrModel, forKey: "ms.saved.asrModel")
                self.configBanner = "Saved"
                self.refreshSpeech()
            case .failure(let err):
                self.configBanner = "Not saved. \(err.localizedDescription)"
            }
        }
    }

    func toggleLive() {
        setLive(!liveEnabled)
    }

    func setLive(_ enabled: Bool) {
        if enabled && !hasAccessToAct() { return }
        liveEnabled = enabled
        session.setLive(enabled)
        if !enabled {
            isSpeaking = false
            micLevel = 0
        }
    }

    func submitDraft() {
        let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, hasAccessToAct() else { return } // the request stays in the field
        draftText = ""
        onWillRunTask?()
        session.sendText(text)
    }

    // MARK: Pick mode

    func openPick() {
        guard pickMode else { return }
        guard !pickOpen else { return closePick() }  // the shortcut closes it too
        guard connection == .connected else { return NSSound.beep() }
        onWillRunTask?()  // suggestions are about the app you were using, not about Encore
        pickOpen = true
        pickScreen = nil
        pickBusy = "Looking at what you could ask"
        onPickPanel?(true)
        eyes.beginRound()
        session.openPick()
    }

    func pick(_ place: Int, by: String = "hand") {
        guard pickOpen, pickBusy == nil, let screen = pickScreen, screen.has(place) else { return }
        if screen.runs(place) {
            guard hasAccessToAct() else { return closePick() }  // the bar says which permission is missing
            eyes.picked(place, on: screen, byEye: by == "eyes")
            hidePick()
            onWillRunTask?()
        } else {
            eyes.picked(place, on: screen, byEye: by == "eyes")
            pickBusy = screen.title  // until the next screen, so a second press does nothing
            eyes.show(nil)
        }
        session.choosePick(place, screen: screen.id, by: by)
    }

    func closePick() {
        guard pickOpen else { return }
        hidePick()
        session.closePick()
    }

    func refreshPickReport() { if pickMode { session.requestPickReport() } }

    private func hidePick() {
        pickOpen = false
        pickScreen = nil
        pickBusy = nil
        eyes.endRound()
        onPickPanel?(false)
    }

    func stopCurrentTask(scope: String = "user") {
        session.sendStop(scope: scope)
        if scope == "escape" {
            liveEnabled = false
            isSpeaking = false
        }
    }

    func dismissEndedTask() {
        endedTaskWork?.cancel()
        endedTask = nil
        dismissBubble()
    }

    func refreshMemory() { session.requestMemory() }

    func remember(_ text: String) { session.addToMemory(text) }

    func reviewEverything() {
        memory.busy = true
        session.reviewEverything()
    }

    /// Opens MEMORY.md in the Mac's text editor. It exists once there is a first note.
    func openMemoryFile() {
        let file = URL(fileURLWithPath: memory.path)
        let editor = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        NSWorkspace.shared.open([file], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    func refreshSpeech() { session.requestSpeechState() }

    func downloadSpeech() {
        speech = "downloading"
        speechPercent = 0
        session.downloadSpeechModel()
    }

    func forget(_ note: MemoryNote) { session.forget(note) }

    private func showEnded(_ task: TaskRecord) {
        endedTaskWork?.cancel()
        endedTask = task
        let work = DispatchWorkItem { [weak self] in
            if self?.endedTask?.id == task.id { self?.endedTask = nil }
        }
        endedTaskWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
    }

    func dismissBubble() {
        bubbleDismissWork?.cancel()
        bubble = nil
    }

    func rerunTask(_ task: TaskRecord) {
        guard hasAccessToAct() else { return }
        onWillRunTask?()
        session.sendTaskAction("task.activate", taskId: task.id)
    }

    func dismissTask(_ task: TaskRecord) {
        session.sendTaskAction("task.dismiss", taskId: task.id)
        if activeTask?.id == task.id {
            activeTask = nil
        }
    }

    func clearCompletedTasks() {
        tasks.removeAll { !$0.isActive }
    }

    func refreshPermissions() {
        hasScreenPermission = CGPreflightScreenCaptureAccess()
        hasAccessibilityPermission = AXIsProcessTrusted()
        micAuthStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        hasMicPermission = (micAuthStatus == .authorized)
        screenCaptureBlocked = !hasScreenPermission || session.screenCapture.permissionDenied
        micCaptureBlocked = liveEnabled && !hasMicPermission
        micSilentWarning = liveEnabled && hasMicPermission && session.micCapture.isDeliveringZeroSilence
        accessibilityBlocked = driveMode && !hasAccessibilityPermission
        if !screenCaptureBlocked && !micCaptureBlocked && !micSilentWarning && !accessibilityBlocked {
            permissionBannerDismissed = false
        }
    }

    /// Without Screen Recording macOS shows an app only the wallpaper, so a task could never finish.
    var missingAccess: Bool { deviceTarget != "android" && (screenCaptureBlocked || accessibilityBlocked) }

    /// Checked before anything starts. Brings the explanation back if it was put off.
    private func hasAccessToAct() -> Bool {
        refreshPermissions()
        if missingAccess { permissionBannerDismissed = false }
        return !missingAccess
    }

    func dismissPermissionBanner() {
        permissionBannerDismissed = true
    }

    func retryMicCapture() {
        session.micCapture.stop()
        if liveEnabled && hasMicPermission {
            session.micCapture.start()
        }
        refreshPermissions()
    }

    private func startPermissionWatchdog() {
        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollPermissionsAndRecover()
            }
        }
    }

    private func pollPermissionsAndRecover() {
        refreshPermissions()
        guard connection == .connected else { return }

        // Only auto-start ScreenCaptureKit when preflight says authorized AND it did not already fail with TCC -3801,
        // so macOS never repeatedly pops the system Screen Recording modal while the user is opening System Settings.
        if hasScreenPermission && !session.screenCapture.permissionDenied && !session.screenCapture.isCapturing &&
            Date().timeIntervalSince(lastScreenRetryAt) >= 4.0 {
            lastScreenRetryAt = Date()
            Task {
                await session.retryScreenCaptureIfNeeded()
                await MainActor.run { self.refreshPermissions() }
            }
        }
        if liveEnabled && hasMicPermission && !session.micCapture.isRunning && !session.micCapture.isRestarting {
            session.micCapture.start()
        }
    }

    func relaunchApp() {
        let bundlePath = Bundle.main.bundleURL.path
        shutdown()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "sleep 0.65 && /usr/bin/open -n \"$1\"", "--", bundlePath]
        try? proc.run()
        NSApp.terminate(nil)
    }

    func requestScreenPermission() {
        CGRequestScreenCaptureAccess()
        openPrivacyPane("Privacy_ScreenCapture")
    }

    func requestAccessibilityPermission() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        openPrivacyPane("Privacy_Accessibility")
    }

    func requestMicPermission() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .notDetermined:
            // Activate first so macOS presents the native TCC prompt cleanly without System Settings covering it.
            NSApp.activate(ignoringOtherApps: true)
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.refreshPermissions()
                    if granted && self.liveEnabled && self.connection == .connected {
                        self.session.micCapture.start()
                    } else if !granted {
                        self.openPrivacyPane("Privacy_Microphone")
                    }
                }
            }
        case .denied, .restricted:
            openPrivacyPane("Privacy_Microphone")
        case .authorized:
            retryMicCapture()
        @unknown default:
            openPrivacyPane("Privacy_Microphone")
        }
    }

    func openSoundInputSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func wireHotkeys() {
        hotkeys.onToggleVoiceMute = { [weak self] in
            Task { @MainActor [weak self] in self?.toggleLive() }
        }
        hotkeys.onToggleFloatingBar = { [weak self] in
            Task { @MainActor [weak self] in self?.onToggleBarRequested?() }
        }
        hotkeys.onToggleDrawMode = { [weak self] in
            Task { @MainActor [weak self] in self?.overlay.toggleDrawMode() }
        }
        eyes.onPick = { [weak self] in self?.pick($0, by: "eyes") }
        eyes.openPrivacy = { [weak self] in self?.openPrivacyPane("Privacy_Camera") }
        hotkeys.onOpenPick = { [weak self] in
            Task { @MainActor [weak self] in self?.openPick() }
        }
        hotkeys.onEscapePressed = { [weak self] isDouble in
            Task { @MainActor in
                guard let self else { return }
                if self.pickOpen {
                    self.closePick()
                    if !isDouble { return }
                }
                if self.overlay.handlesEscape && !isDouble {
                    self.overlay.clearInk()
                }
                if self.activeTask != nil || self.phase == .working || isDouble {
                    self.stopCurrentTask(scope: isDouble ? "escape" : "user")
                }
            }
        }
    }

    private func presentBubble(_ newBubble: LiveBubble, autoDismissAfter seconds: Double?) {
        bubbleDismissWork?.cancel()
        bubble = newBubble
        if let seconds {
            let work = DispatchWorkItem { [weak self] in
                if self?.bubble?.id == newBubble.id {
                    self?.bubble = nil
                }
            }
            bubbleDismissWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }
}

// MARK: - SkydiveSessionDelegate

extension MiniSkydiveViewModel: SkydiveSessionDelegate {
    nonisolated func sessionDidChangeConnection(_ status: ConnectionStatus, detail: String?) {
        Task { @MainActor in
            self.connection = status
            self.connectionNote = (status == .connected) ? nil : detail
            if status != .connected, self.pickOpen { self.hidePick() }
            if status == .connected {
                if self.pickMode { self.session.setPickMode(true) }
                self.session.requestMemory()
                self.session.requestSpeechState()
                await self.syncConfigFromBackend()
            }
        }
    }

    nonisolated func sessionDidReceivePick(_ event: PickEvent) {
        Task { @MainActor in
            switch event {
            case .busy(let text): if self.pickOpen { self.pickBusy = text; self.eyes.show(nil) }
            case .screen(let screen): if self.pickOpen { self.pickBusy = nil; self.pickScreen = screen; self.eyes.show(screen) }
            // "reopened" is about the round before this one.
            case .closed(let reason): if self.pickOpen, reason != "reopened", reason != "user" { self.hidePick() }
            case .report(let text): self.pickReport = text
            }
        }
    }

    nonisolated func sessionDidUpdateSafetyNotice(_ text: String) {
        Task { @MainActor in self.safetyNotice = text }
    }

    nonisolated func sessionDidUpdatePhase(_ phase: AgentPhase, label: String, detail: String?) {
        Task { @MainActor in
            self.phase = phase
            if phase != .working { self.safetyNotice = "" }
            self.phaseLabel = detail?.isEmpty == false ? detail! : label
            self.phaseDetail = detail
        }
    }

    nonisolated func sessionDidChangeLiveState(_ on: Bool, provider: String?) {
        Task { @MainActor in
            self.liveEnabled = on
            if !on {
                self.isSpeaking = false
                self.micLevel = 0
            }
        }
    }

    nonisolated func sessionDidUpdateVoiceActivity(speaking: Bool) {
        Task { @MainActor in
            self.isSpeaking = speaking
        }
    }

    nonisolated func sessionDidReceiveTranscript(_ text: String, final: Bool) {
        Task { @MainActor in
            let useCaption = self.routeRepliesToCaptions && text.count <= 140
            if useCaption {
                self.overlay.showCaption(text, ttlMs: final ? 4500 : nil, isTranscript: true)
            }
            self.presentBubble(
                LiveBubble(text: text, isTranscript: true, isFinal: final, usesScreenCaption: useCaption),
                autoDismissAfter: final ? 5.0 : nil
            )
        }
    }

    nonisolated func sessionDidReceiveReply(_ text: String) {
        Task { @MainActor in
            let useCaption = self.routeRepliesToCaptions && text.count <= 180
            if useCaption {
                self.overlay.showCaption(text, ttlMs: 8000, isTranscript: false)
            }
            self.presentBubble(
                LiveBubble(text: text, isTranscript: false, isFinal: true, usesScreenCaption: useCaption),
                autoDismissAfter: text.count > 160 ? nil : 12.0
            )
        }
    }

    nonisolated func sessionDidReceiveInk(_ instruction: InkDrawInstruction) {
        Task { @MainActor in
            self.overlay.applyInk(instruction)
        }
    }

    nonisolated func sessionDidUpdateSpeech(_ state: String, percent: Int) {
        Task { @MainActor in
            self.speech = state
            self.speechPercent = percent
        }
    }

    nonisolated func sessionDidUpdateMemory(_ memory: AgentMemory) {
        Task { @MainActor in self.memory = memory }
    }

    nonisolated func sessionDidUpdateTask(_ update: TaskRecord) {
        Task { @MainActor in
            var task = update
            if let idx = self.tasks.firstIndex(where: { $0.id == task.id }) {
                task.startedAt = self.tasks[idx].startedAt
                self.tasks[idx] = task
            } else {
                self.tasks.insert(task, at: 0)
                if self.tasks.count > 60 {
                    self.tasks.removeLast(self.tasks.count - 60)
                }
            }
            if task.isActive {
                self.activeTask = task
                self.endedTask = nil
            } else if self.activeTask?.id == task.id {
                self.activeTask = nil
                self.showEnded(task)
            } else if self.endedTask?.id == task.id {
                self.endedTask = task // "learned" arrives just after the task ends
            }
        }
    }

    nonisolated func sessionDidExecuteClick(atDisplayPoint point: CGPoint) {
        Task { @MainActor in
            self.overlay.showClickRipple(atDisplayPoint: point)
        }
    }

    nonisolated func sessionDidMoveVirtualCursor(atDisplayPoint point: CGPoint, verb: String) {
        Task { @MainActor in
            self.overlay.showVirtualCursor(atDisplayPoint: point, verb: verb)
        }
    }

    nonisolated func sessionDidUpdateMicLevel(_ level: Float) {
        Task { @MainActor in
            self.micLevel = level
        }
    }

    nonisolated func sessionDidReceiveError(code: String, message: String) {
        Task { @MainActor in
            self.refreshPermissions()
            if code == "screen" || code == "mic" {
                // Keep the compact permission strip visible rather than spamming transient toast bubbles
                return
            }
            let cleanMsg = message.trimmingCharacters(in: .whitespacesAndNewlines)
            self.presentBubble(
                LiveBubble(text: cleanMsg.isEmpty ? "Request failed" : cleanMsg, isTranscript: false, isFinal: true, usesScreenCaption: false),
                autoDismissAfter: 9.0
            )
        }
    }
}

/// What the user keeps out of Encore's sight, and what of it is switched off for now.
struct PrivateList: Equatable {
    var on: [String]
    var off: [String]
    var all: [String] { on + off }
}

enum PrivateKind: CaseIterable {
    case apps, sites
    var key: String { self == .apps ? PrivateApps.key : PrivateSites.key }
    var usual: [String] { self == .apps ? PrivateApps.usual : [] }
}
