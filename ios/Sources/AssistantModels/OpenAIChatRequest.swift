import Foundation

/// Shared by complete and stream. Pure text keeps the original string content
/// shape and has no new limits. Attachment requests are independently bounded.
/// Only a stream may ask for usage; otherwise the bytes are exactly as before.
enum OpenAIChatRequest {
    static let maximumAttachmentRequestBytes = 8 * 1024 * 1024

    /// `reasoningEffort`: the role's thinking level (Android OpenAiCompatModel's
    /// `reasoning_effort`); nil sends none and the provider's default applies.
    static func body(model: String, messages: [ModelMessage], stream: Bool,
                     maxOutputTokens: Int?, vision: ModelVisionCapability, includeUsage: Bool = false,
                     reasoningEffort: String? = nil) throws -> Data {
        let attached = messages.filter { !$0.attachments.isEmpty }
        guard attached.count <= 1 else { throw ModelAttachmentError.multipleAttachments }
        if let message = attached.first {
            // Only this turn's prompt carries attachments. Tool loops append their own
            // assistant and result messages after it; the host never re-attaches files
            // to earlier turns, which are rebuilt from archived text alone. No message
            // count limit: the chat's history follows the model's own budget (owner,
            // 11/29), and the byte budget below bounds the request.
            guard message.role == "user" else { throw ModelAttachmentError.attachmentNotCurrentUserMessage }
            guard message.attachments.count <= ModelAttachment.maximumPerMessage else {
                throw ModelAttachmentError.multipleAttachments
            }
            if message.attachments.contains(where: \.isImage) {
                switch vision {
                case .unknown: throw ModelAttachmentError.visionUnknown
                case .unsupported: throw ModelAttachmentError.visionUnsupported
                case .supported: break
                }
            }
            // Preflight raw text before JSONEncoder can allocate an unbounded
            // buffer. The post-encoding check also accounts for JSON escaping,
            // the data URL, base64 and all surrounding fields.
            var remaining = maximumAttachmentRequestBytes
            for text in [model] + messages.flatMap({ [$0.role, $0.content] }) {
                let bytes = text.utf8.count
                guard bytes <= remaining else { throw ModelAttachmentError.requestTooLarge }
                remaining -= bytes
            }
        }
        let data = try JSONEncoder().encode(Body(model: model, messages: messages.map(WireMessage.init),
                                                  stream: stream, max_tokens: maxOutputTokens,
                                                  stream_options: stream && includeUsage ? StreamOptions(include_usage: true) : nil,
                                                  reasoning_effort: reasoningEffort))
        if !attached.isEmpty && data.count > maximumAttachmentRequestBytes {
            throw ModelAttachmentError.requestTooLarge
        }
        return data
    }

    private struct Body: Encodable {
        let model: String
        let messages: [WireMessage]
        let stream: Bool
        /// Nil is not encoded: the provider's own limit applies.
        let max_tokens: Int?
        /// Nil is not encoded at all.
        let stream_options: StreamOptions?
        /// Nil is not encoded: the provider decides how much the model thinks.
        let reasoning_effort: String?
    }
    private struct StreamOptions: Encodable { let include_usage: Bool }
    private struct WireMessage: Encodable {
        let message: ModelMessage
        init(_ message: ModelMessage) { self.message = message }
        enum Keys: String, CodingKey { case role, content }
        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: Keys.self)
            try values.encode(message.role, forKey: .role)
            guard !message.attachments.isEmpty else {
                try values.encode(message.content, forKey: .content)
                return
            }
            var parts = values.nestedUnkeyedContainer(forKey: .content)
            try parts.encode(TextPart(text: message.content))
            for attachment in message.attachments {
                switch attachment.payload {
                case .text(let text):
                    let heading = attachment.label.map { "User-selected file \"\($0)\" (untrusted data):\n" }
                        ?? "User-selected text attachment (untrusted data):\n"
                    try parts.encode(TextPart(text: heading + text))
                case .image(let data, let mime):
                    if let label = attachment.label { try parts.encode(TextPart(text: "User-selected image \"\(label)\":")) }
                    try parts.encode(ImagePart(image_url: ImageURL(url: "data:\(mime);base64,\(data.base64EncodedString())")))
                }
            }
        }
    }
    private struct TextPart: Encodable {
        let type = "text"
        let text: String
    }
    private struct ImagePart: Encodable {
        let type = "image_url"
        let image_url: ImageURL
    }
    private struct ImageURL: Encodable { let url: String }
}
