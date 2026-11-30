import AssistantDocuments
import Combine
import Foundation

/// Presentation state for a future request-owned audio source sheet. The owner
/// must supply the live request check and retain the host after either outcome.
/// No model, attachment, or chat entry point instantiates this coordinator yet.
@MainActor
final class ChatAudioSourceApproval: ObservableObject {
    typealias Host = AudioMixSelectedSource
    typealias Context = Host.Context
    typealias Accept = @MainActor (Host, Context, Host.Handle) -> Bool
    typealias RetainForCleanup = @MainActor (Host) -> Void

    enum Problem: Equatable {
        case unavailable, tooLarge, tooLong, unsupported, insufficientSpace, cleanup
    }
    struct Details: Equatable {
        let name: String
        let bytes: Int64
        let duration: TimeInterval
    }
    enum Phase: Equatable {
        case starting, ready, importing, review(Details), approving, failed(Problem), transferred, closed
    }

    @Published private(set) var phase: Phase = .starting
    let context: Context
    private let host: Host
    private let isCurrent: @MainActor (Context) -> Bool
    private let accept: Accept
    private let retainForCleanup: RetainForCleanup
    private var selection: Host.Selection?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var ended = false
    private var transferred = false
    private var started = false

    init(host: Host, context: Context, isCurrent: @escaping @MainActor (Context) -> Bool,
         accept: @escaping Accept, retainForCleanup: @escaping RetainForCleanup) {
        self.host = host
        self.context = context
        self.isCurrent = isCurrent
        self.accept = accept
        self.retainForCleanup = retainForCleanup
    }

    /// The owner must use the request's actual IDs, not a draft or a future ID.
    func start() {
        guard !ended, !transferred, (!started && phase == .starting) || isFailure else { return }
        guard isCurrent(context) else { end(); return }
        let retryCleanup = phase == .failed(.cleanup)
        started = true
        selection = nil
        phase = .starting
        let token = generation
        task = Task { [weak self] in
            guard let self else { return }
            do {
                if retryCleanup { try await host.retryCleanup() }
                try await host.begin(context)
                guard valid(token) else { await cancelStale(); return }
                phase = .ready
            } catch {
                guard valid(token) else { await cancelStale(); return }
                phase = .failed(problem(error))
            }
        }
    }

    /// Only called by the audio picker. No ordinary attachment is accepted here.
    func picked(_ url: URL, access: Host.Access = .picker) {
        guard !ended, !transferred, phase == .ready || isReview else { return }
        guard isCurrent(context) else { end(); return }
        selection = nil
        let name = Self.safeName(url.lastPathComponent)
        phase = .importing
        let token = generation
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let selected = try await host.select(url, access: access, context: context)
                guard valid(token) else { await cancelStale(); return }
                selection = selected
                phase = .review(Details(name: name, bytes: selected.bytes, duration: selected.duration))
            } catch {
                guard valid(token) else { await cancelStale(); return }
                phase = .failed(problem(error))
            }
        }
    }

    /// Picker cancellation leaves the existing review untouched. A picker
    /// failure revokes any previous selection before allowing another try.
    func pickerFailed() {
        guard !ended, !transferred, phase == .ready || isReview else { return }
        guard isCurrent(context) else { end(); return }
        selection = nil
        phase = .starting
        let token = generation
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await host.cancel()
                guard valid(token) else { await cancelStale(); return }
                phase = .failed(.unavailable)
            } catch {
                guard valid(token) else { await cancelStale(); return }
                phase = .failed(.cleanup)
            }
        }
    }

    /// Only the distinct confirmation button calls this. Selecting or cancelling
    /// the system picker never approves, and approval is bound to this request.
    func approve() {
        guard !ended, !transferred, isReview, let selected = selection else { return }
        guard isCurrent(context) else { end(); return }
        phase = .approving
        let token = generation
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let handle = try await host.approve(selected, context: context)
                guard valid(token) else { await cancelStale(); return }
                // The owner must synchronously register this grant to the same
                // live request before returning true, without consuming it here.
                guard accept(host, context, handle) else {
                    do {
                        try await host.cancel()
                    } catch {
                        guard valid(token) else { await cancelStale(); return }
                        selection = nil
                        phase = .failed(.cleanup)
                        return
                    }
                    guard valid(token) else { return }
                    selection = nil
                    phase = .failed(.unavailable)
                    return
                }
                transferred = true
                selection = nil
                phase = .transferred
            } catch {
                guard valid(token) else { await cancelStale(); return }
                phase = .failed(problem(error))
            }
        }
    }

    /// A changed/cancelled request or closed sheet must call this immediately.
    /// Cleanup may drain asynchronously. The owner receives the host after
    /// cancellation is requested and observes cleanupStatus/retryCleanup.
    func end() {
        guard !ended, !transferred else { return }
        ended = true
        generation = UUID()
        task?.cancel()
        selection = nil
        phase = .closed
        let retain = retainForCleanup
        let sourceHost = host
        Task {
            try? await sourceHost.cancel()
            retain(sourceHost)
        }
    }

    func contextChanged() {
        if !isCurrent(context) { end() }
    }

    private var isReview: Bool { if case .review = phase { return true }; return false }
    private var isFailure: Bool { if case .failed = phase { return true }; return false }
    private func valid(_ token: UUID) -> Bool {
        !ended && !transferred && generation == token && !Task.isCancelled && isCurrent(context)
    }
    private func cancelStale() async {
        if !ended && !transferred { end() }
        if !transferred { try? await host.cancel() }
    }
    private func problem(_ error: Error) -> Problem {
        switch error as? Host.Failure {
        case .tooLarge: return .tooLarge
        case .tooLong: return .tooLong
        case .unsupported: return .unsupported
        case .insufficientSpace: return .insufficientSpace
        case .cleanupFailed: return .cleanup
        default: return .unavailable
        }
    }
    private static func safeName(_ name: String) -> String {
        let scalars = name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) &&
            !CharacterSet.illegalCharacters.contains($0) && !(0x202A...0x202E).contains($0.value) &&
            !(0x2066...0x2069).contains($0.value) }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(100))
    }
}
