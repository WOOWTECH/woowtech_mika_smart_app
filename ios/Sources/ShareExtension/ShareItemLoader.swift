import Foundation
import UniformTypeIdentifiers

// Stage A share-in skeleton (12/27): simulator preview only (project-share-preview.yml).

/// One share read into `incoming/<id>/`, not yet visible to the app until `ShareInbox.commit`.
struct PreparedShare {
    var manifest: ShareInboxManifest
    let folder: URL
}

/// Reads what another app shared and copies files into the inbox without loading them into memory: an extension has
/// little memory, so each file is copied inside the item provider's callback while its temporary copy still exists.
struct ShareItemLoader {
    enum Kind: Equatable {
        case webURL
        case text
        case file(typeIdentifier: String)
    }

    private enum CopyOutcome {
        case copied(Int64)
        case rejected(ShareInboxManifest.Rejection.Reason)
    }

    let inbox: ShareInbox
    var fileManager: FileManager = .default
    var now: () -> Date = Date.init

    /// Fills `folder` (from `ShareInbox.beginItem(id:)`, created by the caller so a cancel can always find it).
    /// Throws `CancellationError` before the next item once the task is cancelled.
    func prepare(_ items: [NSExtensionItem], id: String, folder: URL) async throws -> PreparedShare {
        let filesFolder = folder.appendingPathComponent(ShareInbox.filesFolderName, isDirectory: true)
        var manifest = ShareInboxManifest(id: id, createdAt: now())
        var taken = Set<String>()
        let providers = items.flatMap { $0.attachments ?? [] }
        for provider in providers {
            try Task.checkCancellation()
            let shownName = provider.suggestedName ?? ""
            guard manifest.acceptedCount < ShareInboxLimits.maximumItems else {
                manifest.rejected.append(.init(name: shownName, reason: .tooMany))
                continue
            }
            switch Self.kind(of: provider) {
            case .webURL:
                if let url = await loadURL(from: provider) {
                    if let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
                        manifest.urls.append(url)
                    } else {
                        manifest.rejected.append(.init(name: shownName, reason: .unsupported))
                    }
                } else {
                    manifest.rejected.append(.init(name: shownName, reason: .unreadable))
                }
            case .text:
                if let text = await loadText(from: provider), !text.isEmpty {
                    manifest.texts.append(text)
                } else {
                    manifest.rejected.append(.init(name: shownName, reason: .unreadable))
                }
            case .file(let type):
                let name = Self.fileName(for: provider, typeIdentifier: type, taken: taken)
                taken.insert(name)
                switch await copyFile(from: provider, typeIdentifier: type, to: filesFolder.appendingPathComponent(name)) {
                case .copied(let bytes):
                    manifest.files.append(.init(name: name, relativePath: ShareInbox.filesFolderName + "/" + name,
                                                byteCount: bytes, contentType: type))
                case .rejected(let reason):
                    manifest.rejected.append(.init(name: name, reason: reason))
                }
            case nil:
                manifest.rejected.append(.init(name: shownName, reason: .unsupported))
            }
        }
        return PreparedShare(manifest: manifest, folder: folder)
    }

    /// A web link first, then any data (photos, videos, documents), then plain text.
    /// Stage A only, not final: a provider that offers both an image and public.url is kept as the link, and rich text
    /// (public.html, public.rtf) is kept as a file. The rules wait for the Android line's share-in details (8a); pin
    /// them with ShareInboxTests then.
    static func kind(of provider: NSItemProvider) -> Kind? {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        if types.contains(where: { $0.conforms(to: .url) && !$0.conforms(to: .fileURL) }) {
            return .webURL
        }
        if let file = types.first(where: { type in
            (type.conforms(to: .data) || type.conforms(to: .audiovisualContent)) && !type.conforms(to: .plainText)
        }) {
            return .file(typeIdentifier: file.identifier)
        }
        if types.contains(where: { $0.conforms(to: .plainText) }) {
            return .text
        }
        return nil
    }

    static func fileName(for provider: NSItemProvider, typeIdentifier: String, taken: Set<String>) -> String {
        let fileExtension = UTType(typeIdentifier)?.preferredFilenameExtension
        var base = provider.suggestedName ?? ""
        if let fileExtension, !base.isEmpty, (base as NSString).pathExtension.isEmpty {
            base += "." + fileExtension
        }
        let fallback = "shared" + (fileExtension.map { "." + $0 } ?? "")
        return ShareInboxNaming.uniqued(ShareInboxNaming.sanitized(base, fallback: fallback), taken: taken)
    }

    private func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url)
            }
        }
    }

    private func loadText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: String.self) { text, _ in
                continuation.resume(returning: text)
            }
        }
    }

    private func copyFile(from provider: NSItemProvider, typeIdentifier: String, to destination: URL) async -> CopyOutcome {
        let fileManager = self.fileManager
        let folder = destination.deletingLastPathComponent()
        return await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { source, _ in
                // The temporary file is removed when this handler returns, so the copy happens here.
                guard let source else {
                    continuation.resume(returning: .rejected(.unreadable))
                    return
                }
                let size = Int64((try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                guard size <= ShareInboxLimits.maximumFileBytes else {
                    continuation.resume(returning: .rejected(.tooLarge))
                    return
                }
                let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                if let available = values?.volumeAvailableCapacityForImportantUsage,
                   available < ShareInboxLimits.minimumFreeBytes + size {
                    continuation.resume(returning: .rejected(.lowDiskSpace))
                    return
                }
                do {
                    try fileManager.copyItem(at: source, to: destination)
                    continuation.resume(returning: .copied(size))
                } catch {
                    continuation.resume(returning: .rejected(.unreadable))
                }
            }
        }
    }
}
