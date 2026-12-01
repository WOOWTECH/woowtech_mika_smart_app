import Combine
import CryptoKit
import Foundation
import XCTest
@testable import WoowAssistant
import AssistantPersistence

@MainActor final class NativeCSVPreviewTests: XCTestCase {
    private let key = NativeAttachmentKey(messageID: "csv-message", index: 0)
    private let type = "public.comma-separated-values-text"
    private let original = Data("\u{FEFF}姓名,備註\r\n\"王,小明\",\"第一行\r\n第二行 \"\"好\"\"\"\r\n,空欄\r\n".utf8)

    private func observe(_ coordinator: NativeAttachmentCoordinator, _ state: NativeAttachmentCoordinator.State)
        -> (XCTestExpectation, AnyCancellable) {
        let expectation = expectation(description: "CSV state")
        let observation = coordinator.$state.dropFirst().filter { $0 == state }.prefix(1).sink { _ in expectation.fulfill() }
        return (expectation, observation)
    }

    func testPreviewShowsSourceAndPreservesExactSharePayload() async throws {
        let coordinator = NativeAttachmentCoordinator()
        let (ready, observation) = observe(coordinator, .previewing(key))
        coordinator.start(key, intent: .preview) { .init(data: self.original, typeIdentifier: self.type) }
        await fulfillment(of: [ready], timeout: 3)
        let preview = try XCTUnwrap(coordinator.preview)
        XCTAssertEqual(preview.table.rows, [["姓名", "備註"], ["王,小明", "第一行\r\n第二行 \"好\""], ["", "空欄"]])
        XCTAssertEqual(preview.payload.data, original, "share must retain BOM and every original byte")
        XCTAssertFalse(preview.table.truncated)
        coordinator.previewPresented(preview.id)
        coordinator.enteredBackground()
        XCTAssertEqual(coordinator.preview?.id, preview.id)
        coordinator.previewDismissed()
        XCTAssertNil(coordinator.preview)
        XCTAssertEqual(coordinator.state, .idle)
        withExtendedLifetime(observation) { }
    }

    func testUTF8BoundaryDoesNotSplitChineseOrMutateOriginal() throws {
        let bytes = Data(repeating: 0x61, count: NativeCSVPreviewTable.maximumCellBytes - 1) + Data("中文".utf8)
        let preview = try XCTUnwrap(NativeCSVPreviewTable.parse(bytes))
        XCTAssertEqual(preview.rows[0][0].utf8.count, NativeCSVPreviewTable.maximumCellBytes - 1)
        XCTAssertTrue(preview.truncated)
        XCTAssertFalse(preview.rows[0][0].contains("�"))
        XCTAssertTrue(bytes.suffix(6).elementsEqual("中文".utf8))
        XCTAssertNil(NativeCSVPreviewTable.parse(Data([0xff])))
        XCTAssertNil(NativeCSVPreviewTable.parse(Data([0x61, 0, 0x62])))
        XCTAssertNil(NativeCSVPreviewTable.parse(Data("a,\"unfinished\n".utf8)))
        XCTAssertEqual(NativeCSVPreviewTable.parse(Data("x\n=1+1\n".utf8))?.rows, [["x"], ["=1+1"]])
    }

