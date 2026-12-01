#if os(iOS) && canImport(WebKit)
#if DEBUG && targetEnvironment(simulator)
@testable import AssistantPersistence
#else
import AssistantPersistence
#endif
import CryptoKit
import Darwin
import Foundation
import UIKit
import WebKit
import XCTest
@testable import WoowAssistant

/// Local real WK + candidate source checks + synthetic receiver/HTTP. The page
/// assets are the original HA modules, not a production integration or TLS test.
/// ES-module startup is intentionally not described as documentStart bootstrap.
@MainActor final class NativeWorkspaceBootstrapDownloadTests: XCTestCase {
    func testBootstrapWaitsForHelloThenDownloadsCSV() async throws {
        try await exercise(denied: false)
    }

    func testBootstrapWaitsForHelloThenPreserves403WithoutHandle() async throws {
        try await exercise(denied: true)
    }

    func testClassicIIFEWaitsForHelloThenDownloadsCSV() async throws {
        try await exercise(denied: false, mode: .classicIIFE)
    }

    func testClassicIIFEWaitsForHelloThenPreserves403WithoutHandle() async throws {
        try await exercise(denied: true, mode: .classicIIFE)
    }

    #if DEBUG && targetEnvironment(simulator)
    func testSimulatorFixtureKeepsDefaultStrictAndUsesRealStoreWithSimulatedDataProtection() async throws {
        XCTContext.runActivity(named: "simulatedDataProtection=true; device protection unverified") { _ in }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wk-protection-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }

        // Make the environment observation explicit. A simulator that actually
        // reports complete must pass strict init; missing/other must fail closed.
        let observation = BootstrapProtectionProbe.run(root: root)
        if observation.hasPrefix("dir-attrs-complete,") {
            _ = try NativeWorkspaceTransferStore(root: root)
            XCTContext.runActivity(named: "strictDefault=complete") { _ in }
        } else if observation.hasPrefix("dir-attrs-missing,") || observation.hasPrefix("dir-attrs-other,") {
            XCTAssertThrowsError(try NativeWorkspaceTransferStore(root: root)) {
                XCTAssertEqual($0 as? NativeWorkspaceTransferStore.Failure, .unavailable)
            }
            XCTContext.runActivity(named: "strictDefault=failClosed") { _ in }
        } else {
            throw BootstrapFixtureError.state("protection observation unavailable: \(observation)")
        }

        let link = root.appendingPathComponent("synthetic-root-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        XCTAssertThrowsError(try NativeWorkspaceTransferStore(simulatedDataProtectionFixtureRoot: link)) {
            XCTAssertEqual($0 as? NativeWorkspaceTransferStore.Failure, .unavailable)
        }
        try FileManager.default.removeItem(at: link)

        let store = try NativeWorkspaceTransferStore(simulatedDataProtectionFixtureRoot: root)
        let context = await store.openContext()
        let expected = Data("id,name\r\n1,渥屋\r\n".utf8)
        let first = try await store.begin(in: context, expectedBytes: expected.count)
        let second = try await store.begin(in: context)
        do {
            _ = try await store.begin(in: context)
            XCTFail("A synthetic fixture must retain the two-transfer quota")
        } catch {
            XCTAssertEqual(error as? NativeWorkspaceTransferStore.Failure, .capacity)
        }
        try await store.append(expected, sequence: 0, to: first, in: context)
        try await store.finish(first, in: context)
        let chunk = try await store.read(first, in: context, sequence: 0)
        XCTAssertEqual(chunk.data, expected); XCTAssertTrue(chunk.eof)
        var lease: NativeWorkspaceTransferLease? = try await store.lease(first, in: context)
        let file = try XCTUnwrap(lease?.url)
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: file.deletingLastPathComponent().path)
        XCTAssertEqual((fileAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        try await store.cancel(first, in: context)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "The native lease retains the file")
        lease = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "Releasing the lease cleans its file")
        try await store.cancel(second, in: context)
        try await store.closeContext(context)
        let children = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let remaining = try children.flatMap { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
        XCTAssertTrue(remaining.isEmpty)
    }
    #endif

    private func exercise(denied: Bool, mode: BootstrapMode = .customSchemeModules) async throws {
        #if DEBUG && targetEnvironment(simulator)
        XCTContext.runActivity(named: "simulatedDataProtection=true; device protection unverified") { _ in }
        #endif
        if mode == .classicIIFE {
            XCTContext.runActivity(named: "classic IIFE definitions at document start; driver after commit; synthetic HTTP") { _ in }
        }
        let host = try await BootstrapHost(denied: denied, mode: mode)
        do {
            host.checkpoint = "start-navigation"
            try host.start()
            host.checkpoint = "matching-did-commit"
            try await host.wait("matching didCommit") { host.committed || host.failed }
            guard !host.failed else { throw host.failure("navigation") }
            if mode == .classicIIFE {
                host.checkpoint = "classic-definition"
                try await host.waitForClassicDefinition()
                XCTAssertEqual(host.adapter.generation, 0)
                XCTAssertEqual(host.adapter.pendingCount, 0)
                XCTAssertNil(host.gate.helloReply, "Document-start only defines the IIFE")
                host.checkpoint = "classic-driver-after-commit"
                try await host.startClassicDriver()
            } else {
                host.checkpoint = "module-import"
                try await host.waitForModule()
            }
            host.checkpoint = "hello-pending"
            try await host.waitForGate("module hello", until: { host.gate.helloReply != nil })
            host.checkpoint = "pre-hello-assertions"
            if mode == .classicIIFE {
                XCTAssertEqual(host.resource.requests, [], "Classic IIFE must not request module assets")
                XCTAssertEqual(host.adapter.generation, 0)
            } else {
                XCTAssertEqual(Set(host.resource.requests), Set(["bootstrap.mjs", "file-fetch.mjs", "renderer-client.mjs"]))
                XCTAssertEqual(host.resource.requests.count, 3)
            }
            XCTAssertEqual(host.resource.rejected, 0)
            XCTAssertEqual(host.gate.nativeOperations, [], "Product model must remain capability-free")
            XCTAssertEqual(host.gate.opens, 0)
            XCTAssertEqual(host.gate.reads, 0)
            XCTAssertEqual(BootstrapHTTP.observations(), [])
            let before = try await host.state()
            if mode == .classicIIFE { XCTAssertEqual(before["classicLoaded"] as? Bool, true) }
            else { XCTAssertEqual(before["moduleLoaded"] as? Bool, true) }
            XCTAssertEqual(before["fetchRequested"] as? Bool, true)
            XCTAssertEqual(before["appStarted"] as? Bool, false)
            XCTAssertEqual(before["finished"] as? Bool, false)
            host.checkpoint = "release-hello"
            try host.gate.releaseHello()
            host.checkpoint = "native-download"
            try await host.waitForGate("download", until: { host.gate.finishedTransfer })
            host.checkpoint = "js-completion"
            try await host.waitForJSCompletion()
            host.checkpoint = "result-assertions"
            let state = try await host.state()
            XCTAssertEqual(state["appStarted"] as? Bool, true)
            XCTAssertEqual(state["finished"] as? Bool, true)
            XCTAssertEqual(state["error"] as? String, "")
            XCTAssertEqual(state["status"] as? Int, denied ? 403 : 200)
            XCTAssertEqual(host.gate.opens, 1)
            XCTAssertEqual(host.gate.handles.count, 0)
            XCTAssertEqual(try host.stagedCount(), 0)
            XCTAssertEqual(BootstrapHTTP.observations(), [denied ? "denied.csv" : "fixture.csv"])
            if denied {
                XCTAssertEqual(state["errorCode"] as? String, "DOWNLOAD_REFUSED")
                XCTAssertEqual(host.gate.refused, 1)
                XCTAssertEqual(host.gate.reads, 0)
                XCTAssertEqual(host.gate.closes, 0)
            } else {
                XCTAssertEqual(state["bytes"] as? String, BootstrapHTTP.bytes.base64EncodedString())
                XCTAssertEqual(state["contentType"] as? String, "text/csv; charset=utf-8")
                XCTAssertEqual(state["contentLength"] as? String, String(BootstrapHTTP.bytes.count))
                XCTAssertEqual(state["disposition"] as? String,
                               "attachment; filename*=UTF-8''%E5%A0%B1%E8%A1%A8.csv")
                XCTAssertEqual(host.gate.filename, "報表.csv")
                XCTAssertEqual(host.gate.byteCount, BootstrapHTTP.bytes.count)
                XCTAssertEqual(host.gate.sequences, [0])
                XCTAssertTrue(host.gate.sawEOF)
                XCTAssertEqual(host.gate.reads, 1)
                XCTAssertEqual(host.gate.closes, 1)
            }
            if mode == .classicIIFE {
                XCTAssertEqual(host.adapter.generation, 0)
                host.checkpoint = "quota-release"
                try await host.verifyQuotaReleased()
                XCTAssertEqual(try host.stagedCount(), 0)
            }
            host.checkpoint = "shutdown"
            try await host.shutdown()
        } catch {
            // XCTest can replace the associated Swift error during WebView
            // teardown. Record the primary failure while the host is alive.
            host.recordPrimaryFailure(error)
            try? await host.shutdown()
            return // XCTFail above has already failed this test.
        }
    }
}

private enum BootstrapMode { case customSchemeModules, classicIIFE }

private enum BootstrapFixtureError: Error {
    case assets, state(String), receiver
}

