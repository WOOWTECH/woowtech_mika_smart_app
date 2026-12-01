import CoreFoundation
import Foundation

/// Draft v1 errors. Error messages and transport details are deliberately not part of this model.
public enum NativeWorkspaceError: String, Error, Equatable {
    case unsupportedVersion = "UNSUPPORTED_VERSION"
    case untrustedFrame = "UNTRUSTED_FRAME"
    case staleContext = "STALE_CONTEXT"
    case sessionEnded = "SESSION_ENDED"
    case environmentChanged = "ENVIRONMENT_CHANGED"
    case forbiddenRoute = "FORBIDDEN_ROUTE"
    case invalidRequest = "INVALID_REQUEST"
    case busy = "BUSY"
    case tooLarge = "TOO_LARGE"
    case cancelled = "CANCELLED"
    case tlsFailure = "TLS_FAILURE"
    case redirectRefused = "REDIRECT_REFUSED"
    case networkFailure = "NETWORK_FAILURE"
    case unsupportedOperation = "UNSUPPORTED_OPERATION"
    case unsupportedMediaType = "UNSUPPORTED_MEDIA_TYPE"
    case unsupportedRoutePolicy = "UNSUPPORTED_ROUTE_POLICY"
}

/// Local iOS policy only. The server has not advertised or negotiated these limits.
/// Enforcement belongs to each transport before that capability is advertised.
public struct NativeWorkspaceLimits: Equatable {
    public let requestBytes = 1_048_576
    public let responseBytes = 2_097_152
    public let chunkBytes = 65_536
    public let fileBytes = 67_108_864
    public let absoluteBytes = 104_857_600
    public let transfers = 2
    public let requests = 8
    public let events = 1
    public let queuedSSEBytes = 262_144
    public let sseFrameBytes = 1_048_576
    public let timeoutMilliseconds = 30_000
    public let idleMilliseconds = 60_000
    public let requestHeaderBytes = 4_096
    public let responseHeaderBytes = 8_192
    public let headerValueBytes = 2_048

    public init() {}
}

/// Native hello result. Wire encoding and capability negotiation must follow the
/// agreed contract; this independent policy layer advertises no capabilities.
public struct NativeWorkspaceHello {
    public let context: UUID
    public let limits: NativeWorkspaceLimits
    public let routePolicy: String
    public let capabilities: [String]

    init(context: UUID) {
        self.context = context; limits = NativeWorkspaceLimits()
        routePolicy = "woow.native-workspace.core.v1.1"; capabilities = []
    }
}

/// Only the envelope is decoded here. Operation arguments are untrusted and must
/// be independently validated against the eventual server contract before use.
public struct NativeWorkspaceEnvelope {
    public let id: String
    public let operation: String
    public let context: UUID?
    public let arguments: [String: Any]

    public init(body: Any) throws {
        guard let object = body as? [String: Any],
              let version = Self.integer(object["v"]),
              let id = object["id"] as? String,
              (1...64).contains(id.utf8.count), id.utf8.allSatisfy({ $0 < 128 }),
              let operation = object["op"] as? String, !operation.isEmpty,
              let arguments = object["args"] as? [String: Any] else {
            throw NativeWorkspaceError.invalidRequest
        }
        guard version == 1 else { throw NativeWorkspaceError.unsupportedVersion }
        let context: UUID?
        if operation == "hello" {
            guard Set(object.keys) == Set(["v", "id", "op", "args"]),
                  Set(arguments.keys) == Set(["rendererProtocol"]),
                  let renderer = Self.integer(arguments["rendererProtocol"]) else {
                throw NativeWorkspaceError.invalidRequest
            }
            guard renderer == 1 else { throw NativeWorkspaceError.unsupportedVersion }
            context = nil
        } else {
            guard Set(object.keys) == Set(["v", "id", "context", "op", "args"]),
                  let raw = object["context"] as? String, let parsed = UUID(uuidString: raw) else {
                throw NativeWorkspaceError.invalidRequest
            }
            context = parsed
        }
        self.id = id; self.operation = operation; self.context = context; self.arguments = arguments
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue.rounded() == number.doubleValue,
              number.doubleValue >= Double(Int32.min), number.doubleValue <= Double(Int32.max) else { return nil }
        return number.intValue
    }
}
