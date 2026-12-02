#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import Foundation
import XCTest
@testable import WoowAssistant

final class BotWebEntryTests: XCTestCase {
    func testRetryNeverKeepsAFragmentOrQuery() {
        XCTAssertTrue(BotWebSession.retrySafeURL(URL(string: "https://bot.example.invalid/")!))
        XCTAssertFalse(BotWebSession.retrySafeURL(URL(string: "https://bot.example.invalid/pair#code=synthetic")!))
        XCTAssertFalse(BotWebSession.retrySafeURL(URL(string: "https://bot.example.invalid/pair?code=synthetic")!))
    }
}
#endif
