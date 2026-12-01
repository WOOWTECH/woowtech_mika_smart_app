import AVFoundation
import Combine
import Foundation
import AssistantPersistence

struct NativeAttachmentKey: Hashable {
    let messageID: String
    let index: Int
}

struct NativeAttachmentPayload {
    let data: Data
    let typeIdentifier: String
    var file: BotNativeTemporaryFile? = nil
    /// Display metadata only; never used as a filesystem path.
    var suggestedName: String? = nil
}

struct NativeSharedData: Identifiable {
    let id = UUID()
    let payload: NativeAttachmentPayload
}

struct NativeCSVPreviewData: Identifiable {
    let id = UUID()
    let payload: NativeAttachmentPayload
    let table: NativeCSVPreviewTable
}

@MainActor protocol NativeAudioEngine: AnyObject {
    func play(_ payload: NativeAttachmentPayload, finished: @escaping @MainActor (Bool) -> Void) throws -> Bool
    func stop()
}

/// Plays a local file or bounded in-memory data without changing audio-session configuration.
@MainActor final class NativeAVAudioEngine: NSObject, NativeAudioEngine, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var finished: (@MainActor (Bool) -> Void)?

    func play(_ payload: NativeAttachmentPayload, finished: @escaping @MainActor (Bool) -> Void) throws -> Bool {
        let player: AVAudioPlayer
        if let file = payload.file { player = try AVAudioPlayer(contentsOf: file.url) }
        else { player = try AVAudioPlayer(data: payload.data) }
        self.player = player
        self.finished = finished
        player.delegate = self
        guard player.play() else { stop(); return false }
        return true
    }

    func stop() {
        player?.delegate = nil
        player?.stop()
        player = nil
        finished = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let identity = ObjectIdentifier(player)
        Task { @MainActor [weak self] in self?.finish(identity, success: flag) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let identity = ObjectIdentifier(player)
        Task { @MainActor [weak self] in self?.finish(identity, success: false) }
    }

    private func finish(_ identity: ObjectIdentifier, success: Bool) {
        guard let player, ObjectIdentifier(player) == identity else { return }
        let callback = finished
        stop()
        callback?(success)
    }
}

/// Owns only one request, player or share per screen. No action begins until the person taps a control.
@MainActor final class NativeAttachmentCoordinator: ObservableObject {
    enum Intent: Equatable { case play, share, preview }
    enum Failure: Equatable { case tooLarge, unsupported, invalidCSV, download, playback }
    enum State: Equatable {
        case idle, loading(NativeAttachmentKey, Intent), playing(NativeAttachmentKey)
        case sharing(NativeAttachmentKey), previewing(NativeAttachmentKey), failed(NativeAttachmentKey, Failure)
    }

    @Published private(set) var state: State = .idle
    @Published var shared: NativeSharedData?
    @Published var preview: NativeCSVPreviewData?
    private let makeEngine: @MainActor () -> any NativeAudioEngine
    private let parseCSV: @Sendable (Data) -> NativeCSVPreviewTable?
    private var engine: (any NativeAudioEngine)?
    private var operation: Task<Void, Never>?
    private var playingPayload: NativeAttachmentPayload?
    private var generation = UUID()
    private var presentedShare: UUID?
    private var awaitingShareDismissal = false
    private var presentedPreview: UUID?
    private var awaitingPreviewDismissal = false

    init(parseCSV: @escaping @Sendable (Data) -> NativeCSVPreviewTable? = { NativeCSVPreviewTable.parse($0) },
         makeEngine: @escaping @MainActor () -> any NativeAudioEngine = { NativeAVAudioEngine() }) {
        self.parseCSV = parseCSV
        self.makeEngine = makeEngine
    }

