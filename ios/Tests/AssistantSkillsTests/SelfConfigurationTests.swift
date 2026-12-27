#if !SKILL_EXECUTION_SMOKE && !SKILLS_CORE_SMOKE
import Combine
import Foundation
@testable import AssistantSkills
#if !SELF_CONFIGURATION_SMOKE
import XCTest
#endif

/// Settings › 語言與外觀 keeps the appearance in its own defaults suite. As on
/// the Play build, the assistant's settings_list and settings_set may read and
/// change it only while 設定 › 任務執行 › 允許渥屋助理改自己的設定 is on (off
/// by default; the permission older builds stored does not count).
@MainActor enum SelfConfigurationChecks {
    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    @MainActor final class Scope {
        let name = "SelfConfigurationTests." + UUID().uuidString
        let defaults: UserDefaults
        let store: SelfConfigurationStore
        init() {
            defaults = UserDefaults(suiteName: name)!
            store = SelfConfigurationStore(defaults: defaults)
        }
        func cleanup() { defaults.removePersistentDomain(forName: name) }
    }
    static var assertions = 0
    static let appearanceKey = "selfConfiguration.appearance.v1"
    static let assistantKey = "selfConfiguration.assistantMayChange.v2"
    static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        assertions += 1
        if try !value() { throw Failure(message: message) }
    }

    static func defaultsAndIsolation() throws {
        let scope = Scope(), other = Scope(); defer { scope.cleanup(); other.cleanup() }
        try expect(scope.store.appearance == .system, "default follows system")
        try expect(scope.defaults.object(forKey: appearanceKey) == nil, "reading does not persist a default")
        scope.defaults.set("synthetic-secret-sentinel", forKey: "model.apiKey")
        scope.defaults.set("synthetic-login-sentinel", forKey: "browser.login")
        scope.store.setAppearanceFromUser(.light)
        let reopened = SelfConfigurationStore(defaults: UserDefaults(suiteName: scope.name)!)
        try expect(reopened.appearance == .light, "real defaults survive store recreation")
        try expect(other.store.appearance == .system, "separate defaults suite remains untouched")
        try expect(scope.defaults.string(forKey: "model.apiKey") == "synthetic-secret-sentinel"
            && scope.defaults.string(forKey: "browser.login") == "synthetic-login-sentinel", "manual edits do not touch other preferences")
        let written = Set((scope.defaults.persistentDomain(forName: scope.name) ?? [:]).keys)
        try expect(written == ["model.apiKey", "browser.login", appearanceKey], "the choice writes only the appearance key")
    }

    static func manualChangesPublishAndPersist() throws {
        let scope = Scope(); defer { scope.cleanup() }
        var observed: [SelfConfigurationAppearance] = []
        let subscription = scope.store.$appearance.sink { observed.append($0) }; defer { subscription.cancel() }
        for appearance in [SelfConfigurationAppearance.dark, .light, .system] {
            scope.store.setAppearanceFromUser(appearance)
            try expect(scope.store.appearance == appearance && observed.last == appearance, "appearance publishes immediately")
            try expect(SelfConfigurationStore(defaults: UserDefaults(suiteName: scope.name)!).appearance == appearance,
                       "the choice survives another store instance")
        }
        try expect(observed == [.system, .dark, .light, .system], "reactive theme changes include resetting to system")
    }

    /// Builds that let the model change the appearance also stored its
    /// permission and an authorization revision. The appearance still loads;
    /// the other keys are ignored and left as they are.
    static func olderStoredValues() throws {
        let scope = Scope(); defer { scope.cleanup() }
        scope.defaults.set("dark", forKey: appearanceKey)
        scope.defaults.set(true, forKey: "selfConfiguration.allow.v1")
        scope.defaults.set(UUID().uuidString, forKey: "selfConfiguration.authorization.v1")
        let store = SelfConfigurationStore(defaults: scope.defaults)
        try expect(store.appearance == .dark, "a stored appearance still loads")
        store.setAppearanceFromUser(.light)
        try expect(scope.defaults.string(forKey: appearanceKey) == "light", "a manual change keeps the stored key")
        try expect(scope.defaults.bool(forKey: "selfConfiguration.allow.v1"), "older keys are left alone")
        try expect(!store.assistantMayChangeSettings && store.assistantOptions().isEmpty,
                   "the permission older builds stored does not turn the switch on after an upgrade")
        try expect(store.setFromAssistant(key: "appearance", value: "dark") != nil && store.appearance == .light,
                   "nor does it let the assistant change the appearance")
        for value in ["", "Dark", "sepia"] {
            scope.defaults.set(value, forKey: appearanceKey)
            try expect(SelfConfigurationStore(defaults: scope.defaults).appearance == .system, "unknown stored value follows system")
            try expect(scope.defaults.string(forKey: appearanceKey) == value, "loading does not rewrite stored data")
        }
    }

    /// 允許渥屋助理改自己的設定 (Play FeatureFlags.selfConfig): off by default,
    /// changed only by the user's switch, and kept under its own key.
    static func assistantSwitch() throws {
        let scope = Scope(); defer { scope.cleanup() }
        try expect(!scope.store.assistantMayChangeSettings, "the switch is off by default, like Play")
        try expect(scope.store.assistantOptions().isEmpty, "nothing is listed while the switch is off")
        try expect(scope.store.setFromAssistant(key: "appearance", value: "dark") == "the user has not allowed changing settings",
                   "the assistant cannot change a setting while the switch is off")
        try expect(scope.store.appearance == .system && scope.defaults.object(forKey: appearanceKey) == nil,
                   "a refused change writes nothing")
        var observed: [Bool] = []
        let subscription = scope.store.$assistantMayChangeSettings.sink { observed.append($0) }; defer { subscription.cancel() }
        scope.store.setAssistantMayChangeSettingsFromUser(true)
        try expect(scope.store.assistantMayChangeSettings && observed == [false, true], "turning it on publishes at once")
        try expect(SelfConfigurationStore(defaults: UserDefaults(suiteName: scope.name)!).assistantMayChangeSettings,
                   "the switch survives another store instance")
        let written = Set((scope.defaults.persistentDomain(forName: scope.name) ?? [:]).keys)
        try expect(written == [assistantKey], "the switch writes only its own key")
        scope.store.setAssistantMayChangeSettingsFromUser(false)
        try expect(!SelfConfigurationStore(defaults: UserDefaults(suiteName: scope.name)!).assistantMayChangeSettings,
                   "turning it off survives too")
    }

    /// The JSON commands the chat accepts: exactly Play's two tools and their
    /// two arguments, nothing else.
    static func toolCommands() throws {
        let accepted: [(String, SelfConfigurationCommand)] = [
            (#"{"action":"settings_list","arguments":{}}"#, .list),
            (#"{"action":"settings_list"}"#, .list),
            ("```json\n{\"action\":\"settings_list\",\"arguments\":{}}\n```", .list),
            (#"{"action":"settings_set","arguments":{"key":"appearance","value":"dark"}}"#, .set(key: "appearance", value: "dark")),
            (#"{"action":"settings_set","arguments":{"key":"appearance"}}"#, .set(key: "appearance", value: nil)),
            (#"{"action":"settings_set","arguments":{"key":" ","value":"dark"}}"#, .set(key: nil, value: "dark")),
            (#"{"action":"settings_set","arguments":{}}"#, .set(key: nil, value: nil)),
        ]
        for (text, command) in accepted {
            try expect(SelfConfigurationCommand.parse(text) == command, "accepted: " + text)
        }
        let refused = [
            #"{"action":"settings_list","arguments":{"key":"appearance"}}"#,
            #"{"action":"settings_set","arguments":{"key":"appearance","value":1}}"#,
            #"{"action":"settings_set","arguments":{"key":"appearance","value":"dark","extra":true}}"#,
            #"{"action":"settings_set","arguments":[]}"#,
            #"{"action":"settings_set"}"#,
            #"{"action":"settings_list","arguments":{},"note":"x"}"#,
            #"{"action":"settings_reset","arguments":{}}"#,
            #"{"action":"skill_search","arguments":{"query":"settings"}}"#,
            "Switched to dark mode.", "",
            #"{"action":"settings_set","arguments":{"key":"appearance","value":""#
                + String(repeating: "x", count: SelfConfigurationCommand.maxCommandBytes) + #""}}"#,
        ]
        for text in refused {
            try expect(SelfConfigurationCommand.parse(text) == nil, "refused: " + String(text.prefix(80)))
        }
        try expect(SelfConfigurationCommand.list.toolName == "settings_list"
            && SelfConfigurationCommand.set(key: nil, value: nil).toolName == "settings_set"
            && SelfConfigurationCommand.toolNames == ["settings_list", "settings_set"], "Play's tool names")
        // The commands the offer shows are ones the chat accepts.
        try expect(SelfConfigurationCommand.parse(SelfConfigurationPrompts.listCommand) == .list, "the offered list command parses")
        if case .set(let key?, let value?)? = SelfConfigurationCommand.parse(SelfConfigurationPrompts.setCommand) {
            try expect(!key.isEmpty && !value.isEmpty, "the offered set command parses")
        } else {
            try expect(false, "the offered set command parses")
        }
        for prompt in [SelfConfigurationPrompts.offer, SelfConfigurationPrompts.listInStep + "\n" + SelfConfigurationPrompts.setInStep] {
            try expect(prompt.contains(SelfConfigurationPrompts.listCommand) && prompt.contains(SelfConfigurationPrompts.setCommand),
                       "each offer shows both commands")
            try expect(prompt.contains("API keys") && prompt.contains("deleting data"), "each offer says what is never listed")
        }
    }

    /// Play's results: settings_list lists the appearance with its choices;
    /// settings_set changes it at once and returns the new value; every
    /// refusal is {"ok":false,...} and writes nothing.
    static func toolResults() throws {
        let scope = Scope(); defer { scope.cleanup() }
        func object(_ text: String) throws -> [String: Any] {
            guard let value = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                throw Failure(message: "not a JSON object: " + text)
            }
            return value
        }
        func refusal(_ text: String, _ error: String, _ message: String? = nil) throws -> Bool {
            let value = try object(text)
            return value["ok"] as? Bool == false && value["error"] as? String == error && value["recoverable"] as? Bool == true
                && (message == nil || value["message"] as? String == message)
        }
        try expect(try refusal(SelfConfigurationTools.run(.set(key: "appearance", value: "dark"), store: scope.store), "not_allowed"),
                   "with the switch off nothing runs")
        try expect(try refusal(SelfConfigurationTools.run(.list, store: scope.store), "not_allowed"), "nor is anything listed")
        try expect(try refusal(SelfConfigurationTools.run(.list, store: nil), "not_allowed"), "a store that is gone runs nothing")
        try expect(scope.store.appearance == .system && scope.defaults.object(forKey: appearanceKey) == nil, "nothing was written")

        scope.store.setAssistantMayChangeSettingsFromUser(true)
        let listText = SelfConfigurationTools.run(.list, store: scope.store)
        let list = try object(listText)
        let settings = list["settings"] as? [[String: Any]] ?? []
        try expect(list["ok"] as? Bool == true && settings.count == 1, "one setting is listed")
        try expect(settings.first?["key"] as? String == "appearance" && settings.first?["label"] as? String == "外觀"
            && settings.first?["value"] as? String == "system"
            && settings.first?["choices"] as? [String] == ["system", "light", "dark"], "the appearance, its value and choices")
        try expect(!listText.contains("keep_screen_on") && !listText.contains("operating_pace") && !listText.contains("model"),
                   "no keep-screen-on, phone or model setting")

        var observed: [SelfConfigurationAppearance] = []
        let subscription = scope.store.$appearance.sink { observed.append($0) }; defer { subscription.cancel() }
        let setText = SelfConfigurationTools.run(.set(key: "appearance", value: " Dark "), store: scope.store)
        let set = try object(setText)
        try expect(set["ok"] as? Bool == true && set["key"] as? String == "appearance" && set["value"] as? String == "dark",
                   "settings_set returns the new value")
        try expect(setText.contains("\"ok\":true"), "a success counts for the outcome judge")
        try expect(scope.store.appearance == .dark && observed.last == .dark, "the appearance changes at once")
        try expect(SelfConfigurationStore(defaults: UserDefaults(suiteName: scope.name)!).appearance == .dark,
                   "the change is saved like the user's own choice")

        try expect(try refusal(SelfConfigurationTools.run(.set(key: nil, value: "light"), store: scope.store), "missing_key"), "missing key")
        try expect(try refusal(SelfConfigurationTools.run(.set(key: "appearance", value: nil), store: scope.store), "missing_value"),
                   "missing value")
        try expect(try refusal(SelfConfigurationTools.run(.set(key: "appearance", value: "sepia"), store: scope.store), "bad_value",
                               "appearance is one of system, light, dark"), "a value outside the choices")
        for key in ["keep_screen_on", "operating_pace", "mute_apps", "capsule", "model", "Appearance"] {
            try expect(try refusal(SelfConfigurationTools.run(.set(key: key, value: "on"), store: scope.store), "bad_value",
                                   "there is no such setting"), "no such setting: " + key)
        }
        try expect(scope.store.appearance == .dark, "refused changes leave the appearance alone")
        let written = Set((scope.defaults.persistentDomain(forName: scope.name) ?? [:]).keys)
        try expect(written == [appearanceKey, assistantKey], "only the appearance and the switch are ever written")

        scope.store.setAssistantMayChangeSettingsFromUser(false)
        try expect(try refusal(SelfConfigurationTools.run(.set(key: "appearance", value: "light"), store: scope.store), "not_allowed")
            && scope.store.appearance == .dark, "a switch turned off during a request stops the next change")
        try expect(try refusal(SelfConfigurationTools.invalidArguments, "invalid_arguments"), "an unreadable command runs nothing")
    }
}

#if SELF_CONFIGURATION_SMOKE
@main struct SelfConfigurationStandalone {
    @MainActor static func main() throws {
        try SelfConfigurationChecks.defaultsAndIsolation(); print("PASS isolated UserDefaults; only the appearance key is written")
        try SelfConfigurationChecks.manualChangesPublishAndPersist(); print("PASS persistence and immediate Combine appearance updates")
        try SelfConfigurationChecks.olderStoredValues(); print("PASS older stored values still load; unknown values follow system")
        try SelfConfigurationChecks.assistantSwitch(); print("PASS the assistant switch is off by default and kept under its own key")
        try SelfConfigurationChecks.toolCommands(); print("PASS settings_list and settings_set commands are closed")
        try SelfConfigurationChecks.toolResults(); print("PASS settings tool results, refusals and writes")
        let scope = SelfConfigurationChecks.Scope(); defer { scope.cleanup() }
        try SelfConfigurationChecks.expect(scope.store.preferredColorScheme == nil, "system appearance removes override")
        scope.store.setAppearanceFromUser(.dark)
        try SelfConfigurationChecks.expect(scope.store.preferredColorScheme == .dark, "actual SwiftUI color scheme is dark")
        scope.store.setAppearanceFromUser(.light)
        try SelfConfigurationChecks.expect(scope.store.preferredColorScheme == .light, "actual SwiftUI color scheme is light")
        scope.store.setAppearanceFromUser(.system)
        try SelfConfigurationChecks.expect(scope.store.preferredColorScheme == nil, "reset restores system scheme")
        print("PASS SwiftUI ColorScheme mapping; total \(SelfConfigurationChecks.assertions) assertions")
    }
}
#else
@MainActor final class SelfConfigurationTests: XCTestCase {
    func testDefaultAndIsolatedPersistence() throws { try SelfConfigurationChecks.defaultsAndIsolation() }
    func testManualChangesPublishAndPersist() throws { try SelfConfigurationChecks.manualChangesPublishAndPersist() }
    func testOlderStoredValuesStillLoad() throws { try SelfConfigurationChecks.olderStoredValues() }
    func testAssistantSwitchIsOffByDefaultAndPersists() throws { try SelfConfigurationChecks.assistantSwitch() }
    func testSettingsToolCommandsAreClosed() throws { try SelfConfigurationChecks.toolCommands() }
    func testSettingsToolResultsAndWrites() throws { try SelfConfigurationChecks.toolResults() }
}
#endif
#endif
