#if DEBUG && os(macOS)
import Foundation
import Security
import XCTest
import Darwin
@testable import AssistantPersistence

/// This is a real download CONNECT/TLS exchange, not a URLProtocol response. The child
/// process binds only loopback, permits three fixed names and never forwards.
private final class DownloadLoopbackTLSFixture {
    let process: Process
    let input: Pipe
    let output: Pipe
    let port: Int
    let authority: SecCertificate
    let leaf: SecCertificate

    init() throws {
        let process = Process()
        let output = Pipe(), input = Pipe()
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-u", ios.appendingPathComponent("scripts/tests/native-workspace-tls/loopback_proxy.py").path]
        process.standardOutput = output
        process.standardInput = input
        process.standardError = FileHandle.nullDevice
        try process.run()
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: watchdog)
        defer { watchdog.cancel() }
        var line = Data()
        while line.count < 32_768 {
            let byte = output.fileHandleForReading.readData(ofLength: 1)
            guard !byte.isEmpty else { break }
            if byte == Data([10]) { break }
            line.append(byte)
        }
        do {
            guard let object = try JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let port = object["port"] as? Int, (1...65535).contains(port),
                  let text = object["ca"] as? String, let der = Data(base64Encoded: text),
                  let authority = SecCertificateCreateWithData(nil, der as CFData),
                  let leafText = object["leaf"] as? String, let leafDER = Data(base64Encoded: leafText),
                  let leaf = SecCertificateCreateWithData(nil, leafDER as CFData) else {
                throw FixtureError.invalidStartup
            }
            self.process = process; self.input = input; self.output = output; self.port = port
            self.authority = authority; self.leaf = leaf
        } catch {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            throw error
        }
    }

    /// Positive/negative controls use the same leaf, per-evaluation CA and SSL
    /// hostname policy as the live fixture, without changing system trust.
    func evaluateLeaf(host: String) -> Bool {
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates([leaf] as CFArray, SecPolicyCreateSSL(true, host as CFString), &trust) == errSecSuccess,
              let trust, SecTrustSetAnchorCertificates(trust, [authority] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess else { return false }
        return SecTrustEvaluateWithError(trust, nil)
    }

    /// Independent of the TLS request under test. Only a fixed counter schema
    /// crosses the private pipe; a stalled fixture is bounded to three seconds.
    func diagnostics() -> [String: Int]? {
        guard process.isRunning else { return nil }
        do { try input.fileHandleForWriting.write(contentsOf: Data("diagnostics\n".utf8)) }
        catch { return nil }
        let fd = output.fileHandleForReading.fileDescriptor
        let deadline = DispatchTime.now().uptimeNanoseconds + 3_000_000_000
        var line = Data(), buffer = [UInt8](repeating: 0, count: 1024)
        while line.count <= 8192 {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return nil }
            let remaining = Int32(min((deadline - now) / 1_000_000 + 1, 3000))
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard Darwin.poll(&descriptor, 1, remaining) > 0, descriptor.revents & Int16(POLLIN) != 0 else { return nil }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            guard count > 0 else { return nil }
            line.append(contentsOf: buffer.prefix(count))
            if let newline = line.firstIndex(of: 10) {
                guard let object = try? JSONSerialization.jsonObject(with: Data(line[..<newline])) as? [String: Any],
                      let raw = object["stages"] as? [String: Int],
                      Set(raw.keys) == Set(Self.proxyStages), raw.values.allSatisfy({ (0...100_000).contains($0) }) else { return nil }
                return raw
            }
        }
        return nil
    }

    static let proxyStages = ["tcp_accepted", "connect_invalid", "connect_valid", "host_rejected", "host_allowed",
                              "tunnel_sent", "tls_established", "http_headers", "http_body_complete", "response_sent",
                              "timeout", "tls_error", "socket_error", "input_error", "tls_alert_unknown_ca",
                              "tls_alert_certificate_unknown", "tls_alert_bad_certificate", "tls_alert_handshake_failure",
                              "tls_alert_protocol_version", "tls_wrong_version", "tls_no_shared_cipher",
                              "tls_unsupported_protocol", "tls_unexpected_eof", "tls_other"]

    func stop() {
        try? input.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
        try? input.fileHandleForWriting.close()
        let watchdog = DispatchWorkItem { if self.process.isRunning { self.process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: watchdog)
        process.waitUntilExit()
        watchdog.cancel()
    }

    enum FixtureError: Error { case invalidStartup }
}

