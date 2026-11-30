import Foundation

/// Which listed models "測試並儲存" tries first, and which one is the main
/// model by default (Android settings/ModelOptions.kt candidates and
/// defaultMain, woow.33). Only models that may be the main model (the list
/// does not say they can't call tools) and do not look like another purpose
/// (embeddings, reranking, speech, images, moderation…) take part: the
/// provider's own first (a family word in the id or display name), then the
/// ones the list says call tools. The provider's own go newest version first
/// (ModelVersion); the rest keep the list's order. Lists often put old models
/// first, and an old one may be gone; other vendors' version numbers are never
/// compared with each other.
public enum ModelCandidates {
    /// Android ProviderPreset.familyTokens by preset: the word the provider's
    /// own model names share. Services that host many vendors, and the ones
    /// people run themselves, have none.
    static let familyTokensByPreset: [String: [String]] = [
        "Anthropic": ["claude"], "Gemini": ["gemini"], "OpenAI": ["gpt"], "xAI": ["grok"], "Mistral": ["mistral"],
    ]

    /// The family words of the preset with this name.
    public static func familyTokens(preset name: String) -> [String] { familyTokensByPreset[name] ?? [] }

    /// Android ModelOptions.familyOf: the family words of the preset at this
    /// address; none when no preset is there.
    public static func familyTokens(at url: URL) -> [String] {
        ModelProviderPresets.preset(at: url).map { familyTokens(preset: $0.name) } ?? []
    }

    /// Android candidates: the models to try, in order.
    public static func ranked(_ models: [ListedModel], familyTokens: [String] = []) -> [String] {
        ranked(models.map(Option.init), familyTokens: familyTokens)
    }

    /// Android defaultMain: the first candidate, else the first model that may
    /// be the main model.
    public static func defaultMain(_ models: [ListedModel], familyTokens: [String] = []) -> String? {
        ranked(models, familyTokens: familyTokens).first ?? models.first { $0.tools != false }?.id
    }

    /// The model a test call tries when none is a candidate (Android probe's
    /// `options.firstOrNull()`): the first that may be the main model, else the first.
    static func fallback(_ models: [ListedModel]) -> String? {
        (models.first { $0.tools != false } ?? models.first)?.id
    }

    /// One listed model as the ranking reads it (Android ModelOption).
    struct Option {
        let id: String
        let displayName: String
        /// What the list says about tool calls; nil when it does not say.
        let tools: Bool?
        /// Whether the list says it is a chat model; nil when it does not say.
        let chat: Bool?

        init(id: String, displayName: String = "", tools: Bool? = nil, chat: Bool? = nil) {
            self.id = id; self.displayName = displayName; self.tools = tools; self.chat = chat
        }

        init(_ model: ListedModel) {
            self.init(id: model.id, displayName: model.displayName ?? "", tools: model.tools, chat: model.chat)
        }

        /// Android ModelOption.canBeMain: every preset takes tool calls as on.
        var canBeMain: Bool { tools != false }
    }

    static func ranked(_ options: [Option], familyTokens: [String]) -> [String] {
        let rows = options.enumerated().filter { $0.element.canBeMain && !looksNonChat($0.element) }.map { offset, option in
            (offset: offset, id: option.id, family: inFamily(option, familyTokens), toolsKnown: option.tools != nil,
             version: ModelVersion(option.id))
        }
        // Kotlin's sortedWith is stable; the list order breaks every tie here.
        return rows.sorted { a, b in
            if a.family != b.family { return a.family }
            if a.toolsKnown != b.toolsKnown { return a.toolsKnown }
            if a.family {
                let order = ModelVersion.newestFirst(a.version, b.version)
                if order != 0 { return order < 0 }
            }
            return a.offset < b.offset
        }.map(\.id)
    }

    private static func inFamily(_ option: Option, _ tokens: [String]) -> Bool {
        tokens.contains { token in
            option.id.range(of: token, options: .caseInsensitive) != nil
                || option.displayName.range(of: token, options: .caseInsensitive) != nil
        }
    }

    /// Android looksNonChat: what the list says, else a part of the name
    /// (split at anything but a letter or digit) starting with one of these words.
    static func looksNonChat(_ option: Option) -> Bool {
        if let chat = option.chat { return !chat }
        return option.id.lowercased().split(whereSeparator: { !isLetterOrDigit($0) })
            .contains { part in nonChatWords.contains { part.hasPrefix($0) } }
    }

    private static let nonChatWords = [
        "embed", "rerank", "tts", "whisper", "transcribe", "speech", "audio", "realtime", "image", "dall", "moderation", "ocr", "asr",
    ]

    static func isLetterOrDigit(_ character: Character) -> Bool {
        guard let ascii = character.asciiValue else { return false }
        return (97...122).contains(ascii) || (48...57).contains(ascii)
    }
}

/// Android ModelVersion: the version read from a model name, only to order
/// one provider's own models, never to rate a tier (flash, pro, lite…). The
/// name is split at anything but a lower-case letter, a digit or a dot:
/// - `numbers` is the first part that looks like a version: one or two digits
///   with decimals (`2.5`, `3.1`), letters before (`qwen3`, `v3.2`, `k2`,
///   `x4`) and one letter after (`4o`); one ending in b, k or m is a size or a
///   context length (`72b`, `8k`). One- or two-digit parts right after it are
///   minor versions (`claude-3-5` is 3.5).
/// - `date` is the other all-digit parts: year, month and day when one is a
///   four-digit year (`-2025-08-07`, `-09-2025`), otherwise the number as
///   written (`-0827`, `-20241022`, `-001`; six digits alone read as a date in
///   the 2000s).
/// - `stage`: 0 a release, 1 a moving alias (`latest`), 2 a preview or an
///   experiment (`preview`, `exp`, `beta`, `alpha`, `rc`…).
/// Neither numbers nor a date: unreadable (`parsed` is false).
struct ModelVersion: Equatable {
    let numbers: [Int]
    let stage: Int
    let date: Int64?