/// Compiled-in fixture bytes avoid depending on a simulator's access to a host
/// checkout. Original .mjs files are kept alongside the test for audit/review.
/// Each byte array is independently bounded and pinned before WK can request it.
private enum BootstrapAssets {
    static func checked() throws -> [String: Data] {
        let specs: [(String, Int, String, String)] = [
            ("bootstrap.mjs", 6972, "e377f32eb65c90a28a324ba72efee2722f06186af1b813a9b706e89d77a680ca", bootstrap),
            ("file-fetch.mjs", 3906, "99b09ced1057f9d87aa3e1d3fda31eb5a7cae4d24740c02c62c09e232c8b0612", fileFetch),
            ("renderer-client.mjs", 12451, "f90bce11241162e18b22b10a0b80a6d55befcb77b162dd300ed0197f3698a81e", renderer)
        ]
        var files: [String: Data] = [:]
        for (name, count, digest, encoded) in specs {
            guard let data = Data(base64Encoded: encoded), data.count == count,
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else {
                throw BootstrapFixtureError.assets
            }
            files[name] = data
        }
        return files
    }
    private static let bootstrap = "aW1wb3J0IHtjb25uZWN0V29ya3NwYWNlfSBmcm9tICcuL3JlbmRlcmVyLWNsaWVudC5tanMnOwppbXBvcnQge2JvdW5kZWRCb2R5LGZpbGVGZXRjaH0gZnJvbSAnLi9maWxlLWZldGNoLm1qcyc7Cgpjb25zdCBmYXVsdD1jb2RlPT5PYmplY3QuYXNzaWduKG5ldyBFcnJvcihjb2RlKSx7Y29kZX0pOwpjb25zdCBqc29uPXZhbHVlPT5uZXcgUmVzcG9uc2UoSlNPTi5zdHJpbmdpZnkodmFsdWUpLHtzdGF0dXM6MjAwLGhlYWRlcnM6eydjb250ZW50LXR5cGUnOidhcHBsaWNhdGlvbi9qc29uJ319KTsKY29uc3QgY29udHJvbHM9L1tceDAwLVx4MWZceDdmXS87CmNvbnN0IGVuZGVkPWVycm9yPT5bJ1NFU1NJT05fRU5ERUQnLCdTVEFMRV9DT05URVhUJywnRU5WSVJPTk1FTlRfQ0hBTkdFRCddLmluY2x1ZGVzKGVycm9yPy5jb2RlKTsKCi8qKiBDYWxsZWQgYmVmb3JlIGltcG9ydGluZyBhcHAgbW9kdWxlcy4gTmF0aXZlIGhvc3RzIHN0aWxsIGF1dGhlbnRpY2F0ZSBldmVyeSBjYWxsYmFjayBpbmRlcGVuZGVudGx5LiAqLwpleHBvcnQgYXN5bmMgZnVuY3Rpb24gYm9vdHN0cmFwTmF0aXZlV29ya3NwYWNlKHtpbnZva2UsbG9hZEFwcCxyZWFsbT1nbG9iYWxUaGlzfSl7CiAgaWYodHlwZW9mIGxvYWRBcHAhPT0nZnVuY3Rpb24nfHxyZWFsbS5sb2NhdGlvbi5wcm90b2NvbCE9PSdodHRwczonKXRocm93IGZhdWx0KCdVUEdSQURFX1JFUVVJUkVEJyk7CiAgY29uc3Qgb3JpZ2luPXJlYWxtLmxvY2F0aW9uLm9yaWdpbjsKICBsZXQgYWN0aXZlPXRydWUsY2xpZW50OwogIGNvbnN0IHN0cmVhbXM9bmV3IFNldCgpOwogIGxldCBzdHJlYW1CYXJyaWVyPVByb21pc2UucmVzb2x2ZSgpOwogIGNvbnN0IGRlbmllZD0oKT0+e3Rocm93IGZhdWx0KGFjdGl2ZT8nVU5TVVBQT1JURURfT1BFUkFUSU9OJzonU0VTU0lPTl9FTkRFRCcpO307CiAgY29uc3QgcmVhZHk9Y29ubmVjdFdvcmtzcGFjZShpbnZva2UpOwogIC8vIE5ldmVyIHJlc3RvcmUgYSBjb29raWUgdHJhbnNwb3J0IGFmdGVyIGZhaWx1cmUsIGxvZ291dCwgb3IgZG9jdW1lbnQgcmV0aXJlbWVudC4KICByZWFsbS5mZXRjaD1hc3luYyhpbnB1dCxpbml0PXt9KT0+ewogICAgaWYoIWFjdGl2ZSl0aHJvdyBmYXVsdCgnU0VTU0lPTl9FTkRFRCcpOwogICAgYXdhaXQgcmVhZHk7CiAgICBpZighYWN0aXZlKXRocm93IGZhdWx0KCdTRVNTSU9OX0VOREVEJyk7CiAgICBjb25zdCByZXF1ZXN0PWlucHV0IGluc3RhbmNlb2YgcmVhbG0uUmVxdWVzdD9pbnB1dDpudWxsOwogICAgY29uc3QgcmF3PXJlcXVlc3Q/cmVxdWVzdC51cmw6U3RyaW5nKGlucHV0KTsKICAgIGlmKGNvbnRyb2xzLnRlc3QocmF3KXx8cmF3LmluY2x1ZGVzKCdcXCcpKXRocm93IGZhdWx0KCdGT1JCSURERU5fUk9VVEUnKTsKICAgIGNvbnN0IHJhd1BhdGg9cmF3LnJlcGxhY2UoL15bYS16XVthLXowLTkrLi1dKjpcL1wvW14vXSovaSwnJykuc3BsaXQoL1s/I10vLDEpWzBdOwogICAgaWYocmF3UGF0aC5zcGxpdCgnLycpLnNvbWUoc2VnbWVudD0+L14oPzpcLnwlMmUpezEsMn0kL2kudGVzdChzZWdtZW50KSkpdGhyb3cgZmF1bHQoJ0ZPUkJJRERFTl9ST1VURScpOwogICAgY29uc3QgdXJsPW5ldyBVUkwocmF3LG9yaWdpbik7CiAgICBpZih1cmwub3JpZ2luIT09b3JpZ2lufHx1cmwudXNlcm5hbWV8fHVybC5wYXNzd29yZHx8dXJsLmhhc2h8fCF1cmwucGF0aG5hbWUuc3RhcnRzV2l0aCgnL2FwaS8nKSl0aHJvdyBmYXVsdCgnRk9SQklEREVOX1JPVVRFJyk7CiAgICBjb25zdCBtZXRob2Q9KGluaXQubWV0aG9kPz9yZXF1ZXN0Py5tZXRob2Q/PydHRVQnKS50b1VwcGVyQ2FzZSgpOwogICAgY29uc3QgaGVhZGVycz1uZXcgSGVhZGVycyhpbml0LmhlYWRlcnM/P3JlcXVlc3Q/LmhlYWRlcnMpOwogICAgaWYoaGVhZGVycy5oYXMoJ2F1dGhvcml6YXRpb24nKXx8aGVhZGVycy5oYXMoJ2Nvb2tpZScpKXRocm93IGZhdWx0KCdJTlZBTElEX1JFUVVFU1QnKTsKICAgIGNvbnN0IGJhY2tncm91bmQ9aGVhZGVycy5nZXQoJ3gtb21iLWJhY2tncm91bmQnKTsKICAgIGlmKGJhY2tncm91bmQhPT1udWxsJiZiYWNrZ3JvdW5kIT09JzEnKXRocm93IGZhdWx0KCdJTlZBTElEX1JFUVVFU1QnKTsKICAgIGhlYWRlcnMuZGVsZXRlKCd4LW9tYi1iYWNrZ3JvdW5kJyk7CiAgICBsZXQgaGVhZGVyQnl0ZXM9MDsKICAgIGZvcihjb25zdCBbbmFtZSx2YWx1ZV1vZiBoZWFkZXJzKXsKICAgICAgaWYoIVsnYWNjZXB0JywnY29udGVudC10eXBlJywnaWYtbWF0Y2gnLCdpZi1ub25lLW1hdGNoJ10uaW5jbHVkZXMobmFtZSl8fC9bXHgwMC1ceDA4XHgwYS1ceDFmXHg3Zl0vLnRlc3QodmFsdWUpKXRocm93IGZhdWx0KCdJTlZBTElEX1JFUVVFU1QnKTsKICAgICAgY29uc3QgYnl0ZXM9bmV3IFRleHRFbmNvZGVyKCkuZW5jb2RlKHZhbHVlKS5sZW5ndGg7CiAgICAgIGhlYWRlckJ5dGVzKz1uYW1lLmxlbmd0aCtieXRlcztpZihieXRlcz4yMDQ4fHxoZWFkZXJCeXRlcz40MDk2KXRocm93IGZhdWx0KCdUT09fTEFSR0UnKTsKICAgIH0KICAgIGlmKG1ldGhvZD09PSdHRVQnJiZoZWFkZXJzLmdldCgnY29udGVudC10eXBlJyk/LnRvTG93ZXJDYXNlKCk9PT0nYXBwbGljYXRpb24vanNvbicpaGVhZGVycy5kZWxldGUoJ2NvbnRlbnQtdHlwZScpOwogICAgbGV0IGJvZHk9aW5pdC5ib2R5OwogICAgY29uc3Qgc2lnbmFsPWluaXQuc2lnbmFsPz9yZXF1ZXN0Py5zaWduYWw7CiAgICBpZihzaWduYWw/LmFib3J0ZWQpdGhyb3cgZmF1bHQoJ0NBTkNFTExFRCcpOwogICAgdHJ5ewogICAgICBjb25zdCBmaWxlPWF3YWl0IGZpbGVGZXRjaChjbGllbnQsdXJsLHttZXRob2QsaGVhZGVycyxib2R5OmJvZHk/P3JlcXVlc3Q/LmNsb25lKCkuYm9keSxzaWduYWx9KTsKICAgICAgaWYoZmlsZSlyZXR1cm4gZmlsZTsKICAgIH1jYXRjaChlcnJvcil7aWYoZW5kZWQoZXJyb3IpKXJldGlyZSgpO3Rocm93IGVycm9yO30KICAgIGlmKGJvZHk9PT11bmRlZmluZWQmJnJlcXVlc3Q/LmJvZHkpewogICAgICBib2R5PW5ldyBUZXh0RGVjb2RlcigndXRmLTgnLHtmYXRhbDp0cnVlfSkuZGVjb2RlKGF3YWl0IGJvdW5kZWRCb2R5KHJlcXVlc3QuY2xvbmUoKS5ib2R5LGNsaWVudC5saW1pdHMucmVxdWVzdEJ5dGVzLHNpZ25hbCkpOwogICAgfQogICAgaWYoc2lnbmFsPy5hYm9ydGVkKXRocm93IGZhdWx0KCdDQU5DRUxMRUQnKTsKICAgIGlmKG1ldGhvZD09PSdHRVQnJiZ1cmwucGF0aG5hbWU9PT0nL2FwaS9hdXRoL3Nlc3Npb24nJiYhdXJsLnNlYXJjaCl7CiAgICAgIGlmKGJvZHkhPT11bmRlZmluZWQmJmJvZHkhPT1udWxsKXRocm93IGZhdWx0KCdJTlZBTElEX1JFUVVFU1QnKTsKICAgICAgcmV0dXJuIGpzb24oY2xpZW50LnNlc3Npb24pOwogICAgfQogICAgaWYobWV0aG9kPT09J1BPU1QnJiZ1cmwucGF0aG5hbWU9PT0nL2FwaS9hdXRoL2xvZ291dCcmJiF1cmwuc2VhcmNoKXsKICAgICAgaWYoYm9keSE9PXVuZGVmaW5lZCYmYm9keSE9PW51bGwmJmJvZHkhPT0ne30nKXRocm93IGZhdWx0KCdJTlZBTElEX1JFUVVFU1QnKTsKICAgICAgdHJ5e3JldHVybiBqc29uKGF3YWl0IGNsaWVudC5sb2dvdXQoKSk7fWZpbmFsbHl7cmV0aXJlKCk7fQogICAgfQogICAgdHJ5e3JldHVybiBhd2FpdCBjbGllbnQuZmV0Y2godXJsLnBhdGhuYW1lK3VybC5zZWFyY2gse21ldGhvZCxoZWFkZXJzLGJvZHksc2lnbmFsfSk7fQogICAgY2F0Y2goZXJyb3Ipe2lmKGVuZGVkKGVycm9yKSlyZXRpcmUoKTt0aHJvdyBlcnJvcjt9CiAgfTsKICByZWFsbS5YTUxIdHRwUmVxdWVzdD1jbGFzcyB7Y29uc3RydWN0b3IoKXtkZW5pZWQoKTt9fTsKICByZWFsbS5XZWJTb2NrZXQ9Y2xhc3Mge2NvbnN0cnVjdG9yKCl7ZGVuaWVkKCk7fX07CiAgaWYocmVhbG0ubmF2aWdhdG9yKU9iamVjdC5kZWZpbmVQcm9wZXJ0eShyZWFsbS5uYXZpZ2F0b3IsJ3NlbmRCZWFjb24nLHtjb25maWd1cmFibGU6dHJ1ZSx2YWx1ZTpkZW5pZWR9KTsKICBjbGFzcyBOYXRpdmVFdmVudHMgZXh0ZW5kcyByZWFsbS5FdmVudFRhcmdldHsKICAgIHN0YXRpYyBDT05ORUNUSU5HPTA7c3RhdGljIE9QRU49MTtzdGF0aWMgQ0xPU0VEPTI7CiAgICBDT05ORUNUSU5HPTA7T1BFTj0xO0NMT1NFRD0yO3JlYWR5U3RhdGU9MDt3aXRoQ3JlZGVudGlhbHM9ZmFsc2U7CiAgICBvbm9wZW49bnVsbDtvbm1lc3NhZ2U9bnVsbDtvbmVycm9yPW51bGw7CiAgICAjY2xvc2VkPWZhbHNlOyNzdHJlYW07I2NvbXBsZXRpb247CiAgICBjb25zdHJ1Y3RvcihpbnB1dCxvcHRpb25zPXt9KXsKICAgICAgc3VwZXIoKTsKICAgICAgaWYoIWFjdGl2ZSl0aHJvdyBmYXVsdCgnU0VTU0lPTl9FTkRFRCcpOwogICAgICBjb25zdCByYXc9U3RyaW5nKGlucHV0KTsKICAgICAgaWYoY29udHJvbHMudGVzdChyYXcpfHxyYXcuaW5jbHVkZXMoJ1xcJykpdGhyb3cgZmF1bHQoJ0ZPUkJJRERFTl9ST1VURScpOwogICAgICBjb25zdCB1cmw9bmV3IFVSTChyYXcsb3JpZ2luKTsKICAgICAgaWYodXJsLm9yaWdpbiE9PW9yaWdpbnx8dXJsLnVzZXJuYW1lfHx1cmwucGFzc3dvcmR8fHVybC5oYXNofHx1cmwucGF0aG5hbWUhPT0nL2FwaS9ldmVudHMnfHxvcHRpb25zLndpdGhDcmVkZW50aWFscyl0aHJvdyBmYXVsdCgnRk9SQklEREVOX1JPVVRFJyk7CiAgICAgIGNvbnN0IHBhcmFtcz11cmwuc2VhcmNoUGFyYW1zLGtleXM9bmV3IFNldCgpOwogICAgICBmb3IoY29uc3QgW2tleV1vZiBwYXJhbXMpe2lmKGtleXMuaGFzKGtleSl8fCFbJ3NjcmVlbnMnLCd3aW5kb3cnLCdmcmFtZXMnLCdzaW5jZSddLmluY2x1ZGVzKGtleSkpdGhyb3cgZmF1bHQoJ0ZPUkJJRERFTl9ST1VURScpO2tleXMuYWRkKGtleSk7fQogICAgICBpZihwYXJhbXMuZ2V0KCdzY3JlZW5zJykhPT0nb2ZmJ3x8cGFyYW1zLmdldCgnZnJhbWVzJykhPT0ndGhyZWFkJ3x8cGFyYW1zLmdldCgnd2luZG93JykhPT0nMScpdGhyb3cgZmF1bHQoJ1VOU1VQUE9SVEVEX09QRVJBVElPTicpOwogICAgICBjb25zdCBjdXJzb3I9cGFyYW1zLmdldCgnc2luY2UnKT8/Jyc7CiAgICAgIGlmKGN1cnNvciYmIS9eW0EtWmEtejAtOTpfLV17MSwxMjh9JC8udGVzdChjdXJzb3IpKXRocm93IGZhdWx0KCdJTlZBTElEX1JFUVVFU1QnKTsKICAgICAgdGhpcy51cmw9dXJsLmhyZWY7c3RyZWFtcy5hZGQodGhpcyk7CiAgICAgIGNvbnN0IHByZXZpb3VzPXN0cmVhbUJhcnJpZXI7CiAgICAgIHRoaXMuI2NvbXBsZXRpb249dGhpcy4jcnVuKHByZXZpb3VzLGN1cnNvcik7CiAgICAgIHN0cmVhbUJhcnJpZXI9dGhpcy4jY29tcGxldGlvbi5jYXRjaCgoKT0+e30pOwogICAgfQogICAgI2VtaXQodHlwZSxldmVudD1uZXcgRXZlbnQodHlwZSkpewogICAgICB0aGlzLmRpc3BhdGNoRXZlbnQoZXZlbnQpOwogICAgICBjb25zdCBoYW5kbGVyPXRoaXNbJ29uJyt0eXBlXTtpZih0eXBlb2YgaGFuZGxlcj09PSdmdW5jdGlvbicpaGFuZGxlci5jYWxsKHRoaXMsZXZlbnQpOwogICAgfQogICAgYXN5bmMgI3J1bihwcmV2aW91cyxjdXJzb3IpewogICAgICB0cnl7CiAgICAgICAgYXdhaXQgcHJldmlvdXM7YXdhaXQgcmVhZHk7CiAgICAgICAgaWYodGhpcy4jY2xvc2VkfHwhYWN0aXZlKXJldHVybjsKICAgICAgICB0aGlzLiNzdHJlYW09YXdhaXQgY2xpZW50LmV2ZW50cyhjdXJzb3IpOwogICAgICAgIGlmKHRoaXMuI2Nsb3NlZHx8IWFjdGl2ZSlyZXR1cm47CiAgICAgICAgdGhpcy5yZWFkeVN0YXRlPTE7dGhpcy4jZW1pdCgnb3BlbicpOwogICAgICAgIHdoaWxlKCF0aGlzLiNjbG9zZWQmJmFjdGl2ZSl7CiAgICAgICAgICBjb25zdCBwYXJ0PWF3YWl0IHRoaXMuI3N0cmVhbS5yZWFkKDEwMDApOwogICAgICAgICAgaWYodGhpcy4jY2xvc2VkfHwhYWN0aXZlKWJyZWFrOwogICAgICAgICAgZm9yKGNvbnN0IGV2ZW50IG9mIHBhcnQuZXZlbnRzKXsKICAgICAgICAgICAgaWYodGhpcy4jY2xvc2VkfHwhYWN0aXZlKWJyZWFrOwogICAgICAgICAgICB0aGlzLiNlbWl0KGV2ZW50LnR5cGUsbmV3IHJlYWxtLk1lc3NhZ2VFdmVudChldmVudC50eXBlLHtkYXRhOmV2ZW50LmRhdGEsbGFzdEV2ZW50SWQ6ZXZlbnQubGFzdEV2ZW50SWQsb3JpZ2lufSkpOwogICAgICAgICAgfQogICAgICAgICAgaWYocGFydC5lb2YpdGhyb3cgZmF1bHQoJ05FVFdPUktfRkFJTFVSRScpOwogICAgICAgIH0KICAgICAgfWNhdGNoKGVycm9yKXsKICAgICAgICBpZihlbmRlZChlcnJvcikpcmV0aXJlKCk7CiAgICAgICAgaWYoIXRoaXMuI2Nsb3NlZCYmYWN0aXZlKXt0aGlzLnJlYWR5U3RhdGU9Mjt0aGlzLiNlbWl0KCdlcnJvcicpO30KICAgICAgfWZpbmFsbHl7CiAgICAgICAgdGhpcy4jY2xvc2VkPXRydWU7dGhpcy5yZWFkeVN0YXRlPTI7c3RyZWFtcy5kZWxldGUodGhpcyk7CiAgICAgICAgYXdhaXQgdGhpcy4jc3RyZWFtPy5jbG9zZSgpLmNhdGNoKCgpPT57fSk7CiAgICAgIH0KICAgIH0KICAgIGNsb3NlKCl7dGhpcy4jY2xvc2VkPXRydWU7dGhpcy5yZWFkeVN0YXRlPTI7dm9pZCB0aGlzLiNzdHJlYW0/LmNsb3NlKCkuY2F0Y2goKCk9Pnt9KTt9CiAgfQogIHJlYWxtLkV2ZW50U291cmNlPU5hdGl2ZUV2ZW50czsKICBmdW5jdGlvbiByZXRpcmUoKXsKICAgIGlmKCFhY3RpdmUpcmV0dXJuO2FjdGl2ZT1mYWxzZTsKICAgIGZvcihjb25zdCBzdHJlYW0gb2Ygc3RyZWFtcylzdHJlYW0uY2xvc2UoKTsKICAgIGNsaWVudD8uZnJlZXplKCk7CiAgfQogIHJlYWxtLmFkZEV2ZW50TGlzdGVuZXIoJ3BhZ2VoaWRlJyxyZXRpcmUse29uY2U6dHJ1ZX0pOwogIHRyeXsKICAgIGNsaWVudD1hd2FpdCByZWFkeTsKICAgIGlmKCFhY3RpdmUpe2NsaWVudC5mcmVlemUoKTt0aHJvdyBmYXVsdCgnU0VTU0lPTl9FTkRFRCcpO30KICAgIGNvbnN0IHJlc3VsdD1hd2FpdCBsb2FkQXBwKCk7CiAgICByZXR1cm57Y2xpZW50LHJlc3VsdCxyZXRpcmUsY2FwYWJpbGl0eTp7ZnVsbFdvcmtzcGFjZTpmYWxzZSxyZXZpc2lvbjonMjAyNjEyMDEtYm9vdHN0cmFwLTEnfX07CiAgfWNhdGNoKGVycm9yKXtyZXRpcmUoKTt0aHJvdyBlcnJvcjt9Cn0K"
    private static let fileFetch = "Y29uc3QgZmF1bHQ9Y29kZT0+T2JqZWN0LmFzc2lnbihuZXcgRXJyb3IoY29kZSkse2NvZGV9KTsKCmV4cG9ydCBhc3luYyBmdW5jdGlvbiBib3VuZGVkQm9keShib2R5LGxpbWl0LHNpZ25hbCl7CiAgaWYoc2lnbmFsPy5hYm9ydGVkKXRocm93IGZhdWx0KCdDQU5DRUxMRUQnKTsKICBpZihib2R5IGluc3RhbmNlb2YgQmxvYil7CiAgICBpZihib2R5LnNpemU+bGltaXQpdGhyb3cgZmF1bHQoJ1RPT19MQVJHRScpOwogICAgYm9keT1ib2R5LnN0cmVhbSgpOwogIH0KICBpZihib2R5IGluc3RhbmNlb2YgUmVhZGFibGVTdHJlYW0pewogICAgY29uc3QgcmVhZGVyPWJvZHkuZ2V0UmVhZGVyKCkscGFydHM9W107bGV0IGxlbmd0aD0wOwogICAgY29uc3QgYWJvcnQ9KCk9PnZvaWQgcmVhZGVyLmNhbmNlbCgpLmNhdGNoKCgpPT57fSk7CiAgICBzaWduYWw/LmFkZEV2ZW50TGlzdGVuZXIoJ2Fib3J0JyxhYm9ydCx7b25jZTp0cnVlfSk7CiAgICB0cnl7CiAgICAgIHdoaWxlKHRydWUpewogICAgICAgIGlmKHNpZ25hbD8uYWJvcnRlZCl0aHJvdyBmYXVsdCgnQ0FOQ0VMTEVEJyk7CiAgICAgICAgY29uc3QgcGFydD1hd2FpdCByZWFkZXIucmVhZCgpOwogICAgICAgIGlmKHNpZ25hbD8uYWJvcnRlZCl0aHJvdyBmYXVsdCgnQ0FOQ0VMTEVEJyk7CiAgICAgICAgaWYocGFydC5kb25lKWJyZWFrOwogICAgICAgIGlmKCEocGFydC52YWx1ZSBpbnN0YW5jZW9mIFVpbnQ4QXJyYXkpKXRocm93IGZhdWx0KCdJTlZBTElEX1JFUVVFU1QnKTsKICAgICAgICBsZW5ndGgrPXBhcnQudmFsdWUuYnl0ZUxlbmd0aDtpZihsZW5ndGg+bGltaXQpdGhyb3cgZmF1bHQoJ1RPT19MQVJHRScpO3BhcnRzLnB1c2gocGFydC52YWx1ZSk7CiAgICAgIH0KICAgIH1maW5hbGx5e3NpZ25hbD8ucmVtb3ZlRXZlbnRMaXN0ZW5lcignYWJvcnQnLGFib3J0KTthd2FpdCByZWFkZXIuY2FuY2VsKCkuY2F0Y2goKCk9Pnt9KTt9CiAgICBjb25zdCBieXRlcz1uZXcgVWludDhBcnJheShsZW5ndGgpO2xldCBvZmZzZXQ9MDtmb3IoY29uc3QgcGFydCBvZiBwYXJ0cyl7Ynl0ZXMuc2V0KHBhcnQsb2Zmc2V0KTtvZmZzZXQrPXBhcnQubGVuZ3RoO30KICAgIHJldHVybiBieXRlczsKICB9CiAgY29uc3QgYnl0ZXM9dHlwZW9mIGJvZHk9PT0nc3RyaW5nJz9uZXcgVGV4dEVuY29kZXIoKS5lbmNvZGUoYm9keSk6Ym9keSBpbnN0YW5jZW9mIEFycmF5QnVmZmVyP25ldyBVaW50OEFycmF5KGJvZHkpOkFycmF5QnVmZmVyLmlzVmlldyhib2R5KT9uZXcgVWludDhBcnJheShib2R5LmJ1ZmZlcixib2R5LmJ5dGVPZmZzZXQsYm9keS5ieXRlTGVuZ3RoKTpudWxsOwogIGlmKCFieXRlcyl0aHJvdyBmYXVsdCgnVU5TVVBQT1JURURfTUVESUFfVFlQRScpOwogIGlmKGJ5dGVzLmxlbmd0aD5saW1pdCl0aHJvdyBmYXVsdCgnVE9PX0xBUkdFJyk7CiAgcmV0dXJuIGJ5dGVzOwp9CgovKiogT25seSByZWd1bGFyIGZpbGUgb3BlcmF0aW9ucyBpbiBjb3JlLnYxLjIuIEZvbGRlci9tZWRpYSB0aWNrZXRzIHJlbWFpbiB1bnN1cHBvcnRlZC4gKi8KZXhwb3J0IGFzeW5jIGZ1bmN0aW9uIGZpbGVGZXRjaChjbGllbnQsdXJsLHttZXRob2QsaGVhZGVycyxib2R5LHNpZ25hbH0pewogIGNvbnN0IGRvd25sb2FkPXVybC5wYXRobmFtZS5tYXRjaCgvXlwvYXBpXC90aHJlYWRzXC8oW0EtWmEtejAtOV8tXXsxLDEyOH0pXC9tZXNzYWdlc1wvKFtBLVphLXowLTlfLV17MSwxMjh9KVwvZmlsZSQvKTsKICBpZih1cmwucGF0aG5hbWUhPT0nL2FwaS9maWxlcycmJiFkb3dubG9hZClyZXR1cm47CiAgaWYobWV0aG9kIT09J1BPU1QnfHwoZG93bmxvYWQmJnVybC5zZWFyY2gpKXRocm93IGZhdWx0KCdGT1JCSURERU5fUk9VVEUnKTsKICBpZihbLi4uaGVhZGVycy5rZXlzKCldLnNvbWUoaz0+IVsnY29udGVudC10eXBlJywnYWNjZXB0J10uaW5jbHVkZXMoaykpKXRocm93IGZhdWx0KCdJTlZBTElEX1JFUVVFU1QnKTsKICBpZighZG93bmxvYWQpewogICAgY29uc3QgYnl0ZXM9YXdhaXQgYm91bmRlZEJvZHkoYm9keSxjbGllbnQubGltaXRzLmZpbGVCeXRlcyxzaWduYWwpOwogICAgcmV0dXJuIGNsaWVudC51cGxvYWQodXJsLnBhdGhuYW1lK3VybC5zZWFyY2gsaGVhZGVycy5nZXQoJ2NvbnRlbnQtdHlwZScpLGJ5dGVzLHNpZ25hbCk7CiAgfQogIGlmKCEvXmFwcGxpY2F0aW9uXC9qc29uKD86WyBcdF0qO1sgXHRdKmNoYXJzZXRbIFx0XSo9WyBcdF0qdXRmLTgpPyQvaS50ZXN0KGhlYWRlcnMuZ2V0KCdjb250ZW50LXR5cGUnKT8/JycpKXRocm93IGZhdWx0KCdVTlNVUFBPUlRFRF9NRURJQV9UWVBFJyk7CiAgbGV0IGFyZ3M7CiAgdHJ5e2FyZ3M9SlNPTi5wYXJzZShuZXcgVGV4dERlY29kZXIoJ3V0Zi04Jyx7ZmF0YWw6dHJ1ZX0pLmRlY29kZShhd2FpdCBib3VuZGVkQm9keShib2R5LGNsaWVudC5saW1pdHMucmVxdWVzdEJ5dGVzLHNpZ25hbCkpKTt9CiAgY2F0Y2goZSl7aWYoZS5jb2RlKXRocm93IGU7dGhyb3cgZmF1bHQoJ0lOVkFMSURfUkVRVUVTVCcpO30KICBpZighYXJnc3x8dHlwZW9mIGFyZ3MhPT0nb2JqZWN0J3x8QXJyYXkuaXNBcnJheShhcmdzKXx8dHlwZW9mIGFyZ3MucGF0aCE9PSdzdHJpbmcnKXRocm93IGZhdWx0KCdJTlZBTElEX1JFUVVFU1QnKTsKICBpZihPYmplY3Qua2V5cyhhcmdzKS5zb21lKGs9PmshPT0ncGF0aCcpKXRocm93IGZhdWx0KCdVTlNVUFBPUlRFRF9PUEVSQVRJT04nKTsKICBsZXQgdHJhbnNmZXI7CiAgdHJ5e3RyYW5zZmVyPWF3YWl0IGNsaWVudC5kb3dubG9hZCh7dGhyZWFkSWQ6ZG93bmxvYWRbMV0sbWVzc2FnZUlkOmRvd25sb2FkWzJdLHJlZmVyZW5jZTphcmdzLnBhdGh9LHNpZ25hbCk7fQogIGNhdGNoKGUpewogICAgaWYoZS5jb2RlPT09J0RPV05MT0FEX1JFRlVTRUQnJiZlLmh0dHBTdGF0dXMpewogICAgICByZXR1cm4gbmV3IFJlc3BvbnNlKEpTT04uc3RyaW5naWZ5KHtlcnJvcjonRmlsZSBkb3dubG9hZCByZWZ1c2VkJyxjb2RlOmUuY29kZX0pLHtzdGF0dXM6ZS5odHRwU3RhdHVzLGhlYWRlcnM6eydjb250ZW50LXR5cGUnOidhcHBsaWNhdGlvbi9qc29uJ319KTsKICAgIH0KICAgIHRocm93IGU7CiAgfQogIGNvbnN0IG91dHB1dEhlYWRlcnM9bmV3IEhlYWRlcnMoeydjb250ZW50LXR5cGUnOnRyYW5zZmVyLmNvbnRlbnRUeXBlLCd4LWNvbnRlbnQtdHlwZS1vcHRpb25zJzonbm9zbmlmZicsJ2NhY2hlLWNvbnRyb2wnOidwcml2YXRlLCBuby1zdG9yZSd9KTsKICBvdXRwdXRIZWFkZXJzLnNldCgnY29udGVudC1kaXNwb3NpdGlvbicsImF0dGFjaG1lbnQ7IGZpbGVuYW1lKj1VVEYtOCcnIitlbmNvZGVVUklDb21wb25lbnQodHJhbnNmZXIuZmlsZW5hbWUpLnJlcGxhY2UoL1shJygpKl0vZyxjPT4nJScrYy5jaGFyQ29kZUF0KDApLnRvU3RyaW5nKDE2KS50b1VwcGVyQ2FzZSgpKSk7CiAgaWYodHJhbnNmZXIuYnl0ZUNvdW50IT09bnVsbClvdXRwdXRIZWFkZXJzLnNldCgnY29udGVudC1sZW5ndGgnLFN0cmluZyh0cmFuc2Zlci5ieXRlQ291bnQpKTsKICBjb25zdCBzdHJlYW09bmV3IFJlYWRhYmxlU3RyZWFtKHsKICAgIGFzeW5jIHB1bGwoY29udHJvbGxlcil7CiAgICAgIHRyeXtjb25zdCBwYXJ0PWF3YWl0IHRyYW5zZmVyLnJlYWQoKTtpZihwYXJ0LmJ5dGVzLmxlbmd0aCljb250cm9sbGVyLmVucXVldWUocGFydC5ieXRlcyk7aWYocGFydC5lb2Ype2NvbnRyb2xsZXIuY2xvc2UoKTthd2FpdCB0cmFuc2Zlci5jbG9zZSgpO319CiAgICAgIGNhdGNoKGUpe2NvbnRyb2xsZXIuZXJyb3IoZSk7YXdhaXQgdHJhbnNmZXIuY2xvc2UoKS5jYXRjaCgoKT0+e30pO30KICAgIH0sCiAgICBjYW5jZWwoKXtyZXR1cm4gdHJhbnNmZXIuY2xvc2UoKTt9CiAgfSx7aGlnaFdhdGVyTWFyazowfSk7CiAgcmV0dXJuIG5ldyBSZXNwb25zZShzdHJlYW0se3N0YXR1czoyMDAsaGVhZGVyczpvdXRwdXRIZWFkZXJzfSk7Cn0K"
    private static let renderer = "ZXhwb3J0IGNvbnN0IHJlbmRlcmVyQ2FwYWJpbGl0eT1PYmplY3QuZnJlZXplKHtwcm90b2NvbDoxLHJldmlzaW9uOicyMDI2MTIwMS1yZW5kZXJlci1maWxlcy0zJyxyb3V0ZVBvbGljaWVzOlsnd29vdy5uYXRpdmUtd29ya3NwYWNlLmNvcmUudjEuMiddLGludGVncmF0aW9uOid0cmFuc3BvcnQtZml4dHVyZS1vbmx5JyxmdWxsV29ya3NwYWNlOmZhbHNlfSk7CmNvbnN0IGVuY29kZSA9IGJ5dGVzID0+IHtsZXQgdGV4dD0nJztmb3IobGV0IGk9MDtpPGJ5dGVzLmxlbmd0aDtpKz04MTkyKXRleHQrPVN0cmluZy5mcm9tQ2hhckNvZGUoLi4uYnl0ZXMuc3ViYXJyYXkoaSxpKzgxOTIpKTtyZXR1cm4gYnRvYSh0ZXh0KTt9Owpjb25zdCBmYXVsdCA9IGNvZGUgPT4gT2JqZWN0LmFzc2lnbihuZXcgRXJyb3IoY29kZSkse2NvZGV9KTsKY29uc3Qgb3BhcXVlPXZhbHVlPT50eXBlb2YgdmFsdWU9PT0nc3RyaW5nJyYmL15bQS1aYS16MC05Xy1dezEsMTI4fSQvLnRlc3QodmFsdWUpOwpjb25zdCBvYmplY3Q9dmFsdWU9PnZhbHVlIT09bnVsbCYmdHlwZW9mIHZhbHVlPT09J29iamVjdCcmJiFBcnJheS5pc0FycmF5KHZhbHVlKTsKY29uc3QgY2FwPSh2YWx1ZSxtYXgpPT5OdW1iZXIuaXNTYWZlSW50ZWdlcih2YWx1ZSkmJnZhbHVlPjAmJnZhbHVlPD1tYXg7CmNvbnN0IExJTUlUX0NBUFM9T2JqZWN0LmZyZWV6ZSh7cmVxdWVzdEJ5dGVzOjEwNDg1NzYscmVzcG9uc2VCeXRlczoyMDk3MTUyLGNodW5rQnl0ZXM6NjU1MzYsZmlsZUJ5dGVzOjEwNDg1NzYwMCxzc2VGcmFtZUJ5dGVzOjEwNDg1NzYscmVxdWVzdFRpbWVvdXRNczozMDAwMH0pOwpmdW5jdGlvbiBkZWNvZGUodmFsdWUsbWF4KXsKICBpZih0eXBlb2YgdmFsdWUhPT0nc3RyaW5nJyl0aHJvdyBmYXVsdCgnSU5WQUxJRF9SRVNQT05TRScpOwogIGlmKHZhbHVlLmxlbmd0aD40Kk1hdGguY2VpbChtYXgvMykpdGhyb3cgZmF1bHQoJ1RPT19MQVJHRScpOwogIGlmKCEvXig/OltBLVphLXowLTkrL117NH0pKig/OltBLVphLXowLTkrL117Mn09PXxbQS1aYS16MC05Ky9dezN9PSk/JC8udGVzdCh2YWx1ZSkpdGhyb3cgZmF1bHQoJ0lOVkFMSURfUkVTUE9OU0UnKTsKICBjb25zdCBieXRlcz1VaW50OEFycmF5LmZyb20oYXRvYih2YWx1ZSksYz0+Yy5jaGFyQ29kZUF0KDApKTsKICBpZihieXRlcy5sZW5ndGg+bWF4KXRocm93IGZhdWx0KCdUT09fTEFSR0UnKTsKICBpZihlbmNvZGUoYnl0ZXMpIT09dmFsdWUpdGhyb3cgZmF1bHQoJ0lOVkFMSURfUkVTUE9OU0UnKTsKICByZXR1cm4gYnl0ZXM7Cn0KZXhwb3J0IGNsYXNzIFNzZURlY29kZXIgewogICNkZWNvZGVyPW5ldyBUZXh0RGVjb2RlcigndXRmLTgnLHtmYXRhbDp0cnVlfSk7I3RleHQ9Jyc7I2RhdGE9W107I3R5cGU9Jyc7I25leHRJZDsjZnJhbWVCeXRlcz0wOwogIGN1cnNvcj0nJztyZXRyeTsKICBjb25zdHJ1Y3RvcihsaW1pdD0xMDQ4NTc2LGN1cnNvcj0nJyl7dGhpcy5saW1pdD1saW1pdDt0aGlzLmN1cnNvcj1jdXJzb3I7fQogIHB1c2goYnl0ZXMsZW9mPWZhbHNlKXsKICAgIHRoaXMuI3RleHQrPXRoaXMuI2RlY29kZXIuZGVjb2RlKGJ5dGVzLHtzdHJlYW06IWVvZn0pO2NvbnN0IGV2ZW50cz1bXTsKICAgIHdoaWxlKHRydWUpewogICAgICBjb25zdCBtPS9bXHJcbl0vLmV4ZWModGhpcy4jdGV4dCk7aWYoIW0pYnJlYWs7CiAgICAgIGNvbnN0IGluZGV4PW0uaW5kZXg7aWYodGhpcy4jdGV4dFtpbmRleF09PT0nXHInJiZpbmRleD09PXRoaXMuI3RleHQubGVuZ3RoLTEmJiFlb2YpYnJlYWs7CiAgICAgIGNvbnN0IGVuZD1pbmRleCsodGhpcy4jdGV4dFtpbmRleF09PT0nXHInJiZ0aGlzLiN0ZXh0W2luZGV4KzFdPT09J1xuJz8yOjEpLGxpbmU9dGhpcy4jdGV4dC5zbGljZSgwLGluZGV4KTsKICAgICAgdGhpcy4jdGV4dD10aGlzLiN0ZXh0LnNsaWNlKGVuZCk7dGhpcy4jZnJhbWVCeXRlcys9bmV3IFRleHRFbmNvZGVyKCkuZW5jb2RlKGxpbmUpLmxlbmd0aCtlbmQtaW5kZXg7CiAgICAgIGlmKHRoaXMuI2ZyYW1lQnl0ZXM+dGhpcy5saW1pdCl0aHJvdyBmYXVsdCgnVE9PX0xBUkdFJyk7CiAgICAgIGlmKCFsaW5lKXsKICAgICAgICBpZih0aGlzLiNuZXh0SWQhPT11bmRlZmluZWQpdGhpcy5jdXJzb3I9dGhpcy4jbmV4dElkOwogICAgICAgIGlmKHRoaXMuI2RhdGEubGVuZ3RoKWV2ZW50cy5wdXNoKHt0eXBlOnRoaXMuI3R5cGV8fCdtZXNzYWdlJyxkYXRhOnRoaXMuI2RhdGEuam9pbignXG4nKSxsYXN0RXZlbnRJZDp0aGlzLmN1cnNvcn0pOwogICAgICAgIHRoaXMuI2RhdGE9W107dGhpcy4jdHlwZT0nJzt0aGlzLiNuZXh0SWQ9dW5kZWZpbmVkO3RoaXMuI2ZyYW1lQnl0ZXM9MDtjb250aW51ZTsKICAgICAgfQogICAgICBpZihsaW5lLnN0YXJ0c1dpdGgoJzonKSljb250aW51ZTsKICAgICAgY29uc3QgY29sb249bGluZS5pbmRleE9mKCc6Jyksa2V5PWNvbG9uPDA/bGluZTpsaW5lLnNsaWNlKDAsY29sb24pO2xldCB2YWx1ZT1jb2xvbjwwPycnOmxpbmUuc2xpY2UoY29sb24rMSk7aWYodmFsdWUuc3RhcnRzV2l0aCgnICcpKXZhbHVlPXZhbHVlLnNsaWNlKDEpOwogICAgICBpZihrZXk9PT0nZGF0YScpdGhpcy4jZGF0YS5wdXNoKHZhbHVlKTsKICAgICAgZWxzZSBpZihrZXk9PT0nZXZlbnQnKXRoaXMuI3R5cGU9dmFsdWU7CiAgICAgIGVsc2UgaWYoa2V5PT09J2lkJyYmIXZhbHVlLmluY2x1ZGVzKCdcMCcpKXRoaXMuI25leHRJZD12YWx1ZTsKICAgICAgZWxzZSBpZihrZXk9PT0ncmV0cnknJiYvXlxkKyQvLnRlc3QodmFsdWUpJiZOdW1iZXIuaXNTYWZlSW50ZWdlcigrdmFsdWUpKXRoaXMucmV0cnk9K3ZhbHVlOwogICAgfQogICAgaWYodGhpcy4jZnJhbWVCeXRlcytuZXcgVGV4dEVuY29kZXIoKS5lbmNvZGUodGhpcy4jdGV4dCkubGVuZ3RoPnRoaXMubGltaXQpdGhyb3cgZmF1bHQoJ1RPT19MQVJHRScpOwogICAgLy8gQW4gRU9GIHdpdGhvdXQgYSBibGFuayBsaW5lIG5ldmVyIGNvbW1pdHMgYW4gdW5maW5pc2hlZCBldmVudCBvciBjdXJzb3IuCiAgICBpZihlb2Ype3RoaXMuI3RleHQ9Jyc7dGhpcy4jZGF0YT1bXTt0aGlzLiNuZXh0SWQ9dW5kZWZpbmVkO3RoaXMuI2ZyYW1lQnl0ZXM9MDt9CiAgICByZXR1cm4gZXZlbnRzOwogIH0KfQpleHBvcnQgYXN5bmMgZnVuY3Rpb24gY29ubmVjdFdvcmtzcGFjZShpbnZva2Uscm91dGVQb2xpY3k9cmVuZGVyZXJDYXBhYmlsaXR5LnJvdXRlUG9saWNpZXNbMF0pewogIGlmKHR5cGVvZiBpbnZva2UhPT0nZnVuY3Rpb24nKXRocm93IGZhdWx0KCdVUEdSQURFX1JFUVVJUkVEJyk7CiAgbGV0IHNlcXVlbmNlPTAsYWN0aXZlPXRydWUsY29udGV4dDtjb25zdCBwZW5kaW5nPW5ldyBNYXAoKTsKICBjb25zdCBoZWxsbz1hd2FpdCBpbnZva2Uoe3Y6MSxpZDonaGVsbG8nLG9wOidoZWxsbycsYXJnczp7cmVuZGVyZXJQcm90b2NvbDoxLHJvdXRlUG9saWN5fX0pOwogIGlmKGhlbGxvPy52IT09MXx8aGVsbG8uaWQhPT0naGVsbG8nfHxoZWxsby5vayE9PXRydWV8fGhlbGxvLnJlc3VsdD8ucHJvdG9jb2whPT0xfHxoZWxsby5yZXN1bHQucm91dGVQb2xpY3khPT1yb3V0ZVBvbGljeXx8IW9wYXF1ZShoZWxsby5jb250ZXh0KXx8aGVsbG8ucmVzdWx0LnNlc3Npb24/LmtpbmQhPT0nc2Vzc2lvbid8fGhlbGxvLnJlc3VsdC5zZXNzaW9uLmlkIT09aGVsbG8uY29udGV4dHx8IUFycmF5LmlzQXJyYXkoaGVsbG8ucmVzdWx0Lm9wZXJhdGlvbnMpKXRocm93IGZhdWx0KCdVUEdSQURFX1JFUVVJUkVEJyk7CiAgY29uc3QgbGlzdGVkPWhlbGxvLnJlc3VsdC5vcGVyYXRpb25zOwogIGlmKGxpc3RlZC5sZW5ndGg+NjR8fGxpc3RlZC5zb21lKG9wPT50eXBlb2Ygb3AhPT0nc3RyaW5nJ3x8IS9eW2Etei5dezEsMzJ9JC8udGVzdChvcCkpfHxuZXcgU2V0KGxpc3RlZCkuc2l6ZSE9PWxpc3RlZC5sZW5ndGh8fCFsaXN0ZWQuaW5jbHVkZXMoJ3JlcXVlc3QnKXx8IWxpc3RlZC5pbmNsdWRlcygnY2FuY2VsJykpdGhyb3cgZmF1bHQoJ1VQR1JBREVfUkVRVUlSRUQnKTsKICBpZighb2JqZWN0KGhlbGxvLnJlc3VsdC5saW1pdHMpfHxPYmplY3QuZW50cmllcyhMSU1JVF9DQVBTKS5zb21lKChba2V5LG1heF0pPT4hY2FwKGhlbGxvLnJlc3VsdC5saW1pdHNba2V5XSxtYXgpKSl0aHJvdyBmYXVsdCgnVVBHUkFERV9SRVFVSVJFRCcpOwogIGNvbnRleHQ9aGVsbG8uY29udGV4dDtjb25zdCBvcGVyYXRpb25zPW5ldyBTZXQobGlzdGVkKSxsaW1pdHM9T2JqZWN0LmZyZWV6ZSh7Li4uaGVsbG8ucmVzdWx0LmxpbWl0c30pOwogIGZ1bmN0aW9uIHNlbmRDYW5jZWwocmVxdWVzdElkKXsKICAgIHRyeXtQcm9taXNlLnJlc29sdmUoaW52b2tlKHt2OjEsaWQ6J2NhbmNlbCcrKCsrc2VxdWVuY2UpLGNvbnRleHQsb3A6J2NhbmNlbCcsYXJnczp7cmVxdWVzdElkfX0pKS5jYXRjaCgoKT0+e30pO31jYXRjaHt9CiAgfQogIGZ1bmN0aW9uIGZyZWV6ZSgpe2FjdGl2ZT1mYWxzZTtmb3IoY29uc3QgaW50ZXJydXB0IG9mIHBlbmRpbmcudmFsdWVzKCkpaW50ZXJydXB0KCdTRVNTSU9OX0VOREVEJyk7fQogIGFzeW5jIGZ1bmN0aW9uIGNhbGwob3AsYXJncz17fSxzaWduYWwpewogICAgaWYoIWFjdGl2ZSl0aHJvdyBmYXVsdCgnU0VTU0lPTl9FTkRFRCcpO2lmKCFvcGVyYXRpb25zLmhhcyhvcCkpdGhyb3cgZmF1bHQoJ1VOU1VQUE9SVEVEX09QRVJBVElPTicpO2lmKHNpZ25hbD8uYWJvcnRlZCl0aHJvdyBmYXVsdCgnQ0FOQ0VMTEVEJyk7CiAgICBjb25zdCBpZD0ncicrKCsrc2VxdWVuY2UpO2xldCByZWplY3RMb2NhbCxjYW5jZWxTZW50PWZhbHNlOwogICAgY29uc3QgaW50ZXJydXB0ZWQ9bmV3IFByb21pc2UoKF8scmVqZWN0KT0+e3JlamVjdExvY2FsPXJlamVjdDt9KTsKICAgIGNvbnN0IGludGVycnVwdD1jb2RlPT57aWYoIWNhbmNlbFNlbnQpe2NhbmNlbFNlbnQ9dHJ1ZTtyZWplY3RMb2NhbChmYXVsdChjb2RlKSk7c2VuZENhbmNlbChpZCk7fX07CiAgICBwZW5kaW5nLnNldChpZCxpbnRlcnJ1cHQpOwogICAgY29uc3QgYWJvcnQ9KCk9PmludGVycnVwdCgnQ0FOQ0VMTEVEJyk7CiAgICBzaWduYWw/LmFkZEV2ZW50TGlzdGVuZXIoJ2Fib3J0JyxhYm9ydCx7b25jZTp0cnVlfSk7CiAgICBjb25zdCB0aW1lb3V0PXNldFRpbWVvdXQoKCk9PmludGVycnVwdCgnTkVUV09SS19GQUlMVVJFJyksbGltaXRzLnJlcXVlc3RUaW1lb3V0TXMpOwogICAgdHJ5ewogICAgICBjb25zdCBvcmlnaW5hbD1Qcm9taXNlLnJlc29sdmUoKS50aGVuKCgpPT57aWYoIWFjdGl2ZSl0aHJvdyBmYXVsdCgnU0VTU0lPTl9FTkRFRCcpO2lmKHNpZ25hbD8uYWJvcnRlZCl0aHJvdyBmYXVsdCgnQ0FOQ0VMTEVEJyk7cmV0dXJuIGludm9rZSh7djoxLGlkLGNvbnRleHQsb3AsYXJnc30pO30pOwogICAgICBjb25zdCByPWF3YWl0IFByb21pc2UucmFjZShbb3JpZ2luYWwsaW50ZXJydXB0ZWRdKTsKICAgICAgaWYoIWFjdGl2ZSl0aHJvdyBmYXVsdCgnU0VTU0lPTl9FTkRFRCcpO2lmKHNpZ25hbD8uYWJvcnRlZCl0aHJvdyBmYXVsdCgnQ0FOQ0VMTEVEJyk7CiAgICAgIGlmKCFyfHxyLmlkIT09aWR8fHIudiE9PTEpdGhyb3cgZmF1bHQoJ0lOVkFMSURfUkVTUE9OU0UnKTsKICAgICAgaWYoIXIub2spewogICAgICAgIGlmKHIuZXJyb3I/LmNvZGU9PT0nU0VTU0lPTl9FTkRFRCd8fHIuZXJyb3I/LmNvZGU9PT0nU1RBTEVfQ09OVEVYVCcpZnJlZXplKCk7CiAgICAgICAgY29uc3QgZXJyb3I9ZmF1bHQodHlwZW9mIHIuZXJyb3I/LmNvZGU9PT0nc3RyaW5nJyYmL15bQS1aX117MSw2NH0kLy50ZXN0KHIuZXJyb3IuY29kZSk/ci5lcnJvci5jb2RlOidJTlZBTElEX1JFU1BPTlNFJyk7CiAgICAgICAgaWYoTnVtYmVyLmlzSW50ZWdlcihyLmVycm9yPy5odHRwU3RhdHVzKSYmci5lcnJvci5odHRwU3RhdHVzPj00MDAmJnIuZXJyb3IuaHR0cFN0YXR1czw9NTk5KWVycm9yLmh0dHBTdGF0dXM9ci5lcnJvci5odHRwU3RhdHVzOwogICAgICAgIHRocm93IGVycm9yOwogICAgICB9CiAgICAgIGlmKHIub2shPT10cnVlKXRocm93IGZhdWx0KCdJTlZBTElEX1JFU1BPTlNFJyk7CiAgICAgIGlmKHIuY29udGV4dCE9PWNvbnRleHQpe2ZyZWV6ZSgpO3Rocm93IGZhdWx0KCdTVEFMRV9DT05URVhUJyk7fQogICAgICBpZighb2JqZWN0KHIucmVzdWx0KSl0aHJvdyBmYXVsdCgnSU5WQUxJRF9SRVNQT05TRScpO3JldHVybiByLnJlc3VsdDsKICAgIH1maW5hbGx5e2NsZWFyVGltZW91dCh0aW1lb3V0KTtwZW5kaW5nLmRlbGV0ZShpZCk7c2lnbmFsPy5yZW1vdmVFdmVudExpc3RlbmVyKCdhYm9ydCcsYWJvcnQpO30KICB9CiAgZnVuY3Rpb24gcmVzcG9uc2Uocil7CiAgICBpZighTnVtYmVyLmlzSW50ZWdlcihyLnN0YXR1cyl8fHIuc3RhdHVzPDIwMHx8ci5zdGF0dXM+NTk5KXRocm93IGZhdWx0KCdJTlZBTElEX1JFU1BPTlNFJyk7CiAgICBjb25zdCBieXRlcz1kZWNvZGUoci5ib2R5QmFzZTY0LGxpbWl0cy5yZXNwb25zZUJ5dGVzKTsKICAgIGNvbnN0IG5vQm9keT1bMjA0LDIwNSwzMDRdLmluY2x1ZGVzKHIuc3RhdHVzKTsKICAgIGlmKG5vQm9keSYmYnl0ZXMubGVuZ3RoKXRocm93IGZhdWx0KCdJTlZBTElEX1JFU1BPTlNFJyk7CiAgICByZXR1cm4gbmV3IFJlc3BvbnNlKG5vQm9keT9udWxsOmJ5dGVzLHtzdGF0dXM6ci5zdGF0dXMsaGVhZGVyczpyLmhlYWRlcnN9KTsKICB9CiAgZnVuY3Rpb24gc3VwcHJlc3Mob3AsYXJncyl7dm9pZCBjYWxsKG9wLGFyZ3MpLmNhdGNoKCgpPT57fSk7fQogIGZ1bmN0aW9uIGN1cnNvclZhbHVlKHZhbHVlKXtpZih0eXBlb2YgdmFsdWUhPT0nc3RyaW5nJ3x8KHZhbHVlIT09JycmJiEvXltBLVphLXowLTk6Xy1dezEsMTI4fSQvLnRlc3QodmFsdWUpKSl0aHJvdyBmYXVsdCgnSU5WQUxJRF9SRVFVRVNUJyk7cmV0dXJuIHZhbHVlO30KICBmdW5jdGlvbiB2YWxpZFJlYWQocCxleHBlY3RlZCl7CiAgICBpZighTnVtYmVyLmlzU2FmZUludGVnZXIocC5zZXF1ZW5jZSl8fHAuc2VxdWVuY2UhPT1leHBlY3RlZHx8dHlwZW9mIHAuZW9mIT09J2Jvb2xlYW4nKXRocm93IGZhdWx0KCdJTlZBTElEX1JFU1BPTlNFJyk7CiAgICByZXR1cm4gZGVjb2RlKHAuYnl0ZXNCYXNlNjQsbGltaXRzLmNodW5rQnl0ZXMpOwogIH0KICByZXR1cm4gewogICAgY2FwYWJpbGl0eTp7Li4ucmVuZGVyZXJDYXBhYmlsaXR5LHJvdXRlUG9saWN5LG9wZXJhdGlvbnM6Wy4uLm9wZXJhdGlvbnNdfSxzZXNzaW9uOmhlbGxvLnJlc3VsdC5zZXNzaW9uLGxpbWl0cywKICAgIGFzeW5jIGZldGNoKHRhcmdldCxpbml0PXt9KXsKICAgICAgaWYodHlwZW9mIHRhcmdldCE9PSdzdHJpbmcnfHwhdGFyZ2V0LnN0YXJ0c1dpdGgoJy9hcGkvJykpdGhyb3cgZmF1bHQoJ0ZPUkJJRERFTl9ST1VURScpOwogICAgICBjb25zdCBtZXRob2Q9KGluaXQubWV0aG9kfHwnR0VUJykudG9VcHBlckNhc2UoKSxoZWFkZXJzPU9iamVjdC5mcm9tRW50cmllcyhuZXcgSGVhZGVycyhpbml0LmhlYWRlcnMpKTsKICAgICAgbGV0IGJvZHk7CiAgICAgIGlmKGluaXQuYm9keSE9PXVuZGVmaW5lZCYmaW5pdC5ib2R5IT09bnVsbCl7aWYodHlwZW9mIGluaXQuYm9keSE9PSdzdHJpbmcnKXRocm93IGZhdWx0KCdVTlNVUFBPUlRFRF9NRURJQV9UWVBFJyk7Ym9keT1uZXcgVGV4dEVuY29kZXIoKS5lbmNvZGUoaW5pdC5ib2R5KTt9CiAgICAgIGlmKG1ldGhvZD09PSdQT1NUJyl7CiAgICAgICAgaGVhZGVyc1snY29udGVudC10eXBlJ118fD0nYXBwbGljYXRpb24vanNvbic7CiAgICAgICAgYm9keT8/PW5ldyBUZXh0RW5jb2RlcigpLmVuY29kZSgne30nKTsKICAgICAgfQogICAgICBpZihib2R5JiZib2R5Lmxlbmd0aD5saW1pdHMucmVxdWVzdEJ5dGVzKXRocm93IGZhdWx0KCdUT09fTEFSR0UnKTsKICAgICAgY29uc3Qgcj1hd2FpdCBjYWxsKCdyZXF1ZXN0Jyx7bWV0aG9kLHBhdGg6dGFyZ2V0LGhlYWRlcnMsLi4uKGJvZHk/e2JvZHlCYXNlNjQ6ZW5jb2RlKGJvZHkpfTp7fSl9LGluaXQuc2lnbmFsKTsKICAgICAgcmV0dXJuIHJlc3BvbnNlKHIpOwogICAgfSwKICAgIGFzeW5jIGV2ZW50cyhsYXN0RXZlbnRJZD0nJyl7CiAgICAgIGN1cnNvclZhbHVlKGxhc3RFdmVudElkKTsKICAgICAgY29uc3Qgcj1hd2FpdCBjYWxsKCdldmVudHMub3Blbicse3BhdGg6Jy9hcGkvZXZlbnRzP3NjcmVlbnM9b2ZmJmZyYW1lcz10aHJlYWQmd2luZG93PTEnLC4uLihsYXN0RXZlbnRJZD97bGFzdEV2ZW50SWR9Ont9KX0pOwogICAgICBpZighb3BhcXVlKHIuc3RyZWFtKXx8ci5jb250ZW50VHlwZSE9PSd0ZXh0L2V2ZW50LXN0cmVhbScpdGhyb3cgZmF1bHQoJ0lOVkFMSURfUkVTUE9OU0UnKTsKICAgICAgY29uc3QgZGVjb2Rlcj1uZXcgU3NlRGVjb2RlcihsaW1pdHMuc3NlRnJhbWVCeXRlcyxsYXN0RXZlbnRJZCk7bGV0IGNsb3NlZD1mYWxzZSxyZWFkaW5nPWZhbHNlLG5leHRTZXF1ZW5jZT0wOwogICAgICByZXR1cm57CiAgICAgICAgZ2V0IGN1cnNvcigpe3JldHVybiBkZWNvZGVyLmN1cnNvcjt9LAogICAgICAgIGFzeW5jIHJlYWQod2FpdE1zPTEwMDApewogICAgICAgICAgaWYoY2xvc2VkKXRocm93IGZhdWx0KCdDQU5DRUxMRUQnKTtpZihyZWFkaW5nKXRocm93IGZhdWx0KCdCVVNZJyk7aWYoIU51bWJlci5pc0ludGVnZXIod2FpdE1zKXx8d2FpdE1zPDB8fHdhaXRNcz4xNTAwMCl0aHJvdyBmYXVsdCgnSU5WQUxJRF9SRVFVRVNUJyk7CiAgICAgICAgICByZWFkaW5nPXRydWU7CiAgICAgICAgICB0cnl7CiAgICAgICAgICAgIGNvbnN0IHA9YXdhaXQgY2FsbCgnZXZlbnRzLnJlYWQnLHtzdHJlYW06ci5zdHJlYW0sbWF4Qnl0ZXM6bGltaXRzLmNodW5rQnl0ZXMsd2FpdE1zfSk7CiAgICAgICAgICAgIGlmKGNsb3NlZCl0aHJvdyBmYXVsdCgnQ0FOQ0VMTEVEJyk7CiAgICAgICAgICAgIGlmKHAuc3RyZWFtIT09ci5zdHJlYW18fHR5cGVvZiBwLnRpbWVkT3V0IT09J2Jvb2xlYW4nKXRocm93IGZhdWx0KCdJTlZBTElEX1JFU1BPTlNFJyk7CiAgICAgICAgICAgIGNvbnN0IGJ5dGVzPXZhbGlkUmVhZChwLG5leHRTZXF1ZW5jZSk7CiAgICAgICAgICAgIGlmKHAudGltZWRPdXQmJihieXRlcy5sZW5ndGg+MHx8cC5lb2YpKXRocm93IGZhdWx0KCdJTlZBTElEX1JFU1BPTlNFJyk7CiAgICAgICAgICAgIGNvbnN0IGV2ZW50cz1kZWNvZGVyLnB1c2goYnl0ZXMscC5lb2YpO25leHRTZXF1ZW5jZSsrOwogICAgICAgICAgICByZXR1cm57ZXZlbnRzLGVvZjpwLmVvZix0aW1lZE91dDpwLnRpbWVkT3V0fTsKICAgICAgICAgIH1jYXRjaChlKXtjbG9zZWQ9dHJ1ZTtzdXBwcmVzcygnZXZlbnRzLmNsb3NlJyx7c3RyZWFtOnIuc3RyZWFtfSk7dGhyb3cgZTt9ZmluYWxseXtyZWFkaW5nPWZhbHNlO30KICAgICAgICB9LAogICAgICAgIGFzeW5jIGNsb3NlKCl7aWYoIWNsb3NlZCl7Y2xvc2VkPXRydWU7YXdhaXQgY2FsbCgnZXZlbnRzLmNsb3NlJyx7c3RyZWFtOnIuc3RyZWFtfSk7fX0KICAgICAgfTsKICAgIH0sCiAgICBhc3luYyB1cGxvYWQocGF0aCxjb250ZW50VHlwZSxieXRlcyxzaWduYWwpewogICAgICBpZighKGJ5dGVzIGluc3RhbmNlb2YgVWludDhBcnJheSl8fGJ5dGVzLmxlbmd0aD5saW1pdHMuZmlsZUJ5dGVzKXRocm93IGZhdWx0KCdUT09fTEFSR0UnKTsKICAgICAgY29uc3Qgcj1hd2FpdCBjYWxsKCd1cGxvYWQub3Blbicse3BhdGgsY29udGVudFR5cGUsYnl0ZUNvdW50OmJ5dGVzLmxlbmd0aH0sc2lnbmFsKTtsZXQgZmluaXNoZWQ9ZmFsc2U7CiAgICAgIGlmKCFvcGFxdWUoci50cmFuc2ZlcikpdGhyb3cgZmF1bHQoJ0lOVkFMSURfUkVTUE9OU0UnKTsKICAgICAgdHJ5ewogICAgICAgIGxldCBzZXE9MDsKICAgICAgICBmb3IobGV0IHBvcz0wO3BvczxieXRlcy5sZW5ndGg7cG9zKz1saW1pdHMuY2h1bmtCeXRlcyl7CiAgICAgICAgICBjb25zdCBlbmQ9TWF0aC5taW4ocG9zK2xpbWl0cy5jaHVua0J5dGVzLGJ5dGVzLmxlbmd0aCk7CiAgICAgICAgICBjb25zdCBhY2s9YXdhaXQgY2FsbCgndXBsb2FkLndyaXRlJyx7dHJhbnNmZXI6ci50cmFuc2ZlcixzZXF1ZW5jZTpzZXEsYnl0ZXNCYXNlNjQ6ZW5jb2RlKGJ5dGVzLnN1YmFycmF5KHBvcyxlbmQpKX0sc2lnbmFsKTsKICAgICAgICAgIGlmKGFjay5uZXh0U2VxdWVuY2UhPT1zZXErMXx8YWNrLmFjY2VwdGVkQnl0ZXMhPT1lbmQpdGhyb3cgZmF1bHQoJ0lOVkFMSURfUkVTUE9OU0UnKTtzZXErKzsKICAgICAgICB9CiAgICAgICAgY29uc3Qgb3V0PWF3YWl0IGNhbGwoJ3VwbG9hZC5maW5pc2gnLHt0cmFuc2ZlcjpyLnRyYW5zZmVyfSxzaWduYWwpOwogICAgICAgIGNvbnN0IHJlcz1yZXNwb25zZSh7Li4ub3V0LGhlYWRlcnM6eydjb250ZW50LXR5cGUnOidhcHBsaWNhdGlvbi9qc29uJ319KTtmaW5pc2hlZD10cnVlO3JldHVybiByZXM7CiAgICAgIH0KICAgICAgZmluYWxseXtpZighZmluaXNoZWQpYXdhaXQgY2FsbCgndHJhbnNmZXIuY2FuY2VsJyx7dHJhbnNmZXI6ci50cmFuc2Zlcn0pLmNhdGNoKCgpPT57fSk7fQogICAgfSwKICAgIGFzeW5jIGRvd25sb2FkKGFyZ3Msc2lnbmFsKXsKICAgICAgY29uc3Qgcj1hd2FpdCBjYWxsKCdkb3dubG9hZC5vcGVuJyxhcmdzLHNpZ25hbCk7aWYoIW9wYXF1ZShyLnRyYW5zZmVyKSl0aHJvdyBmYXVsdCgnSU5WQUxJRF9SRVNQT05TRScpOwogICAgICBpZih0eXBlb2Ygci5maWxlbmFtZSE9PSdzdHJpbmcnfHwhci5maWxlbmFtZXx8bmV3IFRleHRFbmNvZGVyKCkuZW5jb2RlKHIuZmlsZW5hbWUpLmxlbmd0aD4yNTV8fC9bXFwvXHgwMC1ceDFmXHg3Zi1ceDlmXS8udGVzdChyLmZpbGVuYW1lKXx8WycuJywnLi4nXS5pbmNsdWRlcyhyLmZpbGVuYW1lKXx8dHlwZW9mIHIuY29udGVudFR5cGUhPT0nc3RyaW5nJ3x8IXIuY29udGVudFR5cGV8fHIuY29udGVudFR5cGUubGVuZ3RoPjEyOHx8L1tceDAwLVx4MWZceDdmXS8udGVzdChyLmNvbnRlbnRUeXBlKSl7CiAgICAgICAgc3VwcHJlc3MoJ3RyYW5zZmVyLmNhbmNlbCcse3RyYW5zZmVyOnIudHJhbnNmZXJ9KTt0aHJvdyBmYXVsdCgnSU5WQUxJRF9SRVNQT05TRScpOwogICAgICB9CiAgICAgIGlmKHIuYnl0ZUNvdW50IT09bnVsbCYmKCFOdW1iZXIuaXNTYWZlSW50ZWdlcihyLmJ5dGVDb3VudCl8fHIuYnl0ZUNvdW50PDB8fHIuYnl0ZUNvdW50PmxpbWl0cy5maWxlQnl0ZXMpKXtzdXBwcmVzcygndHJhbnNmZXIuY2FuY2VsJyx7dHJhbnNmZXI6ci50cmFuc2Zlcn0pO3Rocm93IGZhdWx0KCdJTlZBTElEX1JFU1BPTlNFJyk7fQogICAgICBsZXQgY2xvc2VkPWZhbHNlLHJlYWRpbmc9ZmFsc2UsbmV4dFNlcXVlbmNlPTAscmVjZWl2ZWRCeXRlcz0wOwogICAgICBjb25zdCBhYm9ydD0oKT0+e2Nsb3NlZD10cnVlO3N1cHByZXNzKCd0cmFuc2Zlci5jYW5jZWwnLHt0cmFuc2ZlcjpyLnRyYW5zZmVyfSk7fTsKICAgICAgc2lnbmFsPy5hZGRFdmVudExpc3RlbmVyKCdhYm9ydCcsYWJvcnQse29uY2U6dHJ1ZX0pOwogICAgICBpZihzaWduYWw/LmFib3J0ZWQpe2Fib3J0KCk7dGhyb3cgZmF1bHQoJ0NBTkNFTExFRCcpO30KICAgICAgcmV0dXJuey4uLnIsCiAgICAgICAgYXN5bmMgcmVhZCgpewogICAgICAgICAgaWYoY2xvc2VkKXRocm93IGZhdWx0KCdDQU5DRUxMRUQnKTtpZihyZWFkaW5nKXRocm93IGZhdWx0KCdCVVNZJyk7cmVhZGluZz10cnVlOwogICAgICAgICAgdHJ5ewogICAgICAgICAgICBjb25zdCBwPWF3YWl0IGNhbGwoJ2Rvd25sb2FkLnJlYWQnLHt0cmFuc2ZlcjpyLnRyYW5zZmVyLG1heEJ5dGVzOmxpbWl0cy5jaHVua0J5dGVzfSxzaWduYWwpO2lmKGNsb3NlZCl0aHJvdyBmYXVsdCgnQ0FOQ0VMTEVEJyk7CiAgICAgICAgICAgIGNvbnN0IGJ5dGVzPXZhbGlkUmVhZChwLG5leHRTZXF1ZW5jZSksdG90YWw9cmVjZWl2ZWRCeXRlcytieXRlcy5sZW5ndGg7CiAgICAgICAgICAgIGlmKHRvdGFsPmxpbWl0cy5maWxlQnl0ZXMpdGhyb3cgZmF1bHQoJ1RPT19MQVJHRScpOwogICAgICAgICAgICBpZihyLmJ5dGVDb3VudCE9PW51bGwmJih0b3RhbD5yLmJ5dGVDb3VudHx8KHAuZW9mJiZ0b3RhbCE9PXIuYnl0ZUNvdW50KSkpdGhyb3cgZmF1bHQoJ0lOVkFMSURfUkVTUE9OU0UnKTsKICAgICAgICAgICAgcmVjZWl2ZWRCeXRlcz10b3RhbDtuZXh0U2VxdWVuY2UrKztyZXR1cm57Li4ucCxieXRlc307CiAgICAgICAgICB9Y2F0Y2goZSl7Y2xvc2VkPXRydWU7c2lnbmFsPy5yZW1vdmVFdmVudExpc3RlbmVyKCdhYm9ydCcsYWJvcnQpO3N1cHByZXNzKCd0cmFuc2Zlci5jYW5jZWwnLHt0cmFuc2ZlcjpyLnRyYW5zZmVyfSk7dGhyb3cgZTt9ZmluYWxseXtyZWFkaW5nPWZhbHNlO30KICAgICAgICB9LAogICAgICAgIGFzeW5jIGNsb3NlKCl7c2lnbmFsPy5yZW1vdmVFdmVudExpc3RlbmVyKCdhYm9ydCcsYWJvcnQpO2lmKCFjbG9zZWQpe2Nsb3NlZD10cnVlO2F3YWl0IGNhbGwoJ3RyYW5zZmVyLmNhbmNlbCcse3RyYW5zZmVyOnIudHJhbnNmZXJ9KTt9fQogICAgICB9OwogICAgfSwKICAgIGFzeW5jIGxvZ291dCgpe3RyeXtyZXR1cm4gYXdhaXQgY2FsbCgnbG9nb3V0Jyk7fWZpbmFsbHl7ZnJlZXplKCk7fX0sCiAgICBmcmVlemUKICB9Owp9Cg=="
}

