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

/// The App appearance chosen in Settings › 語言與外觀, and the user's switch
/// 設定 › 任務執行 › 允許渥屋助理改自己的設定 (Play FeatureFlags.selfConfig,
/// off by default). Only while the switch is on may the assistant's
/// settings_list and settings_set read and change a setting: like Play's
/// store build (SelfConfigImpl with phoneControl = false) that is the
/// appearance; Play's keep-screen-on has no iOS setting yet.
/// Inject the app's existing isolated defaults suite. Builds before
/// 2026-11-13 kept their own model permission (selfConfiguration.allow.v1)
/// and an authorization revision; those keys are ignored, so an upgrade
/// never turns the switch on.
@MainActor public final class SelfConfigurationStore: ObservableObject {
    @Published public private(set) var appearance: SelfConfigurationAppearance
    /// 允許渥屋助理改自己的設定. Off unless the user turned it on in this build.
    @Published public private(set) var assistantMayChangeSettings: Bool
    private let defaults: UserDefaults
    private static let appearanceKey = "selfConfiguration.appearance.v1"
    private static let assistantKey = "selfConfiguration.assistantMayChange.v2"
    /// Play SelfConfigImpl KEY_THEME.
    public static let appearanceSettingKey = "appearance"

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        appearance = SelfConfigurationAppearance(rawValue: defaults.string(forKey: Self.appearanceKey) ?? "") ?? .system
        assistantMayChangeSettings = defaults.bool(forKey: Self.assistantKey)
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

    /// Play SelfConfig.options(): what the assistant may change now, with the
    /// current values. Empty while the switch is off.
    public func assistantOptions() -> [SelfConfigurationOption] {
        guard assistantMayChangeSettings else { return [] }
        // Play's label is one fixed Chinese word in every language (SelfConfigImpl: 外观, Simplified); this App
        // shows Traditional Chinese, so the word is 外觀. Only the model reads it.
        return [SelfConfigurationOption(key: Self.appearanceSettingKey, label: "外觀", value: appearance.rawValue,
                                        choices: SelfConfigurationAppearance.allCases.map(\.rawValue))]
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
        default:
            return "there is no such setting"
        }
    }
}
