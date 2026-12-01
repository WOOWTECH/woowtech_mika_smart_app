#if DEBUG && os(macOS)
import Foundation
import CryptoKit
import Darwin
import XCTest
@testable import AssistantPersistence

/// Synthetic renderer hello and local CONNECT/TLS peer; not WK, HA or product activation.
final class NativeWorkspaceFiles3TLSInteropTests: XCTestCase {
    private let token = "omb_sess_" + String(repeating: "x", count: 43)
    private let fixtureHash = "f90bce11241162e18b22b10a0b80a6d55befcb77b162dd300ed0197f3698a81e"
    private let payloadHash = "120c518a83325c66464701a6ee080302f332bc768ea3f60473b209f1bfb091df"

    func testFiles3RealDownloadStoreAndLoopbackTLS() async throws {
        executionTimeAllowance = 120
        let fixture = try DownloadLoopbackTLSFixture()
        defer { fixture.stop() }
        XCTAssertTrue(fixture.evaluateLeaf(host: "fixture.example.invalid"), "fixture CA positive failed")
        XCTAssertFalse(fixture.evaluateLeaf(host: "wrong.fixture.example.invalid"), "hostname negative failed")
        let fixtureDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
        let source = fixtureDirectory.appendingPathComponent("native-workspace-renderer-files-3.mjs")
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        guard (attributes[.size] as? NSNumber)?.intValue == 12_451 else { throw InteropFailure.badFixture }
        let inputFile = try FileHandle(forReadingFrom: source)
        defer { try? inputFile.close() }
        let renderer = try inputFile.read(upToCount: 12_452) ?? Data()
        guard renderer.count == 12_451, digest(renderer) == fixtureHash else { throw InteropFailure.badFixture }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("files3-tls-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let module = root.appendingPathComponent("renderer.mjs")
        try renderer.write(to: module, options: .atomic)
        let staging = root.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let store = try NativeWorkspaceTransferStore(root: staging)
        let context = await store.openContext()
        do {
            try await exercise(fixture: fixture, fixtures: fixtureDirectory, module: module, staging: staging,
                               store: store, context: context)
            try await store.closeContext(context)
        } catch {
            try? await store.closeContext(context)
            throw error
        }
    }

    private func exercise(fixture: DownloadLoopbackTLSFixture, fixtures: URL, module: URL, staging: URL,
                          store: NativeWorkspaceTransferStore, context: NativeWorkspaceTransferStore.Context) async throws {
        let candidates = [ProcessInfo.processInfo.environment["WOOW_NODE_BINARY"], "/usr/local/bin/node",
                          "/opt/homebrew/bin/node", "/usr/bin/node"].compactMap { $0 }
        guard let node = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw InteropFailure.nodeUnavailable
        }
        let child = Process(), stdin = Pipe(), stdout = Pipe(), ended = DispatchSemaphore(value: 0)
        child.executableURL = URL(fileURLWithPath: node)
        child.arguments = [fixtures.appendingPathComponent("native-workspace-files3-tls-interop.mjs").path, module.path]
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
        config.connectionProxyDictionary = ["HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": fixture.port, "ExceptionsList": []]
        config.httpAdditionalHeaders = ["Cookie": "synthetic=must-not-send"]
        let trust = TLSInteropTrustCounter()
        let transport = try NativeWorkspaceDownloadTransport(store: store, configuration: config)
        transport.fixtureTrust = NativeWorkspaceTLSFixtureTrust(authority: fixture.authority, onEvaluation: trust.record)
        let origin = try BotServiceOrigin("https://fixture.example.invalid")
        var reader = TLSInteropLineReader(fd: stdout.fileHandleForReading.fileDescriptor)
        let deadline = ProcessInfo.processInfo.systemUptime + 50
        var handles: [String: NativeWorkspaceTransferStore.Handle] = [:]
        var sequence: UInt64 = 0, opens = 0, reads = 0, closes = 0, refused = 0
        var received = Data()
        while true {
            let line = try reader.readLine(deadline: deadline)
            guard !line.contains(token), let data = line.data(using: .utf8),
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let kind = object["kind"] as? String else { throw InteropFailure.badProtocol }
            if kind == "done" {
                guard object["ok"] as? Bool == true, object["stage"] as? String == "complete" else { throw InteropFailure.childFailed }
                break
            }
            guard kind == "invoke", let message = object["message"] as? [String: Any],
                  Set(message.keys) == ["v", "id", "context", "op", "args"], message["v"] as? Int == 1,
                  message["context"] as? String == "fixture-context-1", let id = message["id"] as? String,
                  let operation = message["op"] as? String, let args = message["args"] as? [String: Any] else {
                throw InteropFailure.badProtocol
            }
            var reply: [String: Any] = ["v": 1, "id": id, "context": "fixture-context-1"]
            switch operation {
            case "download.open":
                guard Set(args.keys) == ["threadId", "messageId", "reference"],
                      args["threadId"] as? String == "thread-1", args["messageId"] as? String == "message_1",
                      let reference = args["reference"] as? String, ["fixture.bin", "denied.bin"].contains(reference) else {
                    throw InteropFailure.badProtocol
                }
                let body = try JSONSerialization.data(withJSONObject: ["path": reference])
                let request = try NativeWorkspaceDownloadRequest(threadID: "thread-1", messageID: "message_1", requestJSON: body)
                do {
                    let result = try await transport.open(origin: origin, token: token, request: request, context: context)
                    guard reference == "fixture.bin", handles.isEmpty else { throw InteropFailure.badProtocol }
                    XCTAssertTrue(result.filename == "fixture.bin", "filename mismatch")
                    XCTAssertTrue(result.contentType == "application/octet-stream", "MIME mismatch")
                    XCTAssertEqual(result.byteCount, 65_792)
                    let uploadReservation = try await store.begin(in: context)
                    do { _ = try await store.begin(in: context); XCTFail("shared transfer quota was not enforced") }
                    catch { XCTAssertEqual(error as? NativeWorkspaceTransferStore.Failure, .capacity) }
                    try await store.cancel(uploadReservation, in: context)
                    XCTAssertEqual(try stagedCount(staging), 1)
                    opens += 1; handles[result.handle.opaque] = result.handle
                    reply["ok"] = true
                    reply["result"] = ["transfer": result.handle.opaque, "filename": result.filename,
                                       "contentType": result.contentType, "byteCount": result.byteCount]
                } catch NativeWorkspaceDownloadError.downloadRefused(let status) where reference == "denied.bin" && status == 403 {
                    XCTAssertTrue(handles.isEmpty)
                    XCTAssertEqual(try stagedCount(staging), 0)
                    refused += 1; reply["ok"] = false
                    reply["error"] = ["code": "DOWNLOAD_REFUSED", "httpStatus": status]
                }
            case "download.read":
                guard Set(args.keys) == ["transfer", "maxBytes"], let opaque = args["transfer"] as? String,
                      let handle = handles[opaque], args["maxBytes"] as? Int == NativeWorkspaceTransferStore.chunkLimit,
                      sequence < 2 else { throw InteropFailure.badProtocol }
                let chunk = try await store.read(handle, in: context, sequence: sequence)
                XCTAssertEqual(chunk.data.count, sequence == 0 ? 65_536 : 256)
                XCTAssertEqual(chunk.eof, sequence == 1)
                received.append(chunk.data)
                reads += 1; reply["ok"] = true
                reply["result"] = ["sequence": sequence, "bytesBase64": chunk.data.base64EncodedString(), "eof": chunk.eof]
                sequence += 1
            case "transfer.cancel":
                guard Set(args.keys) == ["transfer"], let opaque = args["transfer"] as? String,
                      let handle = handles.removeValue(forKey: opaque) else { throw InteropFailure.badProtocol }
                try await store.cancel(handle, in: context)
                XCTAssertEqual(try stagedCount(staging), 0)
                closes += 1; reply["ok"] = true; reply["result"] = ["cancelled": true]
            default: throw InteropFailure.badProtocol
            }
            let encoded = try JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys])
            guard encoded.count <= 131_072, !String(decoding: encoded, as: UTF8.self).contains(token) else { throw InteropFailure.badProtocol }
            try stdin.fileHandleForWriting.write(contentsOf: encoded + Data([10]))
        }
        XCTAssertEqual([opens, reads, closes, refused], [1, 2, 1, 1])
        XCTAssertTrue(handles.isEmpty)
        XCTAssertEqual(received.count, 65_792)
        let expected = Data((0..<65_792).map { UInt8($0 % 256) })
        XCTAssertTrue(received == expected, "binary bytes mismatch")
        XCTAssertTrue(digest(received) == payloadHash, "binary hash mismatch")
        XCTAssertEqual(try stagedCount(staging), 0)
        XCTAssertTrue(trust.accepted > 0, "TLS challenge was not verified")
        guard ended.wait(timeout: .now() + 3) == .success else { throw InteropFailure.childFailed }
        childObservedExit = true
        guard child.terminationReason == .exit, child.terminationStatus == 0 else { throw InteropFailure.childFailed }
        try await checkProxyObservations(transport: transport, origin: origin, store: store, context: context, staging: staging)
    }

    private func checkProxyObservations(transport: NativeWorkspaceDownloadTransport, origin: BotServiceOrigin,
                                        store: NativeWorkspaceTransferStore, context: NativeWorkspaceTransferStore.Context,
                                        staging: URL) async throws {
        let request = try NativeWorkspaceDownloadRequest(threadID: "thread-1", messageID: "stats",
            requestJSON: Data("{\"path\":\"synthetic/file.bin\"}".utf8))
        let result = try await transport.open(origin: origin, token: token, request: request, context: context)
        let chunk = try await store.read(result.handle, in: context, sequence: 0)
        guard chunk.eof, let stats = try JSONSerialization.jsonObject(with: chunk.data) as? [String: Any],
              let requests = stats["requests"] as? [String: Int],
              let observations = stats["observations"] as? [String: [String: Bool]] else { throw InteropFailure.badProtocol }
        try await store.cancel(result.handle, in: context)
        for mode in ["files3_success", "files3_forbidden"] {
            XCTAssertEqual(requests[mode], 1)
            XCTAssertEqual(observations[mode]?["bearerValid"], true)
            XCTAssertEqual(observations[mode]?["bodyValid"], true)
            XCTAssertEqual(observations[mode]?["cookiePresent"], false)
        }
        XCTAssertEqual(try stagedCount(staging), 0)
    }

    private func stagedCount(_ root: URL) throws -> Int {
        let iterator = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        var count = 0
        for case let file as URL in iterator {
            if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { count += 1 }
        }
        return count
    }
    private func digest(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
}

