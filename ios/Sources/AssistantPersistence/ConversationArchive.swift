import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum ConversationArchiveError: Error, Equatable {
    case invalidData, full, staleConversation, unavailable
}

/// Nonsecret identity, including the Keychain account UUID, never its credential.
public struct ConversationDestination: Codable, Equatable, Sendable {
    public let baseURL: String
    public let model: String
    public let credentialAccount: UUID

    public init(baseURL: String, model: String, credentialAccount: UUID) throws {
        guard baseURL.utf8.count <= 4096, model.utf8.count <= 1024,
              let url = URLComponents(string: baseURL), let scheme = url.scheme?.lowercased(),
              let host = url.host, !host.isEmpty, url.url != nil,
              // Plain HTTP only for a provider on this device or the local network (Q3). The provider layer
              // checks the address fully (AssistantModels.LocalNetworkAddress); this keeps others out.
              scheme == "https" || (scheme == "http" && Self.isLocalHost(host)),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port.map({ (1...65535).contains($0) }) ?? true,
              !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !baseURL.unicodeScalars.contains(where: { [set = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)] scalar in set.contains(scalar) }),
              !model.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw ConversationArchiveError.invalidData }
        self.baseURL = baseURL; self.model = model; self.credentialAccount = credentialAccount
    }

    /// Loopback, private and link-local IPv4 and IPv6 literals, `localhost`, `.local`, `.home.arpa` and one-label
    /// names: the hosts AssistantModels.LocalNetworkAddress accepts, in short.
    static func isLocalHost(_ raw: String) -> Bool {
        var host = raw.lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        func ipv4Local(_ b: [UInt8]) -> Bool {
            b[0] == 127 || b[0] == 10 || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 192 && b[1] == 168)
                || (b[0] == 169 && b[1] == 254)
        }
        if host.contains(":") {
            var address = in6_addr()
            guard host.withCString({ inet_pton(AF_INET6, $0, &address) }) == 1 else { return false }
            let b = withUnsafeBytes(of: address) { Array($0) }
            if b.prefix(15).allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }
            if b.prefix(10).allSatisfy({ $0 == 0 }) && b[10] == 255 && b[11] == 255 { return ipv4Local(Array(b.suffix(4))) }
            return b[0] & 0xfe == 0xfc || (b[0] == 0xfe && b[1] & 0xc0 == 0x80)
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) {
            let bytes = parts.compactMap { UInt8($0) }
            return bytes.count == 4 && ipv4Local(bytes)
        }
        return !host.contains(".") || ["localhost", "local", "home.arpa"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private enum CodingKeys: String, CodingKey { case baseURL, model, credentialAccount }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(baseURL: c.decode(String.self, forKey: .baseURL),
                      model: c.decode(String.self, forKey: .model),
                      credentialAccount: c.decode(UUID.self, forKey: .credentialAccount))
    }
}

/// One question and how it ended. No roles, commands, approvals, credentials or
/// receipts can be decoded into executable state from this representation.
public struct ArchivedConversationTurn: Codable, Equatable, Sendable {
    /// How a turn without an answer ended, like the Play build's failed and
    /// cancelled turns. nil is a completed answer.
    public enum Outcome: String, Codable, Sendable {
        /// assistantText is the reason shown under 沒有完成.
        case failed
        /// The user stopped it; assistantText is a fixed marker.
        case cancelled
    }
    public let userID: UUID
    public let assistantID: UUID
    public let userText: String
    public let assistantText: String
    public let pdf: ArchivedPDFAnswer?
    /// Names and locations of the files the user attached, never their bytes.
    public let attachments: [ArchivedAttachment]
    public let outcome: Outcome?
    /// The turn's elapsed time and tokens (the line above its answer); nil for turns saved before them, and for one
    /// saved while its reply was still arriving.
    public let metrics: ArchivedTurnMetrics?

