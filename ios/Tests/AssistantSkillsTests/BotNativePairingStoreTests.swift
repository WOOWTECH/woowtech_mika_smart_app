#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import AssistantPersistence
import Foundation
import XCTest
@testable import WoowAssistant

/// The actual exchange, verification and encrypted workspace; no real server or personal Keychain service.
@MainActor final class BotNativePairingStoreTests: XCTestCase {
    @MainActor private final class Fixture {
        let root: URL
        let vaultKeys: LearningKeychainStore
        let nativeKeys: LearningKeychainStore
        let vaultURL: URL
        let store: BotWorkspaceStore
        let http: BotNativeHTTP

        init() throws {
            let id = UUID().uuidString
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("native-pair-test-" + id, isDirectory: true)
            let file = directory.appendingPathComponent("workspace.vault")
            let vaultKeyStore = LearningKeychainStore(service: "io.woowtech.assistant.native-pair-test.vault." + id)
            let sessionKeyStore = LearningKeychainStore(service: "io.woowtech.assistant.native-pair-test.session." + id)
            let args = ["-UITestMode", "-UITestNamespace", id, "-UITestNativePairDiagnostics", BotNativePairingUITestFixture.flag]
            let transport = try XCTUnwrap(BotNativePairingUITestFixture.http(arguments: args,
                origin: BotServiceOrigin(BotNativePairingUITestFixture.origin)))
            root = directory; vaultURL = file; vaultKeys = vaultKeyStore; nativeKeys = sessionKeyStore
            http = transport
            store = BotWorkspaceStore(vault: EncryptedLearningFile(url: file, keys: vaultKeyStore), nativeKeys: sessionKeyStore)
        }

        func reopen() -> BotWorkspaceStore {
            BotWorkspaceStore(vault: EncryptedLearningFile(url: vaultURL, keys: vaultKeys), nativeKeys: nativeKeys)
        }

        func cleanup() {
            do {
                try nativeKeys.removeAll(except: "")
                try vaultKeys.removeAll(except: "")
                if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
            } catch { XCTFail("Could not clean isolated pairing fixture") }
        }
    }

