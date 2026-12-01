#if DEBUG && targetEnvironment(simulator) && WOOWTECHBOT
import AssistantPersistence
import Foundation

/// A closed, opt-in pairing transport. It cannot be enabled on devices or in Release.
enum BotNativePairingUITestFixture {
    static let flag = "-UITestNativePairSynthetic"
    static let origin = "https://pairing.example.invalid"
    static let code = "23456789ABCD"
    static let token = "omb_sess_" + String(repeating: "x", count: 43)
    static let sessionID = "E0499A88-0EBB-4913-BD6A-AD8E76B28967"
    static let environmentID = "synthetic-environment"

    enum Invalid: Error { case arguments, origin }

    private static func namespace(arguments: [String]) throws -> UUID? {
        guard arguments.contains(where: { $0.hasPrefix(flag) }) else { return nil }
        let required = [flag, "-UITestMode", "-UITestNamespace", "-UITestNativePairDiagnostics"]
        guard required.allSatisfy({ item in arguments.filter { $0 == item }.count == 1 }),
              arguments.filter({ $0.hasPrefix(flag) }).count == 1,
              !arguments.contains(where: { $0.hasPrefix("-Live") || $0.hasPrefix("-UITestLegacyServices") }),
              let index = arguments.firstIndex(of: "-UITestNamespace"), arguments.indices.contains(index + 1),
              let id = UUID(uuidString: arguments[index + 1]),
              id.uuidString.lowercased() == arguments[index + 1].lowercased() else { throw Invalid.arguments }
        return id
    }

    static func keychainService(arguments: [String]) throws -> String? {
        guard let id = try namespace(arguments: arguments) else { return nil }
        return "io.woowtech.assistant.native-pair-fixture." + id.uuidString
    }

    static func http(arguments: [String], origin: BotServiceOrigin) throws -> BotNativeHTTP? {
        guard try namespace(arguments: arguments) != nil else { return nil }
        guard origin.value == Self.origin else { throw Invalid.origin }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BotNativePairingFixtureProtocol.self]
        return BotNativeHTTP(configuration: configuration)
    }
}

/// Captures every request in this session and fails closed for every unexpected request.
/// It never forwards a request, persists a request, or logs a body or credential.
private final class BotNativePairingFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.host == "pairing.example.invalid", components.port == nil,
              components.user == nil, components.password == nil, components.fragment == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil else { return fail() }
        let token = BotNativePairingUITestFixture.token
        let payload: [String: Any]
        let status: Int
        switch (request.httpMethod, components.path, components.query) {
        case ("POST", "/api/auth/pair", nil):
            guard request.value(forHTTPHeaderField: "Authorization") == nil,
                  let body = body(), let object = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  Set(object.keys) == Set(["code", "label"]), let code = object["code"],
                  let label = object["label"], !label.isEmpty, label.utf8.count <= 256 else { return fail() }
            if code == BotNativePairingUITestFixture.code {
                status = 200; payload = ["token": token, "session": ["id": BotNativePairingUITestFixture.sessionID]]
            } else { status = 410; payload = ["error": "rejected"] }
        case ("GET", "/api/auth/session", nil):
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token else { return fail() }
            status = 200; payload = ["kind": "session", "via": "bearer", "id": BotNativePairingUITestFixture.sessionID,
                                     "scopes": ["client"], "environmentId": BotNativePairingUITestFixture.environmentID]
        case ("GET", "/api/bots", "messages=1"):
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token else { return fail() }
            status = 200; payload = ["bots": []]
        default: return fail()
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else { return fail() }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func body() -> Data? {
        if let data = request.httpBody { return data.count <= 2048 ? data : nil }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 512)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { return nil }
            if count == 0 { return data }
            guard data.count + count <= 2048 else { return nil }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    private func fail() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
#endif
