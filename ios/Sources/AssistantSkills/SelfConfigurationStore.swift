import Combine
import Foundation

public enum SelfConfigurationAppearance: String, CaseIterable, Codable, Sendable {
    case system, light, dark
}

/// One setting the assistant may read and change (Play SelfConfig.Option):
/// its key, a readable label, the current value and the allowed values.
public struct SelfConfigurationOption: Equatable, Sendable {
    public let key: String
    public let label: String
    public let value: String
    public let choices: [String]
}

/// The App appearance chosen in Settings › 語言與外觀, the rows of 設定 ›
/// 任務執行 (自主模式, Play ApprovalStore.autonomous; 螢幕保持常亮 and 每個任務的
/// 步數上限, Play FeatureFlags.keepScreenOn and taskStepLimit) and the user's switch 允許渥屋助理改自己的設定 (Play
/// FeatureFlags.selfConfig, off by default). Only while the switch is on may
/// the assistant's settings_list and settings_set read and change a setting:
/// like Play's store build (SelfConfigImpl with phoneControl = false) that is
/// the appearance and keep-screen-on. The step limit and 自主模式 are the user's alone.
/// Inject the app's existing isolated defaults suite. Builds before
/// 2026-11-13 kept their own model permission (selfConfiguration.allow.v1)
/// and an authorization revision; those keys are ignored, so an upgrade
/// never turns the switch on.
@MainActor public final class SelfConfigurationStore: ObservableObject {
    @Published public private(set) var appearance: SelfConfigurationAppearance
    /// 允許渥屋助理改自己的設定. Off unless the user turned it on in this build.
    @Published public private(set) var assistantMayChangeSettings: Bool
    /// 螢幕保持常亮 (Play FeatureFlags.keepScreenOn): on unless turned off. A
    /// task reads it when it starts (TaskRun), so a change counts from the next task.
    @Published public private(set) var keepScreenOn: Bool
    /// 每個任務的步數上限 (Play FeatureFlags.taskStepLimit): 1–500 steps, or nil
    /// for 不限制, Play's default.
    @Published public private(set) var taskStepLimit: Int?
    /// 自主模式 (Play ApprovalStore.autonomous, SettingsSubPages DuringWorkScreen): off by default. Each request reads
    /// it when it starts and hands it to its web task (ChatWebApproval). Play's store build keeps asking before paying
    /// when it is on (PlayApprovalPolicy.paymentsAlwaysAsk, owner 2026-11-18), and paying, ordering and anything sent
    /// with an amount to pay are the only steps a web task asks about (ChatWebSpending), so those still ask; Play's
    /// switch otherwise only skips asks iOS has no counterpart for (root commands, controls it cannot place).
    @Published public private(set) var taskAutonomous: Bool
    private let defaults: UserDefaults
    private static let appearanceKey = "selfConfiguration.appearance.v1"
    private static let assistantKey = "selfConfiguration.assistantMayChange.v2"
    private static let keepScreenOnKey = "taskRun.keepScreenOn.v1"
    private static let taskStepLimitKey = "taskRun.stepLimit.v1"
    private static let taskAutonomousKey = "taskRun.autonomous.v1"
    /// Play SelfConfigImpl KEY_THEME.
    nonisolated public static let appearanceSettingKey = "appearance"
    /// Play SelfConfigImpl KEY_KEEP_ON.
    nonisolated public static let keepScreenOnSettingKey = "keep_screen_on"
    /// Play FeatureFlags.MAX_TASK_STEP_LIMIT.
    nonisolated public static let maximumTaskStepLimit = 500
    /// Play STEP_LIMIT_PRESETS (SettingsSubPages.kt); any other number is typed in.
    nonisolated public static let taskStepLimitPresets: [Int] = [30, 60, 120, 240]

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        appearance = SelfConfigurationAppearance(rawValue: defaults.string(forKey: Self.appearanceKey) ?? "") ?? .system
        assistantMayChangeSettings = defaults.bool(forKey: Self.assistantKey)
        keepScreenOn = defaults.object(forKey: Self.keepScreenOnKey) as? Bool ?? true
        // Play: a stored 0 (or anything outside 1–500) is 不限制.
        let limit = defaults.integer(forKey: Self.taskStepLimitKey)
        taskStepLimit = (1...Self.maximumTaskStepLimit).contains(limit) ? limit : nil
        taskAutonomous = defaults.bool(forKey: Self.taskAutonomousKey)
    }

    /// Only a direct user action should call this API.
    public func setAppearanceFromUser(_ value: SelfConfigurationAppearance) {
        defaults.set(value.rawValue, forKey: Self.appearanceKey)
        appearance = value
    }

    /// Only the user's switch calls this; no model tool can.
    public func setAssistantMayChangeSettingsFromUser(_ allowed: Bool) {
        defaults.set(allowed, forKey: Self.assistantKey)
        assistantMayChangeSettings = allowed
    }

    /// Only the user's 螢幕保持常亮 switch calls this; the assistant's
    /// settings_set goes through setFromAssistant.
    public func setKeepScreenOnFromUser(_ on: Bool) {
        defaults.set(on, forKey: Self.keepScreenOnKey)
        keepScreenOn = on
    }

    /// Only the user's 每個任務的步數上限 choice calls this; no model tool can.
    /// Like Play's setTaskStepLimit, nil or 0 is 不限制 and a number above 500 is 500.
    public func setTaskStepLimitFromUser(_ limit: Int?) {
        let stored = min(max(limit ?? 0, 0), Self.maximumTaskStepLimit)
        defaults.set(stored, forKey: Self.taskStepLimitKey)
        taskStepLimit = stored == 0 ? nil : stored
    }

    /// Only the user's 自主模式 switch calls this; settings_set cannot (Play's store
    /// build lists only the appearance and keep-screen-on).
    public func setTaskAutonomousFromUser(_ on: Bool) {
        defaults.set(on, forKey: Self.taskAutonomousKey)
        taskAutonomous = on
    }

    /// Play SelfConfig.options(): what the assistant may change now, with the
    /// current values. Empty while the switch is off.
    public func assistantOptions() -> [SelfConfigurationOption] {
        guard assistantMayChangeSettings else { return [] }
        // Play's labels are fixed Chinese in every language (SelfConfigImpl: 外观, 干活时屏幕常亮, Simplified); this
        // App shows Traditional Chinese, so the same words are written 外觀 and 幹活時屏幕常亮. Only the model reads them.
        return [SelfConfigurationOption(key: Self.appearanceSettingKey, label: "外觀", value: appearance.rawValue,
                                        choices: SelfConfigurationAppearance.allCases.map(\.rawValue)),
                SelfConfigurationOption(key: Self.keepScreenOnSettingKey, label: "幹活時屏幕常亮",
                                        value: keepScreenOn ? "on" : "off", choices: ["on", "off"])]
    }

    /// Play SelfConfig.set: nil once the setting is changed, else why it was
    /// not. Only the assistant's settings_set calls this. The value is
    /// trimmed and lower-cased like Play's; nothing else is ever written.
    public func setFromAssistant(key: String, value: String) -> String? {
        guard assistantMayChangeSettings else { return "the user has not allowed changing settings" }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case Self.appearanceSettingKey:
            guard let mode = SelfConfigurationAppearance(rawValue: normalized) else {
                return "appearance is one of system, light, dark"
            }
            defaults.set(mode.rawValue, forKey: Self.appearanceKey)
            appearance = mode
            return nil
        case Self.keepScreenOnSettingKey:
            // Play SelfConfigImpl onOff(): on, true, yes or off, false, no.
            let on: Bool
            switch normalized {
            case "on", "true", "yes": on = true
            case "off", "false", "no": on = false
            default: return "value is on or off"
            }
            defaults.set(on, forKey: Self.keepScreenOnKey)
            keepScreenOn = on
            return nil
        default:
            return "there is no such setting"
        }
    }
}
