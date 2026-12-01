import AssistantDocuments
import AVFoundation
import Combine
import Darwin
import Foundation

/// One local operation from chat. It does not attach audio to a model request.
@MainActor
final class ChatAudioMix: ObservableObject {
    struct ApprovalSheet: Identifiable {
        let id = UUID()
        let controller: ChatAudioSourceApproval
        let context: AudioMixSelectedSource.Context
    }
    struct Share: Identifiable {
        let url: URL
        var id: URL { url }
    }
    enum State: Equatable { case idle, choosing, mixing, ready, failed }

    @Published var sheet: ApprovalSheet?
    @Published private(set) var state: State = .idle
    @Published private(set) var result: URL?
    @Published private(set) var error: AppText?
    private static let defaultFiles = AudioSpeechTemporaryFiles(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("ChatAudioMixResults", isDirectory: true))
    private static let workBase = FileManager.default.temporaryDirectory.appendingPathComponent("ChatAudioMixWork", isDirectory: true)
    private static let launchID = UUID()
    private let workRoot: URL
    private let files: AudioSpeechTemporaryFiles
    private let appOwnedSourceDirectory: URL?
    private let afterHandoff: @MainActor () -> Void
    private var context: AudioMixSelectedSource.Context?
    private var isCurrentConversation: (@MainActor (UUID) -> Bool)?
    private var activeApproval: ChatAudioSourceApproval?
    private var renderer: AudioMixRenderSession?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var player: AVAudioPlayer?
    private var sharing: URL?

    init(workRoot: URL? = nil,
         files: AudioSpeechTemporaryFiles? = nil, appOwnedSourceDirectory: URL? = nil,
         afterHandoff: @escaping @MainActor () -> Void = {}) {
        self.workRoot = workRoot ?? Self.workBase.appendingPathComponent(Self.launchID.uuidString, isDirectory: true)
        self.files = files ?? Self.defaultFiles
        self.appOwnedSourceDirectory = appOwnedSourceDirectory
        self.afterHandoff = afterHandoff
    }

