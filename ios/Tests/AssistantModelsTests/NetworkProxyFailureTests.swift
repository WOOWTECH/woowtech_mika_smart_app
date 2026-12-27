import Foundation
@testable import AssistantModels
import XCTest

/// B7's error half (docs/play-parity-20261227/platform-diff.md): Play 0.1.37-play.10 tells a failure on the way through
/// the network proxy apart from the service's own (core/net/NetProxy.kt classify and failure, model/HttpSupport.kt,
/// ModelCatalog.kt ListFailure.of, ModelSetupViewModel.proxyReason): 連不上網路代理 and 網路代理拒絕了帳號或密碼 (HTTP 407).
final class NetworkProxyFailureTests: XCTestCase {
    private let remote = URL(string: "https://api.example.com/v1")!

    private func cfNetwork(_ code: Int) -> Error {
        URLError(.cannotConnectToHost, userInfo: [NSUnderlyingErrorKey: NSError(domain: "kCFErrorDomainCFNetwork", code: code)])
    }

    // MARK: classify (Play NetProxyTest)

    func testTheProxyRefusingTheCredentialsIsAnAuthFailure() {
        XCTAssertEqual(NetworkProxy.classify(cfNetwork(307)), .authFailed, "kCFErrorHTTPBadProxyCredentials")
        XCTAssertEqual(NetworkProxy.classify(cfNetwork(122)), .authFailed, "kCFSOCKS5ErrorBadCredentials")
        XCTAssertEqual(NetworkProxy.classify(URLError(.userAuthenticationRequired)), .authFailed)
    }

    func testNotReachingTheProxyOrItsTunnelIsUnreachable() {
        for code in [306, 310, 311, 100, 110, 121, 124] {
            XCTAssertEqual(NetworkProxy.classify(NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown,
                                                         userInfo: [NSUnderlyingErrorKey: NSError(domain: "kCFErrorDomainCFNetwork", code: code)])),
                           .unreachable, "CFNetwork \(code)")
        }
        for code: URLError.Code in [.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed] {
            XCTAssertEqual(NetworkProxy.classify(URLError(code)), .unreachable, "\(code)")
        }
    }

    func testOtherFailuresAreNotTheProxys() {
        for code: URLError.Code in [.networkConnectionLost, .timedOut, .cancelled, .notConnectedToInternet, .secureConnectionFailed,
                                    .badServerResponse] {
            XCTAssertNil(NetworkProxy.classify(URLError(code)), "\(code)")
        }
        XCTAssertNil(NetworkProxy.classify(CancellationError()))
        XCTAssertNil(NetworkProxy.classify(NSError(domain: "kCFErrorDomainCFNetwork", code: 303)), "kCFErrorHTTPParseFailure")
    }

    // MARK: failure(for:) (Play NetProxy.failure)

    func testOnlyARequestThatWentThroughTheProxyBlamesIt() {
        let refused = URLError(.cannotConnectToHost)
        XCTAssertEqual(NetworkProxy(setting: "http://127.0.0.1:7890").failure(for: remote, error: refused), .unreachable)
        XCTAssertEqual(NetworkProxy(setting: "socks5://u:p@10.0.0.2:1080").failure(for: remote, error: cfNetwork(122)), .authFailed)
        XCTAssertNil(NetworkProxy().failure(for: remote, error: refused), "no proxy: the service could not be reached")
        XCTAssertNil(NetworkProxy(setting: "https://proxy.example.com:443").failure(for: remote, error: refused),
                     "an https:// proxy is not used, so it is not to blame")
        XCTAssertNil(NetworkProxy(setting: "http://127.0.0.1:7890").failure(for: URL(string: "https://nas.local/v1"), error: refused),
                     "the local network connects directly")
        XCTAssertNil(NetworkProxy(setting: "http://127.0.0.1:7890").failure(for: nil, error: refused))
    }

    // MARK: Model lists (Play ListFailure.ProxyUnreachable and ProxyAuth)

    private struct Answering: AccountHTTP {
        let answer: @Sendable () throws -> (status: Int, body: Data)
        func send(_ request: URLRequest) async throws -> (status: Int, body: Data) { try answer() }
    }

    func testAModelListSaysWhenTheProxyFailed() async throws {
        let shared = NetworkProxy.shared, before = shared.currentSetting
        defer { shared.update(before) }
        shared.update("http://127.0.0.1:7890")

        XCTAssertEqual(AccountModelList.failure(status: 407, body: Data(#"{"error":{"code":"insufficient_quota"}}"#.utf8)),
                       .proxy(.authFailed), "a 407 is the proxy's whatever its body says")
        do {
            _ = try await AccountModelList.fetch(base: remote, accessToken: "", http: Answering { (407, Data()) })
            XCTFail("a 407 lists nothing")
        } catch let failure as AccountModelList.Failure { XCTAssertEqual(failure, .proxy(.authFailed)) }
        do {
            _ = try await AccountModelList.fetch(base: remote, accessToken: "", http: Answering { throw URLError(.cannotConnectToHost) })
            XCTFail("an unreachable proxy lists nothing")
        } catch let failure as AccountModelList.Failure { XCTAssertEqual(failure, .proxy(.unreachable)) }
        do {
            _ = try await AccountModelList.fetch(base: remote, accessToken: "", http: Answering { throw URLError(.networkConnectionLost) })
            XCTFail("a cut connection lists nothing")
        } catch let failure as AccountModelList.Failure { XCTAssertEqual(failure, .network, "a cut reply is not the proxy's") }

        shared.update("")
        do {
            _ = try await AccountModelList.fetch(base: remote, accessToken: "", http: Answering { throw URLError(.cannotConnectToHost) })
            XCTFail("an unreachable service lists nothing")
        } catch let failure as AccountModelList.Failure { XCTAssertEqual(failure, .network, "no proxy: it is the service") }
    }

    // MARK: Test calls (Play ModelSetupViewModel.proxyReason, ModelErrorCopy.reason)

    func testATestCallThatFailedAtTheProxyIsNotTheModelsFault() {
        XCTAssertEqual(ModelProbeFailure(HTTPChatModelError.proxy(.unreachable)), .proxy(.unreachable))
        XCTAssertEqual(ModelProbeFailure(HTTPChatModelError.proxy(.authFailed)), .proxy(.authFailed))
        XCTAssertFalse(ModelProbeFailure.proxy(.unreachable).modelSide, "another model would fail the same way")
        XCTAssertFalse(ModelProbeFailure.proxy(.authFailed).serverOrRefused)
    }

    private struct Failing: ChatModelClient {
        let error: Error
        func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String { throw error }
    }

    @MainActor
    func testTheConnectionTestNamesTheProxy() async throws {
        for (error, expected) in [(HTTPChatModelError.proxy(.unreachable), ModelConnectionCheck.Failure.proxy(.unreachable)),
                                  (.proxy(.authFailed), .proxy(.authFailed)), (.transportFailure, .network)] {
            let check = ModelConnectionCheck()
            check.start(client: Failing(error: error), configuration: ModelConfiguration(baseURL: remote, model: "test"), apiKey: "")
            for _ in 0..<100 where check.state == .testing { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(check.state, .failed(expected), "\(error)")
        }
    }

    func testTheErrorsNeverCarryTheAddressOrCredentials() {
        for error in [HTTPChatModelError.proxy(.unreachable), .proxy(.authFailed)] {
            let text = error.localizedDescription
            XCTAssertTrue(text.contains("proxy"), text)
            XCTAssertFalse(text.contains("127.0.0.1") || text.contains("@"), text)
        }
    }
}
