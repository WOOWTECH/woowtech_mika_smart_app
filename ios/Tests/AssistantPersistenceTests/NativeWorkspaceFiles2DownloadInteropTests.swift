#if os(macOS)
import Foundation
import CryptoKit
import Darwin
import XCTest
@testable import AssistantPersistence

/// Synthetic Node hello and URLProtocol HTTP; this is not TLS, WebKit, HA or UI evidence.
final class NativeWorkspaceFiles2DownloadInteropTests: XCTestCase {
    func testFiles2RendererUsesNativeDownloadAndPreserves403() async throws {
        try await runFixture(name: "native-workspace-renderer-files-2.mjs", size: 12_347,
                             digest: "1f9243e56fc3f7713050efcab027a618bd33002cc53dc6326b00787eac296b93",
                             revision: "20261201-renderer-files-2")
    }

    func testFiles3RendererUsesNativeDownloadAndPreserves403() async throws {
        try await runFixture(name: "native-workspace-renderer-files-3.mjs", size: 12_451,
                             digest: "f90bce11241162e18b22b10a0b80a6d55befcb77b162dd300ed0197f3698a81e",
                             revision: "20261201-renderer-files-3")
    }

    private func runFixture(name: String, size: Int, digest: String, revision: String) async throws {
        executionTimeAllowance = 120
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
        let module = fixtures.appendingPathComponent(name)
        guard (1...2_097_152).contains(size), digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let attributes = try? FileManager.default.attributesOfItem(atPath: module.path),
              (attributes[.size] as? NSNumber)?.intValue == size else { throw HarnessError.badFixture }
        let moduleFile = try FileHandle(forReadingFrom: module)
        defer { try? moduleFile.close() }
        let moduleData = try moduleFile.read(upToCount: size + 1) ?? Data()
        guard moduleData.count == size,
              SHA256.hash(data: moduleData).map({ String(format: "%02x", $0) }).joined() == digest else { throw HarnessError.badFixture }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("files2-interop-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let checkedModule = root.appendingPathComponent("renderer.mjs")
        try moduleData.write(to: checkedModule, options: .atomic)
        let stage = root.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let store = try NativeWorkspaceTransferStore(root: stage)
        let context = await store.openContext()
        do {
            try await exercise(fixtures: fixtures, module: checkedModule, revision: revision, root: stage, store: store, context: context)
            try await store.closeContext(context)
        } catch {
            try? await store.closeContext(context)
            throw error
        }
    }

    private func exercise(fixtures: URL, module: URL, revision: String, root: URL, store: NativeWorkspaceTransferStore,
                          context: NativeWorkspaceTransferStore.Context) async throws {
        let environment = ProcessInfo.processInfo.environment
        let candidates = [environment["WOOW_NODE_BINARY"], "/usr/local/bin/node", "/opt/homebrew/bin/node", "/usr/bin/node"].compactMap { $0 }
        guard let node = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { throw HarnessError.nodeUnavailable }
        let child = Process(), stdin = Pipe(), stdout = Pipe(), ended = DispatchSemaphore(value: 0)
        child.executableURL = URL(fileURLWithPath: node)
        child.arguments = [fixtures.appendingPathComponent("native-workspace-files2-download-interop.mjs").path, module.path, revision]
        // In particular, do not inherit credentials, cookies, or the caller's environment.
        child.environment = ["PATH": "/usr/bin:/bin", "LANG": "C"]
        child.standardInput = stdin; child.standardOutput = stdout; child.standardError = FileHandle.nullDevice
        child.terminationHandler = { _ in ended.signal() }
        try child.run()
        var childObservedExit = false
        defer {
            try? stdin.fileHandleForWriting.close()
            if child.isRunning { _ = Darwin.kill(child.processIdentifier, SIGKILL) }
            if !childObservedExit { _ = ended.wait(timeout: .now() + 3) }
            try? stdout.fileHandleForReading.close()
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Files2URLProtocol.self]
        // Verify the transport removes an inherited cookie header.
        config.httpAdditionalHeaders = ["Cookie": "synthetic=must-not-send"]
        let transport = try NativeWorkspaceDownloadTransport(store: store, configuration: config)
        let origin = try BotServiceOrigin("https://files2-fixture.example.invalid")
        let token = Files2URLProtocol.fixtureToken
        Files2URLProtocol.reset()
        var reader = HarnessLineReader(fd: stdout.fileHandleForReading.fileDescriptor)
        let deadline = ProcessInfo.processInfo.systemUptime + 50
        var handles: [String: NativeWorkspaceTransferStore.Handle] = [:]
        var sequence: UInt64 = 0, opens = 0, reads = 0, closes = 0, refused = 0
        let expected = Data("id,name\r\n1,渥屋\r\n".utf8)
        while true {
            let line = try reader.readLine(deadline: deadline)
            guard !line.contains(token), let bytes = line.data(using: .utf8),
                  let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  let kind = object["kind"] as? String else { throw HarnessError.badProtocol }
            if kind == "done" {
                guard object["ok"] as? Bool == true, object["stage"] as? String == "complete" else { throw HarnessError.childFailed }
                break
            }
            guard kind == "invoke", let message = object["message"] as? [String: Any],
                  let id = message["id"] as? String, let op = message["op"] as? String,
                  message["v"] as? Int == 1, message["context"] as? String == "fixture-context-1",
                  Set(message.keys) == ["v", "id", "context", "op", "args"], let args = message["args"] as? [String: Any]
            else { throw HarnessError.badProtocol }
            var reply: [String: Any] = ["v": 1, "id": id, "context": "fixture-context-1"]
            switch op {
            case "download.open":
                guard Set(args.keys) == ["threadId", "messageId", "reference"],
                      let thread = args["threadId"] as? String, let messageID = args["messageId"] as? String,
                      let reference = args["reference"] as? String, ["fixture.csv", "denied.csv"].contains(reference) else { throw HarnessError.badProtocol }
                let body = try JSONSerialization.data(withJSONObject: ["path": reference])
                let request = try NativeWorkspaceDownloadRequest(threadID: thread, messageID: messageID, requestJSON: body)
                do {
                    let result = try await transport.open(origin: origin, token: token, request: request, context: context)
                    guard reference == "fixture.csv", handles.isEmpty else { throw HarnessError.badProtocol }
                    opens += 1; handles[result.handle.opaque] = result.handle
                    XCTAssertEqual(result.filename, "報表.csv")
                    XCTAssertEqual(result.byteCount, expected.count)
                    XCTAssertEqual(result.contentType, "text/csv; charset=utf-8")
                    reply["ok"] = true
                    reply["result"] = ["transfer": result.handle.opaque, "filename": result.filename,
                                       "byteCount": result.byteCount, "contentType": result.contentType]
                } catch NativeWorkspaceDownloadError.downloadRefused(let status) where reference == "denied.csv" && status == 403 {
                    XCTAssertTrue(handles.isEmpty, "403 must not create or substitute a handle")
                    XCTAssertEqual(try stagedCount(root), 0)
                    refused += 1; reply["ok"] = false
                    reply["error"] = ["code": "DOWNLOAD_REFUSED", "httpStatus": status]
                }
            case "download.read":
                guard Set(args.keys) == ["transfer", "maxBytes"],
                      let opaque = args["transfer"] as? String, let handle = handles[opaque],
                      args["maxBytes"] as? Int == NativeWorkspaceTransferStore.chunkLimit,
                      sequence == 0 else { throw HarnessError.badProtocol }
                let chunk = try await store.read(handle, in: context, sequence: sequence)
                XCTAssertEqual(chunk.data, expected); XCTAssertTrue(chunk.eof)
                reads += 1; reply["ok"] = true
                reply["result"] = ["sequence": sequence, "bytesBase64": chunk.data.base64EncodedString(), "eof": chunk.eof]
                sequence += 1
            case "transfer.cancel":
                guard Set(args.keys) == ["transfer"], let opaque = args["transfer"] as? String,
                      let handle = handles.removeValue(forKey: opaque) else { throw HarnessError.badProtocol }
                try await store.cancel(handle, in: context)
                XCTAssertEqual(try stagedCount(root), 0, "Closing must remove the staged file")
                closes += 1; reply["ok"] = true; reply["result"] = ["cancelled": true]
            default: throw HarnessError.badProtocol
            }
            let data = try JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys])
            guard data.count <= 131_072, !String(decoding: data, as: UTF8.self).contains(token) else { throw HarnessError.badProtocol }
            try stdin.fileHandleForWriting.write(contentsOf: data + Data([10]))
        }
        XCTAssertEqual([opens, reads, closes, refused], [1, 1, 1, 1])
        XCTAssertTrue(handles.isEmpty)
        XCTAssertEqual(try stagedCount(root), 0)
        XCTAssertEqual(Files2URLProtocol.observations(), ["fixture.csv", "denied.csv"])
        guard ended.wait(timeout: .now() + 3) == .success else { throw HarnessError.childFailed }
        childObservedExit = true
        guard child.terminationReason == .exit, child.terminationStatus == 0 else { throw HarnessError.childFailed }
    }

    private func stagedCount(_ root: URL) throws -> Int {
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        var count = 0
        for case let file as URL in files {
            if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { count += 1 }
        }
        return count
    }
}