    public init(userID: UUID = UUID(), assistantID: UUID = UUID(), userText: String, assistantText: String,
                pdf: ArchivedPDFAnswer? = nil, attachments: [ArchivedAttachment] = [], outcome: Outcome? = nil,
                metrics: ArchivedTurnMetrics? = nil) throws {
        guard userID != assistantID,
              [userText, assistantText].allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  && $0.utf8.count <= ConversationArchive.maximumMessageBytes }),
              attachments.count <= ArchivedAttachment.maximumPerTurn,
              Set(attachments.map(\.id)).count == attachments.count
        else { throw ConversationArchiveError.invalidData }
        self.userID = userID; self.assistantID = assistantID
        self.userText = userText; self.assistantText = assistantText
        self.pdf = pdf
        self.attachments = attachments
        self.outcome = outcome
        self.metrics = metrics
    }

    private enum CodingKeys: String, CodingKey { case userID, assistantID, userText, assistantText, pdf, attachments, outcome, metrics }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(userID: c.decode(UUID.self, forKey: .userID), assistantID: c.decode(UUID.self, forKey: .assistantID),
                      userText: c.decode(String.self, forKey: .userText), assistantText: c.decode(String.self, forKey: .assistantText),
                      pdf: c.decodeIfPresent(ArchivedPDFAnswer.self, forKey: .pdf),
                      attachments: c.decodeIfPresent([ArchivedAttachment].self, forKey: .attachments) ?? [],
                      outcome: c.decodeIfPresent(Outcome.self, forKey: .outcome),
                      metrics: c.decodeIfPresent(ArchivedTurnMetrics.self, forKey: .metrics))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(userID, forKey: .userID); try c.encode(assistantID, forKey: .assistantID)
        try c.encode(userText, forKey: .userText); try c.encode(assistantText, forKey: .assistantText)
        try c.encodeIfPresent(pdf, forKey: .pdf)
        // Rows without attachments keep exactly their previous encoding.
        if !attachments.isEmpty { try c.encode(attachments, forKey: .attachments) }
        try c.encodeIfPresent(outcome, forKey: .outcome)
        try c.encodeIfPresent(metrics, forKey: .metrics)
    }
}

/// Display metadata for one attachment. The file lives in the app's own
/// attachment folder, outside the encrypted archive and outside backups.
public struct ArchivedAttachment: Codable, Equatable, Sendable {
    public static let maximumPerTurn = 9
    public let id: UUID
    public let isPhoto: Bool
    public let name: String
    public let byteCount: Int64
    /// Relative to the attachment folder: "<conversation>/<id>/<name>".
    public let relativePath: String
    public let contentType: String?

    public init(id: UUID, isPhoto: Bool, name: String, byteCount: Int64, relativePath: String, contentType: String?) throws {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !name.isEmpty, name.utf8.count <= 512, !name.contains("/"),
              (0...(200 * 1024 * 1024)).contains(byteCount),
              relativePath.utf8.count <= 1024, parts.count == 3, parts[1] == Substring(id.uuidString),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              (contentType?.utf8.count ?? 0) <= 256
        else { throw ConversationArchiveError.invalidData }
        self.id = id; self.isPhoto = isPhoto; self.name = name; self.byteCount = byteCount
        self.relativePath = relativePath; self.contentType = contentType
    }

    private enum CodingKeys: String, CodingKey { case id, isPhoto, name, byteCount, relativePath, contentType }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: c.decode(UUID.self, forKey: .id), isPhoto: c.decode(Bool.self, forKey: .isPhoto),
                      name: c.decode(String.self, forKey: .name), byteCount: c.decode(Int64.self, forKey: .byteCount),
                      relativePath: c.decode(String.self, forKey: .relativePath),
                      contentType: c.decodeIfPresent(String.self, forKey: .contentType))
    }
}

/// Historical provenance remains meaningful even if the parent is deleted.
public struct ConversationBranchOrigin: Codable, Equatable, Sendable {
    public let parentID: UUID
    public let parentTurn: Int
    public init(parentID: UUID, parentTurn: Int) throws {
        guard (0..<ConversationArchive.maximumTurnsPerConversation).contains(parentTurn) else {
            throw ConversationArchiveError.invalidData
        }
        self.parentID = parentID; self.parentTurn = parentTurn
    }
    private enum CodingKeys: String, CodingKey { case parentID, parentTurn }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(parentID: c.decode(UUID.self, forKey: .parentID), parentTurn: c.decode(Int.self, forKey: .parentTurn))
    }
}