private final class TrustResults {
    private let lock = NSLock()
    private var results: [Bool] = []
    private var counts: [String: Int] = [:]
    static let stages = ["trust_not_server", "trust_host_rejected", "trust_port_rejected", "trust_missing",
                         "trust_policy_error", "trust_anchor_error", "trust_evaluation_failed", "trust_accepted",
                         "trust_challenge", "task_trust_challenge", "task_completed", "task_other_error", "task_dns_error", "task_connect_error",
                         "task_timeout", "task_tls_error", "task_certificate_error", "task_connection_lost",
                         "task_cancelled", "task_other_url_error", "task_client_certificate_error", "task_ats_error",
                         "catch_other_error", "catch_dns_error",
                         "catch_connect_error", "catch_timeout", "catch_tls_error", "catch_certificate_error",
                         "catch_connection_lost", "catch_cancelled", "catch_other_url_error",
                         "catch_client_certificate_error", "catch_ats_error"]
    func record(_ value: Bool) { lock.lock(); results.append(value); lock.unlock() }
    func recordStage(_ value: String) {
        guard Self.stages.contains(value) else { return }
        lock.lock(); counts[value, default: 0] += 1; lock.unlock()
    }
    var values: [Bool] { lock.lock(); defer { lock.unlock() }; return results }
    var stages: [String: Int] { lock.lock(); defer { lock.unlock() }; return counts }
}

@MainActor final class NativeWorkspaceDownloadLoopbackTLSTests: XCTestCase {
    private let token = "omb_sess_" + String(repeating: "x", count: 43)