/// Exact published classic bundle; stored in-tree and independently pinned.
/// It is injected only as a definition, with no automatic bootstrap call.
private enum BootstrapClassicAsset {
    static func checked() throws -> String {
        guard let data = Data(base64Encoded: encoded), data.count == 28_607,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() ==
                "4b659fd624d05fe78ca29f90ba9007a99e0729a79439e2122e828612569fdefc",
              let source = String(data: data, encoding: .utf8) else { throw BootstrapFixtureError.assets }
        return source
    }
    private static let encoded = "dmFyIFdvcmtzcGFjZUJvb3RzdHJhcENhbmRpZGF0ZSA9ICgoKSA9PiB7CiAgdmFyIF9fZGVmUHJvcCA9IE9iamVjdC5kZWZpbmVQcm9wZXJ0eTsKICB2YXIgX19nZXRPd25Qcm9wRGVzYyA9IE9iamVjdC5nZXRPd25Qcm9wZXJ0eURlc2NyaXB0b3I7CiAgdmFyIF9fZ2V0T3duUHJvcE5hbWVzID0gT2JqZWN0LmdldE93blByb3BlcnR5TmFtZXM7CiAgdmFyIF9faGFzT3duUHJvcCA9IE9iamVjdC5wcm90b3R5cGUuaGFzT3duUHJvcGVydHk7CiAgdmFyIF9fZXhwb3J0ID0gKHRhcmdldCwgYWxsKSA9PiB7CiAgICBmb3IgKHZhciBuYW1lIGluIGFsbCkKICAgICAgX19kZWZQcm9wKHRhcmdldCwgbmFtZSwgeyBnZXQ6IGFsbFtuYW1lXSwgZW51bWVyYWJsZTogdHJ1ZSB9KTsKICB9OwogIHZhciBfX2NvcHlQcm9wcyA9ICh0bywgZnJvbSwgZXhjZXB0LCBkZXNjKSA9PiB7CiAgICBpZiAoZnJvbSAmJiB0eXBlb2YgZnJvbSA9PT0gIm9iamVjdCIgfHwgdHlwZW9mIGZyb20gPT09ICJmdW5jdGlvbiIpIHsKICAgICAgZm9yIChsZXQga2V5IG9mIF9fZ2V0T3duUHJvcE5hbWVzKGZyb20pKQogICAgICAgIGlmICghX19oYXNPd25Qcm9wLmNhbGwodG8sIGtleSkgJiYga2V5ICE9PSBleGNlcHQpCiAgICAgICAgICBfX2RlZlByb3AodG8sIGtleSwgeyBnZXQ6ICgpID0+IGZyb21ba2V5XSwgZW51bWVyYWJsZTogIShkZXNjID0gX19nZXRPd25Qcm9wRGVzYyhmcm9tLCBrZXkpKSB8fCBkZXNjLmVudW1lcmFibGUgfSk7CiAgICB9CiAgICByZXR1cm4gdG87CiAgfTsKICB2YXIgX190b0NvbW1vbkpTID0gKG1vZCkgPT4gX19jb3B5UHJvcHMoX19kZWZQcm9wKHt9LCAiX19lc01vZHVsZSIsIHsgdmFsdWU6IHRydWUgfSksIG1vZCk7CgogIC8vIGJvb3RzdHJhcC5tanMKICB2YXIgYm9vdHN0cmFwX2V4cG9ydHMgPSB7fTsKICBfX2V4cG9ydChib290c3RyYXBfZXhwb3J0cywgewogICAgYm9vdHN0cmFwTmF0aXZlV29ya3NwYWNlOiAoKSA9PiBib290c3RyYXBOYXRpdmVXb3Jrc3BhY2UKICB9KTsKCiAgLy8gcmVuZGVyZXItY2xpZW50Lm1qcwogIHZhciByZW5kZXJlckNhcGFiaWxpdHkgPSBPYmplY3QuZnJlZXplKHsgcHJvdG9jb2w6IDEsIHJldmlzaW9uOiAiMjAyNjEyMDEtcmVuZGVyZXItZmlsZXMtMyIsIHJvdXRlUG9saWNpZXM6IFsid29vdy5uYXRpdmUtd29ya3NwYWNlLmNvcmUudjEuMiJdLCBpbnRlZ3JhdGlvbjogInRyYW5zcG9ydC1maXh0dXJlLW9ubHkiLCBmdWxsV29ya3NwYWNlOiBmYWxzZSB9KTsKICB2YXIgZW5jb2RlID0gKGJ5dGVzKSA9PiB7CiAgICBsZXQgdGV4dCA9ICIiOwogICAgZm9yIChsZXQgaSA9IDA7IGkgPCBieXRlcy5sZW5ndGg7IGkgKz0gODE5MikgdGV4dCArPSBTdHJpbmcuZnJvbUNoYXJDb2RlKC4uLmJ5dGVzLnN1YmFycmF5KGksIGkgKyA4MTkyKSk7CiAgICByZXR1cm4gYnRvYSh0ZXh0KTsKICB9OwogIHZhciBmYXVsdCA9IChjb2RlKSA9PiBPYmplY3QuYXNzaWduKG5ldyBFcnJvcihjb2RlKSwgeyBjb2RlIH0pOwogIHZhciBvcGFxdWUgPSAodmFsdWUpID0+IHR5cGVvZiB2YWx1ZSA9PT0gInN0cmluZyIgJiYgL15bQS1aYS16MC05Xy1dezEsMTI4fSQvLnRlc3QodmFsdWUpOwogIHZhciBvYmplY3QgPSAodmFsdWUpID0+IHZhbHVlICE9PSBudWxsICYmIHR5cGVvZiB2YWx1ZSA9PT0gIm9iamVjdCIgJiYgIUFycmF5LmlzQXJyYXkodmFsdWUpOwogIHZhciBjYXAgPSAodmFsdWUsIG1heCkgPT4gTnVtYmVyLmlzU2FmZUludGVnZXIodmFsdWUpICYmIHZhbHVlID4gMCAmJiB2YWx1ZSA8PSBtYXg7CiAgdmFyIExJTUlUX0NBUFMgPSBPYmplY3QuZnJlZXplKHsgcmVxdWVzdEJ5dGVzOiAxMDQ4NTc2LCByZXNwb25zZUJ5dGVzOiAyMDk3MTUyLCBjaHVua0J5dGVzOiA2NTUzNiwgZmlsZUJ5dGVzOiAxMDQ4NTc2MDAsIHNzZUZyYW1lQnl0ZXM6IDEwNDg1NzYsIHJlcXVlc3RUaW1lb3V0TXM6IDNlNCB9KTsKICBmdW5jdGlvbiBkZWNvZGUodmFsdWUsIG1heCkgewogICAgaWYgKHR5cGVvZiB2YWx1ZSAhPT0gInN0cmluZyIpIHRocm93IGZhdWx0KCJJTlZBTElEX1JFU1BPTlNFIik7CiAgICBpZiAodmFsdWUubGVuZ3RoID4gNCAqIE1hdGguY2VpbChtYXggLyAzKSkgdGhyb3cgZmF1bHQoIlRPT19MQVJHRSIpOwogICAgaWYgKCEvXig/OltBLVphLXowLTkrL117NH0pKig/OltBLVphLXowLTkrL117Mn09PXxbQS1aYS16MC05Ky9dezN9PSk/JC8udGVzdCh2YWx1ZSkpIHRocm93IGZhdWx0KCJJTlZBTElEX1JFU1BPTlNFIik7CiAgICBjb25zdCBieXRlcyA9IFVpbnQ4QXJyYXkuZnJvbShhdG9iKHZhbHVlKSwgKGMpID0+IGMuY2hhckNvZGVBdCgwKSk7CiAgICBpZiAoYnl0ZXMubGVuZ3RoID4gbWF4KSB0aHJvdyBmYXVsdCgiVE9PX0xBUkdFIik7CiAgICBpZiAoZW5jb2RlKGJ5dGVzKSAhPT0gdmFsdWUpIHRocm93IGZhdWx0KCJJTlZBTElEX1JFU1BPTlNFIik7CiAgICByZXR1cm4gYnl0ZXM7CiAgfQogIHZhciBTc2VEZWNvZGVyID0gY2xhc3MgewogICAgI2RlY29kZXIgPSBuZXcgVGV4dERlY29kZXIoInV0Zi04IiwgeyBmYXRhbDogdHJ1ZSB9KTsKICAgICN0ZXh0ID0gIiI7CiAgICAjZGF0YSA9IFtdOwogICAgI3R5cGUgPSAiIjsKICAgICNuZXh0SWQ7CiAgICAjZnJhbWVCeXRlcyA9IDA7CiAgICBjdXJzb3IgPSAiIjsKICAgIHJldHJ5OwogICAgY29uc3RydWN0b3IobGltaXQgPSAxMDQ4NTc2LCBjdXJzb3IgPSAiIikgewogICAgICB0aGlzLmxpbWl0ID0gbGltaXQ7CiAgICAgIHRoaXMuY3Vyc29yID0gY3Vyc29yOwogICAgfQogICAgcHVzaChieXRlcywgZW9mID0gZmFsc2UpIHsKICAgICAgdGhpcy4jdGV4dCArPSB0aGlzLiNkZWNvZGVyLmRlY29kZShieXRlcywgeyBzdHJlYW06ICFlb2YgfSk7CiAgICAgIGNvbnN0IGV2ZW50cyA9IFtdOwogICAgICB3aGlsZSAodHJ1ZSkgewogICAgICAgIGNvbnN0IG0gPSAvW1xyXG5dLy5leGVjKHRoaXMuI3RleHQpOwogICAgICAgIGlmICghbSkgYnJlYWs7CiAgICAgICAgY29uc3QgaW5kZXggPSBtLmluZGV4OwogICAgICAgIGlmICh0aGlzLiN0ZXh0W2luZGV4XSA9PT0gIlxyIiAmJiBpbmRleCA9PT0gdGhpcy4jdGV4dC5sZW5ndGggLSAxICYmICFlb2YpIGJyZWFrOwogICAgICAgIGNvbnN0IGVuZCA9IGluZGV4ICsgKHRoaXMuI3RleHRbaW5kZXhdID09PSAiXHIiICYmIHRoaXMuI3RleHRbaW5kZXggKyAxXSA9PT0gIlxuIiA/IDIgOiAxKSwgbGluZSA9IHRoaXMuI3RleHQuc2xpY2UoMCwgaW5kZXgpOwogICAgICAgIHRoaXMuI3RleHQgPSB0aGlzLiN0ZXh0LnNsaWNlKGVuZCk7CiAgICAgICAgdGhpcy4jZnJhbWVCeXRlcyArPSBuZXcgVGV4dEVuY29kZXIoKS5lbmNvZGUobGluZSkubGVuZ3RoICsgZW5kIC0gaW5kZXg7CiAgICAgICAgaWYgKHRoaXMuI2ZyYW1lQnl0ZXMgPiB0aGlzLmxpbWl0KSB0aHJvdyBmYXVsdCgiVE9PX0xBUkdFIik7CiAgICAgICAgaWYgKCFsaW5lKSB7CiAgICAgICAgICBpZiAodGhpcy4jbmV4dElkICE9PSB2b2lkIDApIHRoaXMuY3Vyc29yID0gdGhpcy4jbmV4dElkOwogICAgICAgICAgaWYgKHRoaXMuI2RhdGEubGVuZ3RoKSBldmVudHMucHVzaCh7IHR5cGU6IHRoaXMuI3R5cGUgfHwgIm1lc3NhZ2UiLCBkYXRhOiB0aGlzLiNkYXRhLmpvaW4oIlxuIiksIGxhc3RFdmVudElkOiB0aGlzLmN1cnNvciB9KTsKICAgICAgICAgIHRoaXMuI2RhdGEgPSBbXTsKICAgICAgICAgIHRoaXMuI3R5cGUgPSAiIjsKICAgICAgICAgIHRoaXMuI25leHRJZCA9IHZvaWQgMDsKICAgICAgICAgIHRoaXMuI2ZyYW1lQnl0ZXMgPSAwOwogICAgICAgICAgY29udGludWU7CiAgICAgICAgfQogICAgICAgIGlmIChsaW5lLnN0YXJ0c1dpdGgoIjoiKSkgY29udGludWU7CiAgICAgICAgY29uc3QgY29sb24gPSBsaW5lLmluZGV4T2YoIjoiKSwga2V5ID0gY29sb24gPCAwID8gbGluZSA6IGxpbmUuc2xpY2UoMCwgY29sb24pOwogICAgICAgIGxldCB2YWx1ZSA9IGNvbG9uIDwgMCA/ICIiIDogbGluZS5zbGljZShjb2xvbiArIDEpOwogICAgICAgIGlmICh2YWx1ZS5zdGFydHNXaXRoKCIgIikpIHZhbHVlID0gdmFsdWUuc2xpY2UoMSk7CiAgICAgICAgaWYgKGtleSA9PT0gImRhdGEiKSB0aGlzLiNkYXRhLnB1c2godmFsdWUpOwogICAgICAgIGVsc2UgaWYgKGtleSA9PT0gImV2ZW50IikgdGhpcy4jdHlwZSA9IHZhbHVlOwogICAgICAgIGVsc2UgaWYgKGtleSA9PT0gImlkIiAmJiAhdmFsdWUuaW5jbHVkZXMoIlwwIikpIHRoaXMuI25leHRJZCA9IHZhbHVlOwogICAgICAgIGVsc2UgaWYgKGtleSA9PT0gInJldHJ5IiAmJiAvXlxkKyQvLnRlc3QodmFsdWUpICYmIE51bWJlci5pc1NhZmVJbnRlZ2VyKCt2YWx1ZSkpIHRoaXMucmV0cnkgPSArdmFsdWU7CiAgICAgIH0KICAgICAgaWYgKHRoaXMuI2ZyYW1lQnl0ZXMgKyBuZXcgVGV4dEVuY29kZXIoKS5lbmNvZGUodGhpcy4jdGV4dCkubGVuZ3RoID4gdGhpcy5saW1pdCkgdGhyb3cgZmF1bHQoIlRPT19MQVJHRSIpOwogICAgICBpZiAoZW9mKSB7CiAgICAgICAgdGhpcy4jdGV4dCA9ICIiOwogICAgICAgIHRoaXMuI2RhdGEgPSBbXTsKICAgICAgICB0aGlzLiNuZXh0SWQgPSB2b2lkIDA7CiAgICAgICAgdGhpcy4jZnJhbWVCeXRlcyA9IDA7CiAgICAgIH0KICAgICAgcmV0dXJuIGV2ZW50czsKICAgIH0KICB9OwogIGFzeW5jIGZ1bmN0aW9uIGNvbm5lY3RXb3Jrc3BhY2UoaW52b2tlLCByb3V0ZVBvbGljeSA9IHJlbmRlcmVyQ2FwYWJpbGl0eS5yb3V0ZVBvbGljaWVzWzBdKSB7CiAgICBpZiAodHlwZW9mIGludm9rZSAhPT0gImZ1bmN0aW9uIikgdGhyb3cgZmF1bHQoIlVQR1JBREVfUkVRVUlSRUQiKTsKICAgIGxldCBzZXF1ZW5jZSA9IDAsIGFjdGl2ZSA9IHRydWUsIGNvbnRleHQ7CiAgICBjb25zdCBwZW5kaW5nID0gLyogQF9fUFVSRV9fICovIG5ldyBNYXAoKTsKICAgIGNvbnN0IGhlbGxvID0gYXdhaXQgaW52b2tlKHsgdjogMSwgaWQ6ICJoZWxsbyIsIG9wOiAiaGVsbG8iLCBhcmdzOiB7IHJlbmRlcmVyUHJvdG9jb2w6IDEsIHJvdXRlUG9saWN5IH0gfSk7CiAgICBpZiAoaGVsbG8/LnYgIT09IDEgfHwgaGVsbG8uaWQgIT09ICJoZWxsbyIgfHwgaGVsbG8ub2sgIT09IHRydWUgfHwgaGVsbG8ucmVzdWx0Py5wcm90b2NvbCAhPT0gMSB8fCBoZWxsby5yZXN1bHQucm91dGVQb2xpY3kgIT09IHJvdXRlUG9saWN5IHx8ICFvcGFxdWUoaGVsbG8uY29udGV4dCkgfHwgaGVsbG8ucmVzdWx0LnNlc3Npb24/LmtpbmQgIT09ICJzZXNzaW9uIiB8fCBoZWxsby5yZXN1bHQuc2Vzc2lvbi5pZCAhPT0gaGVsbG8uY29udGV4dCB8fCAhQXJyYXkuaXNBcnJheShoZWxsby5yZXN1bHQub3BlcmF0aW9ucykpIHRocm93IGZhdWx0KCJVUEdSQURFX1JFUVVJUkVEIik7CiAgICBjb25zdCBsaXN0ZWQgPSBoZWxsby5yZXN1bHQub3BlcmF0aW9uczsKICAgIGlmIChsaXN0ZWQubGVuZ3RoID4gNjQgfHwgbGlzdGVkLnNvbWUoKG9wKSA9PiB0eXBlb2Ygb3AgIT09ICJzdHJpbmciIHx8ICEvXlthLXouXXsxLDMyfSQvLnRlc3Qob3ApKSB8fCBuZXcgU2V0KGxpc3RlZCkuc2l6ZSAhPT0gbGlzdGVkLmxlbmd0aCB8fCAhbGlzdGVkLmluY2x1ZGVzKCJyZXF1ZXN0IikgfHwgIWxpc3RlZC5pbmNsdWRlcygiY2FuY2VsIikpIHRocm93IGZhdWx0KCJVUEdSQURFX1JFUVVJUkVEIik7CiAgICBpZiAoIW9iamVjdChoZWxsby5yZXN1bHQubGltaXRzKSB8fCBPYmplY3QuZW50cmllcyhMSU1JVF9DQVBTKS5zb21lKChba2V5LCBtYXhdKSA9PiAhY2FwKGhlbGxvLnJlc3VsdC5saW1pdHNba2V5XSwgbWF4KSkpIHRocm93IGZhdWx0KCJVUEdSQURFX1JFUVVJUkVEIik7CiAgICBjb250ZXh0ID0gaGVsbG8uY29udGV4dDsKICAgIGNvbnN0IG9wZXJhdGlvbnMgPSBuZXcgU2V0KGxpc3RlZCksIGxpbWl0cyA9IE9iamVjdC5mcmVlemUoeyAuLi5oZWxsby5yZXN1bHQubGltaXRzIH0pOwogICAgZnVuY3Rpb24gc2VuZENhbmNlbChyZXF1ZXN0SWQpIHsKICAgICAgdHJ5IHsKICAgICAgICBQcm9taXNlLnJlc29sdmUoaW52b2tlKHsgdjogMSwgaWQ6ICJjYW5jZWwiICsgKytzZXF1ZW5jZSwgY29udGV4dCwgb3A6ICJjYW5jZWwiLCBhcmdzOiB7IHJlcXVlc3RJZCB9IH0pKS5jYXRjaCgoKSA9PiB7CiAgICAgICAgfSk7CiAgICAgIH0gY2F0Y2ggewogICAgICB9CiAgICB9CiAgICBmdW5jdGlvbiBmcmVlemUoKSB7CiAgICAgIGFjdGl2ZSA9IGZhbHNlOwogICAgICBmb3IgKGNvbnN0IGludGVycnVwdCBvZiBwZW5kaW5nLnZhbHVlcygpKSBpbnRlcnJ1cHQoIlNFU1NJT05fRU5ERUQiKTsKICAgIH0KICAgIGFzeW5jIGZ1bmN0aW9uIGNhbGwob3AsIGFyZ3MgPSB7fSwgc2lnbmFsKSB7CiAgICAgIGlmICghYWN0aXZlKSB0aHJvdyBmYXVsdCgiU0VTU0lPTl9FTkRFRCIpOwogICAgICBpZiAoIW9wZXJhdGlvbnMuaGFzKG9wKSkgdGhyb3cgZmF1bHQoIlVOU1VQUE9SVEVEX09QRVJBVElPTiIpOwogICAgICBpZiAoc2lnbmFsPy5hYm9ydGVkKSB0aHJvdyBmYXVsdCgiQ0FOQ0VMTEVEIik7CiAgICAgIGNvbnN0IGlkID0gInIiICsgKytzZXF1ZW5jZTsKICAgICAgbGV0IHJlamVjdExvY2FsLCBjYW5jZWxTZW50ID0gZmFsc2U7CiAgICAgIGNvbnN0IGludGVycnVwdGVkID0gbmV3IFByb21pc2UoKF8sIHJlamVjdCkgPT4gewogICAgICAgIHJlamVjdExvY2FsID0gcmVqZWN0OwogICAgICB9KTsKICAgICAgY29uc3QgaW50ZXJydXB0ID0gKGNvZGUpID0+IHsKICAgICAgICBpZiAoIWNhbmNlbFNlbnQpIHsKICAgICAgICAgIGNhbmNlbFNlbnQgPSB0cnVlOwogICAgICAgICAgcmVqZWN0TG9jYWwoZmF1bHQoY29kZSkpOwogICAgICAgICAgc2VuZENhbmNlbChpZCk7CiAgICAgICAgfQogICAgICB9OwogICAgICBwZW5kaW5nLnNldChpZCwgaW50ZXJydXB0KTsKICAgICAgY29uc3QgYWJvcnQgPSAoKSA9PiBpbnRlcnJ1cHQoIkNBTkNFTExFRCIpOwogICAgICBzaWduYWw/LmFkZEV2ZW50TGlzdGVuZXIoImFib3J0IiwgYWJvcnQsIHsgb25jZTogdHJ1ZSB9KTsKICAgICAgY29uc3QgdGltZW91dCA9IHNldFRpbWVvdXQoKCkgPT4gaW50ZXJydXB0KCJORVRXT1JLX0ZBSUxVUkUiKSwgbGltaXRzLnJlcXVlc3RUaW1lb3V0TXMpOwogICAgICB0cnkgewogICAgICAgIGNvbnN0IG9yaWdpbmFsID0gUHJvbWlzZS5yZXNvbHZlKCkudGhlbigoKSA9PiB7CiAgICAgICAgICBpZiAoIWFjdGl2ZSkgdGhyb3cgZmF1bHQoIlNFU1NJT05fRU5ERUQiKTsKICAgICAgICAgIGlmIChzaWduYWw/LmFib3J0ZWQpIHRocm93IGZhdWx0KCJDQU5DRUxMRUQiKTsKICAgICAgICAgIHJldHVybiBpbnZva2UoeyB2OiAxLCBpZCwgY29udGV4dCwgb3AsIGFyZ3MgfSk7CiAgICAgICAgfSk7CiAgICAgICAgY29uc3QgciA9IGF3YWl0IFByb21pc2UucmFjZShbb3JpZ2luYWwsIGludGVycnVwdGVkXSk7CiAgICAgICAgaWYgKCFhY3RpdmUpIHRocm93IGZhdWx0KCJTRVNTSU9OX0VOREVEIik7CiAgICAgICAgaWYgKHNpZ25hbD8uYWJvcnRlZCkgdGhyb3cgZmF1bHQoIkNBTkNFTExFRCIpOwogICAgICAgIGlmICghciB8fCByLmlkICE9PSBpZCB8fCByLnYgIT09IDEpIHRocm93IGZhdWx0KCJJTlZBTElEX1JFU1BPTlNFIik7CiAgICAgICAgaWYgKCFyLm9rKSB7CiAgICAgICAgICBpZiAoci5lcnJvcj8uY29kZSA9PT0gIlNFU1NJT05fRU5ERUQiIHx8IHIuZXJyb3I/LmNvZGUgPT09ICJTVEFMRV9DT05URVhUIikgZnJlZXplKCk7CiAgICAgICAgICBjb25zdCBlcnJvciA9IGZhdWx0KHR5cGVvZiByLmVycm9yPy5jb2RlID09PSAic3RyaW5nIiAmJiAvXltBLVpfXXsxLDY0fSQvLnRlc3Qoci5lcnJvci5jb2RlKSA/IHIuZXJyb3IuY29kZSA6ICJJTlZBTElEX1JFU1BPTlNFIik7CiAgICAgICAgICBpZiAoTnVtYmVyLmlzSW50ZWdlcihyLmVycm9yPy5odHRwU3RhdHVzKSAmJiByLmVycm9yLmh0dHBTdGF0dXMgPj0gNDAwICYmIHIuZXJyb3IuaHR0cFN0YXR1cyA8PSA1OTkpIGVycm9yLmh0dHBTdGF0dXMgPSByLmVycm9yLmh0dHBTdGF0dXM7CiAgICAgICAgICB0aHJvdyBlcnJvcjsKICAgICAgICB9CiAgICAgICAgaWYgKHIub2sgIT09IHRydWUpIHRocm93IGZhdWx0KCJJTlZBTElEX1JFU1BPTlNFIik7CiAgICAgICAgaWYgKHIuY29udGV4dCAhPT0gY29udGV4dCkgewogICAgICAgICAgZnJlZXplKCk7CiAgICAgICAgICB0aHJvdyBmYXVsdCgiU1RBTEVfQ09OVEVYVCIpOwogICAgICAgIH0KICAgICAgICBpZiAoIW9iamVjdChyLnJlc3VsdCkpIHRocm93IGZhdWx0KCJJTlZBTElEX1JFU1BPTlNFIik7CiAgICAgICAgcmV0dXJuIHIucmVzdWx0OwogICAgICB9IGZpbmFsbHkgewogICAgICAgIGNsZWFyVGltZW91dCh0aW1lb3V0KTsKICAgICAgICBwZW5kaW5nLmRlbGV0ZShpZCk7CiAgICAgICAgc2lnbmFsPy5yZW1vdmVFdmVudExpc3RlbmVyKCJhYm9ydCIsIGFib3J0KTsKICAgICAgfQogICAgfQogICAgZnVuY3Rpb24gcmVzcG9uc2UocikgewogICAgICBpZiAoIU51bWJlci5pc0ludGVnZXIoci5zdGF0dXMpIHx8IHIuc3RhdHVzIDwgMjAwIHx8IHIuc3RhdHVzID4gNTk5KSB0aHJvdyBmYXVsdCgiSU5WQUxJRF9SRVNQT05TRSIpOwogICAgICBjb25zdCBieXRlcyA9IGRlY29kZShyLmJvZHlCYXNlNjQsIGxpbWl0cy5yZXNwb25zZUJ5dGVzKTsKICAgICAgY29uc3Qgbm9Cb2R5ID0gWzIwNCwgMjA1LCAzMDRdLmluY2x1ZGVzKHIuc3RhdHVzKTsKICAgICAgaWYgKG5vQm9keSAmJiBieXRlcy5sZW5ndGgpIHRocm93IGZhdWx0KCJJTlZBTElEX1JFU1BPTlNFIik7CiAgICAgIHJldHVybiBuZXcgUmVzcG9uc2Uobm9Cb2R5ID8gbnVsbCA6IGJ5dGVzLCB7IHN0YXR1czogci5zdGF0dXMsIGhlYWRlcnM6IHIuaGVhZGVycyB9KTsKICAgIH0KICAgIGZ1bmN0aW9uIHN1cHByZXNzKG9wLCBhcmdzKSB7CiAgICAgIHZvaWQgY2FsbChvcCwgYXJncykuY2F0Y2goKCkgPT4gewogICAgICB9KTsKICAgIH0KICAgIGZ1bmN0aW9uIGN1cnNvclZhbHVlKHZhbHVlKSB7CiAgICAgIGlmICh0eXBlb2YgdmFsdWUgIT09ICJzdHJpbmciIHx8IHZhbHVlICE9PSAiIiAmJiAhL15bQS1aYS16MC05Ol8tXXsxLDEyOH0kLy50ZXN0KHZhbHVlKSkgdGhyb3cgZmF1bHQoIklOVkFMSURfUkVRVUVTVCIpOwogICAgICByZXR1cm4gdmFsdWU7CiAgICB9CiAgICBmdW5jdGlvbiB2YWxpZFJlYWQocCwgZXhwZWN0ZWQpIHsKICAgICAgaWYgKCFOdW1iZXIuaXNTYWZlSW50ZWdlcihwLnNlcXVlbmNlKSB8fCBwLnNlcXVlbmNlICE9PSBleHBlY3RlZCB8fCB0eXBlb2YgcC5lb2YgIT09ICJib29sZWFuIikgdGhyb3cgZmF1bHQoIklOVkFMSURfUkVTUE9OU0UiKTsKICAgICAgcmV0dXJuIGRlY29kZShwLmJ5dGVzQmFzZTY0LCBsaW1pdHMuY2h1bmtCeXRlcyk7CiAgICB9CiAgICByZXR1cm4gewogICAgICBjYXBhYmlsaXR5OiB7IC4uLnJlbmRlcmVyQ2FwYWJpbGl0eSwgcm91dGVQb2xpY3ksIG9wZXJhdGlvbnM6IFsuLi5vcGVyYXRpb25zXSB9LAogICAgICBzZXNzaW9uOiBoZWxsby5yZXN1bHQuc2Vzc2lvbiwKICAgICAgbGltaXRzLAogICAgICBhc3luYyBmZXRjaCh0YXJnZXQsIGluaXQgPSB7fSkgewogICAgICAgIGlmICh0eXBlb2YgdGFyZ2V0ICE9PSAic3RyaW5nIiB8fCAhdGFyZ2V0LnN0YXJ0c1dpdGgoIi9hcGkvIikpIHRocm93IGZhdWx0KCJGT1JCSURERU5fUk9VVEUiKTsKICAgICAgICBjb25zdCBtZXRob2QgPSAoaW5pdC5tZXRob2QgfHwgIkdFVCIpLnRvVXBwZXJDYXNlKCksIGhlYWRlcnMgPSBPYmplY3QuZnJvbUVudHJpZXMobmV3IEhlYWRlcnMoaW5pdC5oZWFkZXJzKSk7CiAgICAgICAgbGV0IGJvZHk7CiAgICAgICAgaWYgKGluaXQuYm9keSAhPT0gdm9pZCAwICYmIGluaXQuYm9keSAhPT0gbnVsbCkgewogICAgICAgICAgaWYgKHR5cGVvZiBpbml0LmJvZHkgIT09ICJzdHJpbmciKSB0aHJvdyBmYXVsdCgiVU5TVVBQT1JURURfTUVESUFfVFlQRSIpOwogICAgICAgICAgYm9keSA9IG5ldyBUZXh0RW5jb2RlcigpLmVuY29kZShpbml0LmJvZHkpOwogICAgICAgIH0KICAgICAgICBpZiAobWV0aG9kID09PSAiUE9TVCIpIHsKICAgICAgICAgIGhlYWRlcnNbImNvbnRlbnQtdHlwZSJdIHx8PSAiYXBwbGljYXRpb24vanNvbiI7CiAgICAgICAgICBib2R5ID8/PSBuZXcgVGV4dEVuY29kZXIoKS5lbmNvZGUoInt9Iik7CiAgICAgICAgfQogICAgICAgIGlmIChib2R5ICYmIGJvZHkubGVuZ3RoID4gbGltaXRzLnJlcXVlc3RCeXRlcykgdGhyb3cgZmF1bHQoIlRPT19MQVJHRSIpOwogICAgICAgIGNvbnN0IHIgPSBhd2FpdCBjYWxsKCJyZXF1ZXN0IiwgeyBtZXRob2QsIHBhdGg6IHRhcmdldCwgaGVhZGVycywgLi4uYm9keSA/IHsgYm9keUJhc2U2NDogZW5jb2RlKGJvZHkpIH0gOiB7fSB9LCBpbml0LnNpZ25hbCk7CiAgICAgICAgcmV0dXJuIHJlc3BvbnNlKHIpOwogICAgICB9LAogICAgICBhc3luYyBldmVudHMobGFzdEV2ZW50SWQgPSAiIikgewogICAgICAgIGN1cnNvclZhbHVlKGxhc3RFdmVudElkKTsKICAgICAgICBjb25zdCByID0gYXdhaXQgY2FsbCgiZXZlbnRzLm9wZW4iLCB7IHBhdGg6ICIvYXBpL2V2ZW50cz9zY3JlZW5zPW9mZiZmcmFtZXM9dGhyZWFkJndpbmRvdz0xIiwgLi4ubGFzdEV2ZW50SWQgPyB7IGxhc3RFdmVudElkIH0gOiB7fSB9KTsKICAgICAgICBpZiAoIW9wYXF1ZShyLnN0cmVhbSkgfHwgci5jb250ZW50VHlwZSAhPT0gInRleHQvZXZlbnQtc3RyZWFtIikgdGhyb3cgZmF1bHQoIklOVkFMSURfUkVTUE9OU0UiKTsKICAgICAgICBjb25zdCBkZWNvZGVyID0gbmV3IFNzZURlY29kZXIobGltaXRzLnNzZUZyYW1lQnl0ZXMsIGxhc3RFdmVudElkKTsKICAgICAgICBsZXQgY2xvc2VkID0gZmFsc2UsIHJlYWRpbmcgPSBmYWxzZSwgbmV4dFNlcXVlbmNlID0gMDsKICAgICAgICByZXR1cm4gewogICAgICAgICAgZ2V0IGN1cnNvcigpIHsKICAgICAgICAgICAgcmV0dXJuIGRlY29kZXIuY3Vyc29yOwogICAgICAgICAgfSwKICAgICAgICAgIGFzeW5jIHJlYWQod2FpdE1zID0gMWUzKSB7CiAgICAgICAgICAgIGlmIChjbG9zZWQpIHRocm93IGZhdWx0KCJDQU5DRUxMRUQiKTsKICAgICAgICAgICAgaWYgKHJlYWRpbmcpIHRocm93IGZhdWx0KCJCVVNZIik7CiAgICAgICAgICAgIGlmICghTnVtYmVyLmlzSW50ZWdlcih3YWl0TXMpIHx8IHdhaXRNcyA8IDAgfHwgd2FpdE1zID4gMTVlMykgdGhyb3cgZmF1bHQoIklOVkFMSURfUkVRVUVTVCIpOwogICAgICAgICAgICByZWFkaW5nID0gdHJ1ZTsKICAgICAgICAgICAgdHJ5IHsKICAgICAgICAgICAgICBjb25zdCBwID0gYXdhaXQgY2FsbCgiZXZlbnRzLnJlYWQiLCB7IHN0cmVhbTogci5zdHJlYW0sIG1heEJ5dGVzOiBsaW1pdHMuY2h1bmtCeXRlcywgd2FpdE1zIH0pOwogICAgICAgICAgICAgIGlmIChjbG9zZWQpIHRocm93IGZhdWx0KCJDQU5DRUxMRUQiKTsKICAgICAgICAgICAgICBpZiAocC5zdHJlYW0gIT09IHIuc3RyZWFtIHx8IHR5cGVvZiBwLnRpbWVkT3V0ICE9PSAiYm9vbGVhbiIpIHRocm93IGZhdWx0KCJJTlZBTElEX1JFU1BPTlNFIik7CiAgICAgICAgICAgICAgY29uc3QgYnl0ZXMgPSB2YWxpZFJlYWQocCwgbmV4dFNlcXVlbmNlKTsKICAgICAgICAgICAgICBpZiAocC50aW1lZE91dCAmJiAoYnl0ZXMubGVuZ3RoID4gMCB8fCBwLmVvZikpIHRocm93IGZhdWx0KCJJTlZBTElEX1JFU1BPTlNFIik7CiAgICAgICAgICAgICAgY29uc3QgZXZlbnRzID0gZGVjb2Rlci5wdXNoKGJ5dGVzLCBwLmVvZik7CiAgICAgICAgICAgICAgbmV4dFNlcXVlbmNlKys7CiAgICAgICAgICAgICAgcmV0dXJuIHsgZXZlbnRzLCBlb2Y6IHAuZW9mLCB0aW1lZE91dDogcC50aW1lZE91dCB9OwogICAgICAgICAgICB9IGNhdGNoIChlKSB7CiAgICAgICAgICAgICAgY2xvc2VkID0gdHJ1ZTsKICAgICAgICAgICAgICBzdXBwcmVzcygiZXZlbnRzLmNsb3NlIiwgeyBzdHJlYW06IHIuc3RyZWFtIH0pOwogICAgICAgICAgICAgIHRocm93IGU7CiAgICAgICAgICAgIH0gZmluYWxseSB7CiAgICAgICAgICAgICAgcmVhZGluZyA9IGZhbHNlOwogICAgICAgICAgICB9CiAgICAgICAgICB9LAogICAgICAgICAgYXN5bmMgY2xvc2UoKSB7CiAgICAgICAgICAgIGlmICghY2xvc2VkKSB7CiAgICAgICAgICAgICAgY2xvc2VkID0gdHJ1ZTsKICAgICAgICAgICAgICBhd2FpdCBjYWxsKCJldmVudHMuY2xvc2UiLCB7IHN0cmVhbTogci5zdHJlYW0gfSk7CiAgICAgICAgICAgIH0KICAgICAgICAgIH0KICAgICAgICB9OwogICAgICB9LAogICAgICBhc3luYyB1cGxvYWQocGF0aCwgY29udGVudFR5cGUsIGJ5dGVzLCBzaWduYWwpIHsKICAgICAgICBpZiAoIShieXRlcyBpbnN0YW5jZW9mIFVpbnQ4QXJyYXkpIHx8IGJ5dGVzLmxlbmd0aCA+IGxpbWl0cy5maWxlQnl0ZXMpIHRocm93IGZhdWx0KCJUT09fTEFSR0UiKTsKICAgICAgICBjb25zdCByID0gYXdhaXQgY2FsbCgidXBsb2FkLm9wZW4iLCB7IHBhdGgsIGNvbnRlbnRUeXBlLCBieXRlQ291bnQ6IGJ5dGVzLmxlbmd0aCB9LCBzaWduYWwpOwogICAgICAgIGxldCBmaW5pc2hlZCA9IGZhbHNlOwogICAgICAgIGlmICghb3BhcXVlKHIudHJhbnNmZXIpKSB0aHJvdyBmYXVsdCgiSU5WQUxJRF9SRVNQT05TRSIpOwogICAgICAgIHRyeSB7CiAgICAgICAgICBsZXQgc2VxID0gMDsKICAgICAgICAgIGZvciAobGV0IHBvcyA9IDA7IHBvcyA8IGJ5dGVzLmxlbmd0aDsgcG9zICs9IGxpbWl0cy5jaHVua0J5dGVzKSB7CiAgICAgICAgICAgIGNvbnN0IGVuZCA9IE1hdGgubWluKHBvcyArIGxpbWl0cy5jaHVua0J5dGVzLCBieXRlcy5sZW5ndGgpOwogICAgICAgICAgICBjb25zdCBhY2sgPSBhd2FpdCBjYWxsKCJ1cGxvYWQud3JpdGUiLCB7IHRyYW5zZmVyOiByLnRyYW5zZmVyLCBzZXF1ZW5jZTogc2VxLCBieXRlc0Jhc2U2NDogZW5jb2RlKGJ5dGVzLnN1YmFycmF5KHBvcywgZW5kKSkgfSwgc2lnbmFsKTsKICAgICAgICAgICAgaWYgKGFjay5uZXh0U2VxdWVuY2UgIT09IHNlcSArIDEgfHwgYWNrLmFjY2VwdGVkQnl0ZXMgIT09IGVuZCkgdGhyb3cgZmF1bHQoIklOVkFMSURfUkVTUE9OU0UiKTsKICAgICAgICAgICAgc2VxKys7CiAgICAgICAgICB9CiAgICAgICAgICBjb25zdCBvdXQgPSBhd2FpdCBjYWxsKCJ1cGxvYWQuZmluaXNoIiwgeyB0cmFuc2Zlcjogci50cmFuc2ZlciB9LCBzaWduYWwpOwogICAgICAgICAgY29uc3QgcmVzID0gcmVzcG9uc2UoeyAuLi5vdXQsIGhlYWRlcnM6IHsgImNvbnRlbnQtdHlwZSI6ICJhcHBsaWNhdGlvbi9qc29uIiB9IH0pOwogICAgICAgICAgZmluaXNoZWQgPSB0cnVlOwogICAgICAgICAgcmV0dXJuIHJlczsKICAgICAgICB9IGZpbmFsbHkgewogICAgICAgICAgaWYgKCFmaW5pc2hlZCkgYXdhaXQgY2FsbCgidHJhbnNmZXIuY2FuY2VsIiwgeyB0cmFuc2Zlcjogci50cmFuc2ZlciB9KS5jYXRjaCgoKSA9PiB7CiAgICAgICAgICB9KTsKICAgICAgICB9CiAgICAgIH0sCiAgICAgIGFzeW5jIGRvd25sb2FkKGFyZ3MsIHNpZ25hbCkgewogICAgICAgIGNvbnN0IHIgPSBhd2FpdCBjYWxsKCJkb3dubG9hZC5vcGVuIiwgYXJncywgc2lnbmFsKTsKICAgICAgICBpZiAoIW9wYXF1ZShyLnRyYW5zZmVyKSkgdGhyb3cgZmF1bHQoIklOVkFMSURfUkVTUE9OU0UiKTsKICAgICAgICBpZiAodHlwZW9mIHIuZmlsZW5hbWUgIT09ICJzdHJpbmciIHx8ICFyLmZpbGVuYW1lIHx8IG5ldyBUZXh0RW5jb2RlcigpLmVuY29kZShyLmZpbGVuYW1lKS5sZW5ndGggPiAyNTUgfHwgL1tcXC9ceDAwLVx4MWZceDdmLVx4OWZdLy50ZXN0KHIuZmlsZW5hbWUpIHx8IFsiLiIsICIuLiJdLmluY2x1ZGVzKHIuZmlsZW5hbWUpIHx8IHR5cGVvZiByLmNvbnRlbnRUeXBlICE9PSAic3RyaW5nIiB8fCAhci5jb250ZW50VHlwZSB8fCByLmNvbnRlbnRUeXBlLmxlbmd0aCA+IDEyOCB8fCAvW1x4MDAtXHgxZlx4N2ZdLy50ZXN0KHIuY29udGVudFR5cGUpKSB7CiAgICAgICAgICBzdXBwcmVzcygidHJhbnNmZXIuY2FuY2VsIiwgeyB0cmFuc2Zlcjogci50cmFuc2ZlciB9KTsKICAgICAgICAgIHRocm93IGZhdWx0KCJJTlZBTElEX1JFU1BPTlNFIik7CiAgICAgICAgfQogICAgICAgIGlmIChyLmJ5dGVDb3VudCAhPT0gbnVsbCAmJiAoIU51bWJlci5pc1NhZmVJbnRlZ2VyKHIuYnl0ZUNvdW50KSB8fCByLmJ5dGVDb3VudCA8IDAgfHwgci5ieXRlQ291bnQgPiBsaW1pdHMuZmlsZUJ5dGVzKSkgewogICAgICAgICAgc3VwcHJlc3MoInRyYW5zZmVyLmNhbmNlbCIsIHsgdHJhbnNmZXI6IHIudHJhbnNmZXIgfSk7CiAgICAgICAgICB0aHJvdyBmYXVsdCgiSU5WQUxJRF9SRVNQT05TRSIpOwogICAgICAgIH0KICAgICAgICBsZXQgY2xvc2VkID0gZmFsc2UsIHJlYWRpbmcgPSBmYWxzZSwgbmV4dFNlcXVlbmNlID0gMCwgcmVjZWl2ZWRCeXRlcyA9IDA7CiAgICAgICAgY29uc3QgYWJvcnQgPSAoKSA9PiB7CiAgICAgICAgICBjbG9zZWQgPSB0cnVlOwogICAgICAgICAgc3VwcHJlc3MoInRyYW5zZmVyLmNhbmNlbCIsIHsgdHJhbnNmZXI6IHIudHJhbnNmZXIgfSk7CiAgICAgICAgfTsKICAgICAgICBzaWduYWw/LmFkZEV2ZW50TGlzdGVuZXIoImFib3J0IiwgYWJvcnQsIHsgb25jZTogdHJ1ZSB9KTsKICAgICAgICBpZiAoc2lnbmFsPy5hYm9ydGVkKSB7CiAgICAgICAgICBhYm9ydCgpOwogICAgICAgICAgdGhyb3cgZmF1bHQoIkNBTkNFTExFRCIpOwogICAgICAgIH0KICAgICAgICByZXR1cm4gewogICAgICAgICAgLi4uciwKICAgICAgICAgIGFzeW5jIHJlYWQoKSB7CiAgICAgICAgICAgIGlmIChjbG9zZWQpIHRocm93IGZhdWx0KCJDQU5DRUxMRUQiKTsKICAgICAgICAgICAgaWYgKHJlYWRpbmcpIHRocm93IGZhdWx0KCJCVVNZIik7CiAgICAgICAgICAgIHJlYWRpbmcgPSB0cnVlOwogICAgICAgICAgICB0cnkgewogICAgICAgICAgICAgIGNvbnN0IHAgPSBhd2FpdCBjYWxsKCJkb3dubG9hZC5yZWFkIiwgeyB0cmFuc2Zlcjogci50cmFuc2ZlciwgbWF4Qnl0ZXM6IGxpbWl0cy5jaHVua0J5dGVzIH0sIHNpZ25hbCk7CiAgICAgICAgICAgICAgaWYgKGNsb3NlZCkgdGhyb3cgZmF1bHQoIkNBTkNFTExFRCIpOwogICAgICAgICAgICAgIGNvbnN0IGJ5dGVzID0gdmFsaWRSZWFkKHAsIG5leHRTZXF1ZW5jZSksIHRvdGFsID0gcmVjZWl2ZWRCeXRlcyArIGJ5dGVzLmxlbmd0aDsKICAgICAgICAgICAgICBpZiAodG90YWwgPiBsaW1pdHMuZmlsZUJ5dGVzKSB0aHJvdyBmYXVsdCgiVE9PX0xBUkdFIik7CiAgICAgICAgICAgICAgaWYgKHIuYnl0ZUNvdW50ICE9PSBudWxsICYmICh0b3RhbCA+IHIuYnl0ZUNvdW50IHx8IHAuZW9mICYmIHRvdGFsICE9PSByLmJ5dGVDb3VudCkpIHRocm93IGZhdWx0KCJJTlZBTElEX1JFU1BPTlNFIik7CiAgICAgICAgICAgICAgcmVjZWl2ZWRCeXRlcyA9IHRvdGFsOwogICAgICAgICAgICAgIG5leHRTZXF1ZW5jZSsrOwogICAgICAgICAgICAgIHJldHVybiB7IC4uLnAsIGJ5dGVzIH07CiAgICAgICAgICAgIH0gY2F0Y2ggKGUpIHsKICAgICAgICAgICAgICBjbG9zZWQgPSB0cnVlOwogICAgICAgICAgICAgIHNpZ25hbD8ucmVtb3ZlRXZlbnRMaXN0ZW5lcigiYWJvcnQiLCBhYm9ydCk7CiAgICAgICAgICAgICAgc3VwcHJlc3MoInRyYW5zZmVyLmNhbmNlbCIsIHsgdHJhbnNmZXI6IHIudHJhbnNmZXIgfSk7CiAgICAgICAgICAgICAgdGhyb3cgZTsKICAgICAgICAgICAgfSBmaW5hbGx5IHsKICAgICAgICAgICAgICByZWFkaW5nID0gZmFsc2U7CiAgICAgICAgICAgIH0KICAgICAgICAgIH0sCiAgICAgICAgICBhc3luYyBjbG9zZSgpIHsKICAgICAgICAgICAgc2lnbmFsPy5yZW1vdmVFdmVudExpc3RlbmVyKCJhYm9ydCIsIGFib3J0KTsKICAgICAgICAgICAgaWYgKCFjbG9zZWQpIHsKICAgICAgICAgICAgICBjbG9zZWQgPSB0cnVlOwogICAgICAgICAgICAgIGF3YWl0IGNhbGwoInRyYW5zZmVyLmNhbmNlbCIsIHsgdHJhbnNmZXI6IHIudHJhbnNmZXIgfSk7CiAgICAgICAgICAgIH0KICAgICAgICAgIH0KICAgICAgICB9OwogICAgICB9LAogICAgICBhc3luYyBsb2dvdXQoKSB7CiAgICAgICAgdHJ5IHsKICAgICAgICAgIHJldHVybiBhd2FpdCBjYWxsKCJsb2dvdXQiKTsKICAgICAgICB9IGZpbmFsbHkgewogICAgICAgICAgZnJlZXplKCk7CiAgICAgICAgfQogICAgICB9LAogICAgICBmcmVlemUKICAgIH07CiAgfQoKICAvLyBmaWxlLWZldGNoLm1qcwogIHZhciBmYXVsdDIgPSAoY29kZSkgPT4gT2JqZWN0LmFzc2lnbihuZXcgRXJyb3IoY29kZSksIHsgY29kZSB9KTsKICBhc3luYyBmdW5jdGlvbiBib3VuZGVkQm9keShib2R5LCBsaW1pdCwgc2lnbmFsKSB7CiAgICBpZiAoc2lnbmFsPy5hYm9ydGVkKSB0aHJvdyBmYXVsdDIoIkNBTkNFTExFRCIpOwogICAgaWYgKGJvZHkgaW5zdGFuY2VvZiBCbG9iKSB7CiAgICAgIGlmIChib2R5LnNpemUgPiBsaW1pdCkgdGhyb3cgZmF1bHQyKCJUT09fTEFSR0UiKTsKICAgICAgYm9keSA9IGJvZHkuc3RyZWFtKCk7CiAgICB9CiAgICBpZiAoYm9keSBpbnN0YW5jZW9mIFJlYWRhYmxlU3RyZWFtKSB7CiAgICAgIGNvbnN0IHJlYWRlciA9IGJvZHkuZ2V0UmVhZGVyKCksIHBhcnRzID0gW107CiAgICAgIGxldCBsZW5ndGggPSAwOwogICAgICBjb25zdCBhYm9ydCA9ICgpID0+IHZvaWQgcmVhZGVyLmNhbmNlbCgpLmNhdGNoKCgpID0+IHsKICAgICAgfSk7CiAgICAgIHNpZ25hbD8uYWRkRXZlbnRMaXN0ZW5lcigiYWJvcnQiLCBhYm9ydCwgeyBvbmNlOiB0cnVlIH0pOwogICAgICB0cnkgewogICAgICAgIHdoaWxlICh0cnVlKSB7CiAgICAgICAgICBpZiAoc2lnbmFsPy5hYm9ydGVkKSB0aHJvdyBmYXVsdDIoIkNBTkNFTExFRCIpOwogICAgICAgICAgY29uc3QgcGFydCA9IGF3YWl0IHJlYWRlci5yZWFkKCk7CiAgICAgICAgICBpZiAoc2lnbmFsPy5hYm9ydGVkKSB0aHJvdyBmYXVsdDIoIkNBTkNFTExFRCIpOwogICAgICAgICAgaWYgKHBhcnQuZG9uZSkgYnJlYWs7CiAgICAgICAgICBpZiAoIShwYXJ0LnZhbHVlIGluc3RhbmNlb2YgVWludDhBcnJheSkpIHRocm93IGZhdWx0MigiSU5WQUxJRF9SRVFVRVNUIik7CiAgICAgICAgICBsZW5ndGggKz0gcGFydC52YWx1ZS5ieXRlTGVuZ3RoOwogICAgICAgICAgaWYgKGxlbmd0aCA+IGxpbWl0KSB0aHJvdyBmYXVsdDIoIlRPT19MQVJHRSIpOwogICAgICAgICAgcGFydHMucHVzaChwYXJ0LnZhbHVlKTsKICAgICAgICB9CiAgICAgIH0gZmluYWxseSB7CiAgICAgICAgc2lnbmFsPy5yZW1vdmVFdmVudExpc3RlbmVyKCJhYm9ydCIsIGFib3J0KTsKICAgICAgICBhd2FpdCByZWFkZXIuY2FuY2VsKCkuY2F0Y2goKCkgPT4gewogICAgICAgIH0pOwogICAgICB9CiAgICAgIGNvbnN0IGJ5dGVzMiA9IG5ldyBVaW50OEFycmF5KGxlbmd0aCk7CiAgICAgIGxldCBvZmZzZXQgPSAwOwogICAgICBmb3IgKGNvbnN0IHBhcnQgb2YgcGFydHMpIHsKICAgICAgICBieXRlczIuc2V0KHBhcnQsIG9mZnNldCk7CiAgICAgICAgb2Zmc2V0ICs9IHBhcnQubGVuZ3RoOwogICAgICB9CiAgICAgIHJldHVybiBieXRlczI7CiAgICB9CiAgICBjb25zdCBieXRlcyA9IHR5cGVvZiBib2R5ID09PSAic3RyaW5nIiA/IG5ldyBUZXh0RW5jb2RlcigpLmVuY29kZShib2R5KSA6IGJvZHkgaW5zdGFuY2VvZiBBcnJheUJ1ZmZlciA/IG5ldyBVaW50OEFycmF5KGJvZHkpIDogQXJyYXlCdWZmZXIuaXNWaWV3KGJvZHkpID8gbmV3IFVpbnQ4QXJyYXkoYm9keS5idWZmZXIsIGJvZHkuYnl0ZU9mZnNldCwgYm9keS5ieXRlTGVuZ3RoKSA6IG51bGw7CiAgICBpZiAoIWJ5dGVzKSB0aHJvdyBmYXVsdDIoIlVOU1VQUE9SVEVEX01FRElBX1RZUEUiKTsKICAgIGlmIChieXRlcy5sZW5ndGggPiBsaW1pdCkgdGhyb3cgZmF1bHQyKCJUT09fTEFSR0UiKTsKICAgIHJldHVybiBieXRlczsKICB9CiAgYXN5bmMgZnVuY3Rpb24gZmlsZUZldGNoKGNsaWVudCwgdXJsLCB7IG1ldGhvZCwgaGVhZGVycywgYm9keSwgc2lnbmFsIH0pIHsKICAgIGNvbnN0IGRvd25sb2FkID0gdXJsLnBhdGhuYW1lLm1hdGNoKC9eXC9hcGlcL3RocmVhZHNcLyhbQS1aYS16MC05Xy1dezEsMTI4fSlcL21lc3NhZ2VzXC8oW0EtWmEtejAtOV8tXXsxLDEyOH0pXC9maWxlJC8pOwogICAgaWYgKHVybC5wYXRobmFtZSAhPT0gIi9hcGkvZmlsZXMiICYmICFkb3dubG9hZCkgcmV0dXJuOwogICAgaWYgKG1ldGhvZCAhPT0gIlBPU1QiIHx8IGRvd25sb2FkICYmIHVybC5zZWFyY2gpIHRocm93IGZhdWx0MigiRk9SQklEREVOX1JPVVRFIik7CiAgICBpZiAoWy4uLmhlYWRlcnMua2V5cygpXS5zb21lKChrKSA9PiAhWyJjb250ZW50LXR5cGUiLCAiYWNjZXB0Il0uaW5jbHVkZXMoaykpKSB0aHJvdyBmYXVsdDIoIklOVkFMSURfUkVRVUVTVCIpOwogICAgaWYgKCFkb3dubG9hZCkgewogICAgICBjb25zdCBieXRlcyA9IGF3YWl0IGJvdW5kZWRCb2R5KGJvZHksIGNsaWVudC5saW1pdHMuZmlsZUJ5dGVzLCBzaWduYWwpOwogICAgICByZXR1cm4gY2xpZW50LnVwbG9hZCh1cmwucGF0aG5hbWUgKyB1cmwuc2VhcmNoLCBoZWFkZXJzLmdldCgiY29udGVudC10eXBlIiksIGJ5dGVzLCBzaWduYWwpOwogICAgfQogICAgaWYgKCEvXmFwcGxpY2F0aW9uXC9qc29uKD86WyBcdF0qO1sgXHRdKmNoYXJzZXRbIFx0XSo9WyBcdF0qdXRmLTgpPyQvaS50ZXN0KGhlYWRlcnMuZ2V0KCJjb250ZW50LXR5cGUiKSA/PyAiIikpIHRocm93IGZhdWx0MigiVU5TVVBQT1JURURfTUVESUFfVFlQRSIpOwogICAgbGV0IGFyZ3M7CiAgICB0cnkgewogICAgICBhcmdzID0gSlNPTi5wYXJzZShuZXcgVGV4dERlY29kZXIoInV0Zi04IiwgeyBmYXRhbDogdHJ1ZSB9KS5kZWNvZGUoYXdhaXQgYm91bmRlZEJvZHkoYm9keSwgY2xpZW50LmxpbWl0cy5yZXF1ZXN0Qnl0ZXMsIHNpZ25hbCkpKTsKICAgIH0gY2F0Y2ggKGUpIHsKICAgICAgaWYgKGUuY29kZSkgdGhyb3cgZTsKICAgICAgdGhyb3cgZmF1bHQyKCJJTlZBTElEX1JFUVVFU1QiKTsKICAgIH0KICAgIGlmICghYXJncyB8fCB0eXBlb2YgYXJncyAhPT0gIm9iamVjdCIgfHwgQXJyYXkuaXNBcnJheShhcmdzKSB8fCB0eXBlb2YgYXJncy5wYXRoICE9PSAic3RyaW5nIikgdGhyb3cgZmF1bHQyKCJJTlZBTElEX1JFUVVFU1QiKTsKICAgIGlmIChPYmplY3Qua2V5cyhhcmdzKS5zb21lKChrKSA9PiBrICE9PSAicGF0aCIpKSB0aHJvdyBmYXVsdDIoIlVOU1VQUE9SVEVEX09QRVJBVElPTiIpOwogICAgbGV0IHRyYW5zZmVyOwogICAgdHJ5IHsKICAgICAgdHJhbnNmZXIgPSBhd2FpdCBjbGllbnQuZG93bmxvYWQoeyB0aHJlYWRJZDogZG93bmxvYWRbMV0sIG1lc3NhZ2VJZDogZG93bmxvYWRbMl0sIHJlZmVyZW5jZTogYXJncy5wYXRoIH0sIHNpZ25hbCk7CiAgICB9IGNhdGNoIChlKSB7CiAgICAgIGlmIChlLmNvZGUgPT09ICJET1dOTE9BRF9SRUZVU0VEIiAmJiBlLmh0dHBTdGF0dXMpIHsKICAgICAgICByZXR1cm4gbmV3IFJlc3BvbnNlKEpTT04uc3RyaW5naWZ5KHsgZXJyb3I6ICJGaWxlIGRvd25sb2FkIHJlZnVzZWQiLCBjb2RlOiBlLmNvZGUgfSksIHsgc3RhdHVzOiBlLmh0dHBTdGF0dXMsIGhlYWRlcnM6IHsgImNvbnRlbnQtdHlwZSI6ICJhcHBsaWNhdGlvbi9qc29uIiB9IH0pOwogICAgICB9CiAgICAgIHRocm93IGU7CiAgICB9CiAgICBjb25zdCBvdXRwdXRIZWFkZXJzID0gbmV3IEhlYWRlcnMoeyAiY29udGVudC10eXBlIjogdHJhbnNmZXIuY29udGVudFR5cGUsICJ4LWNvbnRlbnQtdHlwZS1vcHRpb25zIjogIm5vc25pZmYiLCAiY2FjaGUtY29udHJvbCI6ICJwcml2YXRlLCBuby1zdG9yZSIgfSk7CiAgICBvdXRwdXRIZWFkZXJzLnNldCgiY29udGVudC1kaXNwb3NpdGlvbiIsICJhdHRhY2htZW50OyBmaWxlbmFtZSo9VVRGLTgnJyIgKyBlbmNvZGVVUklDb21wb25lbnQodHJhbnNmZXIuZmlsZW5hbWUpLnJlcGxhY2UoL1shJygpKl0vZywgKGMpID0+ICIlIiArIGMuY2hhckNvZGVBdCgwKS50b1N0cmluZygxNikudG9VcHBlckNhc2UoKSkpOwogICAgaWYgKHRyYW5zZmVyLmJ5dGVDb3VudCAhPT0gbnVsbCkgb3V0cHV0SGVhZGVycy5zZXQoImNvbnRlbnQtbGVuZ3RoIiwgU3RyaW5nKHRyYW5zZmVyLmJ5dGVDb3VudCkpOwogICAgY29uc3Qgc3RyZWFtID0gbmV3IFJlYWRhYmxlU3RyZWFtKHsKICAgICAgYXN5bmMgcHVsbChjb250cm9sbGVyKSB7CiAgICAgICAgdHJ5IHsKICAgICAgICAgIGNvbnN0IHBhcnQgPSBhd2FpdCB0cmFuc2Zlci5yZWFkKCk7CiAgICAgICAgICBpZiAocGFydC5ieXRlcy5sZW5ndGgpIGNvbnRyb2xsZXIuZW5xdWV1ZShwYXJ0LmJ5dGVzKTsKICAgICAgICAgIGlmIChwYXJ0LmVvZikgewogICAgICAgICAgICBjb250cm9sbGVyLmNsb3NlKCk7CiAgICAgICAgICAgIGF3YWl0IHRyYW5zZmVyLmNsb3NlKCk7CiAgICAgICAgICB9CiAgICAgICAgfSBjYXRjaCAoZSkgewogICAgICAgICAgY29udHJvbGxlci5lcnJvcihlKTsKICAgICAgICAgIGF3YWl0IHRyYW5zZmVyLmNsb3NlKCkuY2F0Y2goKCkgPT4gewogICAgICAgICAgfSk7CiAgICAgICAgfQogICAgICB9LAogICAgICBjYW5jZWwoKSB7CiAgICAgICAgcmV0dXJuIHRyYW5zZmVyLmNsb3NlKCk7CiAgICAgIH0KICAgIH0sIHsgaGlnaFdhdGVyTWFyazogMCB9KTsKICAgIHJldHVybiBuZXcgUmVzcG9uc2Uoc3RyZWFtLCB7IHN0YXR1czogMjAwLCBoZWFkZXJzOiBvdXRwdXRIZWFkZXJzIH0pOwogIH0KCiAgLy8gYm9vdHN0cmFwLm1qcwogIHZhciBmYXVsdDMgPSAoY29kZSkgPT4gT2JqZWN0LmFzc2lnbihuZXcgRXJyb3IoY29kZSksIHsgY29kZSB9KTsKICB2YXIganNvbiA9ICh2YWx1ZSkgPT4gbmV3IFJlc3BvbnNlKEpTT04uc3RyaW5naWZ5KHZhbHVlKSwgeyBzdGF0dXM6IDIwMCwgaGVhZGVyczogeyAiY29udGVudC10eXBlIjogImFwcGxpY2F0aW9uL2pzb24iIH0gfSk7CiAgdmFyIGNvbnRyb2xzID0gL1tceDAwLVx4MWZceDdmXS87CiAgdmFyIGVuZGVkID0gKGVycm9yKSA9PiBbIlNFU1NJT05fRU5ERUQiLCAiU1RBTEVfQ09OVEVYVCIsICJFTlZJUk9OTUVOVF9DSEFOR0VEIl0uaW5jbHVkZXMoZXJyb3I/LmNvZGUpOwogIGFzeW5jIGZ1bmN0aW9uIGJvb3RzdHJhcE5hdGl2ZVdvcmtzcGFjZSh7IGludm9rZSwgbG9hZEFwcCwgcmVhbG0gPSBnbG9iYWxUaGlzIH0pIHsKICAgIGlmICh0eXBlb2YgbG9hZEFwcCAhPT0gImZ1bmN0aW9uIiB8fCByZWFsbS5sb2NhdGlvbi5wcm90b2NvbCAhPT0gImh0dHBzOiIpIHRocm93IGZhdWx0MygiVVBHUkFERV9SRVFVSVJFRCIpOwogICAgY29uc3Qgb3JpZ2luID0gcmVhbG0ubG9jYXRpb24ub3JpZ2luOwogICAgbGV0IGFjdGl2ZSA9IHRydWUsIGNsaWVudDsKICAgIGNvbnN0IHN0cmVhbXMgPSAvKiBAX19QVVJFX18gKi8gbmV3IFNldCgpOwogICAgbGV0IHN0cmVhbUJhcnJpZXIgPSBQcm9taXNlLnJlc29sdmUoKTsKICAgIGNvbnN0IGRlbmllZCA9ICgpID0+IHsKICAgICAgdGhyb3cgZmF1bHQzKGFjdGl2ZSA/ICJVTlNVUFBPUlRFRF9PUEVSQVRJT04iIDogIlNFU1NJT05fRU5ERUQiKTsKICAgIH07CiAgICBjb25zdCByZWFkeSA9IGNvbm5lY3RXb3Jrc3BhY2UoaW52b2tlKTsKICAgIHJlYWxtLmZldGNoID0gYXN5bmMgKGlucHV0LCBpbml0ID0ge30pID0+IHsKICAgICAgaWYgKCFhY3RpdmUpIHRocm93IGZhdWx0MygiU0VTU0lPTl9FTkRFRCIpOwogICAgICBhd2FpdCByZWFkeTsKICAgICAgaWYgKCFhY3RpdmUpIHRocm93IGZhdWx0MygiU0VTU0lPTl9FTkRFRCIpOwogICAgICBjb25zdCByZXF1ZXN0ID0gaW5wdXQgaW5zdGFuY2VvZiByZWFsbS5SZXF1ZXN0ID8gaW5wdXQgOiBudWxsOwogICAgICBjb25zdCByYXcgPSByZXF1ZXN0ID8gcmVxdWVzdC51cmwgOiBTdHJpbmcoaW5wdXQpOwogICAgICBpZiAoY29udHJvbHMudGVzdChyYXcpIHx8IHJhdy5pbmNsdWRlcygiXFwiKSkgdGhyb3cgZmF1bHQzKCJGT1JCSURERU5fUk9VVEUiKTsKICAgICAgY29uc3QgcmF3UGF0aCA9IHJhdy5yZXBsYWNlKC9eW2Etel1bYS16MC05Ky4tXSo6XC9cL1teL10qL2ksICIiKS5zcGxpdCgvWz8jXS8sIDEpWzBdOwogICAgICBpZiAocmF3UGF0aC5zcGxpdCgiLyIpLnNvbWUoKHNlZ21lbnQpID0+IC9eKD86XC58JTJlKXsxLDJ9JC9pLnRlc3Qoc2VnbWVudCkpKSB0aHJvdyBmYXVsdDMoIkZPUkJJRERFTl9ST1VURSIpOwogICAgICBjb25zdCB1cmwgPSBuZXcgVVJMKHJhdywgb3JpZ2luKTsKICAgICAgaWYgKHVybC5vcmlnaW4gIT09IG9yaWdpbiB8fCB1cmwudXNlcm5hbWUgfHwgdXJsLnBhc3N3b3JkIHx8IHVybC5oYXNoIHx8ICF1cmwucGF0aG5hbWUuc3RhcnRzV2l0aCgiL2FwaS8iKSkgdGhyb3cgZmF1bHQzKCJGT1JCSURERU5fUk9VVEUiKTsKICAgICAgY29uc3QgbWV0aG9kID0gKGluaXQubWV0aG9kID8/IHJlcXVlc3Q/Lm1ldGhvZCA/PyAiR0VUIikudG9VcHBlckNhc2UoKTsKICAgICAgY29uc3QgaGVhZGVycyA9IG5ldyBIZWFkZXJzKGluaXQuaGVhZGVycyA/PyByZXF1ZXN0Py5oZWFkZXJzKTsKICAgICAgaWYgKGhlYWRlcnMuaGFzKCJhdXRob3JpemF0aW9uIikgfHwgaGVhZGVycy5oYXMoImNvb2tpZSIpKSB0aHJvdyBmYXVsdDMoIklOVkFMSURfUkVRVUVTVCIpOwogICAgICBjb25zdCBiYWNrZ3JvdW5kID0gaGVhZGVycy5nZXQoIngtb21iLWJhY2tncm91bmQiKTsKICAgICAgaWYgKGJhY2tncm91bmQgIT09IG51bGwgJiYgYmFja2dyb3VuZCAhPT0gIjEiKSB0aHJvdyBmYXVsdDMoIklOVkFMSURfUkVRVUVTVCIpOwogICAgICBoZWFkZXJzLmRlbGV0ZSgieC1vbWItYmFja2dyb3VuZCIpOwogICAgICBsZXQgaGVhZGVyQnl0ZXMgPSAwOwogICAgICBmb3IgKGNvbnN0IFtuYW1lLCB2YWx1ZV0gb2YgaGVhZGVycykgewogICAgICAgIGlmICghWyJhY2NlcHQiLCAiY29udGVudC10eXBlIiwgImlmLW1hdGNoIiwgImlmLW5vbmUtbWF0Y2giXS5pbmNsdWRlcyhuYW1lKSB8fCAvW1x4MDAtXHgwOFx4MGEtXHgxZlx4N2ZdLy50ZXN0KHZhbHVlKSkgdGhyb3cgZmF1bHQzKCJJTlZBTElEX1JFUVVFU1QiKTsKICAgICAgICBjb25zdCBieXRlcyA9IG5ldyBUZXh0RW5jb2RlcigpLmVuY29kZSh2YWx1ZSkubGVuZ3RoOwogICAgICAgIGhlYWRlckJ5dGVzICs9IG5hbWUubGVuZ3RoICsgYnl0ZXM7CiAgICAgICAgaWYgKGJ5dGVzID4gMjA0OCB8fCBoZWFkZXJCeXRlcyA+IDQwOTYpIHRocm93IGZhdWx0MygiVE9PX0xBUkdFIik7CiAgICAgIH0KICAgICAgaWYgKG1ldGhvZCA9PT0gIkdFVCIgJiYgaGVhZGVycy5nZXQoImNvbnRlbnQtdHlwZSIpPy50b0xvd2VyQ2FzZSgpID09PSAiYXBwbGljYXRpb24vanNvbiIpIGhlYWRlcnMuZGVsZXRlKCJjb250ZW50LXR5cGUiKTsKICAgICAgbGV0IGJvZHkgPSBpbml0LmJvZHk7CiAgICAgIGNvbnN0IHNpZ25hbCA9IGluaXQuc2lnbmFsID8/IHJlcXVlc3Q/LnNpZ25hbDsKICAgICAgaWYgKHNpZ25hbD8uYWJvcnRlZCkgdGhyb3cgZmF1bHQzKCJDQU5DRUxMRUQiKTsKICAgICAgdHJ5IHsKICAgICAgICBjb25zdCBmaWxlID0gYXdhaXQgZmlsZUZldGNoKGNsaWVudCwgdXJsLCB7IG1ldGhvZCwgaGVhZGVycywgYm9keTogYm9keSA/PyByZXF1ZXN0Py5jbG9uZSgpLmJvZHksIHNpZ25hbCB9KTsKICAgICAgICBpZiAoZmlsZSkgcmV0dXJuIGZpbGU7CiAgICAgIH0gY2F0Y2ggKGVycm9yKSB7CiAgICAgICAgaWYgKGVuZGVkKGVycm9yKSkgcmV0aXJlKCk7CiAgICAgICAgdGhyb3cgZXJyb3I7CiAgICAgIH0KICAgICAgaWYgKGJvZHkgPT09IHZvaWQgMCAmJiByZXF1ZXN0Py5ib2R5KSB7CiAgICAgICAgYm9keSA9IG5ldyBUZXh0RGVjb2RlcigidXRmLTgiLCB7IGZhdGFsOiB0cnVlIH0pLmRlY29kZShhd2FpdCBib3VuZGVkQm9keShyZXF1ZXN0LmNsb25lKCkuYm9keSwgY2xpZW50LmxpbWl0cy5yZXF1ZXN0Qnl0ZXMsIHNpZ25hbCkpOwogICAgICB9CiAgICAgIGlmIChzaWduYWw/LmFib3J0ZWQpIHRocm93IGZhdWx0MygiQ0FOQ0VMTEVEIik7CiAgICAgIGlmIChtZXRob2QgPT09ICJHRVQiICYmIHVybC5wYXRobmFtZSA9PT0gIi9hcGkvYXV0aC9zZXNzaW9uIiAmJiAhdXJsLnNlYXJjaCkgewogICAgICAgIGlmIChib2R5ICE9PSB2b2lkIDAgJiYgYm9keSAhPT0gbnVsbCkgdGhyb3cgZmF1bHQzKCJJTlZBTElEX1JFUVVFU1QiKTsKICAgICAgICByZXR1cm4ganNvbihjbGllbnQuc2Vzc2lvbik7CiAgICAgIH0KICAgICAgaWYgKG1ldGhvZCA9PT0gIlBPU1QiICYmIHVybC5wYXRobmFtZSA9PT0gIi9hcGkvYXV0aC9sb2dvdXQiICYmICF1cmwuc2VhcmNoKSB7CiAgICAgICAgaWYgKGJvZHkgIT09IHZvaWQgMCAmJiBib2R5ICE9PSBudWxsICYmIGJvZHkgIT09ICJ7fSIpIHRocm93IGZhdWx0MygiSU5WQUxJRF9SRVFVRVNUIik7CiAgICAgICAgdHJ5IHsKICAgICAgICAgIHJldHVybiBqc29uKGF3YWl0IGNsaWVudC5sb2dvdXQoKSk7CiAgICAgICAgfSBmaW5hbGx5IHsKICAgICAgICAgIHJldGlyZSgpOwogICAgICAgIH0KICAgICAgfQogICAgICB0cnkgewogICAgICAgIHJldHVybiBhd2FpdCBjbGllbnQuZmV0Y2godXJsLnBhdGhuYW1lICsgdXJsLnNlYXJjaCwgeyBtZXRob2QsIGhlYWRlcnMsIGJvZHksIHNpZ25hbCB9KTsKICAgICAgfSBjYXRjaCAoZXJyb3IpIHsKICAgICAgICBpZiAoZW5kZWQoZXJyb3IpKSByZXRpcmUoKTsKICAgICAgICB0aHJvdyBlcnJvcjsKICAgICAgfQogICAgfTsKICAgIHJlYWxtLlhNTEh0dHBSZXF1ZXN0ID0gY2xhc3MgewogICAgICBjb25zdHJ1Y3RvcigpIHsKICAgICAgICBkZW5pZWQoKTsKICAgICAgfQogICAgfTsKICAgIHJlYWxtLldlYlNvY2tldCA9IGNsYXNzIHsKICAgICAgY29uc3RydWN0b3IoKSB7CiAgICAgICAgZGVuaWVkKCk7CiAgICAgIH0KICAgIH07CiAgICBpZiAocmVhbG0ubmF2aWdhdG9yKSBPYmplY3QuZGVmaW5lUHJvcGVydHkocmVhbG0ubmF2aWdhdG9yLCAic2VuZEJlYWNvbiIsIHsgY29uZmlndXJhYmxlOiB0cnVlLCB2YWx1ZTogZGVuaWVkIH0pOwogICAgY2xhc3MgTmF0aXZlRXZlbnRzIGV4dGVuZHMgcmVhbG0uRXZlbnRUYXJnZXQgewogICAgICBzdGF0aWMgQ09OTkVDVElORyA9IDA7CiAgICAgIHN0YXRpYyBPUEVOID0gMTsKICAgICAgc3RhdGljIENMT1NFRCA9IDI7CiAgICAgIENPTk5FQ1RJTkcgPSAwOwogICAgICBPUEVOID0gMTsKICAgICAgQ0xPU0VEID0gMjsKICAgICAgcmVhZHlTdGF0ZSA9IDA7CiAgICAgIHdpdGhDcmVkZW50aWFscyA9IGZhbHNlOwogICAgICBvbm9wZW4gPSBudWxsOwogICAgICBvbm1lc3NhZ2UgPSBudWxsOwogICAgICBvbmVycm9yID0gbnVsbDsKICAgICAgI2Nsb3NlZCA9IGZhbHNlOwogICAgICAjc3RyZWFtOwogICAgICAjY29tcGxldGlvbjsKICAgICAgY29uc3RydWN0b3IoaW5wdXQsIG9wdGlvbnMgPSB7fSkgewogICAgICAgIHN1cGVyKCk7CiAgICAgICAgaWYgKCFhY3RpdmUpIHRocm93IGZhdWx0MygiU0VTU0lPTl9FTkRFRCIpOwogICAgICAgIGNvbnN0IHJhdyA9IFN0cmluZyhpbnB1dCk7CiAgICAgICAgaWYgKGNvbnRyb2xzLnRlc3QocmF3KSB8fCByYXcuaW5jbHVkZXMoIlxcIikpIHRocm93IGZhdWx0MygiRk9SQklEREVOX1JPVVRFIik7CiAgICAgICAgY29uc3QgdXJsID0gbmV3IFVSTChyYXcsIG9yaWdpbik7CiAgICAgICAgaWYgKHVybC5vcmlnaW4gIT09IG9yaWdpbiB8fCB1cmwudXNlcm5hbWUgfHwgdXJsLnBhc3N3b3JkIHx8IHVybC5oYXNoIHx8IHVybC5wYXRobmFtZSAhPT0gIi9hcGkvZXZlbnRzIiB8fCBvcHRpb25zLndpdGhDcmVkZW50aWFscykgdGhyb3cgZmF1bHQzKCJGT1JCSURERU5fUk9VVEUiKTsKICAgICAgICBjb25zdCBwYXJhbXMgPSB1cmwuc2VhcmNoUGFyYW1zLCBrZXlzID0gLyogQF9fUFVSRV9fICovIG5ldyBTZXQoKTsKICAgICAgICBmb3IgKGNvbnN0IFtrZXldIG9mIHBhcmFtcykgewogICAgICAgICAgaWYgKGtleXMuaGFzKGtleSkgfHwgIVsic2NyZWVucyIsICJ3aW5kb3ciLCAiZnJhbWVzIiwgInNpbmNlIl0uaW5jbHVkZXMoa2V5KSkgdGhyb3cgZmF1bHQzKCJGT1JCSURERU5fUk9VVEUiKTsKICAgICAgICAgIGtleXMuYWRkKGtleSk7CiAgICAgICAgfQogICAgICAgIGlmIChwYXJhbXMuZ2V0KCJzY3JlZW5zIikgIT09ICJvZmYiIHx8IHBhcmFtcy5nZXQoImZyYW1lcyIpICE9PSAidGhyZWFkIiB8fCBwYXJhbXMuZ2V0KCJ3aW5kb3ciKSAhPT0gIjEiKSB0aHJvdyBmYXVsdDMoIlVOU1VQUE9SVEVEX09QRVJBVElPTiIpOwogICAgICAgIGNvbnN0IGN1cnNvciA9IHBhcmFtcy5nZXQoInNpbmNlIikgPz8gIiI7CiAgICAgICAgaWYgKGN1cnNvciAmJiAhL15bQS1aYS16MC05Ol8tXXsxLDEyOH0kLy50ZXN0KGN1cnNvcikpIHRocm93IGZhdWx0MygiSU5WQUxJRF9SRVFVRVNUIik7CiAgICAgICAgdGhpcy51cmwgPSB1cmwuaHJlZjsKICAgICAgICBzdHJlYW1zLmFkZCh0aGlzKTsKICAgICAgICBjb25zdCBwcmV2aW91cyA9IHN0cmVhbUJhcnJpZXI7CiAgICAgICAgdGhpcy4jY29tcGxldGlvbiA9IHRoaXMuI3J1bihwcmV2aW91cywgY3Vyc29yKTsKICAgICAgICBzdHJlYW1CYXJyaWVyID0gdGhpcy4jY29tcGxldGlvbi5jYXRjaCgoKSA9PiB7CiAgICAgICAgfSk7CiAgICAgIH0KICAgICAgI2VtaXQodHlwZSwgZXZlbnQgPSBuZXcgRXZlbnQodHlwZSkpIHsKICAgICAgICB0aGlzLmRpc3BhdGNoRXZlbnQoZXZlbnQpOwogICAgICAgIGNvbnN0IGhhbmRsZXIgPSB0aGlzWyJvbiIgKyB0eXBlXTsKICAgICAgICBpZiAodHlwZW9mIGhhbmRsZXIgPT09ICJmdW5jdGlvbiIpIGhhbmRsZXIuY2FsbCh0aGlzLCBldmVudCk7CiAgICAgIH0KICAgICAgYXN5bmMgI3J1bihwcmV2aW91cywgY3Vyc29yKSB7CiAgICAgICAgdHJ5IHsKICAgICAgICAgIGF3YWl0IHByZXZpb3VzOwogICAgICAgICAgYXdhaXQgcmVhZHk7CiAgICAgICAgICBpZiAodGhpcy4jY2xvc2VkIHx8ICFhY3RpdmUpIHJldHVybjsKICAgICAgICAgIHRoaXMuI3N0cmVhbSA9IGF3YWl0IGNsaWVudC5ldmVudHMoY3Vyc29yKTsKICAgICAgICAgIGlmICh0aGlzLiNjbG9zZWQgfHwgIWFjdGl2ZSkgcmV0dXJuOwogICAgICAgICAgdGhpcy5yZWFkeVN0YXRlID0gMTsKICAgICAgICAgIHRoaXMuI2VtaXQoIm9wZW4iKTsKICAgICAgICAgIHdoaWxlICghdGhpcy4jY2xvc2VkICYmIGFjdGl2ZSkgewogICAgICAgICAgICBjb25zdCBwYXJ0ID0gYXdhaXQgdGhpcy4jc3RyZWFtLnJlYWQoMWUzKTsKICAgICAgICAgICAgaWYgKHRoaXMuI2Nsb3NlZCB8fCAhYWN0aXZlKSBicmVhazsKICAgICAgICAgICAgZm9yIChjb25zdCBldmVudCBvZiBwYXJ0LmV2ZW50cykgewogICAgICAgICAgICAgIGlmICh0aGlzLiNjbG9zZWQgfHwgIWFjdGl2ZSkgYnJlYWs7CiAgICAgICAgICAgICAgdGhpcy4jZW1pdChldmVudC50eXBlLCBuZXcgcmVhbG0uTWVzc2FnZUV2ZW50KGV2ZW50LnR5cGUsIHsgZGF0YTogZXZlbnQuZGF0YSwgbGFzdEV2ZW50SWQ6IGV2ZW50Lmxhc3RFdmVudElkLCBvcmlnaW4gfSkpOwogICAgICAgICAgICB9CiAgICAgICAgICAgIGlmIChwYXJ0LmVvZikgdGhyb3cgZmF1bHQzKCJORVRXT1JLX0ZBSUxVUkUiKTsKICAgICAgICAgIH0KICAgICAgICB9IGNhdGNoIChlcnJvcikgewogICAgICAgICAgaWYgKGVuZGVkKGVycm9yKSkgcmV0aXJlKCk7CiAgICAgICAgICBpZiAoIXRoaXMuI2Nsb3NlZCAmJiBhY3RpdmUpIHsKICAgICAgICAgICAgdGhpcy5yZWFkeVN0YXRlID0gMjsKICAgICAgICAgICAgdGhpcy4jZW1pdCgiZXJyb3IiKTsKICAgICAgICAgIH0KICAgICAgICB9IGZpbmFsbHkgewogICAgICAgICAgdGhpcy4jY2xvc2VkID0gdHJ1ZTsKICAgICAgICAgIHRoaXMucmVhZHlTdGF0ZSA9IDI7CiAgICAgICAgICBzdHJlYW1zLmRlbGV0ZSh0aGlzKTsKICAgICAgICAgIGF3YWl0IHRoaXMuI3N0cmVhbT8uY2xvc2UoKS5jYXRjaCgoKSA9PiB7CiAgICAgICAgICB9KTsKICAgICAgICB9CiAgICAgIH0KICAgICAgY2xvc2UoKSB7CiAgICAgICAgdGhpcy4jY2xvc2VkID0gdHJ1ZTsKICAgICAgICB0aGlzLnJlYWR5U3RhdGUgPSAyOwogICAgICAgIHZvaWQgdGhpcy4jc3RyZWFtPy5jbG9zZSgpLmNhdGNoKCgpID0+IHsKICAgICAgICB9KTsKICAgICAgfQogICAgfQogICAgcmVhbG0uRXZlbnRTb3VyY2UgPSBOYXRpdmVFdmVudHM7CiAgICBmdW5jdGlvbiByZXRpcmUoKSB7CiAgICAgIGlmICghYWN0aXZlKSByZXR1cm47CiAgICAgIGFjdGl2ZSA9IGZhbHNlOwogICAgICBmb3IgKGNvbnN0IHN0cmVhbSBvZiBzdHJlYW1zKSBzdHJlYW0uY2xvc2UoKTsKICAgICAgY2xpZW50Py5mcmVlemUoKTsKICAgIH0KICAgIHJlYWxtLmFkZEV2ZW50TGlzdGVuZXIoInBhZ2VoaWRlIiwgcmV0aXJlLCB7IG9uY2U6IHRydWUgfSk7CiAgICB0cnkgewogICAgICBjbGllbnQgPSBhd2FpdCByZWFkeTsKICAgICAgaWYgKCFhY3RpdmUpIHsKICAgICAgICBjbGllbnQuZnJlZXplKCk7CiAgICAgICAgdGhyb3cgZmF1bHQzKCJTRVNTSU9OX0VOREVEIik7CiAgICAgIH0KICAgICAgY29uc3QgcmVzdWx0ID0gYXdhaXQgbG9hZEFwcCgpOwogICAgICByZXR1cm4geyBjbGllbnQsIHJlc3VsdCwgcmV0aXJlLCBjYXBhYmlsaXR5OiB7IGZ1bGxXb3Jrc3BhY2U6IGZhbHNlLCByZXZpc2lvbjogIjIwMjYxMjAxLWJvb3RzdHJhcC0xIiB9IH07CiAgICB9IGNhdGNoIChlcnJvcikgewogICAgICByZXRpcmUoKTsKICAgICAgdGhyb3cgZXJyb3I7CiAgICB9CiAgfQogIHJldHVybiBfX3RvQ29tbW9uSlMoYm9vdHN0cmFwX2V4cG9ydHMpOwp9KSgpOwo="
}

