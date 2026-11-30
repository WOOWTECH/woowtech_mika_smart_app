import CoreFoundation
import Foundation

/// The native transcript accepts only the wire fields it can present safely.
/// HA rc.28 pins OpenMausBot b832de78c43c8d76e92d6f50fb1a8d33be364480.
/// WireMessage/WireTool and server/host/message-pages.ts define these activity fields.
struct BotNativeMessage: Identifiable {
    struct Activity {
        let name: String
        let summary: String?
        let output: String?
        let outputClipped: Bool
        let ok: Bool?
    }

    let id: String
    let role: String
    let text: String
    let activity: Activity?
    let hasUnsupportedContent: Bool

    static func parse(_ row: [String: Any]) -> BotNativeMessage? {
        guard let id = row["id"] as? String, let role = row["role"] as? String,
              ["user", "bot"].contains(role), let kind = row["kind"] as? String else { return nil }
        let text = row["text"] as? String ?? ""
        var activity: Activity?
        if kind == "activity", let tool = row["tool"] as? [String: Any],
           let toolName = nonempty(tool["name"]) {
            activity = Activity(name: nonempty(tool["label"]) ?? toolName, summary: nonempty(tool["summary"]),
                                output: nonempty(tool["output"]),
                                outputClipped: jsonBool(tool["clipped"]) == true,
                                ok: jsonBool(tool["ok"]))
        }
        let attachments = row["attachments"]
        let hasAttachments: Bool
        if attachments == nil || attachments is NSNull { hasAttachments = false }
        else if let list = attachments as? [Any] { hasAttachments = !list.isEmpty }
        else { hasAttachments = true }
        let unsupported = (kind != "text" && activity == nil) || hasAttachments
        guard !text.isEmpty || activity != nil || unsupported else { return nil }
        return BotNativeMessage(id: id, role: role, text: text, activity: activity, hasUnsupportedContent: unsupported)
    }

    private static func nonempty(_ value: Any?) -> String? {
        guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    private static func jsonBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}