    var parsed: Bool { !numbers.isEmpty || date != nil }

    init(numbers: [Int], stage: Int, date: Int64?) {
        self.numbers = numbers; self.stage = stage; self.date = date
    }

    init(_ id: String) {
        let parts = id.lowercased().split(whereSeparator: { !ModelCandidates.isLetterOrDigit($0) && $0 != "." }).map(String.init)
        var numbers: [Int] = []
        var at = -1
        for (index, part) in parts.enumerated() {
            guard let version = Self.versionPart(part) else { continue }
            numbers = version
            at = index
            break
        }
        var end = at + 1
        if at >= 0 && numbers.count == 1 {
            // A minor version after a dash: claude-3-5, seed-1-6.
            while end < parts.count, numbers.count < 3, Self.isMinor(parts[end]) {
                numbers.append(Int(parts[end]) ?? 0)
                end += 1
            }
        }
        let rest = parts.enumerated().filter { $0.offset < at || $0.offset >= end }.map(\.element)
        let stage: Int
        if rest.contains(where: { part in Self.preRelease.contains { part.hasPrefix($0) } }) { stage = 2 }
        else if rest.contains("latest") { stage = 1 }
        else { stage = 0 }
        self.init(numbers: numbers, stage: stage, date: Self.date(rest.filter { !$0.isEmpty && $0.allSatisfy(\.isASCIIDigit) }))
    }

    /// Android NEWEST_FIRST, negative when `a` goes first: readable before
    /// unreadable; a higher version first; at the same version a release, an
    /// alias, then a preview; within those no date (usually the newest
    /// snapshot) first, then the newest date.
    static func newestFirst(_ a: ModelVersion, _ b: ModelVersion) -> Int {
        if a.parsed != b.parsed { return a.parsed ? -1 : 1 }
        guard a.parsed else { return 0 }
        let numbers = compare(b.numbers, a.numbers)
        if numbers != 0 { return numbers }
        if a.stage != b.stage { return a.stage < b.stage ? -1 : 1 }
        let left = b.date ?? .max, right = a.date ?? .max
        return left == right ? 0 : (left < right ? -1 : 1)
    }

    private static func compare(_ a: [Int], _ b: [Int]) -> Int {
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }

    /// Android VERSION.matchEntire, `([a-z]*)((?:0|[1-9]\d?)(?:\.\d{1,3})*)([a-z]?)`,
    /// skipping a size suffix: the version's numbers, or nil.
    static func versionPart(_ part: String) -> [Int]? {
        let bytes = Array(part.utf8)
        var index = 0
        func digit(_ at: Int) -> Int? { at < bytes.count && (48...57).contains(bytes[at]) ? Int(bytes[at] - 48) : nil }
        while index < bytes.count, (97...122).contains(bytes[index]) { index += 1 }
        guard let first = digit(index) else { return nil }
        index += 1
        var major = first
        if first != 0, let second = digit(index) { major = major * 10 + second; index += 1 }
        var numbers = [major]
        while index < bytes.count, bytes[index] == 46 {
            var value = 0, count = 0
            index += 1
            while count < 3, let next = digit(index) { value = value * 10 + next; index += 1; count += 1 }
            guard count > 0 else { return nil }
            numbers.append(value)
        }
        if index == bytes.count { return numbers }
        guard index == bytes.count - 1, (97...122).contains(bytes[index]) else { return nil }
        return [98, 107, 109].contains(bytes[index]) ? nil : numbers
    }

    /// Android MINOR, `[1-9]?\d`.
    private static func isMinor(_ part: String) -> Bool {
        let bytes = Array(part.utf8)
        guard bytes.allSatisfy({ (48...57).contains($0) }) else { return false }
        return bytes.count == 1 || (bytes.count == 2 && bytes[0] != 48)
    }

    private static let preRelease = ["preview", "exp", "beta", "alpha", "rc", "dev", "test"]

    private static func date(_ digits: [String]) -> Int64? {
        guard !digits.isEmpty else { return nil }
        if let year = digits.first(where: { $0.count == 4 && (1990...2099).contains(Int($0) ?? 0) }) {
            var rest = digits
            if let found = rest.firstIndex(of: year) { rest.remove(at: found) }
            let monthDay = rest.prefix(2).map { Int64($0.prefix(2)) ?? 0 }
            let yearValue: Int64 = Int64(year) ?? 0
            let month: Int64 = monthDay.first ?? 0
            let day: Int64 = monthDay.dropFirst().first ?? 0
            return yearValue * 10_000 + month * 100 + day
        }
        let joined = String(digits.joined().prefix(14))
        let value = Int64(joined) ?? 0
        return digits.count == 1 && joined.count == 6 ? 20_000_000 + value : value
    }
}

private extension Character {
    var isASCIIDigit: Bool { asciiValue.map { (48...57).contains($0) } ?? false }
}