    private func configuration(port: Int) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = ["HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1",
                                                    "HTTPSPort": port, "ExceptionsList": []]
        return configuration
    }

    private func open(_ transport: NativeWorkspaceDownloadTransport, origin: BotServiceOrigin,
                      mode: String, context: NativeWorkspaceTransferStore.Context) async throws -> NativeWorkspaceDownloadTransport.Result {
        let body = Data("{\"path\":\"synthetic/file.bin\"}".utf8)
        let request = try NativeWorkspaceDownloadRequest(threadID: "thread-1", messageID: mode, requestJSON: body)
        return try await transport.open(origin: origin, token: token, request: request, context: context)
    }

    private func collect(_ result: NativeWorkspaceDownloadTransport.Result, store: NativeWorkspaceTransferStore,
                         context: NativeWorkspaceTransferStore.Context) async throws -> Data {
        var data = Data(), sequence: UInt64 = 0
        while true {
            let chunk = try await store.read(result.handle, in: context, sequence: sequence)
            data.append(chunk.data)
            if chunk.eof { break }
            sequence += 1
        }
        try await store.cancel(result.handle, in: context)
        return data
    }

    private func stats(_ transport: NativeWorkspaceDownloadTransport, origin: BotServiceOrigin,
                       store: NativeWorkspaceTransferStore, context: NativeWorkspaceTransferStore.Context) async throws -> [String: Any] {
        let result = try await open(transport, origin: origin, mode: "stats", context: context)
        let data = try await collect(result, store: store, context: context)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func stagedFileCount(_ root: URL) throws -> Int {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        var count = 0
        for case let url as URL in enumerator {
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { count += 1 }
        }
        return count
    }

    private func mustRejectTLS(_ transport: NativeWorkspaceDownloadTransport, origin: BotServiceOrigin,
                               context: NativeWorkspaceTransferStore.Context) async {
        do {
            _ = try await open(transport, origin: origin, mode: "success", context: context)
            XCTFail("Invalid TLS trust was accepted")
        } catch {
            let actual = error as? NativeWorkspaceDownloadError
            XCTAssertTrue(actual == .networkFailure || actual == .cancelled)
        }
    }

    private func fixedFailure(_ error: Error) -> String {
        guard let value = error as? NativeWorkspaceDownloadError else { return "other" }
        switch value {
        case .networkFailure: return "network_failure"
        case .cancelled: return "cancelled"
        case .redirectRefused: return "redirect_refused"
        case .sessionEnded: return "session_ended"
        case .downloadRefused: return "download_refused"
        default: return "other_download_error"
        }
    }

    private func fixedCounts(_ values: [String: Int], keys: [String]) -> String {
        keys.map { "\($0)=\(values[$0] ?? 0)" }.joined(separator: ",")
    }

    func testActualBinaryDownloadTLSRedirect403AndCookies() async throws {
        let fixture = try DownloadLoopbackTLSFixture()
        defer { fixture.stop() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-tls-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try NativeWorkspaceTransferStore(root: root)
        let context = await store.openContext()
        let origin = try BotServiceOrigin("https://fixture.example.invalid")
        let wrong = try BotServiceOrigin("https://wrong.fixture.example.invalid")
        let untrusted = try BotServiceOrigin("https://untrusted.fixture.example.invalid")
        let results = TrustResults()
        let offlineValid = fixture.evaluateLeaf(host: "fixture.example.invalid")
        let offlineWrongHost = fixture.evaluateLeaf(host: "wrong.fixture.example.invalid")
        XCTAssertTrue(offlineValid, "offline_fixture_ca_positive_failed")
        XCTAssertFalse(offlineWrongHost, "offline_fixture_ca_wrong_host_accepted")
        let transport = try NativeWorkspaceDownloadTransport(store: store, configuration: configuration(port: fixture.port))
        transport.fixtureTrust = NativeWorkspaceTLSFixtureTrust(authority: fixture.authority,
                                                                 onEvaluation: results.record,
                                                                 onStage: results.recordStage)
        let sessionSelector = transport.responds(to: NSSelectorFromString("URLSession:didReceiveChallenge:completionHandler:"))
        let taskSelector = transport.responds(to: NSSelectorFromString("URLSession:task:didCompleteWithError:"))
        let taskChallengeSelector = transport.responds(to: NSSelectorFromString("URLSession:task:didReceiveChallenge:completionHandler:"))
        XCTAssertTrue(taskChallengeSelector, "task_trust_selector_missing")

        // A successful actual download is the positive control for the proxy.
        let success: NativeWorkspaceDownloadTransport.Result
        do { success = try await open(transport, origin: origin, mode: "success", context: context) }
        catch {
            // Task completion callbacks and the private control channel can be
            // independent of the failing async operation. Never print error data.
            try? await Task.sleep(nanoseconds: 100_000_000)
            let proxy = fixture.diagnostics()
            let proxyCounts = proxy.map { fixedCounts($0, keys: DownloadLoopbackTLSFixture.proxyStages) } ?? "unavailable"
            let trustCounts = fixedCounts(results.stages, keys: TrustResults.stages)
            XCTFail("TLS_POSITIVE_FAILED code=\(fixedFailure(error)) offlineValid=\(offlineValid) offlineWrongHost=\(offlineWrongHost) sessionSelector=\(sessionSelector) taskSelector=\(taskSelector) taskChallengeSelector=\(taskChallengeSelector) proxy=\(proxyCounts) trust=\(trustCounts)")
            return
        }
        XCTAssertTrue(success.filename == "fixture.bin", "fixture filename mismatch")
        XCTAssertTrue(success.contentType == "application/octet-stream", "fixture content type mismatch")
        XCTAssertEqual(success.byteCount, 65_792)
        let bytes = try await collect(success, store: store, context: context)
        var expected = Data()
        for _ in 0..<257 { expected.append(contentsOf: (0..<256).map { UInt8($0) }) }
        XCTAssertTrue(bytes == expected, "fixture byte comparison failed")
        let positive = results.values
        XCTAssertTrue(positive.contains(true))

        await mustRejectTLS(transport, origin: wrong, context: context)
        let wrongResults = results.values
        XCTAssertTrue(wrongResults.dropFirst(positive.count).contains(false))
        await mustRejectTLS(transport, origin: untrusted, context: context)
        XCTAssertTrue(results.values.dropFirst(wrongResults.count).contains(false))
        let before = try await stats(transport, origin: origin, store: store, context: context)
        let systemTrust = try NativeWorkspaceDownloadTransport(store: store, configuration: configuration(port: fixture.port))
        await mustRejectTLS(systemTrust, origin: origin, context: context)
        let after = try await stats(transport, origin: origin, store: store, context: context)
        let beforeConnections = try XCTUnwrap(before["connections"] as? [String: Int])
        let afterConnections = try XCTUnwrap(after["connections"] as? [String: Int])
        XCTAssertGreaterThanOrEqual(afterConnections["fixture.example.invalid"] ?? 0,
                                    (beforeConnections["fixture.example.invalid"] ?? 0) + 2)
        let requestCounts = try XCTUnwrap(after["requests"] as? [String: Int])
        XCTAssertEqual(requestCounts["success"], 1)
        XCTAssertGreaterThanOrEqual(afterConnections["wrong.fixture.example.invalid"] ?? 0, 1)
        XCTAssertGreaterThanOrEqual(afterConnections["untrusted.fixture.example.invalid"] ?? 0, 1)

        do {
            _ = try await open(transport, origin: origin, mode: "redirect", context: context)
            XCTFail("Redirect was followed or accepted")
        } catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, .redirectRefused) }
        do {
            _ = try await open(transport, origin: origin, mode: "forbidden", context: context)
            XCTFail("403 was accepted")
        } catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, .downloadRefused(httpStatus: 403)) }
        XCTAssertEqual(try stagedFileCount(root), 0)
        let cookie = try await open(transport, origin: origin, mode: "cookie", context: context)
        _ = try await collect(cookie, store: store, context: context)
        let check = try await open(transport, origin: origin, mode: "check", context: context)
        _ = try await collect(check, store: store, context: context)
        let final = try await stats(transport, origin: origin, store: store, context: context)
        XCTAssertEqual(final["redirectCount"] as? Int, 0)
        let observations = try XCTUnwrap(final["observations"] as? [String: [String: Bool]])
        for mode in ["success", "redirect", "forbidden", "cookie", "check"] {
            XCTAssertEqual(observations[mode]?["bearerValid"], true)
            XCTAssertEqual(observations[mode]?["bodyValid"], true)
            XCTAssertEqual(observations[mode]?["cookiePresent"], false)
        }
        try await store.closeContext(context)
    }
}
#endif
