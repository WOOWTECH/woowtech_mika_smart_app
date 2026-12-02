#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import Foundation
import XCTest
@testable import WoowAssistant

/// Pure admission checks: no harness, workspace, WebKit store or Keychain opens.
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
}
#endif