    func start(_ key: NativeAttachmentKey, intent: Intent,
               fetch: @escaping @MainActor () async throws -> NativeAttachmentPayload) {
        // The share controller owns its data until dismissed. Do not replace it under an active share.
        guard shared == nil, preview == nil, !isSharing, !awaitingShareDismissal, !awaitingPreviewDismissal else { return }
        stopAndDismiss()
        let current = UUID(); generation = current
        state = .loading(key, intent)
        operation = Task { @MainActor in
            do {
                let payload = try await fetch()
                try Task.checkCancellation()
                guard generation == current else { return }
                guard payload.file != nil || payload.data.count <= 8 * 1024 * 1024 else { throw BotNativeAttachmentError.tooLarge }
                switch intent {
                case .share:
                    state = .sharing(key)
                    shared = NativeSharedData(payload: payload)
                case .preview:
                    guard payload.typeIdentifier == "public.comma-separated-values-text", payload.file == nil
                    else { throw BotNativeAttachmentError.unsupportedType }
                    let bytes = payload.data
                    let parseCSV = self.parseCSV
                    let worker = Task.detached(priority: .userInitiated) { parseCSV(bytes) }
                    let parsed = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
                    try Task.checkCancellation()
                    guard generation == current else { return }
                    guard let table = parsed else { throw CSVPreviewFailure() }
                    state = .previewing(key)
                    preview = NativeCSVPreviewData(payload: payload, table: table)
                case .play:
                    guard ["public.mp3", "public.mpeg-4-audio", "com.microsoft.waveform-audio"].contains(payload.typeIdentifier)
                    else { throw BotNativeAttachmentError.unsupportedType }
                    let engine = makeEngine()
                    self.engine = engine
                    do {
                        playingPayload = payload
                        let started = try engine.play(payload) { [weak self] success in
                            guard let self, self.generation == current, self.state == .playing(key) else { return }
                            self.engine = nil
                            self.playingPayload = nil
                            self.state = success ? .idle : .failed(key, .playback)
                        }
                        guard started else { throw PlaybackFailure() }
                        state = .playing(key)
                    } catch { throw PlaybackFailure() }
                }
            } catch is CancellationError {
                // A stopped or superseded request does not surface an error.
            } catch {
                guard generation == current else { return }
                engine?.stop(); engine = nil; playingPayload = nil
                let failure: Failure
                switch error as? BotNativeAttachmentError {
                case .tooLarge?: failure = .tooLarge
                case .unsupportedType?: failure = .unsupported
                default:
                    if error is CSVPreviewFailure { failure = .invalidCSV }
                    else { failure = intent == .play && error is PlaybackFailure ? .playback : .download }
                }
                state = .failed(key, failure)
            }
            if generation == current { operation = nil }
        }
    }

    private struct PlaybackFailure: Error { }
    private struct CSVPreviewFailure: Error { }
    private var isSharing: Bool { if case .sharing = state { return true }; return false }

    func stopAndDismiss() {
        generation = UUID()
        operation?.cancel(); operation = nil
        engine?.stop(); engine = nil; playingPayload = nil
        if let shared, presentedShare == shared.id { awaitingShareDismissal = true }
        if let preview, presentedPreview == preview.id { awaitingPreviewDismissal = true }
        shared = nil
        preview = nil
        state = .idle
    }

    /// Backgrounding must stop playback without invalidating data already handed to the share sheet.
    func enteredBackground() {
        if !isSharing && !isPreviewing { stopAndDismiss() }
    }

    func sharePresented(_ id: UUID) {
        if shared?.id == id { presentedShare = id }
    }

    func shareDismissed() {
        awaitingShareDismissal = false
        presentedShare = nil
        if isSharing { shared = nil; state = .idle }
    }

    private var isPreviewing: Bool { if case .previewing = state { return true }; return false }
    func previewPresented(_ id: UUID) { if preview?.id == id { presentedPreview = id } }
    func previewDismissed() {
        awaitingPreviewDismissal = false
        presentedPreview = nil
        if isPreviewing { preview = nil; state = .idle }
    }
}