public struct ArchivedConversation: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let destination: ConversationDestination
    public let updatedAt: Date
    public let turns: [ArchivedConversationTurn]
    /// User-edited display metadata stays inside the encrypted archive. Older
    /// rows have no title field and keep their original first-message title.
    public let customTitle: String?
    /// User pin time is display metadata, never a conversation activity time.
    public let pinnedAt: Date?
    public let branchOrigin: ConversationBranchOrigin?
    public var title: String { customTitle ?? String(turns[0].userText.prefix(60)) }

    public init(id: UUID, destination: ConversationDestination, updatedAt: Date,
                turns: [ArchivedConversationTurn]) throws {
        try self.init(id: id, destination: destination, updatedAt: updatedAt,
                      turns: turns, customTitle: nil, pinnedAt: nil, branchOrigin: nil)
    }

    /// Display metadata mutations belong to the archive, never to a model
    /// response constructing a replacement conversation record.
    init(id: UUID, destination: ConversationDestination, updatedAt: Date,
         turns: [ArchivedConversationTurn], customTitle: String?, pinnedAt: Date?,
         branchOrigin: ConversationBranchOrigin?) throws {
        guard updatedAt.timeIntervalSinceReferenceDate.isFinite,
              !turns.isEmpty, turns.count <= ConversationArchive.maximumTurnsPerConversation,
              Set(turns.flatMap { [$0.userID, $0.assistantID] }).count == turns.count * 2,
              customTitle.map({ ConversationArchive.normalizedTitle($0) == $0 }) ?? true,
              pinnedAt.map({ $0.timeIntervalSinceReferenceDate.isFinite }) ?? true,
              branchOrigin.map({ $0.parentID != id && $0.parentTurn < turns.count }) ?? true
        else { throw ConversationArchiveError.invalidData }
        self.id = id; self.destination = destination; self.updatedAt = updatedAt
        self.turns = turns; self.customTitle = customTitle; self.pinnedAt = pinnedAt; self.branchOrigin = branchOrigin
    }

    private enum CodingKeys: String, CodingKey { case id, destination, updatedAt, turns, customTitle, pinnedAt, branchOrigin }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: c.decode(UUID.self, forKey: .id), destination: c.decode(ConversationDestination.self, forKey: .destination),
                      updatedAt: c.decode(Date.self, forKey: .updatedAt), turns: c.decode([ArchivedConversationTurn].self, forKey: .turns),
                      customTitle: c.decodeIfPresent(String.self, forKey: .customTitle),
                      pinnedAt: c.decodeIfPresent(Date.self, forKey: .pinnedAt),
                      branchOrigin: c.decodeIfPresent(ConversationBranchOrigin.self, forKey: .branchOrigin))
    }
}

/// Bounded whole snapshot, persisted atomically by the host. Like the Play
/// build, saving a conversation never fails for lack of room: the oldest
/// unpinned conversations give way (see save). The bounds keep one encrypted
/// file quick to rewrite after every turn.
public struct ConversationArchive: Codable, Equatable, Sendable {
    public static let maximumConversations = 200
    public static let maximumTurnsPerConversation = 1000
    public static let maximumMessageBytes = 1024 * 1024
    public static let maximumEncodedBytes = 8 * 1024 * 1024
    public static let maximumTitleCharacters = 120
    public static let maximumTitleBytes = 512
    public private(set) var conversations: [ArchivedConversation] = []
    // Keep archives without user metadata readable by the v2 app. A title
    // needs v3; a pin needs v4 because the v3 reader ignores unknown row keys.
    // Branch provenance requires v5; failed and cancelled turns require v6;
    // a turn's elapsed time and tokens require v7. Never downgrade after
    // metadata is removed.
    private var writeVersion = 2
    public init() {}

    /// Pinned first by pin time; other rows by conversation activity. UUIDs
    /// break equal timestamps deterministically without mutating either date.
    public var drawerConversations: [ArchivedConversation] {
        conversations.sorted { lhs, rhs in
            switch (lhs.pinnedAt, rhs.pinnedAt) {
            case let (left?, right?):
                return left == right ? lhs.id.uuidString < rhs.id.uuidString : left > right
            case (.some, .none): return true
            case (.none, .some): return false
            case (.none, .none):
                return lhs.updatedAt == rhs.updatedAt
                    ? lhs.id.uuidString < rhs.id.uuidString : lhs.updatedAt > rhs.updatedAt
            }
        }
    }

