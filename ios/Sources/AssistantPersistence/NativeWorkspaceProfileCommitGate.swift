import CryptoKit
import Foundation

// Candidate only. Nothing in this file registers a handler, makes a server
// request, supplies a trusted clock/storage, or changes app credentials.
// A trusted binding owner MUST serialize all selection/session/generation
// changes with withLockedBinding; the callback is synchronous and never awaits.
struct NativeWorkspaceProfileBinding: Equatable {
    let connectionID: UUID
    let environmentUTF8: Data
    let origin: String
    let sessionBinding: UUID
    let generation: UInt64

    init(connectionID: UUID, environmentUTF8: Data, origin: String,
         sessionBinding: UUID, generation: UInt64) throws {
        guard (1...256).contains(environmentUTF8.count),
              String(data: environmentUTF8, encoding: .utf8) != nil,
              let parsed = try? BotServiceOrigin(origin), !parsed.insecureLAN,
              Data(parsed.value.utf8) == Data(origin.utf8) else {
            throw NativeWorkspaceProfileCommitError.invalidBinding
        }
        self.connectionID = connectionID
        self.environmentUTF8 = environmentUTF8
        self.origin = origin
        self.sessionBinding = sessionBinding
        self.generation = generation
    }

    // The exact UTF-8 bytes matter; Swift String's canonical-equivalence
    // comparison must not merge two differently encoded environment IDs.
    var scopeKey: String {
        var uuid = connectionID.uuid
        var input = withUnsafeBytes(of: &uuid) { Data($0) }
        var count = UInt32(environmentUTF8.count).bigEndian
        withUnsafeBytes(of: &count) { input.append(contentsOf: $0) }
        input.append(environmentUTF8)
        return SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined()
    }
}

enum NativeWorkspaceProfileCommitError: Error, Equatable {
    case unavailable, invalidBinding, bindingChanged, clockUnavailable, clockRollback
    case unverified, expired, counterRollback, storageUnavailable
}

/// Durable providers must offer an all-or-nothing serializable transaction
/// across every gate/process sharing a namespace. A lock local to one gate or a
/// bare Keychain read/update pair does not satisfy that contract. Providers
/// must fail on unreadable/corrupt state, not turn it into an empty state.
/// Durability/rollback resistance of the provider and trusted-clock provenance
/// remain explicit assumptions; this type does not establish either property.
struct NativeWorkspaceProfileCommitState: Codable, Equatable {
    var version: Int = 1
    var clockHighWater: Int64? = nil
    var floors: [String: Int64] = [:]

    func isValid() -> Bool {
        let limit = NativeWorkspaceProfileCommitGate.maximumInteger
        return version == 1 && floors.count <= 4096 &&
            (clockHighWater != nil || floors.isEmpty) &&
            (clockHighWater.map { (0...limit).contains($0) } ?? true) &&
            floors.allSatisfy { key, value in
                key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
                    && (1...limit).contains(value)
            }
    }
}

protocol NativeWorkspaceProfileTransactionalStore {
    func transaction<T>(_ operation: (inout NativeWorkspaceProfileCommitState) throws -> T) throws -> T
}

protocol NativeWorkspaceProfileBindingAuthority {
    // Holds the same lock used by every binding invalidation until body returns.
    // `current` reads while locked, including any same-thread invalidation.
    func withLockedBinding<T>(_ body: (_ current: () -> NativeWorkspaceProfileBinding?) throws -> T) throws -> T
}

protocol NativeWorkspaceProfileTrustedClock {
    func nowMilliseconds() throws -> Int64
}

/// Raw bytes and native session facts captured together with the original
/// connection/session/generation. The selected app-owned gate fixes the mode
/// and pinned keys; the page cannot supply either or call the verifier directly.
struct NativeWorkspaceProfileCommitInput {
    let binding: NativeWorkspaceProfileBinding
    let session: NativeWorkspaceSignedProfile.Session
    let documentBytes: Data
    let assets: [String: Data]
    let bootstrapBytes: Data?
}

/// Internal transaction result only. It deliberately omits the native binding,
/// generation and expiry, and exposes no executable source. It must never
/// authorize document-start execution or handler registration. It is not a
/// profile, a server runtime attestation, or a capability.
struct NativeWorkspaceProfileCommittedReceipt {
    let releaseCounter: Int64
    let bootstrapSHA256: String?
    fileprivate init(releaseCounter: Int64, bootstrapSHA256: String?) {
        self.releaseCounter = releaseCounter; self.bootstrapSHA256 = bootstrapSHA256
    }
    var operations: [String] { [] }
    var fullWorkspace: Bool { false }
    var runtimeAttestation: Bool { false }
}