@MainActor private final class BootstrapResource: NSObject, WKURLSchemeHandler {
    let files: [String: Data]
    private(set) var requests: [String] = []
    private(set) var rejected = 0
    init(files: [String: Data]) { self.files = files }
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, url.scheme == "woow-bootstrap-fixture",
              url.host == "assets", url.query == nil, url.fragment == nil,
              ["/bootstrap.mjs", "/file-fetch.mjs", "/renderer-client.mjs"].contains(url.path),
              let data = files[String(url.path.dropFirst())],
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                  headerFields: ["Content-Type": "application/javascript; charset=utf-8",
                                 // Module dependencies can have an opaque custom-scheme
                                 // origin. These are fixed public fixture bytes only.
                                 "Access-Control-Allow-Origin": "*",
                                 "Cache-Control": "no-store"]) else {
            rejected += 1; task.didFailWithError(URLError(.unsupportedURL)); return
        }
        requests.append(url.lastPathComponent)
        task.didReceive(response); task.didReceive(data); task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

@MainActor private final class BootstrapSelection {
    var value: BotServiceRecord?
    init(_ value: BotServiceRecord) { self.value = value }
}

@MainActor private final class BootstrapGate {
    typealias Adapter = NativeWorkspaceWebKitAdapter
    let store: NativeWorkspaceTransferStore
    let context: NativeWorkspaceTransferStore.Context
    let transport: NativeWorkspaceDownloadTransport
    let origin: BotServiceOrigin
    let denied: Bool
    var helloReply: Adapter.Completion?
    var helloContext: UUID?
    var nativeOperations: [String]?
    var handles: [String: NativeWorkspaceTransferStore.Handle] = [:]
    var opens = 0, reads = 0, closes = 0, refused = 0
    var sequences: [UInt64] = []
    var sawEOF = false
    var filename: String?
    var byteCount: Int?
    var finishedTransfer = false
    var failed = false