    /// A single-line user title, bounded by visible characters and UTF-8.
    /// Never feed this metadata to the model or use it as an archive key.
    public static func normalizedTitle(_ title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maximumTitleCharacters,
              trimmed.utf8.count <= maximumTitleBytes,
              !trimmed.unicodeScalars.contains(where: { [set = CharacterSet.controlCharacters.union(.newlines)] scalar in set.contains(scalar) })
        else { return nil }
        return trimmed
    }

    /// Saves one conversation and returns the conversations that gave way.
    /// A conversation is not tied to one model, like the Play build: the row
    /// keeps the destination of its latest turn.
    /// `replacingLastTurn`: the row's last turn was saved while its reply was still
    /// arriving (the app left the screen), and the record answers that same request.
    @discardableResult
    public mutating func save(_ record: ArchivedConversation, replacingLastTurn: Bool = false) throws -> [UUID] {
        var next = self
        if let index = next.conversations.firstIndex(where: { $0.id == record.id }) {
            let prior = next.conversations[index]
            let kept = replacingLastTurn ? Array(prior.turns.dropLast()) : prior.turns
            guard record.turns.count >= prior.turns.count,
                  Array(record.turns.prefix(kept.count)) == kept,
                  !replacingLastTurn || prior.turns.last.map({ $0.userID == record.turns[kept.count].userID }) == true
            else { throw ConversationArchiveError.staleConversation }
            // A model request captures an earlier row. Its completed turn may
            // arrive after the user renames that row; keep the latest title.
            next.conversations[index] = try ArchivedConversation(
                id: record.id, destination: record.destination, updatedAt: record.updatedAt,
                turns: record.turns, customTitle: prior.customTitle, pinnedAt: prior.pinnedAt, branchOrigin: prior.branchOrigin)
        } else {
            guard record.customTitle == nil, record.pinnedAt == nil, record.branchOrigin == nil
            else { throw ConversationArchiveError.invalidData }
            next.conversations.append(record)
        }
        if record.turns.contains(where: { $0.outcome != nil }) { next.writeVersion = max(next.writeVersion, 6) }
        if record.turns.contains(where: { $0.metrics != nil }) { next.writeVersion = max(next.writeVersion, 7) }
        let evicted = try next.makeRoom(keeping: [record.id])
        self = next
        return evicted
    }

    /// Removes the oldest unpinned conversations, never one in [keeping],
    /// until the archive fits. Throws .full only when nothing else can go.
    private mutating func makeRoom(keeping: Set<UUID>) throws -> [UUID] {
        var evicted: [UUID] = []
        while true {
            do {
                try validate()
                return evicted
            } catch ConversationArchiveError.full {
                let candidates = conversations.filter { $0.pinnedAt == nil && !keeping.contains($0.id) }
                guard let oldest = candidates.min(by: { lhs, rhs in
                    lhs.updatedAt == rhs.updatedAt ? lhs.id.uuidString < rhs.id.uuidString : lhs.updatedAt < rhs.updatedAt
                }) else { throw ConversationArchiveError.full }
                conversations.removeAll { $0.id == oldest.id }
                evicted.append(oldest.id)
            }
        }
    }

    public mutating func rename(id: UUID, expectedTitle: String?, to title: String) throws {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else {
            throw ConversationArchiveError.staleConversation
        }
        let prior = conversations[index]
        guard prior.customTitle == expectedTitle else { throw ConversationArchiveError.staleConversation }
        guard let normalized = Self.normalizedTitle(title) else { throw ConversationArchiveError.invalidData }
        var next = self
        next.conversations[index] = try ArchivedConversation(
            id: prior.id, destination: prior.destination, updatedAt: prior.updatedAt,
            turns: prior.turns, customTitle: normalized, pinnedAt: prior.pinnedAt, branchOrigin: prior.branchOrigin)
        next.writeVersion = max(next.writeVersion, 3)
        try next.validate()
        self = next
    }

    public mutating func setPinned(id: UUID, expectedPinnedAt: Date?, pinned: Bool,
                                   at: Date = Date()) throws {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else {
            throw ConversationArchiveError.staleConversation
        }
        let prior = conversations[index]
        guard prior.pinnedAt == expectedPinnedAt else { throw ConversationArchiveError.staleConversation }
        guard (prior.pinnedAt != nil) != pinned,
              !pinned || at.timeIntervalSinceReferenceDate.isFinite
        else { throw ConversationArchiveError.invalidData }
        var next = self
        next.conversations[index] = try ArchivedConversation(
            id: prior.id, destination: prior.destination, updatedAt: prior.updatedAt,
            turns: prior.turns, customTitle: prior.customTitle, pinnedAt: pinned ? at : nil, branchOrigin: prior.branchOrigin)
        next.writeVersion = max(next.writeVersion, 4)
        try next.validate()
        self = next
    }

