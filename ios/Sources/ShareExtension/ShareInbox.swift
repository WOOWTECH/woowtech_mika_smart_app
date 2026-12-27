import Foundation

// Stage A share-in skeleton (12/27): built only by project-share-preview.yml for the simulator. Not compiled into the
// App Store app; Play has no share-in yet (owner 12/25, iOS question 4). When the app side is written, move this file
// to AssistantPersistence (extension-safe APIs only) so the app and the extension share one definition.

/// What one share left for the app. The extension writes the files first, this manifest last, then moves the folder
/// from `incoming/` to `pending/`, so the app only ever sees complete items.
struct ShareInboxManifest: Codable, Equatable {
    struct File: Codable, Equatable {
        var name: String
        /// Relative to the item's folder.
        var relativePath: String
        var byteCount: Int64
        /// A UTType identifier.
        var contentType: String
    }

    struct Rejection: Codable, Equatable {
        enum Reason: String, Codable {
            case tooLarge, tooMany, lowDiskSpace, unreadable, unsupported
        }

        var name: String
        var reason: Reason
    }

    static let currentVersion = 1

    var version = ShareInboxManifest.currentVersion
    var id: String
    var createdAt: Date
    var texts: [String] = []
    var urls: [URL] = []
    var files: [File] = []
    var rejected: [Rejection] = []

    var isEmpty: Bool { texts.isEmpty && urls.isEmpty && files.isEmpty }
    var acceptedCount: Int { texts.count + urls.count + files.count }
}

/// The chat attachment limits (ChatAttachmentLimits; Android AttachmentMessage.kt:82-83, Attachments.kt:23-25) until
/// the Android line settles the share-in details (8a).
enum ShareInboxLimits {
    static let maximumItems = 9
    static let maximumFileBytes: Int64 = 200 * 1024 * 1024
    static let minimumFreeBytes: Int64 = 500 * 1024 * 1024
    /// Suggested; pending items older than this are removed.
    static let pendingLifetime: TimeInterval = 24 * 60 * 60
}

enum ShareInboxError: Error, Equatable {
    case noAppGroup
    case itemMissing
}

/// The ShareInbox folder in the app group container. No UserDefaults.
struct ShareInbox {
    static let manifestName = "manifest.json"
    static let filesFolderName = "files"

    let root: URL
    private let fileManager: FileManager

    init(root: URL, fileManager: FileManager = .default) {
        self.root = root
        self.fileManager = fileManager
    }