    init(store: NativeWorkspaceTransferStore, context: NativeWorkspaceTransferStore.Context,
         transport: NativeWorkspaceDownloadTransport, origin: BotServiceOrigin, denied: Bool) {
        self.store = store; self.context = context; self.transport = transport; self.origin = origin; self.denied = denied
    }

    func receive(_ message: Adapter.Message, reply: @escaping Adapter.Completion) -> Adapter.Cancellation? {
        let envelope = message.envelope
        if let hello = message.hello {
            guard helloReply == nil, helloContext == nil else { failed = true; reply(.failure(.invalidRequest)); return nil }
            nativeOperations = hello.operations
            helloContext = hello.context
            helloReply = reply
            return { [weak self] in self?.helloReply = nil }
        }
        guard let helloContext, envelope.context == helloContext else {
            failed = true; reply(.failure(.staleContext)); return nil
        }
        let task = Task { @MainActor in
            do {
                let result = try await self.perform(envelope)
                reply(.success(result))
            } catch {
                self.failed = true
                reply(.failure(.networkFailure))
            }
        }
        return { task.cancel() }
    }

    func releaseHello() throws {
        guard let reply = helloReply, let uuid = helloContext else { throw BootstrapFixtureError.receiver }
        helloReply = nil
        let id = uuid.uuidString
        // Fixture-only wire capabilities. NativeWorkspaceHello.operations stays empty.
        reply(.success(["v": 1, "id": "hello", "ok": true, "context": id,
                        "result": ["protocol": 1, "routePolicy": NativeWorkspaceProtocolProfile.core,
                                   "session": ["kind": "session", "id": id],
                                   "operations": ["request", "cancel", "download.open", "download.read", "transfer.cancel"],
                                   "limits": ["requestBytes": 1_048_576, "responseBytes": 2_097_152,
                                              "chunkBytes": 65_536, "fileBytes": 67_108_864,
                                              "sseFrameBytes": 1_048_576, "requestTimeoutMs": 30_000]]]))
    }

