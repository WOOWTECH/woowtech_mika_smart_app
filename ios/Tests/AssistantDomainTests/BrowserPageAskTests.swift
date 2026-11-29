import XCTest

final class BrowserPageAskTests: XCTestCase {
    @MainActor func testPageMessageConversationsLoansPanelAndBorrowedTasks() async throws {
        let checks = try await BrowserPageAskChecks.run()
        XCTAssertGreaterThan(checks, 60)
    }
}
