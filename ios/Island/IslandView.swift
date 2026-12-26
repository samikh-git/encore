import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main struct EncoreIsland: WidgetBundle { var body: some Widget { TaskIsland() } }

struct TaskIsland: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: EncoreActivity.self) { context in
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) { Mark(state: context.state, rest: Ink.text); Words(state: context.state) }
                Buttons(state: context.state, field: Ink.text, label: Ink.paper, quiet: Ink.rule)
            }
            .foregroundStyle(Ink.text)
            .padding(20)
            .activityBackgroundTint(Ink.paper)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Mark(state: context.state, rest: .white).padding(.leading, 8) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 14) {
                        Words(state: context.state)
                        Buttons(state: context.state, field: .white, label: .black, quiet: Color(white: 0.2))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                }
            } compactLeading: { Mark(state: context.state, rest: .white) }
            compactTrailing: { Text(short(context.state)).font(.small).monospacedDigit() }
            minimal: { Mark(state: context.state, rest: .white) }
            .keylineTint(Ink.red)
        }
    }
    private func short(_ state: EncoreActivity.ContentState) -> String {
        state.over ? "Done" : state.question != nil ? "OK?" : state.number == 0 ? "On" : "\(state.number)"
    }
}

/// Red while Encore acts.
private struct Mark: View {
    let state: EncoreActivity.ContentState
    let rest: Color
    var body: some View {
        RepeatMark().fill(state.over || state.question != nil ? rest : Ink.red).frame(width: 18, height: 20)
            .accessibilityLabel("Encore")
    }
}
private struct Words: View {
    let state: EncoreActivity.ContentState
    var body: some View {
        Text(state.step).font(.leadBold).lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}
private struct Buttons: View {
    let state: EncoreActivity.ContentState
    let field: Color, label: Color, quiet: Color
    var body: some View {
        if !state.over {
            HStack(spacing: 8) {
                if let question = state.question {
                    Button(intent: AnswerIntent(question, yes: true)) { Text("Allow once") }.buttonStyle(Flat(field: field, label: label))
                    Button(intent: AnswerIntent(question, yes: false)) { Text("No") }.buttonStyle(Flat(field: quiet, label: field))
                } else {
                    Button(intent: StopIntent()) { Text("Stop") }.buttonStyle(Flat(field: Ink.red, label: .white))
                }
            }
        }
    }
}
private struct Flat: ButtonStyle {
    let field: Color, label: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.leadBold).foregroundStyle(label)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.horizontal, 16).background(field)
    }
}
