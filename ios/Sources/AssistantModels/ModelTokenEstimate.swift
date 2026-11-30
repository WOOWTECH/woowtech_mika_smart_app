import Foundation

/// A rough count without a tokenizer, as Android's core TokenEstimate
/// (core/agent/TokenEstimate.kt): other characters / 4 plus Han × 0.75; a
/// picture of known size width × height / 750, otherwise 1000. Only used to
/// decide when to compress and what fits; CJK punctuation, full-width forms,
/// kana and hangul count like Han.
public enum ModelTokenEstimate {
    /// A picture whose size is not known.
    public static let imageTokens = 1000
    /// Most providers' measure (about 28 × 28 pixels a token).
    public static let pixelsPerToken = 750.0
    public static let minimumScale = 0.5
    public static let maximumScale = 3.0
    private static let smoothing = 0.3

    public static func of(_ text: String) -> Int { Int(characters(text).rounded(.up)) }

    /// The messages' text, their text attachments, and 1000 for each picture.
    public static func of(_ messages: [ModelMessage]) -> Int {
        var images = 0
        var text = 0.0
        for message in messages {
            text += characters(message.content)
            for attachment in message.attachments {
                switch attachment.payload {
                case .image: images += imageTokens
                case .text(let content): text += characters(content)
                }
            }
        }
        return images + Int(text.rounded(.up))
    }

    /// A `width` × `height` picture; 1000 when the size is not known.
    public static func image(width: Int, height: Int) -> Int {
        guard width > 0, height > 0 else { return imageTokens }
        return Int((Double(width) * Double(height) / pixelsPerToken).rounded(.up))
    }

    /// The "reported / estimated" ratio after one more reply: this one's ratio
    /// when there was none, else blended with the earlier one; kept between 0.5
    /// and 3 so one odd report cannot pull the estimate far.
    public static func calibrated(previous: Double?, estimated: Int, actual: Int) -> Double {
        guard estimated > 0, actual > 0 else { return previous ?? 1 }
        let ratio = Double(actual) / Double(estimated)
        let next = previous.map { $0 * (1 - smoothing) + ratio * smoothing } ?? ratio
        return min(max(next, minimumScale), maximumScale)
    }

    /// The longest start of `text` within `maxTokens`, then `hint`.
    public static func clip(_ text: String, maxTokens: Int, hint: String = "…") -> String {
        guard maxTokens > 0, !text.isEmpty else { return "" }
        if of(text) <= maxTokens { return text }
        let room = Double(maxTokens - of(hint))
        guard room > 0 else { return hint }
        var kept = String.UnicodeScalarView(), used = 0.0
        for scalar in text.unicodeScalars {
            let cost = wide(scalar) ? 0.75 : 0.25
            if used + cost > room { break }
            kept.append(scalar); used += cost
        }
        return String(kept) + hint
    }

    static func characters(_ text: String) -> Double {
        var han = 0, other = 0
        for scalar in text.unicodeScalars {
            if wide(scalar) { han += 1 } else { other += 1 }
        }
        return Double(han) * 0.75 + Double(other) / 4
    }

    /// Android's Han, Hiragana, Katakana and Hangul scripts, and the CJK
    /// Symbols and Punctuation and Halfwidth and Fullwidth Forms blocks.
    static func wide(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        switch v {
        // CJK Symbols and Punctuation; Halfwidth and Fullwidth Forms.
        case 0x3000...0x303F, 0xFF00...0xFFEF: return true
        // Han: radicals, Kangxi, ideographs and their extensions, compatibility ideographs.
        case 0x2E80...0x2E99, 0x2E9B...0x2EF3, 0x2F00...0x2FD5, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xF900...0xFA6D, 0xFA70...0xFAD9, 0x16FE2...0x16FE3, 0x16FF0...0x16FF1, 0x20000...0x3FFFF:
            return true
        // Hiragana (U+3099–U+309C are shared marks, not Hiragana).
        case 0x3041...0x3096, 0x309D...0x309F, 0x1B001...0x1B11F, 0x1B132, 0x1B150...0x1B152, 0x1F200: return true
        // Katakana (U+30A0, U+30FB and U+30FC are shared marks, not Katakana).
        case 0x30A1...0x30FA, 0x30FD...0x30FF, 0x31F0...0x31FF, 0x32D0...0x32FE, 0x3300...0x3357,
             0x1AFF0...0x1AFFE, 0x1B000, 0x1B120...0x1B122, 0x1B155, 0x1B164...0x1B167:
            return true
        // Hangul: jamo, compatibility jamo, parenthesized and circled, extended, syllables.
        case 0x1100...0x11FF, 0x3131...0x318E, 0x3200...0x321E, 0x3260...0x327E, 0xA960...0xA97C,
             0xAC00...0xD7A3, 0xD7B0...0xD7C6, 0xD7CB...0xD7FB:
            return true
        default: return false
        }
    }
}
