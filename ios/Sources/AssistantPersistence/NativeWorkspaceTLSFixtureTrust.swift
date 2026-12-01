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

    /// Called only from the DEBUG fixture catch, before transport error mapping.
    func recordTransportFailure(_ error: Error) { onStage?(Self.errorStage(error, prefix: "catch")) }

    fileprivate static func errorStage(_ error: Error?, prefix: String) -> String {
        guard let error else { return prefix + "_completed" }
        guard let urlError = error as? URLError else { return prefix + "_other_error" }
        let category: String
        switch urlError.code {
        case .cannotFindHost, .dnsLookupFailed: category = "dns_error"
        case .cannotConnectToHost: category = "connect_error"
        case .timedOut: category = "timeout"
        case .secureConnectionFailed: category = "tls_error"
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateHasBadDate, .serverCertificateNotYetValid: category = "certificate_error"
        case .clientCertificateRequired, .clientCertificateRejected: category = "client_certificate_error"
        case .appTransportSecurityRequiresSecureConnection: category = "ats_error"
        case .networkConnectionLost: category = "connection_lost"
        case .cancelled: category = "cancelled"
        default: category = "other_url_error"
        }
        return prefix + "_" + category
    }
}

extension NativeWorkspaceDownloadTransport {
    @objc public func urlSession(_ session: URLSession, task: URLSessionTask,
                                 didReceive challenge: URLAuthenticationChallenge,
                                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            fixtureTrust?.onStage?("task_trust_challenge")
        }
        // Use the identical host, SSL hostname policy and per-fixture CA checks
        // for either callback. Non-fixture challenges retain default handling.
        urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }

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
        report(NativeWorkspaceTLSFixtureTrust.errorStage(error, prefix: "task"))
    }
}
#endif