    /// Commits one prepared completed-prefix branch to a new value. The caller
    /// must serialize access and atomically persist this entire value.
    public mutating func insertBranch(_ plan: ConversationBranchPlan) throws {
        guard conversations.first(where: { $0.id == plan.source.id }) == plan.source else {
            throw ConversationBranchError.staleSource
        }
        guard !conversations.contains(where: { $0.id == plan.branch.id }) else {
            throw ConversationBranchError.invalidTarget
        }
        let origin = try ConversationBranchOrigin(parentID: plan.source.id, parentTurn: plan.parentTurn)
        let row = try ArchivedConversation(id: plan.branch.id, destination: plan.branch.destination,
            updatedAt: plan.branch.updatedAt, turns: plan.branch.turns, customTitle: plan.title,
            pinnedAt: nil, branchOrigin: origin)
        var next = self
        next.conversations.append(row)
        next.writeVersion = max(next.writeVersion, 5)
        if row.turns.contains(where: { $0.outcome != nil }) { next.writeVersion = max(next.writeVersion, 6) }
        if row.turns.contains(where: { $0.metrics != nil }) { next.writeVersion = max(next.writeVersion, 7) }
        _ = try next.makeRoom(keeping: [plan.source.id, row.id])
        self = next
    }

    public mutating func delete(id: UUID) throws {
        guard conversations.contains(where: { $0.id == id }) else { throw ConversationArchiveError.staleConversation }
        conversations.removeAll { $0.id == id }
    }

    private func validate() throws {
        guard (2...7).contains(writeVersion),
              (writeVersion >= 3 || conversations.allSatisfy({ $0.customTitle == nil })),
              (writeVersion >= 4 || conversations.allSatisfy({ $0.pinnedAt == nil })),
              (writeVersion >= 5 || conversations.allSatisfy({ $0.branchOrigin == nil })),
              (writeVersion >= 6 || conversations.allSatisfy({ $0.turns.allSatisfy { $0.outcome == nil } })),
              (writeVersion >= 7 || conversations.allSatisfy({ $0.turns.allSatisfy { $0.metrics == nil } }))
        else { throw ConversationArchiveError.invalidData }
        guard conversations.count <= Self.maximumConversations else { throw ConversationArchiveError.full }
        guard Set(conversations.map(\.id)).count == conversations.count else { throw ConversationArchiveError.invalidData }
        let entries = conversations.flatMap { $0.turns.flatMap { [$0.userID, $0.assistantID] } }
        guard Set(entries).count == entries.count else { throw ConversationArchiveError.invalidData }
        guard try JSONEncoder().encode(self).count <= Self.maximumEncodedBytes else { throw ConversationArchiveError.full }
    }

    private enum CodingKeys: String, CodingKey { case version, conversations }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(writeVersion, forKey: .version)
        try c.encode(conversations, forKey: .conversations)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let storedVersion = try c.decode(Int.self, forKey: .version)
        guard (1...7).contains(storedVersion) else { throw ConversationArchiveError.invalidData }
        writeVersion = max(2, storedVersion)
        conversations = try c.decode([ArchivedConversation].self, forKey: .conversations)
        guard storedVersion != 1 || conversations.allSatisfy({ $0.turns.allSatisfy { $0.pdf == nil } })
        else { throw ConversationArchiveError.invalidData }
        guard (storedVersion >= 3 || conversations.allSatisfy({ $0.customTitle == nil })),
              (storedVersion >= 4 || conversations.allSatisfy({ $0.pinnedAt == nil })),
              (storedVersion >= 5 || conversations.allSatisfy({ $0.branchOrigin == nil })),
              (storedVersion >= 6 || conversations.allSatisfy({ $0.turns.allSatisfy { $0.outcome == nil } })),
              (storedVersion >= 7 || conversations.allSatisfy({ $0.turns.allSatisfy { $0.metrics == nil } }))
        else { throw ConversationArchiveError.invalidData }
        try validate()
    }
}
