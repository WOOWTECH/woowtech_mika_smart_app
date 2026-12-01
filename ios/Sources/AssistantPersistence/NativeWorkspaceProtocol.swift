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

public enum NativeWorkspaceProtocolProfile {
    public static let core = "woow.native-workspace.core.v1.2"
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
    public let operations: [String]

    init(context: UUID) {
        self.context = context; limits = NativeWorkspaceLimits()
        routePolicy = NativeWorkspaceProtocolProfile.core; capabilities = []; operations = []
    }
}

/// Only the envelope is decoded here. The adapter must first validate the native
/// source snapshot before reading, serializing, or logging the sender's body.
/// Arguments are untrusted and need separate validation against the route contract.
public struct NativeWorkspaceEnvelope {
    public let id: String
    public let operation: String
    public let context: UUID?
    public let arguments: [String: Any]

    public init(body: Any) throws {
        guard let object = body as? [String: Any],
              let version = Self.integer(object["v"]),
              let id = object["id"] as? String,
              Self.visibleIdentifier(id),
              let operation = object["op"] as? String, Self.visibleIdentifier(operation),
              let arguments = object["args"] as? [String: Any] else {
            throw NativeWorkspaceError.invalidRequest
        }
        guard version == 1 else { throw NativeWorkspaceError.unsupportedVersion }
        let context: UUID?
        if operation == "hello" {
            guard Set(object.keys) == Set(["v", "id", "op", "args"]),
                  Set(arguments.keys) == Set(["rendererProtocol", "routePolicy"]),
                  let renderer = Self.integer(arguments["rendererProtocol"]),
                  let requestedPolicy = arguments["routePolicy"] as? String else {
                throw NativeWorkspaceError.invalidRequest
            }
            guard renderer == 1 else { throw NativeWorkspaceError.unsupportedVersion }
            // The renderer's requested policy is not proof of server identity.
            guard requestedPolicy == NativeWorkspaceProtocolProfile.core else { throw NativeWorkspaceError.unsupportedRoutePolicy }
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

    /// Identifiers are 1–64 bytes of visible ASCII, U+0021 through U+007E.
    private static func visibleIdentifier(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count) && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue.rounded() == number.doubleValue,
              number.doubleValue >= Double(Int32.min), number.doubleValue <= Double(Int32.max) else { return nil }
        return number.intValue
    }
}
