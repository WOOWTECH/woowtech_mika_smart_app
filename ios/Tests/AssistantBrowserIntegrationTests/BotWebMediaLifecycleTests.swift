#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import AssistantBrowser
import AssistantPersistence
import AVFoundation
import UIKit
import WebKit
import XCTest
@testable import WoowAssistant

/// Real WK documents and frame metadata; delegate requests and system answers
/// are injected. These do not prove OS permission UI, file picking or capture.
@MainActor final class BotWebMediaLifecycleTests: XCTestCase {
    func testPackagedWhenInUseDescriptionAndWebKitLocationAPIExist() async throws {
        let purpose = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSLocationWhenInUseUsageDescription") as? String)
        XCTAssertFalse(purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "NSLocationAlwaysAndWhenInUseUsageDescription"))
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        let available = try await host.session.webView.evaluateJavaScript("typeof navigator.geolocation.getCurrentPosition === 'function'")
        XCTAssertEqual(available as? Bool, true)
        // Do not request coordinates or present an OS permission prompt here.
    }

    func testBackgroundAndScreenLeavePreserveUnsentDocumentAfterConsent() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        host.session.mediaAuthorizationForTesting = { _ in true }
        let answer = host.request(.microphone)
        host.session.decideMediaConsent(try XCTUnwrap(host.session.mediaConsent).id, allow: true)
        try await host.wait { !answer.values.isEmpty }
        XCTAssertEqual(answer.values, [.grant])
        host.session.mediaSceneChanged(.background)
        host.session.leaveMediaScreen()
        host.session.mediaSceneChanged(.active)
        host.session.enterMediaScreen()
        try await host.wait { host.session.mediaReadyForTesting }
        try await host.assertDraftRetained()
        XCTAssertEqual(host.session.webView.cameraCaptureState, .none)
        XCTAssertEqual(host.session.webView.microphoneCaptureState, .none)
    }

    func testConsentDeclineDoesNotAskSystemAndPreservesDraft() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        var calls = 0
        host.session.mediaAuthorizationForTesting = { _ in calls += 1; return true }
        let answer = host.request(.cameraAndMicrophone)
        let id = try XCTUnwrap(host.session.mediaConsent).id
        host.session.decideMediaConsent(id, allow: false)
        host.session.decideMediaConsent(id, allow: true)
        XCTAssertEqual(answer.values, [.deny]); XCTAssertEqual(calls, 0)
        try await host.assertDraftRetained()
    }

    func testConcurrentRequestCannotReplacePendingConsent() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        let first = host.request(.camera)
        let id = try XCTUnwrap(host.session.mediaConsent).id
        let second = host.request(.microphone)
        XCTAssertEqual(second.values, [.deny])
        XCTAssertEqual(host.session.mediaConsent?.id, id)
        host.session.decideMediaConsent(id, allow: false)
        XCTAssertEqual(first.values, [.deny])
    }

    func testSystemDenialStopsBeforeRequestingSecondDevice() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        var devices: [AVMediaType] = []
        host.session.mediaAuthorizationForTesting = { device in devices.append(device); return false }
        let answer = host.request(.cameraAndMicrophone)
        host.session.decideMediaConsent(try XCTUnwrap(host.session.mediaConsent).id, allow: true)
        try await host.wait { !answer.values.isEmpty }
        XCTAssertEqual(answer.values, [.deny]); XCTAssertEqual(devices, [.video])
    }

    func testBothDevicesRequireExplicitConsentAndBothSystemPermissions() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        var devices: [AVMediaType] = []
        host.session.mediaAuthorizationForTesting = { device in devices.append(device); return true }
        let answer = host.request(.cameraAndMicrophone)
        XCTAssertTrue(devices.isEmpty); XCTAssertTrue(answer.values.isEmpty)
        host.session.decideMediaConsent(try XCTUnwrap(host.session.mediaConsent).id, allow: true)
        try await host.wait { !answer.values.isEmpty }
        XCTAssertEqual(devices, [.video, .audio]); XCTAssertEqual(answer.values, [.grant])
    }

    func testLateSystemApprovalAfterLeaveCannotGrantOrAskSecondDevice() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        let system = SuspendedAuthorization(); defer { system.resolve(true) }
        host.session.mediaAuthorizationForTesting = { await system.authorize($0) }
        let answer = host.request(.cameraAndMicrophone)
        host.session.decideMediaConsent(try XCTUnwrap(host.session.mediaConsent).id, allow: true)
        try await host.wait { system.pending != nil }
        host.session.leaveMediaScreen(); host.session.enterMediaScreen()
        system.resolve(true)
        try await host.wait { system.completed == 1 && host.session.mediaReadyForTesting }
        XCTAssertEqual(answer.values, [.deny]); XCTAssertEqual(system.devices, [.video])
        try await host.assertDraftRetained()
    }

    func testInactiveWaitsForForegroundAndCaptureStopBeforeGrant() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        let system = SuspendedAuthorization(); defer { system.resolve(true) }
        host.session.mediaAuthorizationForTesting = { await system.authorize($0) }
        let answer = host.request(.microphone)
        host.session.decideMediaConsent(try XCTUnwrap(host.session.mediaConsent).id, allow: true)
        try await host.wait { system.pending != nil }
        host.session.mediaSceneChanged(.inactive)
        system.resolve(true)
        try await host.wait { system.completed == 1 }
        XCTAssertTrue(answer.values.isEmpty)
        host.session.mediaSceneChanged(.active)
        try await host.wait { !answer.values.isEmpty }
        XCTAssertEqual(answer.values, [.grant])
        try await host.assertDraftRetained()
    }

    func testBackgroundCancelsPendingAuthorizationEvenAfterReturn() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        let system = SuspendedAuthorization(); defer { system.resolve(true) }
        host.session.mediaAuthorizationForTesting = { await system.authorize($0) }
        let answer = host.request(.microphone)
        host.session.decideMediaConsent(try XCTUnwrap(host.session.mediaConsent).id, allow: true)
        try await host.wait { system.pending != nil }
        host.session.mediaSceneChanged(.background); host.session.mediaSceneChanged(.active)
        system.resolve(true)
        try await host.wait { system.completed == 1 }
        XCTAssertEqual(answer.values, [.deny])
        try await host.assertDraftRetained()
    }

    func testSameURLNavigationCancelsPreviousDocumentAuthorization() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        let system = SuspendedAuthorization(); defer { system.resolve(true) }
        host.session.mediaAuthorizationForTesting = { await system.authorize($0) }
        let answer = host.request(.camera)
        host.session.decideMediaConsent(try XCTUnwrap(host.session.mediaConsent).id, allow: true)
        try await host.wait { system.pending != nil }
        try await host.load()
        system.resolve(true)
        try await host.wait { system.completed == 1 }
        XCTAssertEqual(answer.values, [.deny])
        XCTAssertNil(host.session.mediaConsent)
    }

    func testSelectionRecheckedAfterSystemAuthorization() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        let system = SuspendedAuthorization(); defer { system.resolve(true) }
        host.session.mediaAuthorizationForTesting = { await system.authorize($0) }
        let answer = host.request(.microphone)
        host.session.decideMediaConsent(try XCTUnwrap(host.session.mediaConsent).id, allow: true)
        try await host.wait { system.pending != nil }
        host.selection.selected = false
        system.resolve(true)
        try await host.wait { !answer.values.isEmpty }
        XCTAssertEqual(answer.values, [.deny])
    }

    func testSelectionChangedBeforeTaskStartNeverAsksSystem() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        var calls = 0
        host.session.mediaAuthorizationForTesting = { _ in calls += 1; return true }
        let answer = host.request(.cameraAndMicrophone)
        host.session.decideMediaConsent(try XCTUnwrap(host.session.mediaConsent).id, allow: true)
        // No suspension between consent and selection change: the Task has not
        // started, and cannot rely on the preceding synchronous admission.
        host.selection.selected = false
        try await host.wait { !answer.values.isEmpty }
        XCTAssertEqual(answer.values, [.deny]); XCTAssertEqual(calls, 0)
    }

    func testSubframeAndUnselectedServiceNeverOfferConsent() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        let child = try XCTUnwrap(host.childFrame)
        XCTAssertFalse(child.isMainFrame)
        XCTAssertEqual(host.request(.camera, frame: child).values, [.deny])
        host.selection.selected = false
        XCTAssertEqual(host.request(.microphone).values, [.deny])
        XCTAssertNil(host.session.mediaConsent)
    }

    func testInvalidationDeniesPendingConsentExactlyOnce() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        let answer = host.request(.camera)
        let id = try XCTUnwrap(host.session.mediaConsent).id
        host.session.invalidate()
        host.session.decideMediaConsent(id, allow: true)
        XCTAssertEqual(answer.values, [.deny]); XCTAssertNil(host.session.mediaConsent)
    }

    @MainActor private final class SuspendedAuthorization {
        var devices: [AVMediaType] = []
        var pending: CheckedContinuation<Bool, Never>?
        var completed = 0
        func authorize(_ device: AVMediaType) async -> Bool {
            devices.append(device)
            let result = await withCheckedContinuation { pending = $0 }
            completed += 1
            return result
        }
        func resolve(_ value: Bool) {
            let continuation = pending; pending = nil
            continuation?.resume(returning: value)
        }
    }
    private final class Answers { var values: [WKPermissionDecision] = [] }
    private final class Selection { var selected = true }

    @MainActor private final class Host: NSObject, WKScriptMessageHandler {
        let selection: Selection
        let session: BotWebSession
        let window: UIWindow
        let controller = UIViewController()
        let previous: UIWindow?
        var mainFrame: WKFrameInfo?, childFrame: WKFrameInfo?
        var documentID = UUID().uuidString
        var loaded = false, closed = false
        static func make() throws -> Host {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            return try Host(scene: scene)
        }
        private init(scene: UIWindowScene) throws {
            previous = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            let selected = Selection(); selection = selected
            var service = try BotServiceRecord(name: "Media fixture", address: "https://media.example.invalid")
            service.webProfileSelected = true
            session = BotWebSession(service: service, dataStore: .nonPersistent(), isSelected: { _ in selected.selected })
            super.init()
            session.webView.configuration.userContentController.add(self, name: "mediaFixture")
            controller.view = session.webView
            window.rootViewController = controller; window.makeKeyAndVisible()
            session.enterMediaScreen(); session.mediaSceneChanged(.active)
        }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.frameInfo.isMainFrame { mainFrame = message.frameInfo }
            else { childFrame = message.frameInfo }
        }
        func load() async throws {
            mainFrame = nil; childFrame = nil; documentID = UUID().uuidString
            let html = """
            <!doctype html><meta name="viewport" content="width=device-width"><title>\(documentID)</title>
            <textarea id="draft">UNSENT_DRAFT</textarea><input id="files" type="file">
            <script>window.originalFileInput=document.getElementById('files');</script>
            <iframe srcdoc="<script>webkit.messageHandlers.mediaFixture.postMessage('child')</script>"></iframe>
            """
            _ = try XCTUnwrap(session.webView.loadHTMLString(html, baseURL: session.service.policy.url))
            try await wait(timeout: loaded ? 20 : 75) {
                self.session.webView.title == self.documentID && !self.session.loading && self.session.mediaReadyForTesting
            }
            _ = try await session.webView.evaluateJavaScript("webkit.messageHandlers.mediaFixture.postMessage('main')")
            try await wait { self.mainFrame != nil && self.childFrame != nil }
            XCTAssertEqual(session.webView.url, session.service.policy.url)
            loaded = true
        }
        func request(_ type: WKMediaCaptureType, frame: WKFrameInfo? = nil) -> Answers {
            let answers = Answers()
            guard let frame = frame ?? mainFrame else { XCTFail("Missing native frame metadata"); return answers }
            session.webView(session.webView, requestMediaCapturePermissionFor: frame.securityOrigin,
                            initiatedByFrame: frame, type: type) { answers.values.append($0) }
            return answers
        }
        func assertDraftRetained() async throws {
            let result = try await session.webView.evaluateJavaScript("document.title === '\(documentID)' && document.getElementById('draft').value === 'UNSENT_DRAFT' && window.originalFileInput === document.getElementById('files')")
            XCTAssertEqual(result as? Bool, true, "No reload: preserve the same document, unsent text and input element")
        }
        func wait(timeout: TimeInterval = 5, _ predicate: () -> Bool) async throws {
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            while !predicate(), ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
            guard predicate() else { XCTFail("Media fixture deadline"); throw Failure.deadline }
        }
        func close() {
            guard !closed else { return }; closed = true
            session.mediaAuthorizationForTesting = nil
            session.invalidate()
            session.webView.configuration.userContentController.removeScriptMessageHandler(forName: "mediaFixture")
            controller.view = UIView(); window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
            let folder = PendingFileFolder.live("BotDownloads/" + session.service.profileID.uuidString).root
            do { if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) } }
            catch { XCTFail("Cannot remove fixture download folder") }
        }
    }
    private enum Failure: Error { case deadline }
}
#endif
