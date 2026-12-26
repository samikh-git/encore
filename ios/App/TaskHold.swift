@preconcurrency import BackgroundTasks
import UIKit

/// Keeps Encore running while it works in other apps. iOS gives half a minute by itself. A continued task, which a
/// person starts and can stop from the system's own panel, gives longer. Pairing has its own in SelfPair.swift.
@MainActor final class TaskHold {
    private static let identifier = (Bundle.main.bundleIdentifier ?? "") + ".task.request"
    private static var registered: Bool?   // iOS ends the app if one identifier is registered twice.
    private static weak var current: TaskHold?
    private var task: BGContinuedProcessingTask?
    private var short = UIBackgroundTaskIdentifier.invalid
    private var ticking: Task<Void, Never>?
    private var open = true
    private let ended: () -> Void
    private(set) var granted = false

    /// `ended`: the owner stopped it in the system's panel, or iOS won't let it run any longer.
    init(title: String, ended: @escaping () -> Void) {
        self.ended = ended
        Self.current = self
        short = UIApplication.shared.beginBackgroundTask(withName: "Encore request") { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.task == nil, self.open { self.ended() }
                self.release()
            }
        }
        if Self.registered == nil {
            Self.registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { task in
                MainActor.assumeIsolated {
                    guard let task = task as? BGContinuedProcessingTask, let hold = Self.current, hold.open else {
                        return task.setTaskCompleted(success: false)
                    }
                    hold.attach(task)
                }
            }
        }
        guard Self.registered == true else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: Self.identifier, title: "Encore", subtitle: title)
        request.strategy = .fail
        DispatchQueue.global(qos: .userInitiated).async { BGTaskScheduler.shared.submitTaskRequest(request) { _ in } }
    }
    private func attach(_ next: BGContinuedProcessingTask) {
        task = next
        granted = true
        next.progress.totalUnitCount = 1000
        next.expirationHandler = { [weak self] in Task { @MainActor in if self?.open == true { self?.ended() } } }
        // iOS ends a task whose progress stands still. How long this takes isn't known, so the bar only creeps.
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let bar = self?.task?.progress, bar.completedUnitCount < 990 else { continue }
                bar.completedUnitCount += max(1, (1000 - bar.completedUnitCount) / 100)
            }
        }
    }
    func end() {
        guard open else { return }
        open = false
        ticking?.cancel()
        if let task {
            task.progress.completedUnitCount = 1000
            task.setTaskCompleted(success: true)
        } else { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier) }
        task = nil
        release()
    }
    private func release() {
        guard short != .invalid else { return }
        UIApplication.shared.endBackgroundTask(short)
        short = .invalid
    }
}