    func testConfirmedExchangeVerifiesAndPersistsEncryptedWorkspace() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        XCTAssertTrue(fixture.store.available)
        XCTAssertTrue(fixture.store.services.isEmpty)
        var attempts: [BotPairExchangeAttempt] = []
        fixture.http.exchangeAttemptObserver = { attempts.append($0) }
        let invitation = try BotNativeInvitation.manual(origin: BotNativePairingUITestFixture.origin,
                                                       code: BotNativePairingUITestFixture.code)
        XCTAssertTrue(attempts.isEmpty)
        let credential = try await BotNativePairing.redeem(invitation, label: "Synthetic device", http: fixture.http)
        let verified = try await BotNativeVerification.connection(origin: invitation.origin, credential: credential, http: fixture.http)
        let record = try BotServiceRecord(name: "Synthetic service", address: invitation.origin.value)
        let id = try fixture.store.installNative(record, verified: verified)
        XCTAssertEqual(attempts, [.authPair])
        XCTAssertEqual(fixture.store.services.count, 1)
        let reloaded = fixture.reopen()
        XCTAssertTrue(reloaded.available)
        let saved = try XCTUnwrap(reloaded.services.first)
        XCTAssertEqual(reloaded.services.count, 1)
        XCTAssertEqual(saved.id, id)
        XCTAssertEqual(saved.profileID, record.profileID)
        XCTAssertEqual(fixture.store.services.first, saved)
        XCTAssertEqual(saved.origin, BotNativePairingUITestFixture.origin)
        XCTAssertEqual(saved.policy, verified.origin)
        XCTAssertEqual(saved.nativePairing, true)
        XCTAssertEqual(saved.nativeVerified, true)
        XCTAssertTrue(saved.isSelectable)
        let restored = try reloaded.nativeCredential(saved)
        XCTAssertEqual(restored.token, BotNativePairingUITestFixture.token)
        XCTAssertEqual(restored.sessionID, BotNativePairingUITestFixture.sessionID)
        XCTAssertEqual(restored.environmentID, BotNativePairingUITestFixture.environmentID)
        XCTAssertEqual(restored.token, verified.credential.token)
        XCTAssertEqual(restored.sessionID, verified.credential.sessionID)
        XCTAssertEqual(restored.environmentID, verified.credential.environmentID)
        let ciphertext = try Data(contentsOf: fixture.vaultURL)
        XCTAssertNil(ciphertext.range(of: Data(BotNativePairingUITestFixture.token.utf8)))
        XCTAssertNil(ciphertext.range(of: Data(BotNativePairingUITestFixture.origin.utf8)))
    }

    func testRejectedExchangeDoesNotSaveWorkspace() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        XCTAssertTrue(fixture.store.available)
        var attempts: [BotPairExchangeAttempt] = []
        fixture.http.exchangeAttemptObserver = { attempts.append($0) }
        let invitation = try BotNativeInvitation.manual(origin: BotNativePairingUITestFixture.origin, code: "23456789ABCE")
        let record = try BotServiceRecord(name: "Synthetic service", address: invitation.origin.value)
        do {
            let credential = try await BotNativePairing.redeem(invitation, label: "Synthetic device", http: fixture.http)
            let verified = try await BotNativeVerification.connection(origin: invitation.origin, credential: credential, http: fixture.http)
            _ = try fixture.store.installNative(record, verified: verified)
            XCTFail("Rejected code must not be installed")
        } catch { XCTAssertEqual(error as? BotNativeError, .rejected) }
        XCTAssertEqual(attempts, [.authPair])
        XCTAssertTrue(fixture.store.services.isEmpty)
        XCTAssertNil(try fixture.nativeKeys.read(id: record.profileID.uuidString))
        let reloaded = fixture.reopen()
        XCTAssertTrue(reloaded.available)
        XCTAssertTrue(reloaded.services.isEmpty)
    }

    func testFailedSessionVerificationDoesNotSaveWorkspace() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        XCTAssertTrue(fixture.store.available)
        var attempts: [BotPairExchangeAttempt] = []
        fixture.http.exchangeAttemptObserver = { attempts.append($0) }
        let invitation = try BotNativeInvitation.manual(origin: BotNativePairingUITestFixture.origin,
                                                       code: BotNativePairingUITestFixture.code)
        let credential = try await BotNativePairing.redeem(invitation, label: "Synthetic device", http: fixture.http)
        let wrongSession = BotNativeCredential(token: credential.token, sessionID: UUID().uuidString)
        let record = try BotServiceRecord(name: "Synthetic service", address: invitation.origin.value)
        do {
            let verified = try await BotNativeVerification.connection(origin: invitation.origin, credential: wrongSession, http: fixture.http)
            _ = try fixture.store.installNative(record, verified: verified)
            XCTFail("Unverified credentials must not be installed")
        } catch { XCTAssertEqual(error as? BotNativeError, .rejected) }
        XCTAssertEqual(attempts, [.authPair])
        XCTAssertTrue(fixture.store.services.isEmpty)
        XCTAssertNil(try fixture.nativeKeys.read(id: record.profileID.uuidString))
        let reloaded = fixture.reopen()
        XCTAssertTrue(reloaded.available)
        XCTAssertTrue(reloaded.services.isEmpty)
    }

    func testVerifiedConnectionRollsBackKeyWhenWorkspaceCannotBePersisted() async throws {
        let fixture = try Fixture(); defer { fixture.cleanup() }
        XCTAssertTrue(fixture.store.available)
        XCTAssertTrue(fixture.store.services.isEmpty)
        var attempts: [BotPairExchangeAttempt] = []
        fixture.http.exchangeAttemptObserver = { attempts.append($0) }
        let invitation = try BotNativeInvitation.manual(origin: BotNativePairingUITestFixture.origin,
                                                       code: BotNativePairingUITestFixture.code)
        let credential = try await BotNativePairing.redeem(invitation, label: "Synthetic device", http: fixture.http)
        let verified = try await BotNativeVerification.connection(origin: invitation.origin, credential: credential, http: fixture.http)
        XCTAssertEqual(attempts, [.authPair])
        XCTAssertEqual(verified.origin, invitation.origin)
        XCTAssertEqual(verified.credential.environmentID, BotNativePairingUITestFixture.environmentID)
        let record = try BotServiceRecord(name: "Synthetic service", address: invitation.origin.value)
        XCTAssertNil(try fixture.nativeKeys.read(id: record.profileID.uuidString))

        // An existing directory at the vault's file path is unconditionally invalid,
        // including when the test runs as a user who can bypass file permissions.
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.vaultURL.path))
        try FileManager.default.createDirectory(at: fixture.vaultURL, withIntermediateDirectories: false)
        XCTAssertThrowsError(try fixture.store.installNative(record, verified: verified)) { error in
            // Recheck the vault before inserting any credential.
            XCTAssertEqual(error as? LearningFileError, .invalidData)
        }
        XCTAssertTrue(fixture.store.services.isEmpty)
        XCTAssertNil(try fixture.nativeKeys.read(id: record.profileID.uuidString))
        XCTAssertFalse(fixture.reopen().available, "An invalid vault must not be treated as empty")

        try FileManager.default.removeItem(at: fixture.vaultURL)
        let reloaded = fixture.reopen()
        XCTAssertTrue(reloaded.available)
        XCTAssertTrue(reloaded.services.isEmpty)
        XCTAssertNil(try fixture.nativeKeys.read(id: record.profileID.uuidString))
    }

    func testSyntheticTransportRequiresIsolatedArgumentsAndRejectsUnknownRequests() async throws {
        let id = UUID().uuidString
        let flag = BotNativePairingUITestFixture.flag
        let args = ["-UITestMode", "-UITestNamespace", id, "-UITestNativePairDiagnostics", flag]
        let origin = try BotServiceOrigin(BotNativePairingUITestFixture.origin)
        XCTAssertNil(try BotNativePairingUITestFixture.http(arguments: [], origin: origin))
        XCTAssertEqual(try BotNativePairingUITestFixture.keychainService(arguments: args),
                       "io.woowtech.assistant.native-pair-fixture." + id)
        let required = [flag, "-UITestMode", "-UITestNamespace", "-UITestNativePairDiagnostics"]
        var invalidArguments: [[String]] = []
        for requiredFlag in required {
            invalidArguments.append(args.filter { $0 != requiredFlag })
            invalidArguments.append(args + [requiredFlag])
            invalidArguments.append(args + [requiredFlag + "=unexpected"])
        }
        invalidArguments.append([flag])
        invalidArguments.append(["-UITestMode", "-UITestNamespace", "invalid", "-UITestNativePairDiagnostics", flag])
        invalidArguments.append(args + ["-LiveModelUITest"])
        invalidArguments.append(args + ["-UITestLegacyServicesFixture"])
        let chat = BotNativePairingUITestFixture.chatFlag
        let history = BotNativePairingUITestFixture.historyFlag
        let preparedInvitation = BotNativePairingUITestFixture.historyInvitationFlag
        let manual = BotNativePairingUITestFixture.manualReplyFlag
        let preparedArgs = args + [chat, history, preparedInvitation]
        XCTAssertNil(try BotNativePairingUITestFixture.preparedHistoryInvitation(arguments: []))
        XCTAssertNil(try BotNativePairingUITestFixture.preparedHistoryInvitation(arguments: args + [chat, history]))
        let prepared = try XCTUnwrap(BotNativePairingUITestFixture.preparedHistoryInvitation(arguments: preparedArgs))
        XCTAssertEqual(prepared.origin, origin.value)
        XCTAssertEqual(prepared.code, BotNativePairingUITestFixture.code)
        XCTAssertEqual(try BotNativePairingUITestFixture.keychainService(arguments: preparedArgs),
                       "io.woowtech.assistant.native-pair-fixture." + id)
        invalidArguments.append([preparedInvitation])
        invalidArguments.append(args + [preparedInvitation])
        invalidArguments.append(args + [chat, preparedInvitation])
        invalidArguments.append(args + [history, preparedInvitation])
        invalidArguments.append(preparedArgs + [preparedInvitation])
        invalidArguments.append(preparedArgs + [preparedInvitation + "=true"])
        invalidArguments.append(preparedArgs + ["-LiveModelUITest"])
        for requiredFlag in required + [chat, history] {
            invalidArguments.append(preparedArgs.filter { $0 != requiredFlag })
            invalidArguments.append(preparedArgs + [requiredFlag])
        }
        let manualArgs = args + [chat, history, manual]
        invalidArguments.append([manual])
        invalidArguments.append(args + [manual])
        invalidArguments.append(args + [chat, manual])
        invalidArguments.append(manualArgs + [manual])
        invalidArguments.append(manualArgs + [manual + "=true"])
        invalidArguments.append(manualArgs + ["-LiveModelUITest"])
        for invalid in invalidArguments {
            XCTAssertThrowsError(try BotNativePairingUITestFixture.http(arguments: invalid, origin: origin))
            XCTAssertThrowsError(try BotNativePairingUITestFixture.keychainService(arguments: invalid))
            if invalid.contains(where: { $0.hasPrefix(preparedInvitation) }) {
                XCTAssertThrowsError(try BotNativePairingUITestFixture.preparedHistoryInvitation(arguments: invalid))
            }
        }
        let manualBinding = try XCTUnwrap(BotNativePairingUITestFixture.chatBinding(arguments: manualArgs, origin: origin))
        XCTAssertTrue(manualBinding.hasManualReply)
        withExtendedLifetime(manualBinding) { }
        let other = try BotServiceOrigin("https://other.example.invalid")
        XCTAssertThrowsError(try BotNativePairingUITestFixture.http(arguments: args, origin: other))
        let http = try XCTUnwrap(BotNativePairingUITestFixture.http(arguments: args, origin: origin))
        for (target, path) in [(origin, "/api/not-allowed"), (other, "/api/auth/session")] {
            do {
                _ = try await http.request(origin: target, path: path)
                XCTFail("Unexpected requests must fail inside the fixture session")
            } catch { XCTAssertEqual(error as? BotNativeError, .unavailable) }
        }
    }
}
#endif