    func testGoldenFixturesParseExactRowsAndShareUnmodifiedBytes() async throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: NativeCSVGoldenFixtures.json) as? [String: Any])
        let fixtures = try XCTUnwrap(object["fixtures"] as? [[String: Any]])
        XCTAssertEqual(fixtures.count, 6)
        for fixture in fixtures {
            let id = try XCTUnwrap(fixture["id"] as? String)
            let bytes = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(fixture["base64"] as? String)))
            XCTAssertEqual(bytes.count, fixture["byteCount"] as? Int, id)
            let sha = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(sha, fixture["sha256"] as? String, id)
            let table = NativeCSVPreviewTable.parse(bytes)
            if let expected = fixture["expectedRows"] as? [[String]] {
                XCTAssertEqual(table?.rows, expected, id)
                XCTAssertEqual(table?.truncated, false, id)
                let coordinator = NativeAttachmentCoordinator()
                let (ready, observation) = observe(coordinator, .previewing(key))
                coordinator.start(key, intent: .preview) { .init(data: bytes, typeIdentifier: self.type) }
                await fulfillment(of: [ready], timeout: 3)
                let preview = try XCTUnwrap(coordinator.preview)
                XCTAssertEqual(preview.table.rows, expected, id)
                XCTAssertEqual(preview.payload.data, bytes, id)
                let provider = NativeCSVShare.provider(data: preview.payload.data)
                XCTAssertEqual(provider.suggestedName, "woowtechbot.csv")
                let received = expectation(description: "original bytes for \(id)")
                provider.loadDataRepresentation(forTypeIdentifier: type) { copy, error in
                    XCTAssertNil(error)
                    XCTAssertEqual(copy, bytes, id)
                    received.fulfill()
                }
                await fulfillment(of: [received], timeout: 3)
                withExtendedLifetime(observation) { }
            } else {
                XCTAssertNil(table, "negative fixture \(id) must be rejected locally")
                let coordinator = NativeAttachmentCoordinator()
                let (invalid, observation) = observe(coordinator, .failed(key, .invalidCSV))
                coordinator.start(key, intent: .preview) { .init(data: bytes, typeIdentifier: self.type) }
                await fulfillment(of: [invalid], timeout: 3)
                XCTAssertNil(coordinator.preview, id)
                withExtendedLifetime(observation) { }
            }
        }
    }

    func testGoldenFilesUseLocalReaderAndSameParser() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("native-csv-local-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: NativeCSVGoldenFixtures.json) as? [String: Any])
        let fixtures = try XCTUnwrap(object["fixtures"] as? [[String: Any]])
        for fixture in fixtures {
            let name = try XCTUnwrap(fixture["filename"] as? String)
            let bytes = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(fixture["base64"] as? String)))
            let url = root.appendingPathComponent(name)
            try bytes.write(to: url)
            let payload = try await NativeCSVLocalReader.read(url)
            XCTAssertEqual(payload.data, bytes, name)
            XCTAssertEqual(payload.typeIdentifier, type)
            XCTAssertEqual(NativeCSVPreviewTable.parse(payload.data)?.rows, fixture["expectedRows"] as? [[String]], name)
            XCTAssertEqual(try Data(contentsOf: url), bytes, "local selection must not modify its original")
        }
        let oversized = root.appendingPathComponent("oversized.csv")
        XCTAssertTrue(FileManager.default.createFile(atPath: oversized.path, contents: Data()))
        let handle = try FileHandle(forWritingTo: oversized)
        try handle.truncate(atOffset: UInt64(8 * 1024 * 1024 + 1))
        try handle.close()
        do { _ = try await NativeCSVLocalReader.read(oversized); XCTFail("oversized local file accepted") }
        catch { XCTAssertEqual(error as? BotNativeAttachmentError, .tooLarge) }
    }

    func testRowColumnAndCellLimitsRetainVisibleTruncation() throws {
        let row = Array(repeating: "x", count: NativeCSVPreviewTable.maximumColumns + 1).joined(separator: ",")
        let bytes = Data((Array(repeating: row, count: NativeCSVPreviewTable.maximumRows + 1).joined(separator: "\n")).utf8)
        let table = try XCTUnwrap(NativeCSVPreviewTable.parse(bytes))
        XCTAssertTrue(table.truncated)
        XCTAssertEqual(table.rows.count, NativeCSVPreviewTable.maximumRows)
        XCTAssertEqual(table.rows.first?.count, NativeCSVPreviewTable.maximumColumns)
    }

    func testWrongTypeAndFailedDownloadShowDistinctFailures() async {
        let coordinator = NativeAttachmentCoordinator()
        let (unsupported, first) = observe(coordinator, .failed(key, .unsupported))
        coordinator.start(key, intent: .preview) { .init(data: self.original, typeIdentifier: "public.plain-text") }
        await fulfillment(of: [unsupported], timeout: 3)
        XCTAssertNil(coordinator.preview)
        let (failed, second) = observe(coordinator, .failed(key, .download))
        coordinator.start(key, intent: .preview) { throw BotNativeAttachmentError.unavailable }
        await fulfillment(of: [failed], timeout: 3)
        XCTAssertNil(coordinator.preview)
        let (invalid, third) = observe(coordinator, .failed(key, .invalidCSV))
        coordinator.start(key, intent: .preview) { .init(data: Data("a,\"unfinished".utf8), typeIdentifier: self.type) }
        await fulfillment(of: [invalid], timeout: 3)
        XCTAssertNil(coordinator.preview)
        withExtendedLifetime((first, second, third)) { }
    }

    func testCancellationDoesNotPresentLateCSV() async {
        let coordinator = NativeAttachmentCoordinator()
        let started = expectation(description: "fetch started")
        let returned = expectation(description: "cancelled fetch returned")
        var continuation: CheckedContinuation<NativeAttachmentPayload, Error>?
        coordinator.start(key, intent: .preview) {
            let payload = try await withCheckedThrowingContinuation { (value: CheckedContinuation<NativeAttachmentPayload, Error>) in
                continuation = value
                started.fulfill()
            }
            returned.fulfill()
            return payload
        }
        await fulfillment(of: [started], timeout: 3)
        coordinator.stopAndDismiss()
        continuation?.resume(returning: .init(data: original, typeIdentifier: type))
        await fulfillment(of: [returned], timeout: 3)
        await Task.yield()
        XCTAssertNil(coordinator.preview)
        XCTAssertEqual(coordinator.state, .idle)
    }

    func testCancellationDuringParsingCannotPresentLateCSV() async {
        let started = expectation(description: "parser started")
        let returned = expectation(description: "parser returned after cancellation")
        let gate = DispatchSemaphore(value: 0)
        let coordinator = NativeAttachmentCoordinator(parseCSV: { data in
            started.fulfill()
            _ = gate.wait(timeout: .now() + 3)
            let table = NativeCSVPreviewTable.parse(data)
            returned.fulfill()
            return table
        })
        coordinator.start(key, intent: .preview) { .init(data: self.original, typeIdentifier: self.type) }
        await fulfillment(of: [started], timeout: 3)
        coordinator.stopAndDismiss()
        gate.signal()
        await fulfillment(of: [returned], timeout: 3)
        await Task.yield()
        XCTAssertNil(coordinator.preview)
        XCTAssertEqual(coordinator.state, .idle)
    }
}
