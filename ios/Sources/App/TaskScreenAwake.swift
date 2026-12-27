#if os(iOS)
import UIKit

/// Play's 螢幕保持常亮 (TaskRun with KeepAwake, FeatureFlags.keepScreenOn) on
/// iOS: while a task runs (a reply, its tools or a web task) the system's idle
/// timer is off, so the screen does not lock; once the task ends, or the app
/// leaves the front, it is on again. Like TaskRun the setting is read when a
/// task starts: a change, the assistant's settings_set included, counts from
/// the next task. Nothing is persisted; iOS restores the idle timer when the
/// app ends.
@MainActor
final class TaskScreenAwake {
    private let apply: @MainActor (Bool) -> Void
    private var working = false
    /// keepScreenOn as it was when the running task started.
    private var taskKeepsScreenOn = false
    private var active = true
    /// Whether the idle timer is now turned off by this object.
    private(set) var isHolding = false

    init(apply: @escaping @MainActor (Bool) -> Void = { UIApplication.shared.isIdleTimerDisabled = $0 }) {
        self.apply = apply
    }

    /// The chat's busy state changed (ChatSession.isWorking).
    func workingChanged(_ isWorking: Bool, keepScreenOn: Bool) {
        if isWorking && !working { taskKeepsScreenOn = keepScreenOn }
        if !isWorking { taskKeepsScreenOn = false }
        working = isWorking
        refresh()
    }

    /// The scene phase changed: only an active app keeps the screen on.
    func sceneChanged(isActive: Bool) {
        active = isActive
        refresh()
    }

    private func refresh() {
        let hold = working && taskKeepsScreenOn && active
        guard hold != isHolding else { return }
        isHolding = hold
        apply(hold)
    }
}
#endif
