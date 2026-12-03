#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import Combine
import Foundation
import XCTest
@testable import WoowAssistant

/// Pure admission/observer checks: no harness, workspace, WebKit store or Keychain opens.
final class BotWebProfileRestartFixtureContractTests: XCTestCase {
    private let flag = "-UITestBotWebProfileRestart"

    func testAcceptsOnlyExplicitIsolatedOptIn() {
        let namespace = UUID()
        for value in [namespace.uuidString, namespace.uuidString.lowercased()] {
            let args = ["App", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                        flag, "-UITestMode", "-UITestNamespace", value]
            XCTAssertTrue(BotWebProfileRestartFixture.requested(args))
            XCTAssertEqual(BotWebProfileRestartFixture.namespace(args), namespace)
        }
        for args in [[], ["App"], ["App", "-UITestMode", "-UITestNamespace", namespace.uuidString]] {
            XCTAssertFalse(BotWebProfileRestartFixture.requested(args))
            XCTAssertNil(BotWebProfileRestartFixture.namespace(args), "Ordinary launches never acquire fixture storage")
        }
    }

    func testRejectsMissingDuplicateMalformedLiveAndConflictingFlags() {
        let value = UUID().uuidString
        let valid = ["App", flag, "-UITestMode", "-UITestNamespace", value]
        var invalid: [(String, [String])] = []
        for required in [flag, "-UITestMode", "-UITestNamespace"] {
            invalid.append(("missing " + required, valid.filter { $0 != required }))
            invalid.append(("duplicate " + required, valid + [required]))
        }
        invalid.append(("duplicate namespace with second UUID", valid + ["-UITestNamespace", UUID().uuidString]))
        invalid.append(("missing namespace value", Array(valid.dropLast())))
        for malformed in ["", "not-a-uuid", "{" + value + "}", " " + value, value + " ",
                          String(value.dropLast()), value.replacingOccurrences(of: "-", with: "")] {
            invalid.append(("malformed UUID " + malformed, Array(valid.dropLast()) + [malformed]))
        }
        for lookalike in [flag + "=true", flag + "Typo"] {
            let args = valid.map { $0 == flag ? lookalike : $0 }
            XCTAssertTrue(BotWebProfileRestartFixture.requested(args), "Malformed intent must still bypass production startup")
            invalid.append(("malformed fixture flag", args))
            invalid.append(("exact flag plus malformed duplicate", valid + [lookalike]))
        }
        for lookalike in ["-UITestMode=true", "-UITestNamespace=" + value] {
            invalid.append(("malformed companion flag", valid + [lookalike]))
        }
        for conflict in ["-Live", "-LiveModelUITest", "-LiveModelUITestNamespace", "-LiveModelUITestCleanup",
                         "-UITestResetStorage", "-UITestBotMobileCapabilities", "-UITestNativePairSynthetic",
                         "-UITestNativePairDiagnostics", "-UITestLegacyServicesFixture", "-UITestOtherFixture"] {
            invalid.append(("conflicting " + conflict, valid + [conflict]))
        }
        for (reason, args) in invalid {
            XCTAssertNil(BotWebProfileRestartFixture.namespace(args), reason)
            if args.contains(where: { $0.hasPrefix(flag) }) {
                XCTAssertTrue(BotWebProfileRestartFixture.requested(args), "Keep invalid intent on the disabled fixture screen: " + reason)
            }
        }
    }

    @MainActor func testLoadWatcherIgnoresOldFailureUntilNewNavigationCompletes() {
        let source = ProfileRestartPublishedNavigation(failed: true)
        var failures = 0
        let state = BotWebProfileRestartLoadState(loading: source.$loading, failed: source.$failed) { failures += 1 }
        XCTAssertEqual(failures, 0, "Replaying the previous process failure must not finish this request")
        XCTAssertEqual(state.phase, .awaitingStart)
        XCTAssertFalse(state.isReady(failed: source.failed, loading: false, webLoading: false,
                                     urlMatches: true, titleMatches: true))
        XCTAssertFalse(state.isReady(failed: false, loading: false, webLoading: false,
                                     urlMatches: true, titleMatches: true), "Even an idle snapshot cannot bypass a new start/end")

        // Product didStart publishes loading before clearing the previous failure.
        source.loading = true
        XCTAssertEqual(state.phase, .loading)
        XCTAssertEqual(failures, 0, "Old failed remains true until didStart clears it")
        source.failed = false
        XCTAssertFalse(state.isReady(failed: false, loading: true, webLoading: true,
                                     urlMatches: true, titleMatches: true))
        source.loading = false
        XCTAssertEqual(state.phase, .loadingEnded)
        XCTAssertFalse(state.isReady(failed: false, loading: false, webLoading: false,
                                     urlMatches: true, titleMatches: false), "The previous document cannot finish this load")
        XCTAssertFalse(state.isReady(failed: false, loading: false, webLoading: false,
                                     urlMatches: false, titleMatches: true))
        XCTAssertTrue(state.isReady(failed: false, loading: false, webLoading: false,
                                    urlMatches: true, titleMatches: true))
        XCTAssertEqual(failures, 0)
    }

    @MainActor func testLoadWatcherRejectsNewFailuresEvenIfDocumentLaterLooksReady() {
        for initialFailed in [false, true] {
            for afterStart in [false, true] {
                let source = ProfileRestartPublishedNavigation(failed: initialFailed)
                var failures = 0
                let state = BotWebProfileRestartLoadState(loading: source.$loading, failed: source.$failed) { failures += 1 }
                XCTAssertEqual(failures, 0)
                if afterStart { source.loading = true; source.failed = false }
                // Includes a repeated true before didStart and failure after start.
                source.loading = false
                source.failed = true
                XCTAssertEqual(failures, 1, "A new failure emission is terminal, even before didStart")
                XCTAssertTrue(state.emittedFailure)
                // Reproduce a reset before deferred readiness Tasks inspect state.
                source.loading = true; source.failed = false; source.loading = false
                XCTAssertFalse(state.isReady(failed: false, loading: false, webLoading: false,
                                             urlMatches: true, titleMatches: true), "Later title/readiness cannot erase failure")
                source.failed = true
                XCTAssertEqual(failures, 1, "One request must finish only once")
            }
        }
    }
}

@MainActor private final class ProfileRestartPublishedNavigation {
    @Published var loading = false
    @Published var failed: Bool
    init(failed: Bool) { self.failed = failed }
}
#endif
