import CoreFoundation
import Foundation

/// The native transcript accepts only the wire fields it can present safely.
/// HA rc.28 pins OpenMausBot b832de78c43c8d76e92d6f50fb1a8d33be364480.
/// WireMessage/WireTool and server/host/message-pages.ts define these activity fields.
struct BotNativeMessage: Identifiable, Equatable {
    /// The server reference is used only in the message-scoped POST, never as a URL or log value.
    enum Attachment: Equatable {
        case file(name: String, reference: String)
        case audio(transcript: String?, reference: String)

        var reference: String {
            switch self {
            case .file(_, let value), .audio(_, let value): return value
            }
        }
        var audioOnly: Bool {
            if case .audio = self { return true }
            return false
        }
        /// A filename only decides whether to offer the button; the response MIME and bytes are still checked.
        var isAudioCandidate: Bool {
            switch self {
            case .audio: return true
            case .file(let name, _):
                return ["mp3", "wav", "m4a"].contains((name as NSString).pathExtension.lowercased())
            }
        }
        /// A filename only offers preview; the response type and bytes still decide acceptance.
        var isCSVCandidate: Bool {
            if case .file(let name, _) = self { return (name as NSString).pathExtension.lowercased() == "csv" }
            return false
        }
        var csvSuggestedName: String? {
            if case .file(let name, _) = self, isCSVCandidate { return name }
            return nil
        }
    }
    struct Activity: Equatable {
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
    let attachments: [Attachment]
    let permitsAttachmentRequest: Bool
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
        var attachments: [Attachment] = []
        var unsupported = kind != "text" && activity == nil
        if let raw = row["attachments"], !(raw is NSNull) {
            if let list = raw as? [Any] {
                for item in list {
                    guard let fields = item as? [String: Any],
                          let reference = nonempty(fields["path"]), nonempty(fields["mime"]) != nil,
                          let attachmentKind = fields["kind"] as? String else { unsupported = true; continue }
                    switch attachmentKind {
                    case "file":
                        if let name = displayFilename(fields["name"]) { attachments.append(.file(name: name, reference: reference)) }
                        else { unsupported = true }
                    case "audio":
                        attachments.append(.audio(transcript: nonempty(fields["text"]), reference: reference))
                    default:
                        unsupported = true
                    }
                }
            } else { unsupported = true }
        }
        guard !text.isEmpty || activity != nil || !attachments.isEmpty || unsupported else { return nil }
        return BotNativeMessage(id: id, role: role, text: text, activity: activity,
                                attachments: attachments, permitsAttachmentRequest: role == "bot" && kind == "text",
                                hasUnsupportedContent: unsupported)
    }

    private static func displayFilename(_ value: Any?) -> String? {
        guard let name = value as? String else { return nil }
        let basename = name.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let scalars = basename.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !(0x202A...0x202E).contains($0.value)
                && !(0x2066...0x2069).contains($0.value)
        }
        let clean = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != ".", clean != ".." else { return nil }
        return String(clean.prefix(160))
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
