#if DEBUG && canImport(Darwin) && (os(macOS) || targetEnvironment(simulator))
import Foundation
import Security

/// Internal fixture-only authority. It does not alter system trust.
struct NativeWorkspaceTLSFixtureTrust {
    let authority: SecCertificate
    var onEvaluation: ((Bool) -> Void)? = nil
    private static let hosts: Set<String> = [
        "fixture.example.invalid", "wrong.fixture.example.invalid", "untrusted.fixture.example.invalid"
    ]

    func evaluate(_ challenge: URLAuthenticationChallenge) -> URLCredential? {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              Self.hosts.contains(space.host.lowercased()), space.port == 443, let trust = space.serverTrust,
              SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, space.host as CFString)) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust, [authority] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else { return nil }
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
        let credential = fixtureTrust.evaluate(challenge)
        fixtureTrust.onEvaluation?(credential != nil)
        guard let credential else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, credential)
    }
}
#endif
