@testable import AssistantDomain
import Foundation
import XCTest

/// b1 回覆中也能打字 (queue version, owner 11/29): what waits under a running reply.
final class ChatFollowUpQueueTests: XCTestCase {
    func testWordsWaitTrimmedAndBlankOnesAreNotAdded() {
        var queue = ChatFollowUpQueue()
        XCTAssertNil(queue.enqueue(" \n "))
        XCTAssertFalse(queue.hasWaiting)
        let first = queue.enqueue("  改成明天  ")
        XCTAssertEqual(first?.text, "改成明天")
        XCTAssertEqual(first?.state, .waiting)
        XCTAssertTrue(queue.hasWaiting)
        XCTAssertEqual(queue.items.map(\.text), ["改成明天"])
    }

    func testWaitingOnesGoAsOneMessageOldestFirst() {
        var queue = ChatFollowUpQueue()
        queue.enqueue("要台北的")
        queue.enqueue("再加上明天")
        XCTAssertEqual(queue.takeWaiting(), "要台北的\n\n再加上明天")
        XCTAssertTrue(queue.items.isEmpty)
        XCTAssertNil(queue.takeWaiting())
    }

    func testOnlyAWaitingOneCanBeWithdrawn() throws {
        var queue = ChatFollowUpQueue()
        let first = try XCTUnwrap(queue.enqueue("第一句"))
        let second = try XCTUnwrap(queue.enqueue("第二句"))
        XCTAssertEqual(queue.withdraw(first.id), "第一句")
        XCTAssertNil(queue.withdraw(first.id), "already withdrawn")
        XCTAssertEqual(queue.items.map(\.id), [second.id])
        queue.cancelWaiting()
        XCTAssertNil(queue.withdraw(second.id), "cancelled by 停止")
        XCTAssertNil(queue.withdraw(UUID()))
    }

    func testStopCancelsWhatWaitsAndKeepsItShown() {
        var queue = ChatFollowUpQueue()
        queue.enqueue("第一句")
        queue.enqueue("第二句")
        queue.cancelWaiting()
        XCTAssertEqual(queue.items.map(\.state), [.cancelled, .cancelled])
        XCTAssertFalse(queue.hasWaiting)
        XCTAssertNil(queue.takeWaiting())
        XCTAssertEqual(queue.items.count, 2)
        queue.clear()
        XCTAssertTrue(queue.items.isEmpty)
    }
}