    /// Each entry creates a new operation and requires selection plus approval.
    func open(conversationID: String, isCurrent: @escaping @MainActor (UUID) -> Bool) {
        guard state != .choosing, state != .mixing, let conversation = UUID(uuidString: conversationID),
              isCurrent(conversation) else { return }
        if workRoot.deletingLastPathComponent() == Self.workBase {
            let base = Self.workBase, current = Self.launchID
            Task.detached(priority: .utility) { Self.purgeOldRuns(base: base, current: current) }
        }
        let current = AudioMixSelectedSource.Context(conversation: conversation, request: UUID())
        let work = workRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            let host = try AudioMixSelectedSource(root: work.appendingPathComponent("source", isDirectory: true),
                                                  appOwnedSourceDirectory: appOwnedSourceDirectory)
            context = current
            isCurrentConversation = isCurrent
            state = .choosing
            error = nil
            let controller = ChatAudioSourceApproval(host: host, context: current,
                isCurrent: { [weak self] context in self?.context == context && self?.state == .choosing &&
                    self?.isCurrentConversation?(context.conversation) == true },
                accept: { [weak self] host, context, handle in
                    self?.accept(host: host, context: context, handle: handle, work: work) ?? false
                }, retainForCleanup: { host in Self.drain(host: host, renderer: nil, work: work) })
            activeApproval = controller
            sheet = ApprovalSheet(controller: controller, context: current)
        } catch { state = .failed; self.error = .audioMixFailed }
    }

    private func accept(host: AudioMixSelectedSource, context: AudioMixSelectedSource.Context,
                        handle: AudioMixSelectedSource.Handle, work: URL) -> Bool {
        guard self.context == context, state == .choosing, isCurrentConversation?(context.conversation) == true else { return false }
        let renderer: AudioMixRenderSession
        let destination: URL
        do {
            renderer = try AudioMixRenderSession(host: host, root: work.appendingPathComponent("output", isDirectory: true))
            destination = try files.reserve()
        } catch { self.error = .audioSpeechStorageUnavailable; return false }
        self.renderer = renderer
        error = nil
        state = .mixing
        let token = UUID(); generation = token
        let files = self.files
        let afterHandoff = self.afterHandoff
        task = Task { [weak self] in
            do {
                try await renderer.begin(context)
                let result = try await renderer.mix(handle, context: context)
                try Task.checkCancellation()
                let receipt = try await renderer.handoff(result, context: context) { url in
                    try FileManager.default.moveItem(at: url, to: destination)
                    return true
                }
                afterHandoff()
                guard let self else {
                    files.retireWithRetry(destination)
                    Self.drain(host: host, renderer: renderer, work: work)
                    return
                }
                guard self.generation == token, self.context == context,
                      self.isCurrentConversation?(context.conversation) == true, !Task.isCancelled else {
                    if self.generation == token { self.cancel() }
                    files.retireWithRetry(destination)
                    Self.drain(host: host, renderer: renderer, work: work)
                    return
                }
                self.task = nil; self.renderer = nil
                self.player?.stop(); self.player = nil
                let oldRemoved = self.result.map { files.retireWithRetry($0) } ?? true
                self.result = destination
                self.state = .ready
                self.error = receipt.cleanupPending || !oldRemoved ? .audioSpeechCleanupFailed : nil
                Self.drain(host: host, renderer: renderer, work: work)
            } catch {
                let removed = files.retireWithRetry(destination)
                if let self, self.generation == token {
                    if self.isCurrentConversation?(context.conversation) != true {
                        self.cancel()
                        if !removed { self.state = .failed; self.error = .audioSpeechCleanupFailed }
                    }
                    else {
                        self.task = nil; self.renderer = nil
                        self.state = .failed; self.error = removed ? .audioMixFailed : .audioSpeechCleanupFailed
                    }
                }
                Self.drain(host: host, renderer: renderer, work: work)
            }
        }
        return true
    }

    /// Sheet dismissal after a transfer must not cancel the render.
    func sheetDismissed() {
        if state == .choosing {
            activeApproval?.end(); context = nil; isCurrentConversation = nil
            state = result == nil ? .idle : .ready
        }
        activeApproval = nil
        sheet = nil
    }

    func cancel() {
        generation = UUID(); context = nil; isCurrentConversation = nil
        activeApproval?.end(); activeApproval = nil; sheet = nil
        task?.cancel(); task = nil
        if let renderer { Task { try? await renderer.cancel() } }
        renderer = nil
        player?.stop(); player = nil
        let removed = result.map { files.retireWithRetry($0) } ?? true
        result = nil
        state = removed ? .idle : .failed
        error = removed ? nil : .audioSpeechCleanupFailed
    }

    func play() {
        guard let result else { return }
        do {
            player = try AVAudioPlayer(contentsOf: result)
            guard player?.play() == true else { throw CocoaError(.fileReadUnknown) }
        } catch { self.error = .audioSpeechPlaybackFailed }
    }
    func stopPlayback() { player?.stop(); player = nil }
    func beginShare() -> Share? {
        guard let result, sharing == nil else { return nil }
        files.beginShare(result); sharing = result
        return Share(url: result)
    }
    func endShare() {
        guard let sharing else { return }
        files.endShare(sharing); self.sharing = nil
    }

    /// Retain both owners until blocked providers/workers stop and cleanup has
    /// succeeded. No path, source name, or audio is written to a log.
    private static func drain(host: AudioMixSelectedSource, renderer: AudioMixRenderSession?, work: URL) {
        Task.detached(priority: .utility) {
            try? await renderer?.cancel()
            try? await host.cancel()
            var delay = 1
            while true {
                try? await renderer?.retryCleanup()
                try? await host.retryCleanup()
                let input = await host.cleanupStatus()
                let output = await renderer?.cleanupStatus()
                if input.importsInFlight == 0, input.workersInFlight == 0, input.failedRemovals == 0,
                   output?.rendering != true, output?.cancelling != true, (output?.failedRemovals ?? 0) == 0 {
                    // Remove only this operation's now-empty directories.
                    _ = rmdir(work.appendingPathComponent("source").path)
                    _ = rmdir(work.appendingPathComponent("output").path)
                    _ = rmdir(work.path)
                    return
                }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 30)
            }
        }
    }

    /// Only old run directories in this feature's private sandbox are eligible.
    nonisolated private static func purgeOldRuns(base: URL, current: UUID, now: Date = Date()) {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let roots = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: Array(keys)),
              roots.count <= 256 else { return }
        for url in roots {
            guard let id = UUID(uuidString: url.lastPathComponent), id.uuidString == url.lastPathComponent, id != current,
                  let values = try? url.resourceValues(forKeys: keys), values.isDirectory == true,
                  values.isSymbolicLink != true, let modified = values.contentModificationDate,
                  now.timeIntervalSince(modified) >= 24 * 60 * 60 else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
