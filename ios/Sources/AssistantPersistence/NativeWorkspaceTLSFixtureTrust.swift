#if DEBUG && canImport(Darwin) && (os(macOS) || targetEnvironment(simulator))
import Foundation
import Security

/// Internal fixture-only authority. It does not alter system trust.
struct NativeWorkspaceTLSFixtureTrust {
    let authority: SecCertificate
    var onEvaluation: ((Bool) -> Void)? = nil
    /// Fixed local fixture stages only; never includes challenge data.
    var onStage: ((String) -> Void)? = nil
    private static let hosts: Set<String> = [
        "fixture.example.invalid", "wrong.fixture.example.invalid", "untrusted.fixture.example.invalid"
    ]

    func evaluate(_ challenge: URLAuthenticationChallenge) -> URLCredential? {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust else { onStage?("trust_not_server"); return nil }
        guard Self.hosts.contains(space.host.lowercased()) else { onStage?("trust_host_rejected"); return nil }
        guard space.port == 443 else { onStage?("trust_port_rejected"); return nil }
        guard let trust = space.serverTrust else { onStage?("trust_missing"); return nil }
        guard SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, space.host as CFString)) == errSecSuccess else {
            onStage?("trust_policy_error"); return nil
        }
        guard SecTrustSetAnchorCertificates(trust, [authority] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess else {
            onStage?("trust_anchor_error"); return nil
        }
        guard SecTrustEvaluateWithError(trust, nil) else { onStage?("trust_evaluation_failed"); return nil }
        onStage?("trust_accepted")
        return URLCredential(trust: trust)
    }
}

extension NativeWorkspaceDownloadTransport {
    @objc public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                          completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let fixtureTrust else { completionHandler(.performDefaultHandling, nil); return }
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.performDefaultHandling, nil); return
        }
        fixtureTrust.onStage?("trust_challenge")
        let credential = fixtureTrust.evaluate(challenge)
        fixtureTrust.onEvaluation?(credential != nil)
        guard let credential else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, credential)
    }

    @objc public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let report = fixtureTrust?.onStage else { return }
        guard let error else { report("task_completed"); return }
        guard let urlError = error as? URLError else { report("task_other_error"); return }
        switch urlError.code {
        case .cannotFindHost, .dnsLookupFailed: report("task_dns_error")
        case .cannotConnectToHost: report("task_connect_error")
        case .timedOut: report("task_timeout")
        case .secureConnectionFailed: report("task_tls_error")
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateHasBadDate, .serverCertificateNotYetValid: report("task_certificate_error")
        case .networkConnectionLost: report("task_connection_lost")
        case .cancelled: report("task_cancelled")
        default: report("task_other_url_error")
        }
    }
}
#endif
