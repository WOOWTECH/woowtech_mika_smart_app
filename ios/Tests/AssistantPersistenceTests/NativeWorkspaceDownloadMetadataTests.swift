import Foundation
import CryptoKit
import XCTest
@testable import AssistantPersistence

final class NativeWorkspaceDownloadMetadataTests: XCTestCase {
    func testRequestJSONPreservesOnlyExactMessageReference() throws {
        let reference = "../原樣/%2F/file.csv"
        let body = try JSONSerialization.data(withJSONObject: ["path": reference])
        let request = try NativeWorkspaceDownloadRequest(threadID: "thread-1", messageID: "message_1", requestJSON: body)
        XCTAssertEqual(request.route, "/api/threads/thread-1/messages/message_1/file")
        XCTAssertEqual(try JSONSerialization.jsonObject(with: request.body()) as? [String: String], ["path": reference])
    }

    func testRequestRejectsInvalidIDsReferenceAndUnsupportedKeys() throws {
        let good = Data("{\"path\":\"fixture\"}".utf8)
        for id in ["", "../x", String(repeating: "a", count: 129), "中"] {
            XCTAssertThrowsError(try NativeWorkspaceDownloadRequest(threadID: id, messageID: "m", requestJSON: good))
            XCTAssertThrowsError(try NativeWorkspaceDownloadRequest(threadID: "t", messageID: id, requestJSON: good))
        }
        for reference in ["", String(repeating: "a", count: 2049), "a\n", "a\u{7f}", "a\u{80}", "a\u{85}", "a\u{9f}", "http:x", "HTTPS://invalid"] {
            let body = try JSONSerialization.data(withJSONObject: ["path": reference])
            XCTAssertThrowsError(try NativeWorkspaceDownloadRequest(threadID: "t", messageID: "m", requestJSON: body))
        }
        for body in ["{}", "{\"path\":1}", "[]", "{bad", "{\"reference\":\"fixture\"}"] {
            XCTAssertThrowsError(try NativeWorkspaceDownloadRequest(threadID: "t", messageID: "m", requestJSON: Data(body.utf8)))
        }
        for body in ["{\"path\":\"p\",\"entry\":null}", "{\"path\":\"p\",\"entry\":\"\"}", "{\"path\":\"p\",\"listFolder\":true}"] {
            XCTAssertThrowsError(try NativeWorkspaceDownloadRequest(threadID: "t", messageID: "m", requestJSON: Data(body.utf8))) {
                XCTAssertEqual($0 as? NativeWorkspaceDownloadError, .unsupportedOperation)
            }
        }
        let maximum = try JSONSerialization.data(withJSONObject: ["path": String(repeating: "a", count: 2048)])
        XCTAssertNoThrow(try NativeWorkspaceDownloadRequest(threadID: "t", messageID: "m", requestJSON: maximum))
    }

    func testMultibyteReferenceLimitCountsUTF8AndPreservesOpaqueValue() throws {
        let exact = String(repeating: "中", count: 682) + "ab"
        let oversized = exact + "c"
        XCTAssertEqual(exact.utf8.count, 2048)
        XCTAssertEqual(oversized.utf8.count, 2049)
        let exactBody = try JSONSerialization.data(withJSONObject: ["path": exact])
        let request = try NativeWorkspaceDownloadRequest(threadID: "t", messageID: "m", requestJSON: exactBody)
        XCTAssertEqual(request.reference, exact)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: request.body()) as? [String: String], ["path": exact])
        let oversizedBody = try JSONSerialization.data(withJSONObject: ["path": oversized])
        XCTAssertThrowsError(try NativeWorkspaceDownloadRequest(threadID: "t", messageID: "m", requestJSON: oversizedBody))
    }

    func testFilenameMatchesConservativeMetadataCases() {
        let cases: [(String?, String)] = [
            ("attachment; filename=ascii.csv; filename*=UTF-8''%E6%B8%A5%E5%B1%8B.csv", "渥屋.csv"),
            ("attachment; filename=\"a;b.csv\"", "a;b.csv"),
            (nil, "download"),
            ("attachment; filename*=UTF-8''%FF", "download"),
            ("attachment; filename*=UTF-8''..%2Fsecret", "download"),
            ("attachment; filename=a; filename=b", "download"),
            ("attachment; filename*=UTF-8''a%0Db", "download"),
            ("attachment; filename=\"" + String(repeating: "a", count: 256) + "\"", "download"),
            ("attachment; filename=\"..\"", "download"),
            ("attachment; filename*=UTF-8''%E2%80%AEevil.csv", "download"),
            ("attachment; filename=\" leading.csv\"", "download"),
            ("attachment; filename*=UTF-8''%E4%B8%AD.csv; filename=ok.csv", "中.csv"),
            ("attachment; filename*=UTF-8''%FF; filename=ok.csv", "download"),
            ("attachment; filename=\"bad\\q.csv\"", "badq.csv"),
            ("attachment; filename*=\"UTF-8''good.csv\"", "download")
        ]
        for (header, expected) in cases { XCTAssertEqual(NativeWorkspaceDownloadFilename.parse(header), expected) }
    }

    func testExactHAFilenameVectors() throws {
        struct Corpus: Decodable { let vectors: [Vector] }
        struct Vector: Decodable { let id: String; let header: String?; let expected: String }
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/download-filename-vectors.json")
        let bytes = try Data(contentsOf: file)
        XCTAssertEqual(bytes.count, 14_348)
        XCTAssertEqual(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
                       "b656557c0328709f72c7b420606e788d76277009dfca99468011d1d799b5ebba")
        let corpus = try JSONDecoder().decode(Corpus.self, from: bytes)
        XCTAssertEqual(corpus.vectors.count, 53)
        for vector in corpus.vectors {
            XCTAssertEqual(NativeWorkspaceDownloadFilename.parse(vector.header), vector.expected, vector.id)
        }
    }
}
