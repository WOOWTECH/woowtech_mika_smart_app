#if DEBUG && os(macOS)
import Foundation
import Security
import XCTest
import Darwin
@testable import AssistantPersistence

/// This is a real request CONNECT/TLS exchange, not a URLProtocol response. The child
/// process binds only loopback, permits three fixed names and never forwards.
private final class RequestLoopbackTLSFixture {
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
        process.arguments = ["-u", ios.appendingPathComponent("scripts/tests/native-workspace-tls/rest_request_proxy.py").path]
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

@MainActor final class NativeWorkspaceRequestLoopbackTLSTests: XCTestCase {
    private let token = "omb_sess_" + String(repeating: "x", count: 43)
    private let origin = try! BotServiceOrigin("https://fixture.example.invalid")

    private func get(_ transport: NativeWorkspaceRequestTransport, _ id: String,
                     headers: [String: String] = [:]) async throws -> NativeWorkspaceRequestTransport.Response {
        let route = try NativeWorkspaceRoutePolicy.approve(operation: "request", method: "GET", target: "/api/bots/" + id,
            policy: NativeWorkspaceProtocolProfile.core)
        return try await transport.request(origin: origin, token: token, route: route, headers: headers, body: nil)
    }

    private func waitFor(_ fixture: RequestLoopbackTLSFixture, stage: String, minimum: Int) async throws -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds + 5_000_000_000
        while DispatchTime.now().uptimeNanoseconds < deadline {
            if (fixture.diagnostics()?[stage] ?? 0) >= minimum { return true }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }

    func testActualTLSConditional304BodylessAndRedirect() async throws {
        let fixture = try RequestLoopbackTLSFixture()
        defer { fixture.stop() }
        XCTAssertTrue(fixture.evaluateLeaf(host: "fixture.example.invalid"))
        XCTAssertFalse(fixture.evaluateLeaf(host: "wrong.fixture.example.invalid"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = ["HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1",
                                                    "HTTPSPort": fixture.port, "ExceptionsList": []]
        let observedTrust = TrustResults()
        let trust = NativeWorkspaceTLSFixtureTrust(authority: fixture.authority,
            onEvaluation: observedTrust.record, onStage: observedTrust.recordStage)
        let transport = NativeWorkspaceRequestTransport(configuration: configuration, fixtureTrust: trust)

        // A real 200 is required before any negative cases; proxy/DNS failures
        // must not be mistaken for successful rejection of an HTTP response.
        let positive = try await get(transport, "restok")
        XCTAssertEqual(positive.status, 200); XCTAssertEqual(positive.body, Data("{}".utf8))
        XCTAssertTrue(observedTrust.values.contains(true))
        let first = try XCTUnwrap(fixture.diagnostics())
        XCTAssertGreaterThanOrEqual(first["tls_established"] ?? 0, 1)

        let cached = try await get(transport, "rest304", headers: ["If-None-Match": "\"fixture-v1\""])
        XCTAssertEqual(cached.status, 304); XCTAssertTrue(cached.body.isEmpty)
        XCTAssertEqual(cached.headers["etag"], "\"fixture-v1\"")
        XCTAssertEqual(cached.headers["content-length"], "2097153")
        do { _ = try await get(transport, "rest304unconditional"); XCTFail("Unconditional 304 accepted") }
        catch { XCTAssertEqual(error as? NativeWorkspaceRequestError, .invalidResponse) }

        for (id, status) in [("rest204", 204), ("rest205", 205)] {
            let response = try await get(transport, id)
            XCTAssertEqual(response.status, status); XCTAssertTrue(response.body.isEmpty)
        }
        let beforeRedirect = try XCTUnwrap(fixture.diagnostics())
        do { _ = try await get(transport, "rest302"); XCTFail("302 accepted") }
        catch { XCTAssertEqual(error as? NativeWorkspaceRequestError, .redirectRefused) }
        let afterRedirect = try XCTUnwrap(fixture.diagnostics())
        XCTAssertEqual(afterRedirect["http_headers"], (beforeRedirect["http_headers"] ?? 0) + 1,
                       "redirect target must not receive a request")

        // The peer writes a forbidden byte; Foundation may suppress it or fail
        // the exchange. A local send is not proof of client-side delivery.
        for (id, status) in [("rest204wire", 204), ("rest205wire", 205)] {
            let before = try XCTUnwrap(fixture.diagnostics())
            do {
                let response = try await get(transport, id)
                XCTAssertEqual(response.status, status); XCTAssertTrue(response.body.isEmpty)
                print("REST_WIRE_\(status): empty response delivered; peer attempted extra byte")
            } catch {
                let failure = error as? NativeWorkspaceRequestError
                XCTAssertTrue(failure == .invalidResponse || failure == .networkFailure)
                print("REST_WIRE_\(status): request rejected after peer attempted extra byte")
            }
            let peerSent = try await waitFor(fixture, stage: "response_sent", minimum: (before["response_sent"] ?? 0) + 1)
            XCTAssertTrue(peerSent, "the fixture must report a completed local send")
        }

        let baseline = try XCTUnwrap(fixture.diagnostics())
        let task = Task { () -> NativeWorkspaceRequestError? in
            do { _ = try await self.get(transport, "resthold"); return nil }
            catch { return error as? NativeWorkspaceRequestError }
        }
        defer { task.cancel() }
        let started = try await waitFor(fixture, stage: "http_headers", minimum: (baseline["http_headers"] ?? 0) + 1)
        task.cancel()
        let cancelled = await task.value
        XCTAssertTrue(started, "the real TLS request must reach the fixture before cancellation")
        XCTAssertEqual(cancelled, .cancelled)
    }
}
#endif
