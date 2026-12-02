#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import XCTest
@testable import WoowAssistant

/// Launch admission only; the UI suite supplies native WK/keyboard evidence.
@MainActor final class BotWebReadingFixtureContractTests: XCTestCase {
    func testReadingFixtureAcceptsOnlyOneCompleteIsolatedNamespace() {
        let id = UUID()
        for spelling in [id.uuidString, id.uuidString.lowercased()] {
            let args = ["App", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                        "-UITestMode", "-UITestNamespace", spelling, "-UITestBotWebReading"]
            XCTAssertTrue(BotWebReadingFixture.requested(args))
            XCTAssertEqual(BotWebReadingFixture.namespace(args), id)
        }
        XCTAssertFalse(BotWebReadingFixture.requested(["App", "-UITestMode"]))
    }

    func testMalformedDuplicateLiveAndConflictingReadingLaunchesFailClosed() {
        let flag = "-UITestBotWebReading", id = UUID().uuidString
        let valid = [flag, "-UITestMode", "-UITestNamespace", id]
        let invalid: [[String]] = [
            [], [flag], [flag, "-UITestMode"], [flag, "-UITestNamespace", id],
            ["-UITestMode", "-UITestNamespace", id],
            [flag, "-UITestMode", "-UITestNamespace"],
            [flag, "-UITestMode", "-UITestNamespace", "not-a-uuid"],
            [flag, "-UITestMode", "-UITestNamespace", "{" + id + "}"],
            [flag, "-UITestMode", "-UITestNamespace", id.replacingOccurrences(of: "-", with: "")],
            valid + [flag], valid + ["-UITestMode"], valid + ["-UITestNamespace", UUID().uuidString],
            valid + ["-Live"], valid + ["-LiveModelUITest"], valid + ["-LiveAnything"],
            valid + ["-UITestBotMobileCapabilities"], valid + ["-UITestReset"],
            valid + ["-UITestUnknown"], valid + ["-UITestMode=true"],
            [flag + "=true", "-UITestMode", "-UITestNamespace", id]
        ]
        for args in invalid {
            XCTAssertNil(BotWebReadingFixture.namespace(args), "Must reject \(args)")
            if args.contains(where: { $0.hasPrefix(flag) }) {
                XCTAssertTrue(BotWebReadingFixture.requested(args),
                              "Malformed reading requests must reach the owner's disabled root, never the live app")
            }
        }
    }
}
#endif
