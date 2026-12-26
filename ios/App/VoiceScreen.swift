import AVFoundation
import SwiftUI

/// Talk back: whether Encore speaks, how much, and with which voice.
struct VoiceScreen: View {
    @ObservedObject var voice: Voice
    @ObservedObject var speaker: Speaker
    let close: () -> Void
    @AppStorage(Speaker.on) private var on = false
    @AppStorage(Speaker.doneToo) private var doneToo = false
    @AppStorage(Speaker.cloud) private var cloud = false
    @AppStorage(Speaker.local) private var local = ""
    @AppStorage(Speaker.rate) private var rate = 1.0
    @AppStorage(Speaker.model) private var model = Speaker.usualModel
    @AppStorage(Speaker.voice) private var name = Speaker.usualVoice
    @AppStorage(Speaker.speed) private var speed = 1.0
    @AppStorage(Speaker.style) private var style = ""
    @AppStorage(Choice.privately) private var privately = false
    @State private var models = [VoiceModel]()
    @State private var trouble: String?
    private enum Pick: String, Identifiable { case model, voice, local; var id: String { rawValue } }
    @State private var picking: Pick?

    private var chosen: VoiceModel? { models.first { $0.id == model } }

    var body: some View {
        SettingPage(title: "Talk back", close: { speaker.stop(); close() }) {
            SettingToggle("Speak replies", $on, info: "While you talk with Encore, it reads questions, answers and problems aloud, in a sentence or two.")
            if on {
                SettingToggle("Say when it’s done", $doneToo)
                Picker("Voice", selection: $cloud) { Text("This iPhone").tag(false); Text("OpenRouter").tag(true) }
                    .pickerStyle(.segmented).padding(.vertical, 16)
                Rule()
                if cloud { stronger } else { own }
                SettingRow(speaker.speaking ? "Stop" : "Play a sample") { speaker.speaking ? speaker.stop() : speaker.sample { voice.active } }
                if let problem = speaker.problem { Text(problem).font(.leadBold).padding(.top, 12) }
            }
        }
        .task(id: cloud) { if cloud, models.isEmpty { await load() } }
        .sheet(item: $picking) { what in
            switch what {
            case .model: ChoiceList(title: "Model", rows: models.map { .init(id: $0.id, name: $0.name, more: $0.cost) }, chosen: model) { id in
                model = id
                if let new = chosen { name = new.voice(name); if let range = new.speeds { speed = min(max(speed, range.lowerBound), range.upperBound) } else { speed = 1 }; if !new.styled { style = "" } }
            }
            case .voice: ChoiceList(title: "Voice", rows: (chosen?.voices ?? []).map { .init(id: $0, name: VoiceModel.readable($0), more: "") }, chosen: name) { name = $0 }
            case .local: ChoiceList(title: "Voice", rows: Self.installed, chosen: local) { local = $0 }
            }
        }
    }

    @ViewBuilder private var own: some View {
        row("Voice", local.isEmpty ? "Automatic" : AVSpeechSynthesisVoice(identifier: local)?.name ?? "Automatic",
            info: "Nothing leaves this iPhone. Better voices are free from Apple: Settings › Accessibility › Read & Speak › Voices. Choose one marked Premium, then pick it here.") { picking = .local }
        pace($rate, 0.5...2)
    }
    @ViewBuilder private var stronger: some View {
        row("Model", chosen.map { $0.name.components(separatedBy: ": ").last ?? $0.name } ?? model,
            info: (chosen.map { "\($0.cost), charged to your OpenRouter account. " } ?? "Charged to your OpenRouter account. ")
                + "The words Encore says go to OpenRouter and the company behind the voice. If it doesn’t answer in 5 seconds, your iPhone’s own voice speaks."
                + (privately ? " Private providers only is on, so some voices may not work." : "")) { if models.isEmpty { Task { await load() } } else { picking = .model } }
        if let chosen {
            if chosen.voices.isEmpty { field("Voice ID, from the model’s page", $name) } else { row("Voice", VoiceModel.readable(name)) { picking = .voice } }
            if let range = chosen.speeds { pace($speed, range) }
            if chosen.styled { field("Style, such as calm and quick", $style) }
        }
        if let trouble { Text(trouble).font(.leadBold).padding(.vertical, 12) }
    }

    /// The information sits beside the button, not inside it.
    private func row(_ name: String, _ value: String, info: String? = nil, _ action: @escaping () -> Void) -> some View {
        SettingRow(name, value, action: action)
            .padding(.trailing, info == nil ? 0 : 44)
            .overlay(alignment: .trailing) { if let info { Info(info).offset(x: 10) } }
            .overlay(alignment: .bottom) { Rule() }
    }
    private func pace(_ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Text("Speed").font(.leadBold)
                Slider(value: value, in: range, step: 0.1) { Text("Speed") }.tint(Ink.text)
                Text("\(value.wrappedValue, format: .number.precision(.fractionLength(1)))×").font(.lead).monospacedDigit().foregroundStyle(Ink.quiet)
            }
            .frame(minHeight: 56)
            Rule()
        }
    }
    private func field(_ name: String, _ text: Binding<String>) -> some View {
        VStack(spacing: 0) {
            TextField(name, text: text).font(.lead).autocorrectionDisabled().textInputAutocapitalization(.never).frame(minHeight: 56)
            Rule()
        }
    }
    private func load() async {
        trouble = nil
        do { models = try await OpenRouter.voiceModels() } catch { trouble = "The list of voices didn’t load. Tap Model to try again." }
    }
    /// The owner's languages first, and in each the best voices first.
    private static var installed: [ChoiceList.Row] {
        let mine = Locale.preferredLanguages.map { String($0.prefix(2)) }
        func place(_ v: AVSpeechSynthesisVoice) -> Int { mine.firstIndex(of: String(v.language.prefix(2))) ?? 99 }
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { (place($0), -$0.quality.rawValue, $0.language, $0.name) < (place($1), -$1.quality.rawValue, $1.language, $1.name) }
        return [.init(id: "", name: "Automatic", more: "")] + voices.map {
            let grade = $0.quality == .premium ? "Premium · " : $0.quality == .enhanced ? "Enhanced · " : ""
            return .init(id: $0.identifier, name: $0.name, more: grade + (Locale.current.localizedString(forIdentifier: $0.language) ?? $0.language))
        }
    }
}

/// A long list with search.
struct ChoiceList: View {
    struct Row: Identifiable { let id: String, name: String, more: String }
    let title: String
    let rows: [Row]
    let chosen: String
    let choose: (String) -> Void
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.title).padding(.top, 28).accessibilityAddTraits(.isHeader)
            TextField("Search", text: $search).font(.lead).autocorrectionDisabled().textInputAutocapitalization(.never).padding(.vertical, 16)
            Rule()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows.filter { search.isEmpty || "\($0.name) \($0.more) \($0.id)".localizedCaseInsensitiveContains(search) }) { row in
                        Button { choose(row.id); dismiss() } label: {
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(row.name).font(row.id == chosen ? .leadBold : .lead)
                                    if !row.more.isEmpty { Text(row.more).font(.small).foregroundStyle(Ink.quiet) }
                                }
                                Spacer()
                                if row.id == chosen { Rectangle().fill(Ink.red).frame(width: 8, height: 8).accessibilityLabel("Chosen") }
                            }
                            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 56, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Rule()
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .foregroundStyle(Ink.text).padding(.horizontal, 24).background(Ink.paper.ignoresSafeArea())
    }
}
