import Foundation

// The Play build's settings_list and settings_set (core/settings/SelfConfig.kt,
// app/settings/SelfConfigImpl.kt and prompts/tools/settings_*.md @e1606772),
// carried by the chat's JSON command text like the skill tools, not by
// provider-native function calling. The App offers them only while the user's
// switch 允許渥屋助理改自己的設定 is on (SelfConfigurationStore).

/// One settings command. A missing or blank key or value is kept as nil so
/// the result can say so, like Play's missing_key and missing_value.
public enum SelfConfigurationCommand: Equatable, Sendable {
    case list
    case set(key: String?, value: String?)

    public static let listName = "settings_list"
    public static let setName = "settings_set"
    public static let toolNames: Set<String> = [listName, setName]
    static let maxCommandBytes = 4 * 1024

    public var toolName: String {
        switch self {
        case .list: return Self.listName
        case .set: return Self.setName
        }
    }

    /// Exactly one settings command, or nil. A single surrounding code fence
    /// is tolerated; any other key or a non-string argument is not.
    public static func parse(_ text: String) -> SelfConfigurationCommand? {
        let body = unfenced(text)
        guard body.utf8.count <= maxCommandBytes,
              let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              let action = object["action"] as? String, toolNames.contains(action) else { return nil }
        let keys = Set(object.keys)
        guard keys == ["action", "arguments"] || (action == listName && keys == ["action"]) else { return nil }
        let arguments: [String: Any]
        if let raw = object["arguments"] {
            guard let dictionary = raw as? [String: Any] else { return nil }
            arguments = dictionary
        } else {
            arguments = [:]
        }
        if action == listName { return arguments.isEmpty ? .list : nil }
        guard Set(arguments.keys).isSubset(of: ["key", "value"]) else { return nil }
        func field(_ name: String) -> (valid: Bool, text: String?) {
            guard let raw = arguments[name] else { return (true, nil) }
            guard let text = raw as? String else { return (false, nil) }
            return (true, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text)
        }
        let key = field("key"), value = field("value")
        guard key.valid, value.valid else { return nil }
        return .set(key: key.text, value: value.text)
    }

    static func unfenced(_ text: String) -> String {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.hasPrefix("```"), body.hasSuffix("```"), body.count > 6,
              let newline = body.firstIndex(of: "\n") else { return body }
        body = String(body[body.index(after: newline)...].dropLast(3))
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Runs one settings command against the store and returns Play's tool result
/// JSON ({"ok":true,...} or {"ok":false,"error","message","recoverable"}).
public enum SelfConfigurationTools {
    @MainActor public static func run(_ command: SelfConfigurationCommand, store: SelfConfigurationStore?) -> String {
        guard let store, store.assistantMayChangeSettings else { return notAllowed }
        switch command {
        case .list:
            let settings: [[String: Any]] = store.assistantOptions().map { option in
                var entry: [String: Any] = ["key": option.key, "label": option.label, "value": option.value]
                if !option.choices.isEmpty { entry["choices"] = option.choices }
                return entry
            }
            return json(["ok": true, "settings": settings])
        case .set(let key, let value):
            guard let key else { return failure("missing_key", "Give the setting key from settings_list.") }
            guard let value else { return failure("missing_value", "Give the new value.") }
            if let problem = store.setFromAssistant(key: key, value: value) { return failure("bad_value", problem) }
            let now = store.assistantOptions().first { $0.key == key }?.value ?? value
            return json(["ok": true, "key": key, "value": now])
        }
    }

    /// The switch was turned off after the tools were offered: nothing ran.
    public static let notAllowed = failure("not_allowed",
        "Nothing was changed: the user does not allow you to change your own settings now. They can allow it in 設定 › 任務執行 (Settings › Task running).")

    /// A command the host could not read; nothing ran.
    public static let invalidArguments = failure("invalid_arguments",
        "Nothing was changed: send exactly one settings_list or settings_set object as offered.")

    static func failure(_ error: String, _ message: String, recoverable: Bool = true) -> String {
        json(["ok": false, "error": error, "message": message, "recoverable": recoverable])
    }

    static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return "{\"ok\":false}"
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// How the commands are offered: Play's tool descriptions, for this app. One
/// difference is forced: Play's settings_set says what it is about to change
/// before it changes it, but here a command reply holds only the command, so
/// the model says what it changed afterwards (platform-diff.md B4e).
public enum SelfConfigurationPrompts {
    static let listCommand = #"{"action":"settings_list","arguments":{}}"#
    static let setCommand = #"{"action":"settings_set","arguments":{"key":"a key from settings_list","value":"one of that setting's choices"}}"#
    static let listHelp = "settings_list lists your own settings that may be changed: each key, a readable label, the current value and, when the value must be one of a few, the choices. Model, API keys, network access and anything that deletes data are never listed. Call it before settings_set, and only when the user asks to change how you behave (\"switch to dark mode\")."
    static let setHelp = "settings_set changes one of your own settings and returns its new value. Use exactly a key and a value from settings_list; never guess either. Change only what the user asked for. A reply that holds a command holds nothing else, so you cannot say first what you are about to change: after the change, tell the user what you changed and its new value; the appearance changes at once, keep_screen_on only from the next task. If the user asks for something that is not listed (model, API keys, network access, deleting data), say you cannot do it and that they can change it in Settings."

    /// Offered in an ordinary chat request, beside the skill tools.
    public static let offer = "Your own settings: the user allows you to read and change some of your own settings. When the user asks for that, reply with exactly one of these JSON objects and nothing else; the host runs it and gives you the result.\n"
        + [listCommand, listHelp, setCommand, setHelp].joined(separator: "\n")

    /// Offered inside a step that already runs the host's commands (the skill
    /// tools step, the MCP step): one part for each tool.
    public static let listInStep = "You may also read and change your own settings when the user asks: reply with exactly one of these JSON objects; the host runs it and gives you the result.\n"
        + listCommand + "\n" + listHelp
    public static let setInStep = setCommand + "\n" + setHelp
}
