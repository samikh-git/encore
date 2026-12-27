import SwiftUI
import UIKit

/// Where everything starts and ends: ask, watch, allow, read the answer.
struct AskScreen: View {
    @ObservedObject var assistant: Assistant
    @ObservedObject var voice: Voice
    @ObservedObject var link: PhoneLink
    @ObservedObject var share: ScreenShare
    let mind: () -> Mind?
    /// Pairing or installing is needed. `true` shows what installing does first.
    let setUp: (_ install: Bool) -> Void
    let openSettings: () -> Void
    @State private var words = ""
    @State private var reply = ""
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                ZStack {
                    RepeatMark().fill(acting ? Ink.red : Ink.text).frame(width: 24, height: 28)
                    Target { link.target = $0 }
                }
                .frame(width: 44, height: 44).padding(.leading, -10).accessibilityHidden(true)
                Spacer()
                if !assistant.busy {
                    Button("Settings", action: openSettings).font(.small).frame(minHeight: 44).contentShape(Rectangle())
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.title).padding(.top, 20).accessibilityAddTraits(.isHeader)
                    if !lead.isEmpty { Text(LocalizedStringKey(lead)).font(.lead).padding(.top, 8).textSelection(.enabled) }
                    if case .over(.fault(let fault)) = assistant.phase { list(fault.steps, bold: true).padding(.top, 20) }
                    if !assistant.steps.isEmpty { list(assistant.steps.suffix(8).map { $0 }, from: max(0, assistant.steps.count - 8)).padding(.top, 20) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            controls.padding(.top, 16)
        }
        .foregroundStyle(Ink.text)
        .padding(EdgeInsets(top: 8, leading: 24, bottom: 16, trailing: 24))
        .background(Ink.paper.ignoresSafeArea())
    }

    private var acting: Bool { assistant.phase == .working }
    private var title: String {
        switch assistant.phase {
        case .idle: "What should I do?"
        case .working: link.state == .connecting ? "Getting ready" : "Working"
        case .asking(let q): switch q.kind { case .approve: "Needs your OK"; case .reply: "A question"; case .paused: "Paused" }
        case .over(let ending):
            switch ending {
            case .done: "Done"
            case .answer: "Answer"
            case .stuck: "Couldn’t finish"
            case .stopped: "Stopped"
            case .problem: "The AI didn’t answer"
            case .fault(let fault): fault.title
            }
        }
    }
    /// What the model wrote is shown as it is, never as links or formatting.
    private var lead: String {
        func raw(_ text: String) -> String { text.map { "\\`*_{}[]()#+-.!|<>~".contains($0) ? "\\\($0)" : String($0) }.joined() }
        return switch assistant.phase {
        case .idle: ""
        case .working: raw(assistant.request)
        case .asking(let q): raw(q.words) + (q.kind == .approve ? "\\.\n\nYour request: \(raw(assistant.request))" : "")
        case .over(let ending):
            switch ending {
            case .done(let words), .answer(let words), .stuck(let words): raw(words)
            case .stopped(let why): why ?? ""
            case .problem(let problem): problem.message
            case .fault(let fault): fault.message
            }
        }
    }

    private func list(_ rows: [String], from: Int = 0, bold: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                Rule()
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text("\(from + index + 1)").foregroundStyle(Ink.quiet).monospacedDigit().frame(width: 32, alignment: .leading)
                    if bold { Text(LocalizedStringKey(row)) } else { Text(verbatim: row) }
                }
                .font(.small).padding(.vertical, 12)
            }
            Rule()
        }
    }

    @ViewBuilder private var controls: some View {
        VStack(spacing: 8) {
            switch assistant.phase {
            case .working:
                hearing
                Button("Stop") { assistant.stop() }.buttonStyle(MainButton(field: Ink.red, label: .white))
            case .asking(let q):
                switch q.kind {
                case .approve:
                    Button("Allow once") { assistant.reply("yes", to: q.id) }.buttonStyle(MainButton())
                    quiet("No") { assistant.reply(nil, to: q.id) }
                case .paused:
                    // Changing the request goes on with it, too.
                    field("What should change?", $reply)
                    Button(reply.isEmpty ? "Continue" : "Change") { if reply.isEmpty { assistant.reply("yes", to: q.id) } else { assistant.add(reply); reply = "" } }.buttonStyle(MainButton())
                    quiet("Stop") { assistant.stop() }
                case .reply:
                    field("Your answer", $reply)
                    Button("Answer") { assistant.reply(reply, to: q.id); reply = "" }.buttonStyle(MainButton()).disabled(reply.isEmpty)
                    quiet("Stop") { assistant.stop() }
                }
            case .over(.fault(let fault)):
                if fault == .missingControls { Button("Install") { setUp(true) }.buttonStyle(MainButton()) }
                else if fault.fix == .pair { Button("Pair again") { setUp(false) }.buttonStyle(MainButton()) }
                else { Button("Try again") { go(assistant.request) }.buttonStyle(MainButton()) }
                copyDetails
                quiet("Back") { assistant.reset() }
            case .over(.problem(let problem)):
                if [.key, .provider].contains(problem.kind) { Button("Settings", action: openSettings).buttonStyle(MainButton()) }
                else { Button("Try again") { go(assistant.request) }.buttonStyle(MainButton()) }
                copyDetails
                quiet("Back") { assistant.reset() }
            case .idle, .over: ask
            }
        }
    }
    private var copyDetails: some View { quiet("Copy details") { UIPasteboard.general.string = assistant.details } }
    /// What Encore hears, as it is said.
    @ViewBuilder private var hearing: some View {
        if voice.listening { Text(!voice.words.isEmpty ? voice.words : voice.deaf ? "Can’t hear you" : "Listening").font(.small).foregroundStyle(voice.words.isEmpty ? Ink.quiet : Ink.text).frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8) }
    }
    @ViewBuilder private var ask: some View {
        switch voice.state {
        case .on:
            VStack(alignment: .leading, spacing: 8) {
                Text(voice.deaf ? "Can’t hear you" : voice.words.isEmpty ? "Listening" : voice.words).font(.lead).padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rectangle().fill(Ink.red).frame(height: 2) }
                    .overlay(alignment: .bottom) { Rule() }
                Text(voice.deaf ? "iOS has silenced the microphone while something captures the screen. Stop any recording or sharing. If that doesn’t help, restart the iPhone." : sharing).font(.small).foregroundStyle(Ink.quiet).frame(minHeight: 32)
                if share.state != .on { quiet("Share screen") { voice.begin(sharing: true) }.disabled(share.state == .asking || share.state == .starting) }
                Button("Turn off") { voice.end() }.buttonStyle(MainButton())
            }
        case .preparing(let what):
            VStack(alignment: .leading, spacing: 8) {
                Text(what).font(.lead).padding(.vertical, 14)
                quiet("Cancel") { voice.end() }
            }
        case .off, .failed: write
        }
    }
    private var sharing: String {
        switch share.state {
        case .on: "Stays on in other apps, also while Encore works. Speak up any time."
        case .failed(let why): why
        case .asking, .starting: "Choose “Share Screen” in Apple’s panel."
        case .off: "Stays on in other apps. Encore works faster when you share your screen with it."
        }
    }
    private var write: some View {
        VStack(alignment: .leading, spacing: 8) {
            if case .failed(let why) = voice.state { Text(why).font(.leadBold).padding(.bottom, 8) }
            field("Open Spotify and play some jazz", $words)
            HStack(spacing: 8) {
                Text(status).font(.small).foregroundStyle(Ink.quiet)
                if case .failed = link.state { Button("Connect") { link.warm() }.font(.small).underline().frame(minHeight: 44) }
            }
            .frame(minHeight: 32)
            Button("Go") { go(words) }.buttonStyle(MainButton()).disabled(blank).opacity(blank ? 0.35 : 1)
            quiet("Talk") { typing = false; if mind() == nil { openSettings() } else { voice.begin(sharing: true) } }
        }
    }
    private var blank: Bool { words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var status: String {
        switch link.state {
        case .off: "Connects when you start"
        case .connecting: "Connecting to this iPhone"
        case .ready: "Connected"
        case .failed(let fault): "Not connected: \(fault.title)"
        }
    }
    private func field(_ hint: String, _ text: Binding<String>) -> some View {
        TextField(hint, text: text, prompt: Text(hint).foregroundStyle(Ink.quiet), axis: .vertical)
            .font(.lead).lineLimit(1...5).focused($typing)
            .padding(.vertical, 14)
            .overlay(alignment: .top) { Rectangle().fill(Ink.text).frame(height: 2) }
            .overlay(alignment: .bottom) { Rule() }
    }
    private func go(_ request: String) {
        guard let mind = mind() else { return openSettings() }
        typing = false
        if assistant.start(request, mind: mind) { words = "" }
    }
    private func quiet(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(label, action: action).buttonStyle(MainButton(field: Ink.rule, label: Ink.text))
    }
}
