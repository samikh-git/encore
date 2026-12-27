import SwiftUI

enum Choice {
    static let model = "encore.model", privately = "encore.privateProviders", fast = "encore.fastLane"
    /// What the Mac sent. The key replaces an earlier one only once OpenRouter has accepted it.
    static func keep(_ parcel: KeyTransfer.Parcel) async throws {
        try await OpenRouter.check(parcel.key)
        guard OpenRouter.vault.save(Data(parcel.key.utf8)) else { throw FlightFault.internalProblem }
        UserDefaults.standard.set(parcel.model == OpenRouter.usualModel ? "" : parcel.model, forKey: model)
        UserDefaults.standard.set(parcel.privately, forKey: privately)
    }
    /// Nil without a key.
    static func mind() -> Mind? {
        guard let key = OpenRouter.vault.read().map({ String(decoding: $0, as: UTF8.self) }) else { return nil }
        let saved = UserDefaults.standard.string(forKey: model) ?? ""
        return OpenRouter(key: key, model: saved.isEmpty ? OpenRouter.usualModel : saved, privately: UserDefaults.standard.bool(forKey: privately), fast: UserDefaults.standard.bool(forKey: fast))
    }
}

/// The AI key first, because nothing works without it. The rest appears once there is one.
struct SettingsScreen: View {
    let testTap: () -> Void
    let memory: () -> Void
    @ObservedObject var names: NameBook
    let talkBack: () -> Void
    let close: () -> Void
    @State private var saved = OpenRouter.vault.present
    @State private var key = ""
    @State private var checking = false
    @State private var problem: String?
    @State private var scanning = false
    @AppStorage(Choice.model) private var model = ""
    @AppStorage(Choice.fast) private var fast = false
    @AppStorage(Choice.privately) private var privately = false
    @AppStorage(NameBook.typed) private var typed = ""
    @AppStorage(NameBook.people) private var people = false

    private enum Part { case all, ai, names }
    @State private var part: Part = {
        #if DEBUG
        ["ai": Part.ai, "names": .names][ProcessInfo.processInfo.environment["ENCORE_PART"] ?? ""] ?? .all
        #else
        .all
        #endif
    }()
    @State private var removing = false
    @AppStorage(Speaker.on) private var speaks = false
    @AppStorage(Learner.setting) private var learns = true
    @AppStorage(Record.setting) private var keepsRuns = false

    var body: some View {
        Group {
            if !saved { connect } else {
                switch part {
                case .all: options
                case .ai: ai
                case .names: naming
                }
            }
        }
        .fullScreenCover(isPresented: $scanning) { KeyFromMac { let first = !saved; saved = true; if first { close() } } }
    }

    // MARK: The key