    /// The inbox of the group named by `WoowShareAppGroup` in the bundle's Info.plist.
    static func shared(bundle: Bundle = .main, fileManager: FileManager = .default) throws -> ShareInbox {
        guard let group = bundle.object(forInfoDictionaryKey: "WoowShareAppGroup") as? String, !group.isEmpty,
              let container = fileManager.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw ShareInboxError.noAppGroup
        }
        return ShareInbox(root: container.appendingPathComponent("ShareInbox", isDirectory: true), fileManager: fileManager)
    }

    var incomingFolder: URL { root.appendingPathComponent("incoming", isDirectory: true) }
    var pendingFolder: URL { root.appendingPathComponent("pending", isDirectory: true) }

    // MARK: Writing (extension)

    /// A fresh, empty folder for one share; its files go under `files/`.
    func beginItem(id: String = UUID().uuidString) throws -> URL {
        let folder = incomingFolder.appendingPathComponent(id, isDirectory: true)
        try fileManager.createDirectory(at: folder.appendingPathComponent(Self.filesFolderName, isDirectory: true),
                                        withIntermediateDirectories: true,
                                        attributes: [.protectionKey: FileProtectionType.complete])
        return folder
    }

    /// Writes the manifest last, then moves the whole item into `pending/` in one rename.
    func commit(_ manifest: ShareInboxManifest, folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(manifest)
        try data.write(to: folder.appendingPathComponent(Self.manifestName), options: [.atomic, .completeFileProtection])
        try fileManager.createDirectory(at: pendingFolder, withIntermediateDirectories: true)
        try fileManager.moveItem(at: folder, to: pendingFolder.appendingPathComponent(manifest.id, isDirectory: true))
    }

    /// Drops an item that was never committed (the user cancelled, or nothing could be read).
    func discardIncoming(folder: URL) {
        try? fileManager.removeItem(at: folder)
    }

    // MARK: Reading (app)

    /// Committed items, oldest first. Unreadable manifests are skipped and left for `removeExpired`.
    func pending() -> [ShareInboxManifest] {
        guard let folders = try? fileManager.contentsOfDirectory(at: pendingFolder, includingPropertiesForKeys: nil) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifests = folders.compactMap { folder -> ShareInboxManifest? in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.manifestName)) else { return nil }
            return try? decoder.decode(ShareInboxManifest.self, from: data)
        }
        return manifests.sorted { $0.createdAt < $1.createdAt }
    }

    func folder(for id: String) -> URL {
        pendingFolder.appendingPathComponent(id, isDirectory: true)
    }

    func remove(id: String) throws {
        let folder = folder(for: id)
        guard fileManager.fileExists(atPath: folder.path) else { throw ShareInboxError.itemMissing }
        try fileManager.removeItem(at: folder)
    }

    /// Removes pending items older than the lifetime and any leftover incoming folders of the same age.
    func removeExpired(now: Date = Date(), lifetime: TimeInterval = ShareInboxLimits.pendingLifetime) {
        for parent in [incomingFolder, pendingFolder] {
            guard let folders = try? fileManager.contentsOfDirectory(at: parent,
                                                                     includingPropertiesForKeys: [.creationDateKey]) else {
                continue
            }
            for folder in folders {
                let created = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                if now.timeIntervalSince(created) > lifetime {
                    try? fileManager.removeItem(at: folder)
                }
            }
        }
    }
}

enum ShareInboxNaming {
    /// APFS allows 255 UTF-8 bytes per name; the rest leaves room for `uniqued`'s " (2)".
    static let maximumNameBytes = 240

    /// No path separators or control characters, at most `maximumNameBytes` UTF-8 bytes, the extension kept.
    /// Counted in bytes, not characters, so long Chinese names still fit. ChatAttachmentNaming still counts 120
    /// characters; use one rule for both when this moves to AssistantPersistence.
    static func sanitized(_ raw: String, fallback: String) -> String {
        let cleaned = String(raw.unicodeScalars.filter { scalar in
            scalar != "/" && scalar != "\\" && !CharacterSet.controlCharacters.contains(scalar)
                && !CharacterSet.newlines.contains(scalar)
        }).trimmingCharacters(in: .whitespaces)
        let name = cleaned.isEmpty || cleaned == "." || cleaned == ".." ? fallback : cleaned
        guard name.utf8.count > maximumNameBytes else { return name }
        let ext = (name as NSString).pathExtension
        let suffix = ext.isEmpty || ext.utf8.count > 16 ? "" : "." + ext
        let stem = suffix.isEmpty ? name : (name as NSString).deletingPathExtension
        return prefix(stem, utf8Bytes: maximumNameBytes - suffix.utf8.count) + suffix
    }

    /// The longest prefix of whole characters that fits in `limit` UTF-8 bytes.
    static func prefix(_ text: String, utf8Bytes limit: Int) -> String {
        var result = ""
        var used = 0
        for character in text {
            let size = String(character).utf8.count
            guard used + size <= limit else { break }
            result.append(character)
            used += size
        }
        return result
    }

    /// "a.txt", then "a (2).txt".
    static func uniqued(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        for number in 2... {
            let candidate = base + " (\(number))" + (ext.isEmpty ? "" : "." + ext)
            if !taken.contains(candidate) { return candidate }
        }
        return name
    }
}
