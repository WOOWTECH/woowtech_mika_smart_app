import Foundation

/// Only the verifier can construct this proof; a successful exchange alone is insufficient.
public struct BotVerifiedNativeConnection {
    public let origin: BotServiceOrigin
    public let credential: BotNativeCredential
    fileprivate init(origin: BotServiceOrigin, credential: BotNativeCredential) {
        self.origin = origin; self.credential = credential
    }
}

public enum BotNativeVerification {
    // The list needs only bot identity. Explicit pagination avoids downloading its full history.
    public static let botListPath = "/api/bots?messages=1"

    public static func session(origin: BotServiceOrigin, credential: BotNativeCredential,
                               http: BotNativeHTTP) async throws -> BotNativeCredential {
        let data = try await http.request(origin: origin, path: "/api/auth/session", token: credential.token)
        guard let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              result["kind"] as? String == "session", result["via"] as? String == "bearer",
              (result["id"] as? String)?.lowercased() == credential.sessionID.lowercased(),
              let scopes = result["scopes"] as? [String], scopes.contains("client"),
              let environment = result["environmentId"] as? String,
              (1...200).contains(environment.utf8.count), environment.utf8.allSatisfy({
                  (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 58, 95].contains($0)
              }), credential.environmentID == nil || credential.environmentID == environment
        else { throw BotNativeError.rejected }
        return BotNativeCredential(token: credential.token, sessionID: credential.sessionID, environmentID: environment)
    }

    public static func connection(origin: BotServiceOrigin, credential: BotNativeCredential,
                                  http: BotNativeHTTP) async throws -> BotVerifiedNativeConnection {
        let checked = try await session(origin: origin, credential: credential, http: http)
        let data = try await http.request(origin: origin, path: botListPath, token: checked.token)
        guard let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let bots = result["bots"] as? [[String: Any]], bots.allSatisfy({ bot in
                  guard let id = bot["id"] as? String, let thread = bot["threadId"] as? String,
                        bot["name"] is String else { return false }
                  return validID(id) && validID(thread)
              }) else { throw BotNativeError.invalidResponse }
        try Task.checkCancellation()
        return BotVerifiedNativeConnection(origin: origin, credential: checked)
    }

    private static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }
}
