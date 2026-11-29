import Foundation

/// Android McpAnnotations: what a server says about one of its tools in
/// tools/list's "annotations" (MCP 2025-03-26 ToolAnnotations). Hints only:
/// they never authorize a call, and readOnlyHint counts only on a server whose
/// annotations the user trusts (MCPServerTrust).
public struct MCPToolAnnotations: Equatable, Sendable {
    public var readOnlyHint: Bool?
    public var destructiveHint: Bool?
    public var openWorldHint: Bool?

    public init(readOnlyHint: Bool? = nil, destructiveHint: Bool? = nil, openWorldHint: Bool? = nil) {
        self.readOnlyHint = readOnlyHint; self.destructiveHint = destructiveHint; self.openWorldHint = openWorldHint
    }

    /// Android mcpToolDescriptor: a hint that is not a boolean (JsonPrimitive.booleanOrNull, which also reads
    /// the strings "true" and "false") is absent, and so is everything when "annotations" is not an object.
    init(_ value: JSONValue?) {
        func hint(_ name: String) -> Bool? {
            switch value?[name] {
            case .bool(let flag)?: return flag
            case .string("true")?: return true
            case .string("false")?: return false
            default: return nil
            }
        }
        self.init(readOnlyHint: hint("readOnlyHint"), destructiveHint: hint("destructiveHint"), openWorldHint: hint("openWorldHint"))
    }
}

/// Android McpTrust, saved with each server (McpServerConfig.trust: "restricted" or "trust-annotations",
/// 信任伺服器的唯讀註解). Restricted, the default, ignores the server's read-only hints.
public enum MCPServerTrust: String, Codable, Sendable {
    case restricted
    case trustAnnotations = "trust-annotations"
}

/// The risk Android gives each MCP tool (McpClient.kt mcpApprovalRisk): a destructive tool is irreversible,
/// an open-world one external, a read-only one on a trusted server a read, and every other tool a change.
/// Like Android it never asks before a call (ApprovalPolicy asks only for payments); a change whose result
/// was not read is checked before the answer (MCPConversationRunner, Android AgentLoop's unread change).
public enum MCPToolRisk: String, Sendable {
    case read, change, external, irreversible

    public init(_ annotations: MCPToolAnnotations, trust: MCPServerTrust) {
        if annotations.destructiveHint == true { self = .irreversible }
        else if annotations.openWorldHint == true { self = .external }
        else if annotations.readOnlyHint == true && trust == .trustAnnotations { self = .read }
        else { self = .change }
    }

    /// Android ActionExecutor: an off-screen tool whose declared risk is not Read changes state.
    public var changesState: Bool { self != .read }
}