    private func perform(_ e: NativeWorkspaceEnvelope) async throws -> [String: Any] {
        guard let contextString = helloContext?.uuidString else { throw BootstrapFixtureError.receiver }
        var wire: [String: Any] = ["v": 1, "id": e.id, "context": contextString]
        switch e.operation {
        case "download.open":
            guard Set(e.arguments.keys) == ["threadId", "messageId", "reference"],
                  let thread = e.arguments["threadId"] as? String, thread == "thread-1",
                  let message = e.arguments["messageId"] as? String, message == "message_1",
                  let reference = e.arguments["reference"] as? String,
                  reference == (denied ? "denied.csv" : "fixture.csv"), opens == 0 else {
                throw BootstrapFixtureError.receiver
            }
            opens += 1
            let body = try JSONSerialization.data(withJSONObject: ["path": reference])
            let request = try NativeWorkspaceDownloadRequest(threadID: thread, messageID: message, requestJSON: body)
            do {
                let output = try await transport.open(origin: origin, token: BootstrapHTTP.token, request: request, context: context)
                guard !denied, handles.isEmpty else { throw BootstrapFixtureError.receiver }
                handles[output.handle.opaque] = output.handle
                filename = output.filename; byteCount = output.byteCount
                wire["ok"] = true
                wire["result"] = ["transfer": output.handle.opaque, "filename": output.filename,
                                  "byteCount": output.byteCount, "contentType": output.contentType]
            } catch NativeWorkspaceDownloadError.downloadRefused(let status) where denied && status == 403 {
                guard handles.isEmpty else { throw BootstrapFixtureError.receiver }
                refused += 1; finishedTransfer = true
                wire["ok"] = false; wire["error"] = ["code": "DOWNLOAD_REFUSED", "httpStatus": status]
            }
        case "download.read":
            guard Set(e.arguments.keys) == ["transfer", "maxBytes"],
                  let key = e.arguments["transfer"] as? String, let handle = handles[key],
                  e.arguments["maxBytes"] as? Int == NativeWorkspaceTransferStore.chunkLimit,
                  reads == 0 else { throw BootstrapFixtureError.receiver }
            let sequence: UInt64 = 0
            let chunk = try await store.read(handle, in: context, sequence: sequence)
            sequences.append(sequence); reads += 1; sawEOF = chunk.eof
            wire["ok"] = true
            wire["result"] = ["sequence": sequence, "bytesBase64": chunk.data.base64EncodedString(), "eof": chunk.eof]
        case "transfer.cancel":
            guard Set(e.arguments.keys) == ["transfer"], let key = e.arguments["transfer"] as? String,
                  let handle = handles.removeValue(forKey: key) else { throw BootstrapFixtureError.receiver }
            try await store.cancel(handle, in: context)
            closes += 1; finishedTransfer = true
            wire["ok"] = true; wire["result"] = ["cancelled": true]
        default:
            // request/cancel are advertised solely to satisfy the fixture client;
            // this fixture does not claim their production implementation.
            throw BootstrapFixtureError.receiver
        }
        return wire
    }
}

