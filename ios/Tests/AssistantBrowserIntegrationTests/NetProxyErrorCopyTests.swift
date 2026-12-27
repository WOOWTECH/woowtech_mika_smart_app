#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import AssistantMCP
import AssistantModels
import XCTest
@testable import WoowAssistant

/// B7's error half (docs/play-parity-20261227/platform-diff.md): where a request failed on the way through the network
/// proxy, Play 0.1.37-play.10 says net_proxy_unreachable or net_proxy_auth_failed in place of the service's reason
/// (ModelErrorCopy.failure, reason and listFailure; ModelSetupViewModel.proxyReason). Its words, in both languages.
@MainActor final class NetProxyErrorCopyTests: XCTestCase {
    private let zh = AppLocalizer(language: .traditionalChinese)
    private let en = AppLocalizer(language: .english)

    func testPlaysTwoSentences() {
        XCTAssertEqual(zh.text(.netProxyUnreachable), "連不上網路代理，或代理沒有轉送這個請求。請檢查代理是否開著、設定 › 網路代理 裡的位址是否正確。")
        XCTAssertEqual(zh.text(.netProxyAuthFailed), "網路代理拒絕了帳號或密碼，請在 設定 › 網路代理 裡檢查。")
        XCTAssertEqual(en.text(.netProxyUnreachable),
                       "Couldn’t reach the network proxy, or it didn’t pass the request on. Check that the proxy is running and that the address in Settings › Network proxy is right.")
        XCTAssertEqual(en.text(.netProxyAuthFailed), "The network proxy rejected the user name or password. Check them in Settings › Network proxy.")
    }

    /// ModelErrorCopy.failure: a chat that ended at the proxy says only the proxy's sentence.
    func testAChatThatFailedAtTheProxySaysOnlyThat() {
        XCTAssertEqual(ChatModelFailure(HTTPChatModelError.proxy(.unreachable))?.text, .netProxyUnreachable)
        XCTAssertEqual(ChatModelFailure(HTTPChatModelError.proxy(.authFailed))?.text, .netProxyAuthFailed)
        XCTAssertEqual(ChatModelFailure(HTTPChatModelError.transportFailure)?.text, .chatModelFailedNetwork, "no proxy: as before")
        XCTAssertEqual(ChatSession.proxyFailureText(.modelProxyUnreachable), .netProxyUnreachable, "the MCP step's model call")
        XCTAssertEqual(ChatSession.proxyFailureText(.modelProxyAuthFailed), .netProxyAuthFailed)
        XCTAssertNil(ChatSession.proxyFailureText(.modelTransportFailed))
        XCTAssertNil(ChatSession.proxyFailureText(nil))
    }

    /// ModelErrorCopy.listFailure: ListFailure.ProxyUnreachable and ProxyAuth, without a status.
    func testAModelListThatFailedAtTheProxySaysSo() {
        XCTAssertEqual(ModelAccountSignIn.listFailureText(AccountModelList.Failure.proxy(.unreachable)),
                       ModelListFailure(reason: .netProxyUnreachable))
        XCTAssertEqual(ModelAccountSignIn.listFailureText(AccountModelList.Failure.proxy(.authFailed)),
                       ModelListFailure(reason: .netProxyAuthFailed))
        XCTAssertEqual(ModelAccountSignIn.listFailureText(AccountModelList.Failure.network), ModelListFailure(reason: .listErrorNetwork))
    }

    /// model_probe_failed with proxyReason; the single connection test and the speech trial give the same reason.
    func testATestCallThatFailedAtTheProxySaysSo() {
        XCTAssertEqual(zh.probeFailure("m", .proxy(.unreachable), example: .modelExampleCompat),
                       zh.text(.modelProbeFailed(model: "m", reason: zh.text(.netProxyUnreachable))))
        XCTAssertEqual(en.probeReason(.proxy(.authFailed)), en.text(.netProxyAuthFailed))
        XCTAssertEqual(ModelConnectionCheck.Failure.proxy(.unreachable).reason, .netProxyUnreachable)
        XCTAssertEqual(ModelConnectionCheck.Failure.proxy(.authFailed).reason, .netProxyAuthFailed)
        XCTAssertEqual(SpeechProviderPicker.problem(SpeechProviderError.proxy(.authFailed), model: "m"), .failed(.proxy(.authFailed)))
    }
}
#endif
