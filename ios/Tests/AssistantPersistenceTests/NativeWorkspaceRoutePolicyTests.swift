import Foundation
import CryptoKit
import XCTest
@testable import AssistantPersistence

final class NativeWorkspaceRoutePolicyTests: XCTestCase {
    typealias Policy = NativeWorkspaceRoutePolicy
    private let uploadID = "12345678-1234-1234-1234-123456789abc"
    private func approve(_ path: String, method: String = "GET", op: String = "request") throws -> NativeWorkspaceApprovedRoute {
        try Policy.approve(operation: op, method: method, target: path,
                           contentType: method == "POST" ? (op == "upload.open" ? "application/octet-stream" : "application/json") : nil,
                           policy: Policy.identifier)
    }
    func testOnlyNamedCoreReadRoutesAreApproved() throws {
        for path in ["/api/auth/session", "/api/health", "/api/edition", "/api/brand", "/api/team-map", "/api/notifications", "/api/inbox", "/api/inbox/count", "/api/bots", "/api/bots/bot_1-2?messages=50", "/api/threads/thread-1/messages?limit=50&before=message-2", "/api/search?q=test&limit=10"] {
            XCTAssertEqual(try approve(path).method, "GET")
        }
        XCTAssertTrue(try approve("/api/auth/session").requiresNativeSessionProjection)
        XCTAssertFalse(try approve("/api/bots").requiresNativeSessionProjection)
    }
    func testMutationRoutesAreExplicitAndMethodBound() throws {
        for path in ["/api/bots/b/messages", "/api/bots/b/read", "/api/bots/b/interrupt", "/api/notifications/read-all", "/api/notifications/n/read", "/api/inbox/read-all", "/api/inbox/i/read", "/api/inbox/i/done"] {
            XCTAssertNoThrow(try approve(path, method: "POST"))
            for method in ["GET", "HEAD", "OPTIONS", "PUT", "PATCH", "DELETE", "post"] { XCTAssertThrowsError(try approve(path, method: method)) }
        }
        XCTAssertThrowsError(try approve("/api/auth/logout", method: "POST"))
        XCTAssertNoThrow(try approve("/api/auth/logout", method: "POST", op: "logout"))
    }
    func testUnknownAndCredentialRoutesFailClosed() {
        for path in ["/api/internal", "/api/auth/pair", "/api/auth/signin", "/api/auth/sessions", "/api/auth/stream-ticket", "/api/config", "/api/credentials", "/api/bots/b/delete", "/api/bots/b/messages/m", "/api/attachments", "/", "/api/bots/", "/api/bots/b/../b", "/api//bots", "/api/bots/."] {
            for method in ["GET", "POST", "HEAD"] { XCTAssertThrowsError(try approve(path, method: method)) }
        }
        XCTAssertThrowsError(try Policy.approve(operation: "request", method: "GET", target: "/api/bots", policy: "future")) {
            XCTAssertEqual($0 as? NativeWorkspacePolicyError, .unsupportedRoutePolicy)
        }
    }
    func testURLConfusionAndPathEncodingAreRejected() {
        for path in ["https://example.com/api/bots", "//example.com/api/bots", "/api/bots#x", "/api/bots\\x", "/api/%62ots", "/api/bots/%2f", "/api/bots/%252f", "/api/bots/%2e%2e", "/api/bots/中", "/api/bots\n", "/api/bots?", "/api/bots?messages=%", "/api/bots?messages=%GG"] { XCTAssertThrowsError(try approve(path)) }
    }
    func testQueryDuplicatesUnknownAndAmbiguousIntegersAreRejected() {
        for query in ["messages=1&messages=2", "messages=1&%6dessages=2", "messages=1&token=x", "messages=1&since=2", "messages=-1", "messages=501", "messages=01", "messages=+1", "messages=1.0", "messages=999999999999999999999999", "messages=1&", "messages", "messages=1%00", "messages=1%0A", "messages=1;token=x"] { XCTAssertThrowsError(try approve("/api/bots?" + query)) }
        XCTAssertNoThrow(try approve("/api/bots?messages=0"))
        XCTAssertNoThrow(try approve("/api/bots?messages=500"))
        XCTAssertThrowsError(try approve("/api/threads/t/messages?limit=0"))
        XCTAssertThrowsError(try approve("/api/search?q="))
        XCTAssertThrowsError(try approve("/api/search?q=" + String(repeating: "中", count: 171)))
        XCTAssertThrowsError(try approve("/api/search?q=" + String(repeating: "%41", count: 700)))
    }
    func testQueryIsDecodedOnceAndSafelyReencodedOnExactOrigin() throws {
        let origin = try BotServiceOrigin("https://example.com:8443")
        let route = try approve("/api/search?q=%252F%2B+%E4%B8%AD")
        XCTAssertEqual(route.query["q"], "%2F+ 中")
        let url = try route.url(origin: origin)
        XCTAssertEqual(url.absoluteString, "https://example.com:8443/api/search?q=%252F%2B%20%E4%B8%AD")
        XCTAssertEqual(try approve(url.path + "?" + url.query!).query, route.query)
        let insecure = try BotServiceOrigin("http://192.168.2.2", allowHTTPLAN: true)
        XCTAssertThrowsError(try route.url(origin: insecure))
    }
    func testIdentifierByteBoundaryAndNoArbitraryFiles() throws {
        XCTAssertNoThrow(try approve("/api/bots/" + String(repeating: "a", count: 128)))
        XCTAssertThrowsError(try approve("/api/bots/" + String(repeating: "a", count: 129)))
        let file = "/api/threads/t/messages/m/file"
        XCTAssertNoThrow(try approve(file, method: "POST", op: "download.open"))
        XCTAssertThrowsError(try approve(file, method: "POST"))
        XCTAssertThrowsError(try approve(file + "?path=x", method: "POST", op: "download.open"))
    }
    func testEventsRequireBothFixedSubscriptionsAndNoCursorQuery() throws {
        let valid = "/api/events?screens=off&frames=thread"
        XCTAssertNoThrow(try approve(valid, op: "events.open"))
        XCTAssertNoThrow(try approve(valid + "&window=1", op: "events.open"))
        for path in ["/api/events", "/api/events?screens=off", "/api/events?screens=on&frames=thread", valid + "&since=1", valid + "&window=0", valid + "&stream_ticket=fake"] { XCTAssertThrowsError(try approve(path, op: "events.open")) }
        XCTAssertThrowsError(try approve(valid))
    }
    func testUploadRequiresUUIDAndSafeNameAndDoesNotEnableAttachmentsRoute() throws {
        let valid = "/api/files?name=%E4%B8%AD%E6%96%87.csv&uploadId=" + uploadID
        XCTAssertNoThrow(try approve(valid, method: "POST", op: "upload.open"))
        for target in ["/api/files", "/api/files?name=test.csv", "/api/files?name=test.csv&uploadId=no", "/api/files?name=a%2Fb.csv&uploadId=" + uploadID, "/api/files?name=a%5Cb.csv&uploadId=" + uploadID, "/api/files?name=..&uploadId=" + uploadID, "/api/attachments?uploadId=" + uploadID] { XCTAssertThrowsError(try approve(target, method: "POST", op: "upload.open")) }
        for mime in Policy.uploadMIMEs {
            XCTAssertNoThrow(try Policy.validateUploadMIME(mime))
            XCTAssertNoThrow(try Policy.validateUploadMIME(mime.uppercased() + " ; charset = UTF-8"))
        }
        for mime in ["text/html", "image/svg+xml", "application/javascript", "audio/mp4;foo=bar"] { XCTAssertThrowsError(try Policy.validateUploadMIME(mime)) }
        XCTAssertEqual(Policy.fileBytes, 64 * 1024 * 1024)
    }
    func testRequestHeadersNeverAcceptCredentialsOrUnknownHeaders() throws {
        let route = try approve("/api/bots/b/messages", method: "POST")
        let json = Data("{\"text\":\"synthetic\"}".utf8)
        XCTAssertEqual(try Policy.requestHeaders(["Content-Type": "application/json; charset=UTF-8"], body: json, route: route)["content-type"], "application/json; charset=UTF-8")
        for name in ["Authorization", "Cookie", "Host", "Origin", "Referer", "Forwarded", "Sec-Fetch-Site", "X-Unknown"] { XCTAssertThrowsError(try Policy.requestHeaders([name: "synthetic"], body: nil, route: route)) }
        XCTAssertThrowsError(try Policy.requestHeaders(["Accept": "application/json", "accept": "application/json"], body: nil, route: route))
        XCTAssertThrowsError(try Policy.requestHeaders(["if-match": "x\r\nHost: fake"], body: nil, route: route))
        XCTAssertThrowsError(try Policy.requestHeaders(["if-match": String(repeating: "x", count: 2049)], body: nil, route: route))
        XCTAssertThrowsError(try Policy.requestHeaders(["if-match": String(repeating: "x", count: 2048), "if-none-match": String(repeating: "x", count: 2048)], body: nil, route: route))
    }
    func testRequestBodyMIMEJSONAndByteLimits() throws {
        let read = try approve("/api/bots"), write = try approve("/api/bots/b/messages", method: "POST")
        let headers = ["content-type": "application/json"]
        XCTAssertThrowsError(try Policy.requestHeaders(headers, body: Data("{}".utf8), route: read))
        XCTAssertThrowsError(try Policy.requestHeaders([:], body: Data("{}".utf8), route: write))
        for body in [Data([0xff]), Data("<html>".utf8), Data("{".utf8)] { XCTAssertThrowsError(try Policy.requestHeaders(headers, body: body, route: write)) }
        XCTAssertThrowsError(try Policy.requestHeaders(["content-type": "text/plain"], body: Data("{}".utf8), route: write))
        let exact = Data(("\"" + String(repeating: "a", count: Policy.requestBytes - 2) + "\"").utf8)
        XCTAssertNoThrow(try Policy.requestHeaders(headers, body: exact, route: write))
        XCTAssertThrowsError(try Policy.requestHeaders(headers, body: exact + Data([32]), route: write))
    }
    func testPOSTRequiresExplicitJSONBodyWhileGETRejectsAnyBody() throws {
        let read = try approve("/api/bots"), write = try approve("/api/bots/b/read", method: "POST")
        let headers = ["content-type": "application/json"]
        XCTAssertThrowsError(try Policy.requestHeaders(headers, body: nil, route: write)) {
            XCTAssertEqual($0 as? NativeWorkspacePolicyError, .unsupportedMediaType)
        }
        XCTAssertThrowsError(try Policy.requestHeaders(headers, body: Data(), route: write)) {
            XCTAssertEqual($0 as? NativeWorkspacePolicyError, .unsupportedMediaType)
        }
        XCTAssertEqual(try Policy.requestHeaders(headers, body: Data("{}".utf8), route: write), headers)
        XCTAssertNoThrow(try Policy.requestHeaders([:], body: nil, route: read))
        for body in [Data(), Data("{}".utf8)] {
            XCTAssertThrowsError(try Policy.requestHeaders([:], body: body, route: read)) {
                XCTAssertEqual($0 as? NativeWorkspacePolicyError, .invalidRequest)
            }
        }
    }
    func testRequestHeaderAllowsTabOWSAndRejectsControlCharacters() throws {
        let write = try approve("/api/bots/b/read", method: "POST")
        let contentType = "application/json\t;\tcharset\t=\tUTF-8"
        let headers = ["content-type": contentType]
        XCTAssertEqual(try Policy.requestHeaders(headers, body: Data("{}".utf8), route: write), headers)
        let read = try approve("/api/bots")
        for value in ["x\ry", "x\ny", "x\r\ny", "x\u{007f}y", "x\u{0085}y", "x\u{009f}y"] {
            XCTAssertThrowsError(try Policy.requestHeaders(["if-match": value], body: nil, route: read)) {
                XCTAssertEqual($0 as? NativeWorkspacePolicyError, .invalidRequest)
            }
        }
    }
    func testRequestHeaderValueAndTotalByteBoundaries() throws {
        let read = try approve("/api/bots")
        let value2048 = String(repeating: "a", count: 2048)
        XCTAssertEqual(try Policy.requestHeaders(["if-match": value2048], body: nil, route: read)["if-match"], value2048)
        XCTAssertThrowsError(try Policy.requestHeaders(["if-match": value2048 + "a"], body: nil, route: read)) {
            XCTAssertEqual($0 as? NativeWorkspacePolicyError, .tooLarge)
        }
        // 8 + 2048 + 4, plus 13 + 2019 + 4: exactly 4096 bytes.
        let atLimit = ["if-match": value2048, "if-none-match": String(repeating: "b", count: 2019)]
        XCTAssertEqual(try Policy.requestHeaders(atLimit, body: nil, route: read), atLimit)
        let overLimit = ["if-match": value2048, "if-none-match": String(repeating: "b", count: 2020)]
        XCTAssertThrowsError(try Policy.requestHeaders(overLimit, body: nil, route: read)) {
            XCTAssertEqual($0 as? NativeWorkspacePolicyError, .tooLarge)
        }
    }
    func testResponseProjectsOnlyAllowedHeadersAndChecksBounds() throws {
        let headers = ["Content-Type": "application/json", "Set-Cookie": "fake=only", "Location": "https://example.invalid", "Authorization": "synthetic", "ETag": "v1", "X-Content-Type-Options": "nosniff"]
        let filtered = try Policy.responseHeaders(headers, requireJSON: true)
        XCTAssertEqual(Set(filtered.keys), ["content-type", "etag", "x-content-type-options"])
        XCTAssertThrowsError(try Policy.responseHeaders(["content-type": "text/html"], requireJSON: true))
        XCTAssertThrowsError(try Policy.responseHeaders(["content-type": "application/json; charset=iso-8859-1"], requireJSON: true))
        XCTAssertThrowsError(try Policy.responseHeaders(["etag": String(repeating: "x", count: 2049)], requireJSON: false))
        XCTAssertThrowsError(try Policy.responseHeaders(["unknown": String(repeating: "x", count: 16384)], requireJSON: false))
        let large = Dictionary(uniqueKeysWithValues: ["etag", "content-disposition", "cache-control", "x-content-type-options"].map { ($0, String(repeating: "x", count: 2048)) })
        XCTAssertThrowsError(try Policy.responseHeaders(large, requireJSON: false))
    }
    func testResponseRequiresBoundedActualJSON() {
        XCTAssertNoThrow(try Policy.validateJSONResponse(Data("{\"synthetic\":true}".utf8)))
        XCTAssertThrowsError(try Policy.validateJSONResponse(Data([0xff])))
        XCTAssertThrowsError(try Policy.validateJSONResponse(Data("<html></html>".utf8)))
        let exact = Data(("\"" + String(repeating: "a", count: Policy.responseBytes - 2) + "\"").utf8)
        XCTAssertNoThrow(try Policy.validateJSONResponse(exact))
        XCTAssertThrowsError(try Policy.validateJSONResponse(exact + Data([32])))
    }
    func testExactHACommonV12Vectors() throws {
        struct Corpus: Decodable { let policy: String; let vectors: [Vector] }
        struct Vector: Decodable {
            let name: String; let expected: Bool; let verifiedPolicy: String?
            let op: String; let method: String; let target: String; let contentType: String?
        }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/native-workspace-v12-vectors.json")
        let data = try Data(contentsOf: fixture)
        XCTAssertEqual(data.count, 15_689)
        XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                       "af91d62b6edfecc73a33d80bc0bed72568908da34abdab7e923718d54331f705")
        let corpus = try JSONDecoder().decode(Corpus.self, from: data)
        XCTAssertEqual(corpus.policy, Policy.identifier)
        XCTAssertEqual(corpus.vectors.count, 80)
        for vector in corpus.vectors {
            let result = try? Policy.approve(operation: vector.op, method: vector.method, target: vector.target,
                                            contentType: vector.contentType, policy: vector.verifiedPolicy)
            XCTAssertEqual(result != nil, vector.expected, vector.name)
        }
    }

}
