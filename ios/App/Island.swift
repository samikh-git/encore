import ActivityKit
import Foundation

/// Encore in the Dynamic Island and on the Lock Screen while it works.
@MainActor final class Island {
    private var activity: Activity<EncoreActivity>?
    private var state = EncoreActivity.ContentState(step: "Starting")
    /// False when the owner turned Live Activities off. Then Encore asks in its own window.
    var shows: Bool { activity?.activityState == .active }

    init() {
        let old = Activity<EncoreActivity>.activities   // Left by a run that iOS ended.
        Task { for one in old { await one.end(nil, dismissalPolicy: .immediate) } }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        activity = try? .request(attributes: EncoreActivity(), content: .init(state: state, staleDate: nil))
    }
    /// `loud` opens the island for a moment, for what the owner should see.
    func show(_ step: String, number: Int? = nil, question: Int? = nil, loud: Bool = false) async {
        state.step = step
        if let number { state.number = number }
        state.question = question
        await activity?.update(.init(state: state, staleDate: nil),
                               alertConfiguration: loud ? .init(title: "Encore", body: "\(step)", sound: .default) : nil)
    }
    func end(_ words: String, loud: Bool) async {
        if loud { state.over = true; await show(words, loud: true) }
        state.step = words
        state.over = true
        await activity?.end(.init(state: state, staleDate: nil), dismissalPolicy: .after(.now + (loud ? 8 : 0)))
        activity = nil
    }
}