private enum InteropFailure: Error { case badFixture, nodeUnavailable, badProtocol, childFailed, timeout }

private final class TLSInteropTrustCounter {
    private let lock = NSLock()
    private var count = 0
    func record(_ accepted: Bool) { guard accepted else { return }; lock.lock(); count += 1; lock.unlock() }
    var accepted: Int { lock.lock(); defer { lock.unlock() }; return count }
}

private struct TLSInteropLineReader {
    let fd: Int32
    private var buffered = Data()
    init(fd: Int32) { self.fd = fd }
    mutating func readLine(deadline: TimeInterval) throws -> String {
        while true {
            if let newline = buffered.firstIndex(of: 10) {
                let line = buffered.prefix(upTo: newline)
                guard line.count <= 131_072, let result = String(data: line, encoding: .utf8) else { throw InteropFailure.badProtocol }
                buffered.removeSubrange(...newline)
                return result
            }
            guard buffered.count <= 131_072 else { throw InteropFailure.badProtocol }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw InteropFailure.timeout }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let status = Darwin.poll(&descriptor, 1, Int32(min(1000, max(1, remaining * 1000))))
            if status < 0 { if errno == EINTR { continue }; throw InteropFailure.badProtocol }
            if status == 0 { continue }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            guard count > 0 else { throw InteropFailure.childFailed }
            buffered.append(contentsOf: chunk.prefix(count))
        }
    }
}
#endif
