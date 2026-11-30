#if canImport(Darwin)
import Foundation
import XCTest
@testable import AssistantPersistence

private final class AttachmentProtocol: URLProtocol {
    static var requests: [URLRequest] = []
    static var bodies: [Data] = []
    static var data = Data()
    static var headers: [String: String] = [:]
    static var status = 200
    static var onStart: (() -> Void)?
    static var onStop: (() -> Void)?
    static var hold = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            body = data
        }
        Self.bodies.append(body ?? Data())
        Self.onStart?()
        if Self.hold { return }
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: Self.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { Self.onStop?() }
}

final class BotNativeAttachmentTests: XCTestCase {
    private let token = "omb_sess_" + String(repeating: "x", count: 43)
    private let origin = try! BotServiceOrigin("https://bot.example.com")

    override func setUp() {
        super.setUp()
        AttachmentProtocol.requests = []; AttachmentProtocol.bodies = []
        AttachmentProtocol.data = Data("%PDF-test".utf8)
        AttachmentProtocol.headers = ["Content-Type": "application/pdf"]
        AttachmentProtocol.status = 200; AttachmentProtocol.hold = false
        AttachmentProtocol.onStart = nil; AttachmentProtocol.onStop = nil
    }
    private func transport() -> BotNativeHTTP {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AttachmentProtocol.self]
        return BotNativeHTTP(configuration: configuration)
    }
    private func fetch(_ http: BotNativeHTTP, reference: String = "/api/attachments/example", audio: Bool = false,
                       limit: Int = 32) async throws -> BotNativeAttachmentData {
        try await http.attachment(origin: origin, threadID: "thread-1", messageID: "message_1", reference: reference,
                                  audioOnly: audio, token: token, limit: limit)
    }

    func testMessageScopedPostUsesBearerWithoutCookieOrReferenceInURL() async throws {
        let result = try await fetch(transport())
        XCTAssertEqual(result.data, Data("%PDF-test".utf8))
        XCTAssertEqual(result.typeIdentifier, "com.adobe.pdf")
        let request = try XCTUnwrap(AttachmentProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://bot.example.com/api/threads/thread-1/messages/message_1/file")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: XCTUnwrap(AttachmentProtocol.bodies.first)) as? [String: String],
                       ["path": "/api/attachments/example"])
    }

    func testRejectsBadIdentifiersAndReferenceBeforeTransport() async throws {
        for id in ["../thread", "", String(repeating: "a", count: 129)] {
            do {
                _ = try await transport().attachment(origin: origin, threadID: id, messageID: "m", reference: "p",
                                                      audioOnly: false, token: token)
                XCTFail("invalid identifier accepted")
            } catch { XCTAssertEqual(error as? BotNativeAttachmentError, .invalid) }
        }
        do { _ = try await fetch(transport(), reference: "bad\npath"); XCTFail("invalid reference accepted") }
        catch { XCTAssertEqual(error as? BotNativeAttachmentError, .invalid) }
        do {
            _ = try await transport().attachment(origin: origin, threadID: "t", messageID: "m", reference: "p",
                                                  audioOnly: false, token: "invalid")
            XCTFail("invalid credential accepted")
        } catch { XCTAssertEqual(error as? BotNativeAttachmentError, .invalid) }
        XCTAssertTrue(AttachmentProtocol.requests.isEmpty)
    }

    func testReferenceThatLooksLikeAURLIsOnlySentAsPostBody() async throws {
        let value = "https://other.example/attachment"
        _ = try await fetch(transport(), reference: value)
        XCTAssertEqual(AttachmentProtocol.requests.first?.url?.host, "bot.example.com")
        XCTAssertEqual(try JSONSerialization.jsonObject(with: XCTUnwrap(AttachmentProtocol.bodies.first)) as? [String: String],
                       ["path": value])
    }

    func testTypeAndStatusBoundaries() async throws {
        for (mime, audio, expected) in [("audio/mpeg", true, "public.mp3"), ("audio/mp4", true, "public.mpeg-4-audio"),
                                         ("audio/wav", true, "com.microsoft.waveform-audio"), ("text/plain", false, "public.plain-text")] {
            AttachmentProtocol.headers = ["Content-Type": mime]
            switch mime {
            case "audio/mpeg": AttachmentProtocol.data = Data("ID3".utf8)
            case "audio/mp4": AttachmentProtocol.data = Data([0, 0, 0, 8] + Array("ftyp".utf8))
            case "audio/wav": AttachmentProtocol.data = Data("RIFF0000WAVE".utf8)
            default: AttachmentProtocol.data = Data("text".utf8)
            }
            let result = try await fetch(transport(), audio: audio)
            XCTAssertEqual(result.typeIdentifier, expected)
        }
        for (mime, audio) in [("text/html", false), ("application/pdf", true), ("audio/ogg", true), ("application/octet-stream", false)] {
            AttachmentProtocol.headers = ["Content-Type": mime]
            do { _ = try await fetch(transport(), audio: audio); XCTFail("unsupported type accepted") }
            catch { XCTAssertEqual(error as? BotNativeAttachmentError, .unsupportedType) }
        }
        AttachmentProtocol.status = 403
        do { _ = try await fetch(transport()); XCTFail("error status accepted") }
        catch { XCTAssertEqual(error as? BotNativeAttachmentError, .unavailable) }
    }

    func testDeclaredAndStreamingSizeBounds() async throws {
        AttachmentProtocol.headers = ["Content-Type": "application/pdf", "Content-Length": "9"]
        do { _ = try await fetch(transport(), limit: 8); XCTFail("large declared size accepted") }
        catch { XCTAssertEqual(error as? BotNativeAttachmentError, .tooLarge) }
        AttachmentProtocol.headers = ["Content-Type": "application/pdf"]
        AttachmentProtocol.data = Data(repeating: 0, count: 9)
        do { _ = try await fetch(transport(), limit: 8); XCTFail("large streamed body accepted") }
        catch { XCTAssertEqual(error as? BotNativeAttachmentError, .tooLarge) }
        AttachmentProtocol.data = Data("%PDF-123".utf8)
        let exact = try await fetch(transport(), limit: 8)
        XCTAssertEqual(exact.data.count, 8)
    }

    func testMismatchedBytesAndTruncatedResponseAreRejected() async throws {
        AttachmentProtocol.data = Data("<html>".utf8)
        do { _ = try await fetch(transport()); XCTFail("wrong bytes accepted") }
        catch { XCTAssertEqual(error as? BotNativeAttachmentError, .unsupportedType) }
        AttachmentProtocol.data = Data("%PDF-".utf8)
        AttachmentProtocol.headers["Content-Length"] = "7"
        do { _ = try await fetch(transport()); XCTFail("truncated body accepted") }
        catch { XCTAssertEqual(error as? BotNativeAttachmentError, .unavailable) }
    }

    func testRedirectDelegateRejectsEvenSameOrigin() {
        let http = transport()
        let session = URLSession(configuration: .ephemeral)
        let url = URL(string: "https://bot.example.com/api/test")!
        let task = session.dataTask(with: url)
        let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil)!
        var redirected: URLRequest? = URLRequest(url: url)
        http.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: url)) { redirected = $0 }
        XCTAssertNil(redirected)
        session.invalidateAndCancel()
    }

    func testCancellationStopsPendingTransport() async {
        let started = expectation(description: "request started")
        let stopped = expectation(description: "request cancelled")
        AttachmentProtocol.hold = true
        AttachmentProtocol.onStart = { started.fulfill() }
        AttachmentProtocol.onStop = { stopped.fulfill() }
        let http = transport()
        let task = Task { try await self.fetch(http) }
        await fulfillment(of: [started], timeout: 3)
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled request completed") } catch { }
        await fulfillment(of: [stopped], timeout: 3)
    }
}
#endif
