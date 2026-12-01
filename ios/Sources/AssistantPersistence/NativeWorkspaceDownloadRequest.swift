import Foundation

/// Fixed failures only: no server response body, reference or credential is exposed.
public enum NativeWorkspaceDownloadError: Error, Equatable {
    case invalidRequest
    case unsupportedOperation
    case sessionEnded(httpStatus: Int)
    case downloadRefused(httpStatus: Int)
    case unexpectedStatus(httpStatus: Int)
    case redirectRefused
    case invalidResponse
    case unsupportedMediaType
    case tooLarge
    case lengthMismatch
    case cancelled
    case networkFailure
}

/// A message-granted reference is sent as-is to the server, never resolved locally.
public struct NativeWorkspaceDownloadRequest {
    public let threadID: String
    public let messageID: String
    public let reference: String

    public init(threadID: String, messageID: String, requestJSON: Data) throws {
        guard Self.validID(threadID), Self.validID(messageID), requestJSON.count <= 1_048_576,
              let decoded = try? JSONSerialization.jsonObject(with: requestJSON),
              let object = decoded as? [String: Any] else { throw NativeWorkspaceDownloadError.invalidRequest }
        guard Set(object.keys).isSubset(of: ["path"]) else { throw NativeWorkspaceDownloadError.unsupportedOperation }
        guard let reference = object["path"] as? String,
              !reference.isEmpty, reference.utf8.count <= 2048,
              !reference.unicodeScalars.contains(where: { $0.value < 32 || (127...159).contains($0.value) }),
              !reference.lowercased().hasPrefix("http:"), !reference.lowercased().hasPrefix("https:") else {
            throw NativeWorkspaceDownloadError.invalidRequest
        }
        self.threadID = threadID
        self.messageID = messageID
        self.reference = reference
    }

    public var route: String { "/api/threads/\(threadID)/messages/\(messageID)/file" }
    public func body() throws -> Data {
        try JSONSerialization.data(withJSONObject: ["path": reference])
    }

    private static func validID(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count) && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }
}
