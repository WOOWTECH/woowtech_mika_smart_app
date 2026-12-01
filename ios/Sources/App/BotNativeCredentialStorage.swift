#if WOOWTECHBOT
import AssistantPersistence
import Foundation

/// The real adapter uses Security; tests may inject status/readback failures.
/// Callers serialize native writes with the workspace vault's exclusive lease.
protocol BotNativeKeyStore: LearningKeyStore {
    func replace(_ data: Data, id: String) throws
}
extension LearningKeychainStore: BotNativeKeyStore {}

enum BotNativeCredentialStorage {
    static func decode(_ data: Data?) throws -> BotNativeCredential {
        guard let data, data.count <= 4096,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              Set(object.keys).isSubset(of: ["token", "sessionID", "environmentID"]),
              let token = object["token"], BotNativeHTTP.validToken(token),
              let id = object["sessionID"], UUID(uuidString: id) != nil,
              object["environmentID"].map(validEnvironment) ?? true else { throw BotNativeError.storage }
        return BotNativeCredential(token: token, sessionID: id, environmentID: object["environmentID"])
    }
    static func validEnvironment(_ value: String) -> Bool {
        (1...200).contains(value.utf8.count) && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 58, 95].contains($0)
        }
    }
    static func sameIdentity(_ a: BotNativeCredential, _ b: BotNativeCredential) -> Bool {
        a.token == b.token && UUID(uuidString: a.sessionID) == UUID(uuidString: b.sessionID)
    }
}
#endif
