#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import AssistantPersistence
import Foundation
import XCTest
@testable import WoowAssistant

/// Synthetic vault and isolated key services. Navigation is intercepted before any network load.
@MainActor final class BotWebSelectorTests: XCTestCase {
    @MainActor private final class Fixture {
        let root: URL
        let vaultKeys: LearningKeychainStore
        let nativeKeys: LearningKeychainStore
        let store: BotWorkspaceStore
        let native: BotServiceRecord
        let oldWeb: BotServiceRecord
        let otherWeb: BotServiceRecord
        let unrelated: BotServiceRecord
        let key = Data("synthetic-native-key-do-not-transfer".utf8)

        init() throws {
            let id = UUID().uuidString
            root = FileManager.default.temporaryDirectory.appendingPathComponent("web-selector-" + id)
            vaultKeys = LearningKeychainStore(service: "web-selector.vault." + id)
            nativeKeys = LearningKeychainStore(service: "web-selector.native." + id)
            store = BotWorkspaceStore(vault: EncryptedLearningFile(url: root.appendingPathComponent("workspace.vault"), keys: vaultKeys), nativeKeys: nativeKeys)
            var record = try BotServiceRecord(name: "Native", address: "https://same.example.invalid")
            record.nativePairing = true; record.nativeVerified = true; native = record
            oldWeb = try BotServiceRecord(name: "Old web", address: "https://same.example.invalid")
            otherWeb = try BotServiceRecord(name: "Other web account", address: "https://same.example.invalid")
            unrelated = try BotServiceRecord(name: "Unrelated", address: "https://else.example.invalid")
            try nativeKeys.insert(key, id: native.profileID.uuidString)
            try store.change {
                try $0.registry.add(native); try $0.registry.add(oldWeb)
                try $0.registry.add(otherWeb); try $0.registry.add(unrelated)
            }
        }
        func cleanup() {
            store.webNavigationForTesting = nil
            do {
                try nativeKeys.removeAll(except: ""); try vaultKeys.removeAll(except: "")
                if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
            } catch { XCTFail("Isolated fixture cleanup failed") }
        }
        func target(_ service: BotServiceRecord, event: String = "event-1") throws -> BotNotificationTarget {
            try BotNotificationTarget(fields: ["v": "1", "serviceId": service.id.uuidString,
                "botId": "bot", "threadId": "thread", "eventId": event, "reason": "finished"])
        }
    }

    func testNativeOpenAndResumeRequireChoiceWithoutTouchingNativeKey() throws {
        let f = try Fixture(); defer { f.cleanup() }
        f.store.openService(f.native.id)
        XCTAssertEqual(f.store.selectedService, f.native.id)
        XCTAssertEqual(f.store.webChoice, BotWebChoice(sourceID: f.native.id, target: nil))
        XCTAssertFalse(f.store.services.first(where: { $0.id == f.oldWeb.id })!.isSelectable)
        XCTAssertEqual(try f.nativeKeys.read(id: f.native.profileID.uuidString), f.key)
        f.store.cancelWebChoice()
        f.store.rememberResume(f.native.id); f.store.resumeIfNeeded()
        XCTAssertEqual(f.store.webChoice?.sourceID, f.native.id)
        XCTAssertEqual(try f.nativeKeys.read(id: f.native.profileID.uuidString), f.key)
    }

    func testRestorationIsExplicitAndDoesNotMergeSameOriginAccounts() throws {
        let f = try Fixture(); defer { f.cleanup() }
        f.store.openService(f.native.id)
        try f.store.restoreWebProfile(f.oldWeb.id)
        let a = try XCTUnwrap(f.store.services.first(where: { $0.id == f.oldWeb.id }))
        let b = try XCTUnwrap(f.store.services.first(where: { $0.id == f.otherWeb.id }))
        XCTAssertTrue(a.isSelectable); XCTAssertNil(a.nativeVerified)
        XCTAssertFalse(b.isSelectable); XCTAssertNotEqual(a.profileID, b.profileID)
        XCTAssertThrowsError(try f.store.restoreWebProfile(f.native.id))
        XCTAssertEqual(try f.nativeKeys.read(id: f.native.profileID.uuidString), f.key)
    }

    func testNativeNotificationWaitsForChoiceAndNeverRoutesItsTargetToWebAccount() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let target = try f.target(f.native)
        XCTAssertTrue(f.store.openNotificationTarget(target))
        XCTAssertEqual(f.store.webChoice?.target, target)
        XCTAssertTrue(f.store.state.openedEvents.isEmpty)
        try f.store.restoreWebProfile(f.oldWeb.id)
        var invoked = false
        f.store.webNavigationForTesting = { id, pairing, targeted in
            invoked = true
            XCTAssertEqual(f.store.selectedService, id)
            XCTAssertEqual(id, f.oldWeb.id); XCTAssertFalse(pairing); XCTAssertFalse(targeted)
        }
        f.store.openWebService(f.oldWeb.id, pairingURL: nil)
        XCTAssertTrue(invoked); XCTAssertNil(f.store.webChoice)
        XCTAssertEqual(f.store.state.openedEvents, [target.deduplicationKey])
        XCTAssertEqual(try f.nativeKeys.read(id: f.native.profileID.uuidString), f.key)
    }

    func testWebNotificationTargetsOnlyExactProfileAndPairingSelectsBeforeLoad() throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.store.restoreWebProfile(f.oldWeb.id)
        let target = try f.target(f.oldWeb)
        XCTAssertTrue(f.store.openNotificationTarget(target))
        var calls: [(Bool, Bool)] = []
        f.store.webNavigationForTesting = { id, pairing, targeted in
            XCTAssertEqual(f.store.selectedService, id)
            calls.append((pairing, targeted))
        }
        f.store.openWebService(f.oldWeb.id, pairingURL: nil)
        XCTAssertEqual(calls.count, 1); XCTAssertTrue(calls[0].1)
        f.store.showWebChoice(f.native.id)
        try f.store.restoreWebProfile(f.unrelated.id)
        f.store.openWebService(f.unrelated.id, pairingURL: nil)
        XCTAssertEqual(calls.count, 1, "A stale or unrelated profile cannot satisfy this choice")
        let url = try BotPairingLink.validate("https://same.example.invalid/pair#code=synthetic-code", for: f.oldWeb.policy)
        f.store.openWebService(f.oldWeb.id, pairingURL: url)
        XCTAssertEqual(calls.count, 2); XCTAssertTrue(calls[1].0)
    }

    func testCancelNotificationChoiceDoesNotConsumeEvent() throws {
        let f = try Fixture(); defer { f.cleanup() }
        let target = try f.target(f.native)
        XCTAssertTrue(f.store.openNotificationTarget(target))
        f.store.cancelWebChoice()
        XCTAssertTrue(f.store.state.openedEvents.isEmpty)
        XCTAssertTrue(f.store.openNotificationTarget(target))
    }
}
#endif