    private var connect: some View {
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            RepeatMark().fill(Ink.text).frame(width: 24, height: 28).accessibilityHidden(true)
            Text("Connect the AI").font(.title).padding(.top, 28).accessibilityAddTraits(.isHeader)
            Text("Encore uses your own OpenRouter account. If Encore on your Mac has your key, get it from there. Or copy it at OpenRouter and paste it here.")
                .font(.lead).padding(.top, 8).padding(.bottom, 20)
            fact("Leaves this iPhone", "While Encore works, pictures of your screen go to OpenRouter and the AI company behind the model. With Talk on, the words it hears go to DeepSeek through OpenRouter too.")
            fact("Stays here", "Your key, in this iPhone’s Keychain. Password apps are never pictured.")
            Rule()
            SecureField("OpenRouter key", text: $key).font(.lead).textContentType(.none).autocorrectionDisabled().textInputAutocapitalization(.never)
                .padding(.vertical, 16)
            Rule()
            if let problem { Text(problem).font(.leadBold).padding(.top, 12) }
            VStack(alignment: .leading, spacing: 8) {
                if key.isEmpty {
                    Button("Get key from Mac") { scanning = true }.buttonStyle(MainButton())
                    PasteButton(payloadType: String.self) { found in if let first = found.first { Task { @MainActor in key = first; save() } } }
                        .labelStyle(.titleOnly).buttonBorderShape(.roundedRectangle(radius: 0)).controlSize(.extraLarge).tint(Ink.text)
                } else {
                    Button(checking ? "Checking" : "Connect", action: save).buttonStyle(MainButton()).disabled(checking)
                }
                Link("Get a key at openrouter.ai", destination: URL(string: "https://openrouter.ai/settings/keys")!)
                    .font(.small).underline().frame(minHeight: 44)
            }
            .padding(.top, 20)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(Ink.text)
        .padding(EdgeInsets(top: 20, leading: 24, bottom: 16, trailing: 24))
        .background(Ink.paper.ignoresSafeArea())
    }
    private func fact(_ name: String, _ words: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Rule().padding(.bottom, 8)
            Text(name).font(.small).foregroundStyle(Ink.quiet)
            Text(words).font(.small).padding(.bottom, 12)
        }
        .accessibilityElement(children: .combine)
    }
    private func save() {
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !checking, !clean.isEmpty else { return }
        checking = true
        problem = nil
        Task {
            defer { checking = false }
            do {
                try await OpenRouter.check(clean)
                guard OpenRouter.vault.save(Data(clean.utf8)) else { problem = "iOS didn’t save the key. Unlock your iPhone and try again."; return }
                key = ""
                saved = true
                close()
            } catch { problem = (error as? MindProblem)?.message ?? "That didn’t work. Try again."; key = "" }
        }
    }

    // MARK: The rest

    private var options: some View {
        SettingPage(title: "Settings", close: close) {
            SettingRow("AI", shortModel) { part = .ai }
            SettingRow("Talk back", speaks ? "On" : "Off", action: talkBack)
            SettingRow("Names", nameCount) { part = .names }
            SettingRow("Memory", learns ? "On" : "Off", action: memory)
            SettingRow("Connection", "Test", action: testTap)
            SettingToggle("Keep runs", $keepsRuns, info: "For Raindrop Workshop on your Mac: your last 100 requests with each step, what it tapped and how long it took. No screenshots. They stay on this iPhone until your Mac fetches them. Turning this off deletes them here.")
                .onChange(of: keepsRuns) { if !keepsRuns { Record.erase() } }
        }
    }
    /// Without the company and the date.
    private var shortModel: String {
        let id = model.isEmpty ? OpenRouter.usualModel : model
        return (id.split(separator: "/").last.map(String.init) ?? id).replacingOccurrences(of: #"-\d{4,}$"#, with: "", options: .regularExpression)
    }
    private var nameCount: String {
        let count = Names.list(typed).count
        return people ? (count == 0 ? "Contacts" : "Contacts and \(count)") : count == 0 ? "None" : "\(count)"
    }
    private var ai: some View {
        SettingPage(title: "AI", close: { part = .all }) {
            HStack(spacing: 16) {
                Text("Model").font(.leadBold)
                TextField(OpenRouter.usualModel, text: $model).font(.lead).foregroundStyle(Ink.quiet).multilineTextAlignment(.trailing)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            .frame(minHeight: 56)
            Rule()
            if !model.isEmpty { SettingToggle("Fast lane", $fast, info: "Answers come sooner and usually cost twice as much. Not every model has one.") }
            SettingToggle("Private providers only", $privately, info: "Uses only companies that say they neither keep nor train on what they get. Some models may not work.")
            SettingRow("Get key from Mac") { scanning = true }
            SettingRow("Remove key") { removing = true }
                .confirmationDialog("Remove the AI key from this iPhone?", isPresented: $removing, titleVisibility: .visible) {
                    Button("Remove key", role: .destructive) { OpenRouter.vault.remove(); part = .all; saved = false }
                }
        }
    }
    private var naming: some View {
        SettingPage(title: "Names", close: { part = .all }) {
            SettingToggle("Use contacts", $people, info: "Helps Encore understand who you mean when you talk. Your contacts stay on this iPhone. Only names that sound like what you said go to the AI.")
                .onChange(of: people) { Task { await names.usePeople(people) } }
            if names.refused { Text("Allow contacts in Settings › Apps › Encore.").font(.leadBold).padding(.vertical, 12) }
            TextField("Other names, separated by commas", text: $typed, axis: .vertical).font(.lead).autocorrectionDisabled().padding(.vertical, 16)
            Rule()
        }
    }
}
