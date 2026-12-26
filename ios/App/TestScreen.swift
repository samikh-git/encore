import SwiftUI
import UIKit

struct TestScreen: View {
    @ObservedObject var test: PhoneTest
    let leave: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        ZStack {
            Ink.paper.ignoresSafeArea()
            if showsTarget { square.ignoresSafeArea() }
            VStack(alignment: .leading, spacing: 0) {
                RepeatMark().fill(Ink.text).frame(width: 24, height: 28).accessibilityHidden(true)
                Text(title).font(.title).fixedSize(horizontal: false, vertical: true).padding(.top, 28).accessibilityAddTraits(.isHeader)
                if case .failed(let fault) = test.phase { faultSteps(fault) }
                else if test.phase == .offer { terms }
                else {
                    Text(lead).font(.lead).padding(.top, 8).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if case .preparing(let step) = test.phase { bar(step) } else { steps }
                }
                buttons.padding(.top, 24)
            }
            .foregroundStyle(Ink.text)
            .padding(EdgeInsets(top: 20, leading: 24, bottom: 16, trailing: 24))
        }
    }

    // MARK: Words

    private var title: String {
        switch test.phase {
        case .unpaired: "Pair this iPhone"
        case .pairing(let listed): listed ? "Approve in Settings" : "One moment"
        case .ready: "Ready to test"
        case .running(let step, _): step == .calculator ? "In Calculator" : "Testing"
        case .offer: "Install Apple’s controls"
        case .preparing: "Installing"
        case .asking: "What did Calculator show?"
        case .passed: "It works"
        case .offTarget: "Nearly there"
        case .nothing: "No tap arrived"
        case .failed(let fault): fault.title
        }
    }
    private var lead: String {
        switch test.phase {
        case .unpaired: "Encore needs your OK to control this iPhone. You give it once, in Settings."
        case .pairing(let listed):
            listed ? "Tap Open Settings and go back to its main page. Then open Privacy & Security › Developer Mode, choose Encore and approve."
                   : "If iOS asks about Local Network, tap Allow."
        case .ready: "Unplug the cable. Encore taps the square, then opens Calculator and presses 5."
        case .running(_, let words): words + "."
        case .offer: "iOS needs Apple’s control files before Encore can tap. They aren’t on this iPhone. A restart can remove them."
        case .preparing: "Keep Encore open. The test starts by itself afterwards."
        case .asking: "Encore pressed one key."
        case .passed: "Encore controlled another app on this iPhone with no computer."
        case .offTarget: "The tap reached Calculator but hit the wrong key. This test expects Scientific mode, which you choose with Calculator’s mode button."
        case .nothing: "Encore connected, but iOS didn’t deliver the tap. Copy the details for Claude."
        case .failed(let fault): fault.message
        }
    }
    private var acting: Bool { if case .running = test.phase { true } else { false } }
    private var showsTarget: Bool {
        switch test.phase { case .ready, .running: true; default: false }
    }

    // MARK: Parts

    /// In the exact middle of the screen. Red while Encore acts.
    private var square: some View {
        ZStack {
            Rectangle().fill(acting ? Ink.red : Ink.text)
            RepeatMark().fill(acting ? Color.white : Ink.paper).frame(width: 48, height: 48)
            Target { test.target = $0 }
        }
        .frame(width: 112, height: 112)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var steps: some View {
        VStack(spacing: 0) {
            ForEach(PhoneTest.Step.allCases, id: \.self) { step in
                Rule()
                HStack {
                    Text(name(step)).font(.small)
                    Spacer()
                    Text(state(step)).font(.small).foregroundStyle(test.done.contains(step) ? Ink.text : Ink.quiet)
                }
                .frame(minHeight: 44)
                .accessibilityElement(children: .combine)
            }
            Rule()
        }
    }
    private func name(_ step: PhoneTest.Step) -> String {
        switch step { case .pair: "Pair"; case .own: "Tap inside Encore"; case .calculator: "Tap in Calculator" }
    }
    private func state(_ step: PhoneTest.Step) -> String {
        if test.done.contains(step) { return "Done" }
        if case .running(step, _) = test.phase { return "Now" }
        return "Not yet"
    }

    /// What installing does, before it starts. Scrolls, so large text never hides any of it.
    private var terms: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(lead).font(.lead).padding(.top, 8).padding(.bottom, 20)
                term("Downloads", "20.5 MB from GitHub or its copy, jsDelivr. A file that isn’t exactly Apple’s is refused.")
                term("Goes to Apple", "Numbers that identify this iPhone, so Apple can approve the files for it.")
                term("Needs", "Wi-Fi. Apple’s software terms apply.")
                Rule()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
    private func term(_ name: String, _ words: String) -> some View {
        let big = size.isAccessibilitySize
        let row = big ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                      : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 16))
        return VStack(alignment: .leading, spacing: 0) {
            Rule()
            row {
                Text(name).font(.small).foregroundStyle(Ink.quiet).frame(width: big ? nil : 104, alignment: .leading)
                Text(words).font(.small).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 12)
            .accessibilityElement(children: .combine)
        }
    }
    private func bar(_ step: SupportStep) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(step.words).font(.leadBold).monospacedDigit()
            GeometryReader { space in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Ink.rule)
                    Rectangle().fill(Ink.text).frame(width: space.size.width * step.progress)
                }
            }
            .frame(height: 4)
            .animation(.linear(duration: 0.2), value: step)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(step.words)
    }

    private func faultSteps(_ fault: FlightFault) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(fault.message).font(.lead).padding(.top, 8).padding(.bottom, 20)
                ForEach(Array(fault.steps.enumerated()), id: \.offset) { index, step in
                    Rule()
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text("\(index + 1)").font(.leadBold).frame(width: 32, alignment: .leading)
                        Text(LocalizedStringKey(step)).font(.lead)
                    }
                    .padding(.vertical, 12)
                }
                Rule()
                Text("Code \(fault.label)").font(.small).foregroundStyle(Ink.quiet).padding(.top, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var buttons: some View {
        VStack(spacing: 8) {
            switch test.phase {
            case .unpaired: Button("Pair", action: test.pair).buttonStyle(MainButton())
            case .pairing(let listed):
                if listed { settings }
                quiet("Cancel", test.stop)
            case .ready:
                again("Run test")
                quiet("Use Encore", leave)
            case .running: Button("Stop", action: test.stop).buttonStyle(MainButton(field: Ink.red, label: .white))
            case .offer:
                Button("Install and test") { test.run(install: true) }.buttonStyle(MainButton())
                quiet("Not now", leave)
            case .preparing: quiet("Cancel", test.stop)
            case .asking:
                Button("A 5") { test.answer(.passed) }.buttonStyle(MainButton())
                quiet("Another key") { test.answer(.offTarget) }
                quiet("Nothing changed") { test.answer(.nothing) }
            case .passed:
                Button("Use Encore", action: leave).buttonStyle(MainButton())
                quiet("Run it again") { test.run() }
            case .offTarget, .nothing:
                again("Run it again")
                copy
                quiet("Use Encore", leave)
            case .failed(let fault):
                switch fault.fix {
                case .retry: again("Try again")
                case .install: Button("Try again") { test.run(install: true) }.buttonStyle(MainButton())
                case .pair: Button("Pair again", action: test.pair).buttonStyle(MainButton())
                case .appSettings:
                    settings
                    if test.done.contains(.pair) { quiet("Try again") { test.run() } } else { quiet("Pair again", test.pair) }
                }
                if !test.report.isEmpty { copy }
                if test.done.contains(.pair) { quiet("Back", leave) }
            }
        }
    }
    private func again(_ label: String) -> some View { Button(label) { test.run() }.buttonStyle(MainButton()) }
    private var settings: some View {
        Button("Open Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        }.buttonStyle(MainButton())
    }
    private var copy: some View { quiet("Copy details") { UIPasteboard.general.string = test.report } }
    private func quiet(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(label, action: action).buttonStyle(MainButton(field: Ink.rule, label: Ink.text))
    }
}
