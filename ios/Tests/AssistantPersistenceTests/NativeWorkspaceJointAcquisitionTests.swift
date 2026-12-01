import CryptoKit
import Foundation
import XCTest
@testable import AssistantPersistence

final class NativeWorkspaceJointDiscoveryTests: XCTestCase {
    private func document(joint: Data = Data("joint".utf8), profile: Data = Data("profile".utf8)) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["v": 1, "jointEnvelopeBase64": joint.base64EncodedString(),
            "packageEnvelopeBase64": Data("package".utf8).base64EncodedString(), "profileDocumentBase64": profile.base64EncodedString()], options: .sortedKeys)
    }
    func testOriginalPublicDiscoveryBytesWithoutTreatingThemAsSignedProof() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/native-workspace-joint-discovery.json")
        let bytes = try Data(contentsOf: url)
        func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
        XCTAssertEqual(bytes.count, 4460)
        XCTAssertEqual(hash(bytes), "8750820c0335b75b8c4ea83cb11a0c7a1c78fbfc88b69ae1f922951ad66921cb")
        let value = try NativeWorkspaceJointDiscovery(bytes: bytes)
        XCTAssertEqual(value.jointEnvelope.count, 1300); XCTAssertEqual(value.packageEnvelope.count, 688)
        XCTAssertEqual(value.profileDocument.count, 1275)
        XCTAssertEqual(value.jointID, "0d1d584c6360a73a27b234fd7dc765df3c12e109be0466bba3427dd9f31c3383")
        XCTAssertEqual(hash(value.packageEnvelope), "368f92cf108649e5d463d7a69273fc5e3a0a67a2a1d2618240df7c5092b62350")
        XCTAssertEqual(hash(value.profileDocument), "c832d68a21bc190ca7b5df9e26d183bb50e620f26f30df33b32de229fa609c15")
        XCTAssertEqual(value.path(for: .source(.renderer)), NativeWorkspaceJointDiscovery.prefix + "/" + value.jointID + "/sources/renderer-client.mjs")
    }
    func testDuplicateUnknownMalformedAndNoncanonicalBase64Rejected() throws {
        let text = String(decoding: try document(), as: UTF8.self)
        let invalid = [
            "\u{FEFF}" + text,
            text.replacingOccurrences(of: "\"v\":1", with: "\"v\":1,\"\\u0076\":1"),
            text.replacingOccurrences(of: "\"v\":1", with: "\"v\":true"),
            text.replacingOccurrences(of: "\"v\":1", with: "\"v\":1.0"),
            text.replacingOccurrences(of: "\"v\":1", with: "\"v\":01"),
            text.replacingOccurrences(of: "\"v\":1", with: "\"v\":1,\"url\":\"https://other.invalid\""),
            text.replacingOccurrences(of: "am9pbnQ=", with: "am9pbnQ"),
            text.replacingOccurrences(of: "am9pbnQ=", with: "am9pbnR="),
            text.replacingOccurrences(of: "am9pbnQ=", with: "am9p bnQ="),
            text.replacingOccurrences(of: "am9pbnQ=", with: "")
        ]
        for value in invalid { XCTAssertThrowsError(try NativeWorkspaceJointDiscovery(bytes: Data(value.utf8))) }
        XCTAssertThrowsError(try NativeWorkspaceJointDiscovery(bytes: Data([0xff])))
    }
    func testEncodedAndDecodedLimitsAndEmptyBodies() throws {
        _ = try NativeWorkspaceJointDiscovery(bytes: document(joint: Data(repeating: 65, count: 8192), profile: Data(repeating: 66, count: 49152)))
        XCTAssertThrowsError(try NativeWorkspaceJointDiscovery(bytes: document(joint: Data(repeating: 65, count: 8193))))
        XCTAssertThrowsError(try NativeWorkspaceJointDiscovery(bytes: document(profile: Data(repeating: 66, count: 49153))))
        XCTAssertThrowsError(try NativeWorkspaceJointDiscovery(bytes: Data(repeating: 32, count: 131073)))
        XCTAssertThrowsError(try NativeWorkspaceJointDiscovery(bytes: Data()))
    }
}