/// A bounded failure-only probe of the same filesystem and protection operations
/// as directory initialization. It owns and removes only its unique empty child;
/// fixed labels and numeric error codes avoid exposing a simulator's paths.
private enum BootstrapProtectionProbe {
    static func run(root: URL) -> String {
        let parent = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { return "root-open-errno-\(errno)" }
        defer { close(parent) }
        let child = "bootstrap-probe-" + UUID().uuidString
        guard mkdirat(parent, child, mode_t(0o700)) == 0 else { return "mkdir-errno-\(errno)" }
        defer { _ = unlinkat(parent, child, AT_REMOVEDIR) }
        let fd = openat(parent, child, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return "child-open-errno-\(errno)" }
        defer { close(fd) }
        guard fchmod(fd, mode_t(0o700)) == 0 else { return "chmod-errno-\(errno)" }
        let directory = root.appendingPathComponent(child, isDirectory: true)
        let directoryResult = protectionObservations(directory)
        // The URL resource key is documented for regular files. Probe one owned,
        // empty synthetic file separately; do not infer device data protection.
        let name = "empty-fixture"
        let file = openat(fd, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard file >= 0 else { return "dir-\(directoryResult);file-open-errno-\(errno)" }
        defer { close(file); _ = unlinkat(fd, name, 0) }
        guard fchmod(file, mode_t(0o600)) == 0 else { return "dir-\(directoryResult);file-chmod-errno-\(errno)" }
        let fileResult = protectionObservations(directory.appendingPathComponent(name))
        return "dir-\(directoryResult);file-\(fileResult)"
    }
    private static func protectionObservations(_ url: URL) -> String {
        do {
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        } catch { return "set-\(errorClass(error))" }
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) }
        catch { return "attrs-\(errorClass(error))" }
        let raw = (attributes[.protectionKey] as? FileProtectionType)?.rawValue ??
                  (attributes[.protectionKey] as? String)
        let attrState = raw == nil ? "missing" : raw == FileProtectionType.complete.rawValue ? "complete" : "other"
        let urlState: String
        do {
            let values = try url.resourceValues(forKeys: [.fileProtectionKey])
            // Presence only; not a claim that this is .complete or encrypted.
            urlState = values.fileProtection == nil ? "missing" : "present"
        } catch { urlState = "error-\(errorClass(error))" }
        return "attrs-\(attrState),url-\(urlState)"
    }
    private static func errorClass(_ error: Error) -> String {
        let value = error as NSError
        let domain = value.domain == NSCocoaErrorDomain ? "cocoa" :
                     value.domain == NSPOSIXErrorDomain ? "posix" : "other"
        return "\(domain)-\(value.code)"
    }
}

