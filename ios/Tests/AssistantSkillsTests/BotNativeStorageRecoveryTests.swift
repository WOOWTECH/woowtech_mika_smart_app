#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import AssistantPersistence
import Foundation
import XCTest
@testable import WoowAssistant

/// Fault injection at the secure-store boundary; no real credentials or server.
/// The workspace still uses the real encrypted file and registry implementation.
@MainActor final class BotNativeStorageRecoveryTests: XCTestCase {
    private final class Keys: BotNativeKeyStore {
        var values: [String: Data] = [:]
        var unreadable = false
        var transientReadFailures = 0
        var inserts = 0, replacements = 0, removals = 0
        var afterInsert: (() throws -> Void)?
        func read(id: String) throws -> Data? {
            if unreadable { throw LearningFileError.unavailable }
            if transientReadFailures > 0 {
                transientReadFailures -= 1
                throw LearningFileError.unavailable
            }
            return values[id]
        }
        func insert(_ data: Data, id: String) throws {
            inserts += 1
            guard values[id] == nil else { throw LearningFileError.conflict }
            values[id] = data
            try afterInsert?()
        }
        func replace(_ data: Data, id: String) throws {
            replacements += 1
            guard !unreadable, values[id] != nil else { throw LearningFileError.unavailable }
            values[id] = data
        }
        func remove(id: String) throws { removals += 1; values.removeValue(forKey: id) }
        func removeAll(except id: String) throws {
            removals += 1; values = values.filter { $0.key == id }
        }
    }

    @MainActor private final class Fixture {
        let root: URL
        let file: URL
        let vaultKeys = Keys()
        let nativeKeys = Keys()
        let vault: EncryptedLearningFile
        let store: BotWorkspaceStore
        let http: BotNativeHTTP
        var exchanges = 0

        init() throws {
            let id = UUID().uuidString
            root = FileManager.default.temporaryDirectory.appendingPathComponent("native-storage-recovery-" + id)
            file = root.appendingPathComponent("workspace.vault")
            vault = EncryptedLearningFile(url: file, keys: vaultKeys)
            store = BotWorkspaceStore(vault: vault, nativeKeys: nativeKeys)
            let args = ["-UITestMode", "-UITestNamespace", id, "-UITestNativePairDiagnostics", BotNativePairingUITestFixture.flag]
            http = try XCTUnwrap(BotNativePairingUITestFixture.http(arguments: args,
                origin: BotServiceOrigin(BotNativePairingUITestFixture.origin)))
            http.exchangeAttemptObserver = { [weak self] _ in self?.exchanges += 1 }
        }

        func candidate() async throws -> (BotServiceRecord, BotVerifiedNativeConnection) {
            let invitation = try BotNativeInvitation.manual(origin: BotNativePairingUITestFixture.origin,
                                                           code: BotNativePairingUITestFixture.code)
            let credential = try await BotNativePairing.redeem(invitation, label: "Synthetic device", http: http)
            let verified = try await BotNativeVerification.connection(origin: invitation.origin, credential: credential, http: http)
            return (try BotServiceRecord(name: "Synthetic service", address: invitation.origin.value), verified)
        }

        func bytes(token: String = BotNativePairingUITestFixture.token, environment: String? = nil) throws -> Data {
            var object = ["token": token, "sessionID": BotNativePairingUITestFixture.sessionID]
            object["environmentID"] = environment
            return try JSONSerialization.data(withJSONObject: object)
        }

        func seedLegacyCredential() throws -> BotServiceRecord {
            var record = try BotServiceRecord(name: "Preserved service", address: BotNativePairingUITestFixture.origin)
            record.nativePairing = true
            nativeKeys.values[record.profileID.uuidString] = try bytes()
            try store.change { try $0.registry.add(record) }
            return record
        }

        func reopen() -> BotWorkspaceStore {
            BotWorkspaceStore(vault: EncryptedLearningFile(url: file, keys: vaultKeys), nativeKeys: nativeKeys)
        }
        func cleanup() {
            do { try FileManager.default.removeItem(at: root) }
            catch { XCTFail("Could not remove synthetic workspace") }
        }
    }