private enum HarnessError: Error { case badFixture, nodeUnavailable, badProtocol, childFailed, timeout }

/// poll bounds the whole exchange and rejects oversized or unterminated lines.
private struct HarnessLineReader {
    let fd: Int32
    private var buffered = Data()
    init(fd: Int32) { self.fd = fd }
    mutating func readLine(deadline: TimeInterval) throws -> String {
        while true {
            if let newline = buffered.firstIndex(of: 10) {
                let line = buffered.prefix(upTo: newline)
                guard line.count <= 131_072 else { throw HarnessError.badProtocol }
                let result = String(data: line, encoding: .utf8)
                buffered.removeSubrange(...newline)
                guard let result else { throw HarnessError.badProtocol }
                return result
            }
            guard buffered.count <= 131_072 else { throw HarnessError.badProtocol }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw HarnessError.timeout }
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let status = Darwin.poll(&poller, 1, Int32(min(1000, max(1, remaining * 1000))))
            if status < 0 { if errno == EINTR { continue }; throw HarnessError.badProtocol }
            if status == 0 { continue }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            guard count > 0 else { throw HarnessError.childFailed }
            buffered.append(contentsOf: chunk.prefix(count))
        }
    }
}

/// Intercepts only the synthetic host. The private fixture token never enters Node.
private final class Files2URLProtocol: URLProtocol {
    static let fixtureToken = "omb_sess_" + String(repeating: "s", count: 43)
    private static let lock = NSLock()
    private static var references: [String] = []
    static func reset() { lock.lock(); defer { lock.unlock() }; references = [] }
    static func observations() -> [String] { lock.lock(); defer { lock.unlock() }; return references }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "files2-fixture.example.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, request.httpMethod == "POST", !request.httpShouldHandleCookies,
              request.value(forHTTPHeaderField: "Authorization") == "Bearer " + Self.fixtureToken,
              request.value(forHTTPHeaderField: "Cookie") == nil,
              url.path == "/api/threads/thread-1/messages/message_1/file",
              let body = boundedBody(),
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: String],
              Set(object.keys) == ["path"], let path = object["path"], ["fixture.csv", "denied.csv"].contains(path)
        else { client?.urlProtocol(self, didFailWithError: HarnessError.badProtocol); return }
        Self.lock.lock(); Self.references.append(path); Self.lock.unlock()
        let bytes = Data("id,name\r\n1,渥屋\r\n".utf8), status = path == "denied.csv" ? 403 : 200
        let headers = ["Content-Type": "text/csv; charset=utf-8", "Content-Length": String(status == 200 ? bytes.count : 0),
                       "Content-Disposition": "attachment; filename*=UTF-8''%E5%A0%B1%E8%A1%A8.csv"]
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: HarnessError.badProtocol); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if status == 200 { client?.urlProtocol(self, didLoad: bytes) }
        client?.urlProtocolDidFinishLoading(self)
    }
    private func boundedBody() -> Data? {
        if let body = request.httpBody { return body.count <= 4096 ? body : nil }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open(); defer { stream.close() }
        var data = Data(), bytes = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&bytes, maxLength: bytes.count)
            if count < 0 { return nil }
            if count == 0 { break }
            guard data.count + count <= 4096 else { return nil }
            data.append(contentsOf: bytes.prefix(count))
        }
        return data
    }
    override func stopLoading() {}
}
#endif