@MainActor private final class BootstrapHost: NSObject, WKNavigationDelegate {
    let url = URL(string: "https://workspace.example.invalid/page")!
    let root: URL
    let mode: BootstrapMode
    let store: NativeWorkspaceTransferStore
    let context: NativeWorkspaceTransferStore.Context
    let gate: BootstrapGate
    let resource: BootstrapResource
    let selection: BootstrapSelection
    let webView: WKWebView
    let adapter: NativeWorkspaceWebKitAdapter
    let window: UIWindow
    let previousKeyWindow: UIWindow?
    private var navigation: WKNavigation?
    private var initialPolicyPending = true
    var checkpoint = "setup"
    private var recordedPrimaryFailure = false
    private var lastModuleLoaded = false, lastFetchRequested = false, lastAppStarted = false, lastJSFinished = false
    private var lastJSError = "none"
    private(set) var committed = false, finished = false, navigationFailed = false
    var failed: Bool { navigationFailed || gate.failed || !adapter.isRegistered }

    init(denied: Bool, mode: BootstrapMode) async throws {
        let assets = try BootstrapAssets.checked()
        let classicSource = mode == .classicIIFE ? try BootstrapClassicAsset.checked() : nil
        self.mode = mode
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wk-bootstrap-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { throw BootstrapFixtureError.state("host.init.root-create") }
        self.root = root
        var initStage = "store"
        do {
            #if DEBUG && targetEnvironment(simulator)
            // Only synthetic CSV and synthetic credentials enter this instance.
            // This explicitly does not test platform Data Protection.
            let store = try NativeWorkspaceTransferStore(simulatedDataProtectionFixtureRoot: root)
            #else
            let store = try NativeWorkspaceTransferStore(root: root)
            #endif
            self.store = store
            let localContext = await store.openContext()
            context = localContext
            initStage = "transport"
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [BootstrapHTTP.self]
            let transport = try NativeWorkspaceDownloadTransport(store: store, configuration: config)
            initStage = "service"
            let origin = try BotServiceOrigin("https://workspace.example.invalid")
            var record = try BotServiceRecord(name: "WK bootstrap fixture", address: origin.value)
            record.nativePairing = true; record.nativeVerified = true
            let selection = BootstrapSelection(record), resource = BootstrapResource(files: assets)
            let gate = BootstrapGate(store: store, context: localContext, transport: transport, origin: origin, denied: denied)
            self.selection = selection; self.resource = resource; self.gate = gate
            BootstrapHTTP.reset()
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.setURLSchemeHandler(resource, forURLScheme: "woow-bootstrap-fixture")
            if let classicSource {
                // Definitions only: no hello or receiver call before the exact
                // initial WKNavigation has committed through the adapter.
                configuration.userContentController.addUserScript(WKUserScript(
                    source: classicSource, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
                configuration.userContentController.addUserScript(WKUserScript(source: """
                    window.classicDefinition = {
                      available: typeof WorkspaceBootstrapCandidate !== 'undefined' &&
                        typeof WorkspaceBootstrapCandidate.bootstrapNativeWorkspace === 'function',
                      beforeBody: document.body === null, readyState: document.readyState
                    };
                    """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
            }
            initStage = "adapter"
            let candidate = try NativeWorkspaceWebKitAdapter.prepare(configuration: configuration,
                verifiedServerProfile: .init(serviceID: record.id, profileID: record.profileID,
                    origin: record.policy, identifier: NativeWorkspaceProtocolProfile.core),
                selectedService: { [weak selection] in selection?.value },
                receiver: { [weak gate] message, reply in
                    guard let gate else { reply(.failure(.sessionEnded)); return nil }
                    return gate.receive(message, reply: reply)
                })
            let prepared = try XCTUnwrap(candidate)
            webView = prepared.webView; adapter = prepared.adapter
            initStage = "scene"
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            super.init()
            let controller = UIViewController(); window.rootViewController = controller
            webView.frame = window.bounds; webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            controller.view.addSubview(webView); webView.navigationDelegate = self; window.makeKeyAndVisible()
        } catch {
            let unavailable = (error as? NativeWorkspaceTransferStore.Failure) == .unavailable
            // A replica probe is run only after store init fails, on a new owned
            // sibling directory. It distinguishes likely causes without changing
            // the store, disclosing paths, or claiming the original syscall failed.
            let probe = initStage == "store" && unavailable ? BootstrapProtectionProbe.run(root: root) : "not-run"
            try? FileManager.default.removeItem(at: root)
            throw BootstrapFixtureError.state("host.init=\(initStage), storeUnavailable=\(unavailable), replica=\(probe)")
        }
    }

    func start() throws {
        if mode == .classicIIFE {
            let html = """
            <!doctype html><html><head><meta http-equiv="Content-Security-Policy"
            content="default-src 'none'; connect-src 'none'"></head><body>Synthetic fixture</body></html>
            """
            navigation = try adapter.beginInitialNavigation(to: url) { webView.loadHTMLString(html, baseURL: url) }
            return
        }
        let reference = gate.denied ? "denied.csv" : "fixture.csv"
        let html = """
        <!doctype html><html><head><meta http-equiv="Content-Security-Policy"
        content="default-src 'none'; script-src 'unsafe-inline' woow-bootstrap-fixture:; connect-src 'none'">
        <script>window.fixture={moduleLoaded:false,fetchRequested:false,appStarted:false,finished:false,error:''};</script>
        <script type="module">
        try {
          const module = await import('woow-bootstrap-fixture://assets/bootstrap.mjs');
          window.fixture.moduleLoaded = true;
          const invoke = message => window.webkit.messageHandlers['\(adapter.handlerName)'].postMessage(message);
          let pending;
          const ready = module.bootstrapNativeWorkspace({invoke, loadApp: async () => {
            window.fixture.appStarted = true; return await pending;
          }});
          pending = window.fetch('/api/threads/thread-1/messages/message_1/file', {
            method:'POST', headers:{'content-type':'application/json'}, body:JSON.stringify({path:'\(reference)'})
          });
          window.fixture.fetchRequested = true;
          const out = await ready; const response = out.result;
          window.fixture.status = response.status;
          if (response.status === 200) {
            window.fixture.contentType = response.headers.get('content-type');
            window.fixture.contentLength = response.headers.get('content-length');
            window.fixture.disposition = response.headers.get('content-disposition');
            window.fixture.bytes = btoa(String.fromCharCode(...new Uint8Array(await response.arrayBuffer())));
          } else { window.fixture.errorCode = (await response.json()).code; }
          window.fixture.finished = true;
        } catch (error) { window.fixture.error = String(error && (error.code || error.name) || 'UNKNOWN'); }
        </script></head><body>Local synthetic fixture</body></html>
        """
        navigation = try adapter.beginInitialNavigation(to: url) { webView.loadHTMLString(html, baseURL: url) }
    }

    func waitForClassicDefinition() async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        while true {
            let value = try await webView.evaluateJavaScript("JSON.stringify(window.classicDefinition || {})")
            guard let text = value as? String, let data = text.data(using: .utf8),
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw failure("classic definition state")
            }
            if object["available"] as? Bool == true {
                guard object["beforeBody"] as? Bool == true, object["readyState"] as? String == "loading" else {
                    throw failure("classic definition timing")
                }
                return
            }
            if failed || ProcessInfo.processInfo.systemUptime >= deadline { throw failure("classic definition") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    func startClassicDriver() async throws {
        guard mode == .classicIIFE, committed, !failed else { throw failure("classic before commit") }
        let reference = gate.denied ? "denied.csv" : "fixture.csv"
        // Invoke only after matching didCommit forwarded to the actual adapter.
        // This is fixture startup, not a claim that the IIFE auto-starts.
        let script = """
        (() => {
          window.fixture={classicLoaded:true,fetchRequested:false,appStarted:false,finished:false,error:''};
          (async()=>{try {
            const invoke = message => window.webkit.messageHandlers['\(adapter.handlerName)'].postMessage(message);
            let pending;
            const ready = WorkspaceBootstrapCandidate.bootstrapNativeWorkspace({invoke, loadApp: async () => {
              window.fixture.appStarted=true; return await pending;
            }});
            pending=window.fetch('/api/threads/thread-1/messages/message_1/file', {
              method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({path:'\(reference)'})
            });
            window.fixture.fetchRequested=true;
            const response=(await ready).result;
            window.fixture.status=response.status;
            if(response.status===200){
              window.fixture.contentType=response.headers.get('content-type');
              window.fixture.contentLength=response.headers.get('content-length');
              window.fixture.disposition=response.headers.get('content-disposition');
              window.fixture.bytes=btoa(String.fromCharCode(...new Uint8Array(await response.arrayBuffer())));
            } else {window.fixture.errorCode=(await response.json()).code;}
            window.fixture.finished=true;
          } catch(error) { window.fixture.error=String(error && (error.code || error.name) || 'UNKNOWN'); }})();
          return true;
        })()
        """
        guard try await webView.evaluateJavaScript(script) as? Bool == true else { throw failure("classic driver") }
    }
    /// Prove both bounded transfer slots are available after the download (or
    /// 403), before closeContext could hide a leaked handle. Synthetic files only.
    func verifyQuotaReleased() async throws {
        let first = try await store.begin(in: context)
        var second: NativeWorkspaceTransferStore.Handle?
        var unexpected: NativeWorkspaceTransferStore.Handle?
        do {
            second = try await store.begin(in: context)
            do {
                unexpected = try await store.begin(in: context)
                XCTFail("Expected the two-transfer limit")
            } catch { XCTAssertEqual(error as? NativeWorkspaceTransferStore.Failure, .capacity) }
            if let unexpected { try await store.cancel(unexpected, in: context) }
            if let second { try await store.cancel(second, in: context) }
            try await store.cancel(first, in: context)
        } catch {
            if let unexpected { try? await store.cancel(unexpected, in: context) }
            if let second { try? await store.cancel(second, in: context) }
            try? await store.cancel(first, in: context)
            throw error
        }
    }
    func wait(_ stage: String, _ condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        while !condition() {
            if ProcessInfo.processInfo.systemUptime >= deadline { throw failure(stage) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    func waitForGate(_ stage: String, until condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        while !condition() {
            let value = try await state()
            if let error = value["error"] as? String, !error.isEmpty { throw failure("\(stage): JS \(Self.safeJSError(error))") }
            if failed { throw failure("\(stage): navigation or receiver") }
            if ProcessInfo.processInfo.systemUptime >= deadline { throw failure("\(stage) deadline") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    func waitForModule() async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        while true {
            let value = try await state()
            if value["moduleLoaded"] as? Bool == true { return }
            if let error = value["error"] as? String, !error.isEmpty { throw failure("module import: \(Self.safeJSError(error))") }
            if failed { throw failure("module import: navigation or adapter") }
            if ProcessInfo.processInfo.systemUptime >= deadline { throw failure("module import deadline") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    func waitForJSCompletion() async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        while true {
            let value = try await state()
            if value["finished"] as? Bool == true { return }
            if let error = value["error"] as? String, !error.isEmpty { throw failure("JS error \(Self.safeJSError(error))") }
            if ProcessInfo.processInfo.systemUptime >= deadline { throw failure("JS completion") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    func state() async throws -> [String: Any] {
        let value: Any?
        do { value = try await webView.evaluateJavaScript("JSON.stringify(window.fixture || {})") }
        catch { recordPrimaryFailure(error); throw error }
        guard let text = value as? String, let data = text.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw failure("fixture state")
        }
        lastModuleLoaded = object["moduleLoaded"] as? Bool == true
        lastFetchRequested = object["fetchRequested"] as? Bool == true
        lastAppStarted = object["appStarted"] as? Bool == true
        lastJSFinished = object["finished"] as? Bool == true
        lastJSError = Self.safeJSError(object["error"] as? String ?? "")
        return object
    }
    private static func safeJSError(_ value: String) -> String {
        if value.isEmpty { return "none" }
        let allowed: Set<String> = ["TypeError", "Error", "SecurityError", "AbortError", "InvalidStateError",
                                    "NetworkError", "UPGRADE_REQUIRED", "SESSION_ENDED", "STALE_CONTEXT",
                                    "ENVIRONMENT_CHANGED", "FORBIDDEN_ROUTE", "UNSUPPORTED_OPERATION",
                                    "INVALID_REQUEST", "INVALID_RESPONSE", "NETWORK_FAILURE", "UNKNOWN"]
        return allowed.contains(value) ? value : "other"
    }
    private var nativeState: String {
        "commit=\(committed), finish=\(finished), navigationFailed=\(navigationFailed), " +
        "registered=\(adapter.isRegistered), pending=\(adapter.pendingCount), " +
        "assetRequests=\(resource.requests), assetRejected=\(resource.rejected), " +
        "hello=\(gate.helloReply != nil), opens=\(gate.opens), reads=\(gate.reads), gateFailed=\(gate.failed), " +
        "moduleLoaded=\(lastModuleLoaded), fetchRequested=\(lastFetchRequested), " +
        "appStarted=\(lastAppStarted), jsFinished=\(lastJSFinished), jsError=\(lastJSError)"
    }
    func recordPrimaryFailure(_ error: Error) {
        guard !recordedPrimaryFailure else { return }
        recordedPrimaryFailure = true
        let detail: String
        if let fixture = error as? BootstrapFixtureError { detail = String(describing: fixture) }
        else if let native = error as? NativeWorkspaceError { detail = native.rawValue }
        else {
            let value = error as NSError
            let bytes = value.domain.utf8
            let domain = (1...128).contains(bytes.count) && bytes.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
            } ? value.domain : "other"
            detail = "domain=\(domain), code=\(value.code)"
        }
        XCTFail("Bootstrap primary failure before cleanup: checkpoint=\(checkpoint), error=\(detail); \(nativeState)")
        XCTContext.runActivity(named: "Bootstrap failure: checkpoint=\(checkpoint); \(nativeState)") { _ in }
    }
    func failure(_ stage: String) -> BootstrapFixtureError {
        .state("\(stage): \(nativeState)")
    }
    func stagedCount() throws -> Int {
        let iterator = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        var count = 0
        for case let item as URL in iterator where try item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { count += 1 }
        return count
    }
    func shutdown() async throws {
        adapter.close(); webView.stopLoading(); webView.navigationDelegate = nil
        webView.removeFromSuperview(); window.isHidden = true; window.rootViewController = nil
        previousKeyWindow?.makeKeyAndVisible()
        try await store.closeContext(context)
        try FileManager.default.removeItem(at: root)
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        adapter.willAllowNavigation(in: webView, action: action)
        if initialPolicyPending, action.targetFrame?.isMainFrame != false {
            initialPolicyPending = false; decisionHandler(.allow)
        } else { decisionHandler(.cancel) }
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        adapter.didStartProvisionalNavigation(in: webView, navigation: navigation)
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard let expected = self.navigation, navigation === expected else { return }
        committed = true; adapter.didCommit(in: webView, navigation: navigation)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let expected = self.navigation, navigation === expected { finished = true }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed = true; adapter.didFailNavigation(in: webView, navigation: navigation)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed = true; adapter.didFailNavigation(in: webView, navigation: navigation)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        navigationFailed = true; adapter.webContentProcessDidTerminate(in: webView)
    }
}

/// Synthetic transport only. No token, origin or app credentials leave Swift.
private final class BootstrapHTTP: URLProtocol {
    static let token = "omb_sess_" + String(repeating: "s", count: 43)
    static let bytes = Data("id,name\r\n1,渥屋\r\n".utf8)
    private static let lock = NSLock()
    private static var paths: [String] = []
    static func reset() { lock.lock(); defer { lock.unlock() }; paths = [] }
    static func observations() -> [String] { lock.lock(); defer { lock.unlock() }; return paths }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "workspace.example.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, request.httpMethod == "POST", !request.httpShouldHandleCookies,
              request.value(forHTTPHeaderField: "Authorization") == "Bearer " + Self.token,
              request.value(forHTTPHeaderField: "Cookie") == nil,
              url.path == "/api/threads/thread-1/messages/message_1/file",
              let body = readBody(), let object = try? JSONSerialization.jsonObject(with: body) as? [String: String],
              Set(object.keys) == ["path"], let path = object["path"], ["fixture.csv", "denied.csv"].contains(path) else {
            client?.urlProtocol(self, didFailWithError: BootstrapFixtureError.receiver); return
        }
        Self.lock.lock(); Self.paths.append(path); Self.lock.unlock()
        let status = path == "denied.csv" ? 403 : 200
        let headers = ["Content-Type": "text/csv; charset=utf-8", "Content-Length": String(status == 200 ? Self.bytes.count : 0),
                       "Content-Disposition": "attachment; filename*=UTF-8''%E5%A0%B1%E8%A1%A8.csv"]
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: BootstrapFixtureError.receiver); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if status == 200 { client?.urlProtocol(self, didLoad: Self.bytes) }
        client?.urlProtocolDidFinishLoading(self)
    }
    private func readBody() -> Data? {
        if let body = request.httpBody { return body.count <= 4096 ? body : nil }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open(); defer { stream.close() }
        var body = Data(), buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { return nil }; if count == 0 { break }
            guard body.count + count <= 4096 else { return nil }
            body.append(contentsOf: buffer.prefix(count))
        }
        return body
    }
    override func stopLoading() {}
}
#endif