    func testUnreadableCredentialBlocksPairingAndLocalReloadRecoversWithoutExchange() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let record = try f.seedLegacyCredential()
        let before = f.nativeKeys.values
        let ciphertext = try Data(contentsOf: f.file)
        f.nativeKeys.unreadable = true
        XCTAssertThrowsError(try f.store.prepareNativePairing())
        XCTAssertFalse(f.store.available)
        XCTAssertEqual(f.store.services, [record])
        XCTAssertThrowsError(try f.store.nativeCredential(record))
        let restarted = f.reopen()
        XCTAssertThrowsError(try restarted.prepareNativePairing())
        XCTAssertEqual(f.nativeKeys.values, before)
        XCTAssertEqual(try Data(contentsOf: f.file), ciphertext)
        XCTAssertEqual(f.nativeKeys.inserts + f.nativeKeys.replacements + f.nativeKeys.removals, 0)
        f.nativeKeys.unreadable = false
        try restarted.prepareNativePairing()
        XCTAssertTrue(restarted.available)
        XCTAssertEqual(restarted.services, [record])
        XCTAssertEqual(try restarted.nativeCredential(record).sessionID, BotNativePairingUITestFixture.sessionID)
        XCTAssertEqual(f.exchanges, 0)
    }

    func testMalformedOrMissingCredentialNeverBecomesAnEmptyWorkspace() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let record = try f.seedLegacyCredential()
        let original = try XCTUnwrap(f.nativeKeys.values[record.profileID.uuidString])
        for bad: Data? in [Data("broken".utf8), Data("{}".utf8), nil] {
            f.nativeKeys.values[record.profileID.uuidString] = bad
            let before = f.nativeKeys.values
            let restarted = f.reopen()
            XCTAssertThrowsError(try restarted.prepareNativePairing())
            XCTAssertFalse(restarted.available)
            XCTAssertEqual(restarted.services, [record])
            XCTAssertEqual(f.nativeKeys.values, before)
            XCTAssertEqual(f.nativeKeys.inserts + f.nativeKeys.replacements + f.nativeKeys.removals, 0)
        }
        f.nativeKeys.values[record.profileID.uuidString] = original
        let restored = f.reopen()
        try restored.prepareNativePairing()
        XCTAssertEqual(restored.services, [record])
        XCTAssertEqual(f.exchanges, 0)
    }

    func testUnreadableRegistryPreservesCredentialAndOriginalFileAcrossRestart() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let record = try f.seedLegacyCredential()
        let ciphertext = try Data(contentsOf: f.file), before = f.nativeKeys.values
        f.vaultKeys.unreadable = true
        let restarted = f.reopen()
        XCTAssertFalse(restarted.available)
        XCTAssertThrowsError(try restarted.prepareNativePairing())
        XCTAssertEqual(f.nativeKeys.values, before)
        XCTAssertEqual(try Data(contentsOf: f.file), ciphertext)
        XCTAssertEqual(f.nativeKeys.inserts + f.nativeKeys.replacements + f.nativeKeys.removals, 0)
        f.vaultKeys.unreadable = false
        try restarted.prepareNativePairing()
        XCTAssertEqual(restarted.services, [record])
        XCTAssertEqual(f.exchanges, 0)
    }

    func testExplicitlySignedOutEmptyProfileDoesNotBlockNewPairing() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let record = try f.seedLegacyCredential()
        try f.store.change {
            _ = try $0.registry.retire(record.id, remove: false)
            $0.registry.acknowledgeRemoval(record.profileID)
        }
        f.nativeKeys.values.removeValue(forKey: record.profileID.uuidString)
        let restarted = f.reopen()
        try restarted.prepareNativePairing()
        XCTAssertTrue(restarted.available)
        let signedOut = try XCTUnwrap(restarted.services.first)
        XCTAssertEqual(signedOut.id, record.id)
        XCTAssertNotEqual(signedOut.profileID, record.profileID)
        XCTAssertFalse(signedOut.enabled)
        XCTAssertFalse(signedOut.isSelectable)
        XCTAssertEqual(f.nativeKeys.inserts + f.nativeKeys.replacements + f.nativeKeys.removals, 0)
        XCTAssertEqual(f.exchanges, 0)
        f.nativeKeys.unreadable = true
        XCTAssertThrowsError(try restarted.prepareNativePairing(), "Even a signed-out profile must not hide a thrown read")
    }

    func testUnreadableCredentialCannotRetireOrRemoveService() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let record = try f.seedLegacyCredential(), before = f.nativeKeys.values
        let ciphertext = try Data(contentsOf: f.file)
        f.nativeKeys.unreadable = true
        for remove in [false, true] {
            do { try await f.store.retire(record.id, remove: remove); XCTFail("Unreadable data must not be retired") }
            catch { XCTAssertEqual(error as? BotNativeError, .storage) }
        }
        XCTAssertEqual(f.store.services, [record])
        XCTAssertEqual(f.nativeKeys.values, before)
        XCTAssertTrue(f.store.state.registry.retiredProfiles.isEmpty)
        XCTAssertEqual(try Data(contentsOf: f.file), ciphertext)
        XCTAssertEqual(f.nativeKeys.removals, 0)
    }

    func testBindingCannotOverwriteNewerCredentialWithStaleMemory() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let record = try f.seedLegacyCredential(), stale = try f.store.nativeCredential(record)
        let newer = try f.bytes(token: "omb_sess_" + String(repeating: "z", count: 43))
        f.nativeKeys.values[record.profileID.uuidString] = newer
        XCTAssertThrowsError(try f.store.bindNativeEnvironment(record, credential: stale, environmentID: "synthetic-environment")) {
            XCTAssertEqual($0 as? BotNativeError, .storageRecoveryRequired)
        }
        XCTAssertEqual(f.nativeKeys.values[record.profileID.uuidString], newer)
        XCTAssertEqual(f.nativeKeys.replacements + f.nativeKeys.removals, 0)
        XCTAssertEqual(try f.reopen().nativeCredential(record).token, "omb_sess_" + String(repeating: "z", count: 43))
        let newlyBound = try f.bytes(environment: "different-environment")
        f.nativeKeys.values[record.profileID.uuidString] = newlyBound
        XCTAssertThrowsError(try f.store.bindNativeEnvironment(record, credential: stale, environmentID: "synthetic-environment"))
        XCTAssertEqual(f.nativeKeys.values[record.profileID.uuidString], newlyBound)
        XCTAssertEqual(f.nativeKeys.replacements + f.nativeKeys.removals, 0)
    }

    func testStaleRetirementCannotRemoveAReplacedProfile() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let record = try f.seedLegacyCredential(), before = f.nativeKeys.values
        let other = f.reopen()
        try other.change {
            _ = try $0.registry.retire(record.id, remove: false)
            $0.registry.acknowledgeRemoval(record.profileID)
        }
        let ciphertext = try Data(contentsOf: f.file)
        do { try await f.store.retire(record.id, remove: true); XCTFail("Stale caller must not retire a new profile") }
        catch { XCTAssertEqual(error as? BotServiceError, .stale) }
        XCTAssertEqual(try Data(contentsOf: f.file), ciphertext)
        XCTAssertEqual(f.reopen().services, other.services)
        XCTAssertEqual(f.nativeKeys.values, before)
        XCTAssertEqual(f.nativeKeys.removals, 0)
    }

    func testBindingRequiresReadableCredentialAndFreshEnabledRegistry() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let record = try f.seedLegacyCredential(), credential = try f.store.nativeCredential(record)
        let before = f.nativeKeys.values
        f.nativeKeys.unreadable = true
        XCTAssertThrowsError(try f.store.bindNativeEnvironment(record, credential: credential, environmentID: "synthetic-environment"))
        f.nativeKeys.unreadable = false
        // A second store disables the service after the first took its snapshot.
        let other = f.reopen()
        try other.change { try $0.registry.setEnabled(record.id, false) }
        XCTAssertThrowsError(try f.store.bindNativeEnvironment(record, credential: credential, environmentID: "synthetic-environment"))
        XCTAssertEqual(f.nativeKeys.values, before)
        XCTAssertEqual(f.nativeKeys.replacements + f.nativeKeys.removals, 0)
    }

    func testBindingIsIdempotentAndPersistsAfterReopen() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let record = try f.seedLegacyCredential(), credential = try f.store.nativeCredential(record)
        let environment = "synthetic-environment"
        _ = try f.store.bindNativeEnvironment(record, credential: credential, environmentID: environment)
        _ = try f.store.bindNativeEnvironment(record, credential: credential, environmentID: environment)
        XCTAssertEqual(f.nativeKeys.replacements, 1)
        let restarted = f.reopen(), restored = try restarted.nativeCredential(record)
        XCTAssertEqual(restored.token, credential.token)
        XCTAssertEqual(restored.sessionID, credential.sessionID)
        XCTAssertEqual(restored.environmentID, environment)
        XCTAssertEqual(restarted.services, [record])
    }

    func testInstallRechecksUnreadableAndOccupiedKeyBeforeInserting() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let (record, verified) = try await f.candidate()
        f.nativeKeys.unreadable = true
        XCTAssertThrowsError(try f.store.installNative(record, verified: verified))
        XCTAssertEqual(f.nativeKeys.inserts + f.nativeKeys.removals, 0)
        f.nativeKeys.unreadable = false
        let old = try f.bytes(token: "omb_sess_" + String(repeating: "z", count: 43))
        f.nativeKeys.values[record.profileID.uuidString] = old
        try f.store.prepareNativePairing()
        XCTAssertThrowsError(try f.store.installNative(record, verified: verified))
        XCTAssertEqual(f.nativeKeys.values[record.profileID.uuidString], old)
        XCTAssertEqual(f.nativeKeys.inserts + f.nativeKeys.replacements + f.nativeKeys.removals, 0)
        XCTAssertTrue(f.reopen().services.isEmpty)
    }

    func testUnknownSecureInsertPreservesDataAndNeverPublishesService() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let (record, verified) = try await f.candidate()
        f.nativeKeys.afterInsert = { throw LearningFileError.unavailable }
        XCTAssertThrowsError(try f.store.installNative(record, verified: verified)) {
            XCTAssertEqual($0 as? BotNativeError, .storageRecoveryRequired)
        }
        let stored = try XCTUnwrap(f.nativeKeys.values[record.profileID.uuidString])
        XCTAssertEqual(try BotNativeCredentialStorage.decode(stored).token, verified.credential.token)
        XCTAssertEqual(f.nativeKeys.removals, 0)
        XCTAssertFalse(f.store.available)
        let restarted = f.reopen()
        XCTAssertTrue(restarted.services.isEmpty, "Unreferenced keys must not automatically become visible services")
        XCTAssertEqual(f.nativeKeys.values[record.profileID.uuidString], stored)
    }

    func testUnknownRegistrySaveRetainsNewKeyAndExistingWorkspace() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let existing = try f.seedLegacyCredential()
        let ciphertext = try Data(contentsOf: f.file)
        let (record, verified) = try await f.candidate()
        // Secure storage becomes unavailable between the last registry read and
        // its attempted save. Rollback cannot prove that publication failed.
        f.nativeKeys.afterInsert = { [weak f] in f?.vaultKeys.unreadable = true }
        XCTAssertThrowsError(try f.store.installNative(record, verified: verified)) {
            XCTAssertEqual($0 as? BotNativeError, .storageRecoveryRequired)
        }
        XCTAssertNotNil(f.nativeKeys.values[record.profileID.uuidString])
        XCTAssertEqual(f.nativeKeys.removals, 0)
        XCTAssertEqual(try Data(contentsOf: f.file), ciphertext)
        f.vaultKeys.unreadable = false
        let restarted = f.reopen()
        XCTAssertEqual(restarted.services, [existing])
        XCTAssertNotNil(f.nativeKeys.values[record.profileID.uuidString])
        XCTAssertEqual(f.exchanges, 1, "Local recovery must not automatically repeat the exchange")
    }

    func testProvenUnpublishedSaveRollsBackOnlyItsOwnNewCredential() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let existing = try f.seedLegacyCredential(), before = f.nativeKeys.values
        let ciphertext = try Data(contentsOf: f.file)
        let (record, verified) = try await f.candidate()
        f.nativeKeys.afterInsert = { [weak f] in f?.vaultKeys.transientReadFailures = 1 }
        XCTAssertThrowsError(try f.store.installNative(record, verified: verified))
        XCTAssertEqual(f.nativeKeys.values, before)
        XCTAssertEqual(f.nativeKeys.removals, 1)
        XCTAssertEqual(try Data(contentsOf: f.file), ciphertext)
        let restarted = f.reopen()
        try restarted.prepareNativePairing()
        XCTAssertEqual(restarted.services, [existing])
        XCTAssertEqual(f.exchanges, 1)
    }
}
#endif