struct NativeWorkspaceProfileCommitGate {
    static let maximumInteger: Int64 = 9_007_199_254_740_991
    private let store: (any NativeWorkspaceProfileTransactionalStore)?
    private let authority: (any NativeWorkspaceProfileBindingAuthority)?
    private let clock: (any NativeWorkspaceProfileTrustedClock)?
    private let pinnedKeys: [String: Data]?
    private let mode: NativeWorkspaceSignedProfile.Mode?
    private let appMinimum: Int64?

    /// Default is unavailable; caller cannot accidentally enable the candidate.
    init() { store = nil; authority = nil; clock = nil; pinnedKeys = nil; mode = nil; appMinimum = nil }
    init(store: any NativeWorkspaceProfileTransactionalStore,
         authority: any NativeWorkspaceProfileBindingAuthority,
         clock: any NativeWorkspaceProfileTrustedClock, pinnedKeys: [String: Data],
         mode: NativeWorkspaceSignedProfile.Mode, appMinimum: Int64) {
        self.store = store; self.authority = authority; self.clock = clock
        self.pinnedKeys = pinnedKeys; self.mode = mode; self.appMinimum = appMinimum
    }

    func verifyAndCommit(input: NativeWorkspaceProfileCommitInput) throws -> NativeWorkspaceProfileCommittedReceipt {
        guard let store, let authority, let clock, let pinnedKeys, !pinnedKeys.isEmpty, let mode, let appMinimum,
              (1...Self.maximumInteger).contains(appMinimum) else { throw NativeWorkspaceProfileCommitError.unavailable }
        let binding = input.binding
        // Byte comparison avoids Swift String canonical Unicode equivalence.
        guard input.binding.environmentUTF8 == Data(input.session.environmentID.utf8),
              Data(input.session.origin.utf8) == Data(binding.origin.utf8),
              input.session.kind.utf8.elementsEqual("session".utf8),
              input.session.via.utf8.elementsEqual("bearer".utf8),
              input.session.scopes.contains(where: { $0.utf8.elementsEqual("client".utf8) }) else {
            throw NativeWorkspaceProfileCommitError.bindingChanged
        }
        do {
            return try authority.withLockedBinding { current in
                guard current() == binding else { throw NativeWorkspaceProfileCommitError.bindingChanged }
                let outcome: Result<(proof: NativeWorkspaceSignedProfile.Proof, verifiedAt: Int64), NativeWorkspaceProfileCommitError> = try store.transaction { state in
                    guard state.isValid() else { throw NativeWorkspaceProfileCommitError.storageUnavailable }
                    guard current() == binding else { throw NativeWorkspaceProfileCommitError.bindingChanged }
                    let start: Int64
                    do { start = try clock.nowMilliseconds() } catch { throw NativeWorkspaceProfileCommitError.clockUnavailable }
                    guard (0...Self.maximumInteger).contains(start) else { throw NativeWorkspaceProfileCommitError.clockUnavailable }
                    guard start >= (state.clockHighWater ?? 0) else { throw NativeWorkspaceProfileCommitError.clockRollback }
                    let floor = max(appMinimum, state.floors[binding.scopeKey] ?? 0)
                    let verifierInput = NativeWorkspaceSignedProfile.Inputs(
                        documentBytes: input.documentBytes, pinnedKeys: pinnedKeys, session: input.session,
                        origin: binding.origin, minimumReleaseCounter: UInt64(floor), nowMilliseconds: UInt64(start),
                        mode: mode, assets: input.assets, bootstrapBytes: input.bootstrapBytes)
                    // Proof has a fileprivate initializer in the verifier: no
                    // injected fake verifier or page-supplied proof is accepted.
                    let verified = Result { try NativeWorkspaceSignedProfile.verify(verifierInput) }
                    // Sample again so verification cannot complete after expiry or
                    // hide a clock rollback that happened during verification.
                    let end = Result { try clock.nowMilliseconds() }
                    guard current() == binding else { throw NativeWorkspaceProfileCommitError.bindingChanged }
                    if case .success(let proof) = verified,
                       (Data(proof.origin.utf8) != Data(binding.origin.utf8) ||
                        Data(proof.environmentID.utf8) != binding.environmentUTF8) {
                        throw NativeWorkspaceProfileCommitError.bindingChanged
                    }
                    guard current() == binding else { throw NativeWorkspaceProfileCommitError.bindingChanged }
                    // Only after final binding checks may even trusted time be written.
                    // Return a Result so a failed verifier can still durably advance
                    // the trustworthy time observation without advancing counter.
                    state.clockHighWater = max(state.clockHighWater ?? 0, start)
                    guard case .success(let finalTime) = end,
                          (0...Self.maximumInteger).contains(finalTime) else { return .failure(.clockUnavailable) }
                    guard finalTime >= start else { return .failure(.clockRollback) }
                    state.clockHighWater = max(state.clockHighWater ?? 0, finalTime)
                    guard case .success(let proof) = verified else { return .failure(.unverified) }
                    guard proof.releaseCounter <= UInt64(Self.maximumInteger),
                          proof.releaseCounter >= UInt64(floor) else { return .failure(.counterRollback) }
                    guard proof.expiresAtMs <= UInt64(Self.maximumInteger),
                          proof.expiresAtMs > UInt64(finalTime),
                          proof.matchesNativeSession(input.session, origin: binding.origin, nowMilliseconds: UInt64(finalTime)) else {
                        return .failure(.expired)
                    }
                    guard state.floors[binding.scopeKey] != nil || state.floors.count < 4096 else {
                        return .failure(.storageUnavailable)
                    }
                    state.floors[binding.scopeKey] = Int64(proof.releaseCounter)
                    return .success((proof: proof, verifiedAt: finalTime))
                }
                let committed = try outcome.get()
                // Storage may block after its callback. Keep the binding lock
                // until persistence returns and reject a stale/expired result.
                // A refusal here leaves the already-persisted floor intact; it
                // does not roll back the transaction or authorize later use.
                guard current() == binding else { throw NativeWorkspaceProfileCommitError.bindingChanged }
                let returnedAt: Int64
                do { returnedAt = try clock.nowMilliseconds() }
                catch { throw NativeWorkspaceProfileCommitError.clockUnavailable }
                guard current() == binding else { throw NativeWorkspaceProfileCommitError.bindingChanged }
                guard (0...Self.maximumInteger).contains(returnedAt) else { throw NativeWorkspaceProfileCommitError.clockUnavailable }
                guard returnedAt >= committed.verifiedAt else { throw NativeWorkspaceProfileCommitError.clockRollback }
                // Persist this observation even when it discovers expiry, so a
                // later retry cannot resurrect the profile with an older clock.
                // Reopen a serializable transaction: other gates may meanwhile
                // have advanced either time or this connection's release floor.
                let final: Result<NativeWorkspaceProfileCommittedReceipt, NativeWorkspaceProfileCommitError> = try store.transaction { state in
                    guard state.isValid() else { throw NativeWorkspaceProfileCommitError.storageUnavailable }
                    guard current() == binding else { throw NativeWorkspaceProfileCommitError.bindingChanged }
                    guard returnedAt >= (state.clockHighWater ?? 0) else { return .failure(.clockRollback) }
                    state.clockHighWater = returnedAt
                    guard let savedFloor = state.floors[binding.scopeKey],
                          savedFloor >= Int64(committed.proof.releaseCounter) else { return .failure(.storageUnavailable) }
                    guard savedFloor == Int64(committed.proof.releaseCounter) else { return .failure(.counterRollback) }
                    guard committed.proof.matchesNativeSession(input.session, origin: binding.origin,
                                                               nowMilliseconds: UInt64(returnedAt)) else { return .failure(.expired) }
                    return .success(NativeWorkspaceProfileCommittedReceipt(releaseCounter: Int64(committed.proof.releaseCounter),
                                                                           bootstrapSHA256: committed.proof.bootstrap?.sha256))
                }
                guard current() == binding else { throw NativeWorkspaceProfileCommitError.bindingChanged }
                // Time can advance during this second persistence too. This
                // digest-only receipt attests the recorded observation, never
                // live admission; an execution consumer must check at use.
                return try final.get()
            }
        } catch let failure as NativeWorkspaceProfileCommitError { throw failure }
        catch { throw NativeWorkspaceProfileCommitError.storageUnavailable }
    }
}