#if canImport(Darwin)
/// URLProtocol fixtures only: these cases do not exercise real TLS, a published
/// endpoint, the three release signatures, WebKit or device credentials.
private final class JointAcquisitionProtocol: URLProtocol {
    struct Plan {
        var status = 200
        var headers = ["Content-Type": "application/json", "X-Content-Type-Options": "nosniff"]
        var body = Data("{\"v\":1,\"jointEnvelopeBase64\":\"eA==\",\"packageEnvelopeBase64\":\"eQ==\",\"profileDocumentBase64\":\"eg==\"}".utf8)
        var hold = false
        var onStart: (() -> Void)?
    }
    private static let lock = NSLock()
    private static var plan = Plan()
    private static var requests: [URLRequest] = []
    static func configure(_ next: Plan, clear: Bool = false) {
        lock.lock(); defer { lock.unlock() }; plan = next
        if clear { requests = [] }
    }
    static var seen: [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); let plan = Self.plan; Self.requests.append(request); Self.lock.unlock()
        plan.onStart?(); if plan.hold { return }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: plan.status, httpVersion: nil, headerFields: plan.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !plan.body.isEmpty { client?.urlProtocol(self, didLoad: plan.body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

@MainActor final class NativeWorkspaceJointAcquisitionTests: XCTestCase {
    private let token = "omb_sess_" + String(repeating: "x", count: 43)
    override func setUp() { super.setUp(); JointAcquisitionProtocol.configure(.init(), clear: true) }
    private func binding(revision: UInt64 = 1, expires: Int64 = 1000) throws -> NativeWorkspaceAcquisitionBinding {
        let profile = try NativeWorkspaceProfileBinding(connectionID: UUID(), environmentUTF8: Data("synthetic-env".utf8),
            origin: "https://workspace.example.invalid", sessionBinding: UUID(), generation: 1)
        return try NativeWorkspaceAcquisitionBinding(profile: profile, revision: revision,
            sessionExpiresAtMilliseconds: expires, scopes: ["client"])
    }
    private func owner(_ binding: NativeWorkspaceAcquisitionBinding, mode: NativeWorkspaceSignedProfile.Mode = .classicIIFE,
                       current: (@MainActor () -> NativeWorkspaceAcquisitionBinding?)? = nil,
                       clock: @escaping @MainActor () throws -> Int64 = { 100 }) throws -> NativeWorkspaceJointAcquisition {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [JointAcquisitionProtocol.self]
        config.httpAdditionalHeaders = ["Cookie": "fixture=ignored", "X-Inherited": "ignored"]
        return try NativeWorkspaceJointAcquisition(binding: binding, token: token, mode: mode,
            configuration: config, current: current ?? { binding }, clock: clock)
    }
    private func expect(_ expected: NativeWorkspaceJointError, _ action: () async throws -> Void,
                        file: StaticString = #filePath, line: UInt = #line) async {
        do { try await action(); XCTFail("Expected fixed error", file: file, line: line) }
        catch { XCTAssertEqual(error as? NativeWorkspaceJointError, expected, file: file, line: line) }
    }
    func testDiscoveryAndNativeOnlyFixedSourcePathWithoutCookies() async throws {
        let loader = try owner(binding()); let discovered = try await loader.discovery()
        var plan = JointAcquisitionProtocol.Plan(); plan.body = Data([0, 1, 2, 255])
        plan.headers = ["Content-Type": "application/octet-stream", "Content-Length": "4", "Set-Cookie": "synthetic=ignore"]
        JointAcquisitionProtocol.configure(plan)
        let bytes = try await loader.resource(.source(.renderer))
        XCTAssertEqual(bytes, plan.body)
        let requests = JointAcquisitionProtocol.seen; XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.last?.url?.path, discovered.path(for: .source(.renderer)))
        for request in requests {
            XCTAssertEqual(request.httpMethod, "GET"); XCTAssertNil(request.httpBody)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + token)
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie")); XCTAssertNil(request.value(forHTTPHeaderField: "X-Inherited"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Encoding"), "identity")
        }
        loader.invalidate()
    }
    func testMissingBindingAndExpiredSessionNeverCreateTransport() async throws {
        let b = try binding(); let missing = try owner(b, current: { nil })
        await expect(.bindingChanged) { _ = try await missing.discovery() }
        let expired = try owner(binding(expires: 100))
        await expect(.expired) { _ = try await expired.discovery() }
        XCTAssertEqual(JointAcquisitionProtocol.seen.count, 0)
    }
    func testObserved401PrecedesInvalidMIMEAndEndsOwnerBut403DoesNot() async throws {
        var plan = JointAcquisitionProtocol.Plan(); plan.status = 401; plan.headers = ["Content-Type": "text/html"]
        let closed = try owner(binding()); JointAcquisitionProtocol.configure(plan)
        await expect(.httpStatus(401)) { _ = try await closed.discovery() }
        await expect(.cancelled) { _ = try await closed.discovery() }
        XCTAssertEqual(JointAcquisitionProtocol.seen.count, 1)
        let reusable = try owner(binding()); plan.status = 403; JointAcquisitionProtocol.configure(plan)
        await expect(.httpStatus(403)) { _ = try await reusable.discovery() }
        JointAcquisitionProtocol.configure(.init()); _ = try await reusable.discovery()
        XCTAssertEqual(JointAcquisitionProtocol.seen.count, 3); reusable.invalidate()
    }
    func testBoundsAreEnforcedWithAndWithoutDeclaredLength() async throws {
        var plan = JointAcquisitionProtocol.Plan(); plan.headers["Content-Length"] = "131073"; plan.body = Data()
        JointAcquisitionProtocol.configure(plan)
        let declared = try owner(binding()); await expect(.tooLarge) { _ = try await declared.discovery() }
        plan.headers.removeValue(forKey: "Content-Length"); plan.body = Data(repeating: 32, count: 131073)
        JointAcquisitionProtocol.configure(plan)
        let streamed = try owner(binding()); await expect(.tooLarge) { _ = try await streamed.discovery() }
    }
    func testWrongMIMECompressionAndRedirectAreRefused() async throws {
        for headers in [["Content-Type": "text/html"], ["Content-Type": "application/json", "Content-Encoding": "gzip"]] {
            var plan = JointAcquisitionProtocol.Plan(); plan.headers = headers; JointAcquisitionProtocol.configure(plan)
            let loader = try owner(binding()); await expect(.invalidResponse) { _ = try await loader.discovery() }
        }
        var redirect = JointAcquisitionProtocol.Plan(); redirect.status = 302
        redirect.headers["Location"] = "https://other.example.invalid/"; JointAcquisitionProtocol.configure(redirect)
        let loader = try owner(binding()); await expect(.redirectRefused) { _ = try await loader.discovery() }
        XCTAssertEqual(JointAcquisitionProtocol.seen.count, 3)
    }
    func testInvalidationCancelsPendingTransportAndSecondRequestIsBusy() async throws {
        let started = expectation(description: "synthetic request began")
        var plan = JointAcquisitionProtocol.Plan(); plan.hold = true; plan.onStart = { started.fulfill() }
        JointAcquisitionProtocol.configure(plan)
        let loader = try owner(binding()); let pending = Task { try await loader.discovery() }
        defer { pending.cancel(); loader.invalidate() }
        await fulfillment(of: [started], timeout: 2)
        await expect(.busy) { _ = try await loader.discovery() }
        loader.invalidate()
        await expect(.cancelled) { _ = try await pending.value }
        XCTAssertEqual(JointAcquisitionProtocol.seen.count, 1)
    }
    func testSameSessionPermissionRevisionChangeAfterIORejectsResult() async throws {
        let b = try binding(); var current: NativeWorkspaceAcquisitionBinding? = b; var samples = 0
        let loader = try owner(b, current: { current }, clock: {
            samples += 1
            if samples == 2 {
                current = try NativeWorkspaceAcquisitionBinding(profile: b.profile, revision: 2,
                    sessionExpiresAtMilliseconds: b.sessionExpiresAtMilliseconds, scopes: b.scopes)
            }
            return 100
        })
        await expect(.bindingChanged) { _ = try await loader.discovery() }
        await expect(.cancelled) { _ = try await loader.discovery() }
        XCTAssertEqual(JointAcquisitionProtocol.seen.count, 1)
    }
    func testClockRollbackRejectsResultAndCannotRetryOnSameOwner() async throws {
        var samples = 0
        let loader = try owner(binding(), clock: { samples += 1; return samples == 1 ? 100 : 99 })
        await expect(.clockUnavailable) { _ = try await loader.discovery() }
        await expect(.cancelled) { _ = try await loader.discovery() }
        XCTAssertEqual(JointAcquisitionProtocol.seen.count, 1)
    }
    func testResourceRequiresDiscoveryAndNativeClassicMode() async throws {
        let loader = try owner(binding(), mode: .sourceModules)
        await expect(.unavailable) { _ = try await loader.resource(.manifest) }
        _ = try await loader.discovery()
        await expect(.invalidRequest) { _ = try await loader.resource(.classicBootstrap) }
        XCTAssertEqual(JointAcquisitionProtocol.seen.count, 1); loader.invalidate()
    }
    func testSynchronousProviderInvalidationNeverStartsRequest() async throws {
        for invalidateFromClock in [false, true] {
            let b = try binding()
            var loader: NativeWorkspaceJointAcquisition!
            defer { loader = nil }
            loader = try owner(b, current: {
                if !invalidateFromClock { loader.invalidate() }
                return b
            }, clock: {
                if invalidateFromClock { loader.invalidate() }
                return 100
            })
            await expect(.cancelled) { _ = try await loader.discovery() }
        }
        XCTAssertEqual(JointAcquisitionProtocol.seen.count, 0)
    }
    func testInvalidationFromFinalDiscoveryClockDoesNotPublish() async throws {
        var samples = 0
        var loader: NativeWorkspaceJointAcquisition!
        defer { loader = nil }
        loader = try owner(binding(), clock: {
            samples += 1
            if samples == 3 { loader.invalidate() }
            return 100
        })
        await expect(.cancelled) { _ = try await loader.discovery() }
        await expect(.unavailable) { _ = try await loader.resource(.manifest) }
        XCTAssertEqual(samples, 3); XCTAssertEqual(JointAcquisitionProtocol.seen.count, 1)
    }
    func testTaskCancellationAtFinalDiscoveryCheckDoesNotPublish() async throws {
        var samples = 0
        let loader = try owner(binding(), clock: {
            samples += 1
            if samples == 3 { withUnsafeCurrentTask { $0?.cancel() } }
            return 100
        })
        let pending = Task { try await loader.discovery() }
        await expect(.cancelled) { _ = try await pending.value }
        await expect(.unavailable) { _ = try await loader.resource(.manifest) }
        XCTAssertEqual(samples, 3); XCTAssertEqual(JointAcquisitionProtocol.seen.count, 1)
        loader.invalidate()
    }
}
#endif
