#if canImport(Darwin)
import Foundation
import AVFoundation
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
    static var holdAfterBody = false
    static var afterBody: (() -> Void)?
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
        Self.afterBody?()
        if !Self.holdAfterBody { client?.urlProtocolDidFinishLoading(self) }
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
        AttachmentProtocol.holdAfterBody = false; AttachmentProtocol.afterBody = nil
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

    func testCSVUsesMessageScopedBearerAndPreservesOriginalUTF8Bytes() async throws {
        // HA synthetic golden csv-bom-crlf; keep the original BOM and CRLF bytes.
        let bytes = try XCTUnwrap(Data(base64Encoded: "77u/5aeT5ZCNLOWCmeiouyzmlbjph48s56m65qyEDQrmuKzoqabnlLIsIuWQqyzpgJfomZ8iLDIsDQrmuKzoqabkuZksIuS7luiqqiIi5L2g5aW9IiIiLDAsDQrmuKzoqabkuJksIuesrOS4gOihjA0K56ys5LqM6KGMIiwzLA0K5ris6Kmm5LiBLOWJjeW+jCDnqbrnmb0gLC0xLOWujOaIkA0K"))
        AttachmentProtocol.headers = ["Content-Type": "text/csv; charset=utf-8", "Content-Length": String(bytes.count)]
        AttachmentProtocol.data = bytes
        let value = try await fetch(transport(), reference: "/private/fixture.csv", limit: 1024)
        XCTAssertEqual(value.typeIdentifier, "public.comma-separated-values-text")
        XCTAssertEqual(value.data, bytes)
        XCTAssertTrue(value.data.starts(with: [0xef, 0xbb, 0xbf]))
        let request = try XCTUnwrap(AttachmentProtocol.requests.first)
        XCTAssertEqual(request.url?.path, "/api/threads/thread-1/messages/message_1/file")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + token)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: XCTUnwrap(AttachmentProtocol.bodies.first)) as? [String: String],
                       ["path": "/private/fixture.csv"])
    }

    func testCSVRejectsInvalidBytesAudioUseLimitsAndHTTPFailure() async throws {
        AttachmentProtocol.headers = ["Content-Type": "text/csv; charset=utf-8"]
        for bytes in [Data([0xff, 0xfe]), Data([0x61, 0, 0x62])] {
            AttachmentProtocol.data = bytes
            do { _ = try await fetch(transport()); XCTFail("invalid CSV text accepted") }
            catch { XCTAssertEqual(error as? BotNativeAttachmentError, .unsupportedType) }
        }
        AttachmentProtocol.data = Data("a,b\r\n".utf8)
        for mime in ["text/csv", "text/comma-separated-values"] {
            AttachmentProtocol.headers["Content-Type"] = mime
            do { _ = try await fetch(transport(), audio: true); XCTFail("CSV accepted as audio") }
            catch { XCTAssertEqual(error as? BotNativeAttachmentError, .unsupportedType) }
        }
        AttachmentProtocol.headers["Content-Type"] = "text/csv"
        AttachmentProtocol.headers["Content-Length"] = String(8 * 1024 * 1024 + 1)
        do { _ = try await fetch(transport(), limit: 8 * 1024 * 1024); XCTFail("oversized CSV accepted") }
        catch { XCTAssertEqual(error as? BotNativeAttachmentError, .tooLarge) }
        AttachmentProtocol.headers = ["Content-Type": "text/csv"]
        AttachmentProtocol.data = Data("a,b\r\n".utf8)
        do { _ = try await fetch(transport(), limit: 4); XCTFail("oversized CSV stream accepted") }
        catch { XCTAssertEqual(error as? BotNativeAttachmentError, .tooLarge) }
        for status in [400, 403, 404, 415, 500] {
            AttachmentProtocol.status = status
            do { _ = try await fetch(transport()); XCTFail("HTTP failure accepted") }
            catch { XCTAssertEqual(error as? BotNativeAttachmentError, .unavailable) }
        }
    }

    func testValidUTF8WithUnclosedQuoteRemainsOpaqueOnDownload() async throws {
        let bytes = try XCTUnwrap(Data(base64Encoded: "bmFtZSx2YWx1ZQpmaXh0dXJlLCJ1bmZpbmlzaGVkCg=="))
        AttachmentProtocol.headers = ["Content-Type": "text/csv; charset=utf-8"]
        AttachmentProtocol.data = bytes
        let result = try await fetch(transport(), limit: 1024)
        XCTAssertEqual(result.data, bytes, "download does not pretend the server validates CSV syntax")
        XCTAssertEqual(result.typeIdentifier, "public.comma-separated-values-text")
    }

    func testCancelledCSVRequestDoesNotReturnBytes() async {
        AttachmentProtocol.headers = ["Content-Type": "text/csv"]
        AttachmentProtocol.hold = true
        let started = expectation(description: "CSV request started")
        let stopped = expectation(description: "CSV request stopped")
        AttachmentProtocol.onStart = { started.fulfill() }
        AttachmentProtocol.onStop = { stopped.fulfill() }
        let task = Task { try await self.fetch(self.transport(), reference: "/private/fixture.csv") }
        await fulfillment(of: [started], timeout: 3)
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled CSV returned") } catch { }
        await fulfillment(of: [stopped], timeout: 3)
    }

    private func audioFile(limit: Int) async throws -> BotNativeAttachmentData {
        try await transport().attachment(origin: origin, threadID: "thread-1", messageID: "message_1",
            reference: "/api/attachments/audio", audioOnly: true, token: token,
            limit: limit, streamAudioToFile: true)
    }

    func testTwoMinutePCMExceedingOldLimitUsesTemporaryFileAndCleansUp() async throws {
        let size = 120 * 44_100 * 2 * 2 + 44
        AttachmentProtocol.headers = ["Content-Type": "audio/wav", "Content-Length": String(size)]
        func le16(_ n: UInt16) -> [UInt8] { [UInt8(truncatingIfNeeded: n), UInt8(truncatingIfNeeded: n >> 8)] }
        func le32(_ n: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) } }
        var header = Array("RIFF".utf8)
        header += le32(UInt32(size - 8)); header += Array("WAVEfmt ".utf8); header += le32(16)
        header += le16(1); header += le16(2); header += le32(44_100); header += le32(44_100 * 4)
        header += le16(4); header += le16(16); header += Array("data".utf8); header += le32(UInt32(size - 44))
        AttachmentProtocol.data = Data(header) + Data(repeating: 0, count: size - header.count)
        var result: BotNativeAttachmentData? = try await audioFile(limit: 64 * 1024 * 1024)
        let url = try XCTUnwrap(result?.file?.url)
        XCTAssertTrue(result?.data.isEmpty == true)
        XCTAssertEqual(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        #if os(iOS)
        let rawProtection = attributes[.protectionKey]
        let protection = (rawProtection as? FileProtectionType)?.rawValue ?? (rawProtection as? String)
        let valueType = rawProtection.map { String(reflecting: type(of: $0)) } ?? "missing"
        print("audio protection: present=\(rawProtection != nil), type=\(valueType), complete=\(protection == FileProtectionType.complete.rawValue)")
        #if targetEnvironment(simulator)
        // The simulator may omit the protection key even after setAttributes succeeds.
        if rawProtection != nil { XCTAssertEqual(protection, FileProtectionType.complete.rawValue) }
        #else
        XCTAssertEqual(protection, FileProtectionType.complete.rawValue,
                       "protection present=\(rawProtection != nil), type=\(valueType), raw=\(String(describing: rawProtection))")
        #endif
        #endif
        XCTAssertEqual(result?.typeIdentifier, "com.microsoft.waveform-audio")
        let decoded = try AVAudioFile(forReading: url)
        XCTAssertEqual(decoded.length, AVAudioFramePosition(120 * 44_100))
        XCTAssertEqual(decoded.fileFormat.sampleRate, 44_100)
        result = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testAudioStreamBoundsTypeAndTruncatedBody() async throws {
        AttachmentProtocol.headers = ["Content-Type": "audio/wav", "Content-Length": "65"]
        do { _ = try await audioFile(limit: 64); XCTFail("declared size accepted") }
        catch { XCTAssertEqual(error as? BotNativeAttachmentError, .tooLarge) }
        AttachmentProtocol.headers = ["Content-Type": "audio/wav"]
        AttachmentProtocol.data = Data("RIFF0000WAVE".utf8) + Data(repeating: 0, count: 53)
        do { _ = try await audioFile(limit: 64); XCTFail("stream size accepted") }
        catch { XCTAssertEqual(error as? BotNativeAttachmentError, .tooLarge) }
        AttachmentProtocol.data = Data("not a wave".utf8)
        do { _ = try await audioFile(limit: 64); XCTFail("mismatched signature accepted") }
        catch { XCTAssertEqual(error as? BotNativeAttachmentError, .unsupportedType) }
        AttachmentProtocol.data = Data("RIFF0000WAVE".utf8)
        AttachmentProtocol.headers["Content-Length"] = "20"
        do { _ = try await audioFile(limit: 64); XCTFail("truncated body accepted") }
        catch { XCTAssertEqual(error as? BotNativeAttachmentError, .unavailable) }
        AttachmentProtocol.headers = ["Content-Type": "audio/x-wav"]
        _ = try await audioFile(limit: 64)
        AttachmentProtocol.headers = ["Content-Type": "text/plain"]
        do { _ = try await audioFile(limit: 64); XCTFail("non-audio accepted") }
        catch { XCTAssertEqual(error as? BotNativeAttachmentError, .unsupportedType) }
    }

    func testCancelledAudioStreamCleansPartialFile() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(BotNativeAudioTempStore.directoryName, isDirectory: true)
        func directories() throws -> Set<String> {
            guard FileManager.default.fileExists(atPath: root.path) else { return [] }
            return Set(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("bot-audio-") })
        }
        let before = try directories()
        AttachmentProtocol.headers = ["Content-Type": "audio/wav"]
        AttachmentProtocol.data = Data("RIFF0000WAVE".utf8) + Data(repeating: 0, count: 128 * 1024)
        AttachmentProtocol.holdAfterBody = true
        let delivered = expectation(description: "partial data delivered")
        AttachmentProtocol.afterBody = { delivered.fulfill() }
        let task = Task { try await self.audioFile(limit: 256 * 1024) }
        await fulfillment(of: [delivered], timeout: 3)
        // Ensure actual bytes have reached the file, not just an empty directory.
        var writtenBytes: Int64 = 0
        for _ in 0..<300 {
            if let name = try directories().subtracting(before).first {
                let file = root.appendingPathComponent(name).appendingPathComponent("audio.wav")
                writtenBytes = ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? NSNumber)?.int64Value ?? 0
                if writtenBytes >= 64 * 1024 { break }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(try directories().subtracting(before).count, 1)
        XCTAssertGreaterThanOrEqual(writtenBytes, 64 * 1024)
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled stream completed") } catch { }
        XCTAssertEqual(try directories(), before)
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
