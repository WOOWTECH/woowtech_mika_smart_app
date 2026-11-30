#if !MCP_SMOKE
import AssistantModels
import Foundation
import XCTest
@testable import AssistantMCP

/// b17: Android's read/change classification of MCP tools (McpClient.kt mcpApprovalRisk, McpClientTest) and the one
/// place its product path uses it, the unread-change reminder before the answer (AgentLoop). Nothing asks the user.
final class MCPToolSafetyTests: XCTestCase {
    private static let schema: JSONValue = .object(["type": .string("object")])
    private static let finish = #"{"action":"finish","answer":"done"}"#

    /// A server whose calls answer from a script, recording what ran.
    private actor Server: MCPConversationExecuting {
        private var results: [JSONValue]
        private(set) var calls: [MCPConversationAction] = []
        init(_ results: [JSONValue]) { self.results = results }
        func callAuthorizedTool(name: String, arguments: JSONValue) throws -> JSONValue {
            calls.append(.callTool(name: name, arguments: arguments))
            return results.isEmpty ? Server.text("ok") : results.removeFirst()
        }
        func readResource(uri: String) throws -> JSONValue {
            calls.append(.readResource(uri: uri))
            return .object(["contents": .array([])])
        }
        static func text(_ text: String) -> JSONValue {
            .object(["content": .array([.object(["type": .string("text"), "text": .string(text)])])])
        }
    }

    private static func tool(_ name: String, _ annotations: MCPToolAnnotations = MCPToolAnnotations()) -> MCPTool {
        MCPTool(name: name, inputSchema: schema, annotations: annotations)
    }

    private static func call(_ name: String) -> String {
        #"{"action":"call_tool","name":"\#(name)","arguments":{}}"#
    }

    /// Android's table, including McpClientTest: restricted reads every hint-less or read-only tool as a change.
    func testClassificationMatchesAndroid() {
        let read = MCPToolAnnotations(readOnlyHint: true)
        XCTAssertEqual(MCPToolRisk(read, trust: .restricted), .change, "restricted does not believe readOnlyHint")
        XCTAssertEqual(MCPToolRisk(read, trust: .trustAnnotations), .read)
        XCTAssertEqual(MCPToolRisk(MCPToolAnnotations(), trust: .trustAnnotations), .change, "no hint is a change")
        XCTAssertEqual(MCPToolRisk(MCPToolAnnotations(readOnlyHint: false), trust: .trustAnnotations), .change)
        XCTAssertEqual(MCPToolRisk(MCPToolAnnotations(readOnlyHint: true, destructiveHint: true), trust: .trustAnnotations),
                       .irreversible, "destructive first")
        XCTAssertEqual(MCPToolRisk(MCPToolAnnotations(readOnlyHint: true, openWorldHint: true), trust: .trustAnnotations),
                       .external, "then open world")
        XCTAssertEqual(MCPToolRisk(MCPToolAnnotations(destructiveHint: false, openWorldHint: false), trust: .restricted), .change)
        XCTAssertTrue(MCPToolRisk.change.changesState && MCPToolRisk.external.changesState && MCPToolRisk.irreversible.changesState)
        XCTAssertFalse(MCPToolRisk.read.changesState)
        XCTAssertEqual(MCPServerTrust(rawValue: "trust-annotations"), .trustAnnotations, "Android's saved value")
        XCTAssertEqual(MCPTransportKind(rawValue: "http-sse"), .legacySSE)
        XCTAssertEqual(MCPTransportKind(rawValue: "streamable-http"), .streamableHTTP)
    }

    /// Android booleanOrNull: booleans and the strings "true"/"false"; anything else, or no object, is no hint.
    func testAnnotationsParseLikeAndroid() {
        let parsed = MCPToolAnnotations(.object(["readOnlyHint": .bool(true), "destructiveHint": .string("false"),
                                                 "openWorldHint": .number(1), "title": .string("x")]))
        XCTAssertEqual(parsed, MCPToolAnnotations(readOnlyHint: true, destructiveHint: false, openWorldHint: nil))
        XCTAssertEqual(MCPToolAnnotations(.string("readOnly")), MCPToolAnnotations())
        XCTAssertEqual(MCPToolAnnotations(nil), MCPToolAnnotations())
        XCTAssertEqual(MCPToolAnnotations(.object(["readOnlyHint": .string("yes")])), MCPToolAnnotations())
    }

    /// The hints never reach the model: the catalog JSON is what it was.
    func testAnnotationsStayOutOfTheCatalog() throws {
        let plain = MCPTool(name: "t", description: "d", inputSchema: MCPToolSafetyTests.schema)
        let hinted = MCPTool(name: "t", description: "d", inputSchema: MCPToolSafetyTests.schema,
                             annotations: MCPToolAnnotations(readOnlyHint: true, destructiveHint: false))
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        XCTAssertEqual(try encoder.encode(hinted), try encoder.encode(plain))
        XCTAssertNotEqual(hinted, plain)
        let decoded = try JSONDecoder().decode(MCPTool.self, from: encoder.encode(hinted))
        XCTAssertEqual(decoded, plain, "decoding knows no hints")
    }

    /// The combined catalog classifies by each server's trust; resources are reads; SSE servers say so.
    func testCatalogRiskAndTransport() async throws {
        let hinted = MCPToolSafetyTests.tool("lookup", MCPToolAnnotations(readOnlyHint: true))
        let trusted = MCPServerOffer(key: "0a11ce00", name: "Trusted", tools: [hinted, MCPToolSafetyTests.tool("write")],
                                     resources: [MCPResource(uri: "doc://a", name: "A")], executor: Server([]),
                                     transport: .legacySSE, trust: .trustAnnotations)
        let restricted = MCPServerOffer(key: "0b0b0b00", name: "Restricted", tools: [hinted], resources: [], executor: Server([]))
        let catalog = MCPCombinedCatalog(servers: [trusted, restricted])
        let names = catalog.tools.map(\.name)
        XCTAssertEqual(names, ["mcp_0a11ce00__lookup", "mcp_0a11ce00__write", "mcp_0b0b0b00__lookup"])
        XCTAssertEqual(catalog.risk(of: .callTool(name: names[0], arguments: .object([:]))), .read)
        XCTAssertEqual(catalog.risk(of: .callTool(name: names[1], arguments: .object([:]))), .change)
        XCTAssertEqual(catalog.risk(of: .callTool(name: names[2], arguments: .object([:]))), .change, "the same hint, not trusted")
        XCTAssertEqual(catalog.risk(of: .readResource(uri: "doc://a")), .read)
        XCTAssertNil(catalog.risk(of: .callTool(name: "mcp_unknown__x", arguments: .object([:]))))
        XCTAssertEqual(catalog.tools[0].description, "Configured MCP server: \"Trusted\"; transport: SSE.\n",
                       "Android McpProvenance names the transport")
        XCTAssertTrue(catalog.tools[2].description?.hasPrefix("Configured MCP server: \"Restricted\"; transport: HTTP.\n") == true)
        XCTAssertFalse(catalog.catalogJSON()?.contains("readOnlyHint") ?? true, "the model never sees the hints")
    }

    /// tools/list's annotations reach MCPTool over Streamable HTTP.
    func testClientReadsAnnotations() async throws {
        let scenario = MCPProtocolFixture.Scenario { _, body, _ in
            if let reply = try MCPClientChecks.initialized(body) { return reply }
            return try .result(.object(["tools": .array([
                .object(["name": .string("a"), "inputSchema": MCPToolSafetyTests.schema,
                         "annotations": .object(["readOnlyHint": .bool(true), "openWorldHint": .bool(false)])]),
                .object(["name": .string("b"), "inputSchema": MCPToolSafetyTests.schema, "annotations": .string("broken")])
            ])]), request: body)
        }
        let endpoint = MCPProtocolFixture.register(scenario)
        defer { MCPProtocolFixture.remove(endpoint) }
        let client = MCPClient(endpoint: endpoint, configuration: MCPProtocolFixture.configuration())
        _ = try await client.initialize()
        let tools = try await client.listTools()
        XCTAssertEqual(tools.map(\.annotations), [MCPToolAnnotations(readOnlyHint: true, openWorldHint: false), MCPToolAnnotations()])
    }

    // MARK: The unread change (Android AgentLoop: "The result of the last action has not been read yet")

    private func run(_ replies: [String], results: [JSONValue], tools: [MCPTool], trust: MCPServerTrust = .restricted,
                     limits: MCPConversationLimits = MCPConversationLimits()) async throws
        -> (result: MCPConversationResult, inputs: [[ModelMessage]], calls: [MCPConversationAction]) {
        let server = Server(results)
        let catalog = MCPCombinedCatalog(servers: [MCPServerOffer(key: "0a11ce00", name: "Fixture", tools: tools,
                                                                  resources: [MCPResource(uri: "doc://a", name: "A")],
                                                                  executor: server, trust: trust)])
        let model = MCPConversationChecks.Model(replies)
        let result = try await MCPConversationRunner(client: model).run(
            messages: [.init(role: "user", content: "Turn the light on.")], configuration: MCPConversationChecks.configuration,
            apiKey: "fixture-not-a-key", tools: catalog.tools, resources: catalog.resources, executor: catalog, limits: limits)
        return (result, await model.inputs, await server.calls)
    }

    private static let empty: JSONValue = .object(["content": .array([])])
    private static let write = "mcp_0a11ce00__write"
    private static let lookup = "mcp_0a11ce00__lookup"

    func testUnreadChangeIsCheckedOnceBeforeTheAnswer() async throws {
        let (result, inputs, calls) = try await run([MCPToolSafetyTests.call(MCPToolSafetyTests.write), MCPToolSafetyTests.finish, MCPToolSafetyTests.finish],
                                                    results: [MCPToolSafetyTests.empty], tools: [MCPToolSafetyTests.tool("write")])
        XCTAssertEqual(result.stopReason, .finished)
        XCTAssertEqual(result.modelCallCount, 3, "one more model call for the reminder")
        XCTAssertEqual(calls.count, 1, "the reminder runs nothing")
        XCTAssertEqual(inputs[2].last?.content, MCPConversationRunner.unreadChangeFeedback)
        XCTAssertEqual(inputs[2].dropLast().last?.content, MCPToolSafetyTests.finish, "the model reads its own answer, then the reminder")
        XCTAssertTrue(inputs[1].allSatisfy { $0.content != MCPConversationRunner.unreadChangeFeedback })
    }

    func testReadResultsNeedNoReminder() async throws {
        // A change whose own result has text was read with it.
        var run1 = try await run([MCPToolSafetyTests.call(MCPToolSafetyTests.write), MCPToolSafetyTests.finish], results: [Server.text("Light on.")], tools: [MCPToolSafetyTests.tool("write")])
        XCTAssertEqual(run1.result.modelCallCount, 2)
        // structuredContent alone is a result too (Android's mcpToolResult falls back to it).
        run1 = try await run([MCPToolSafetyTests.call(MCPToolSafetyTests.write), MCPToolSafetyTests.finish], results: [.object(["content": .array([]), "structuredContent": .object([:])])],
                             tools: [MCPToolSafetyTests.tool("write")])
        XCTAssertEqual(run1.result.modelCallCount, 2)
        // A trusted read-only tool changes nothing, even with an empty result.
        let read = try await run([MCPToolSafetyTests.call(MCPToolSafetyTests.lookup), MCPToolSafetyTests.finish], results: [MCPToolSafetyTests.empty],
                                 tools: [MCPToolSafetyTests.tool("lookup", MCPToolAnnotations(readOnlyHint: true))], trust: .trustAnnotations)
        XCTAssertEqual(read.result.modelCallCount, 2)
        // A later read with text reads the change.
        let later = try await run([MCPToolSafetyTests.call(MCPToolSafetyTests.write), MCPToolSafetyTests.call(MCPToolSafetyTests.lookup), MCPToolSafetyTests.finish], results: [MCPToolSafetyTests.empty, Server.text("on")],
                                  tools: [MCPToolSafetyTests.tool("write"), MCPToolSafetyTests.tool("lookup", MCPToolAnnotations(readOnlyHint: true))],
                                  trust: .trustAnnotations)
        XCTAssertEqual(later.result.modelCallCount, 3)
        // So does a resource read.
        let resource = try await run([MCPToolSafetyTests.call(MCPToolSafetyTests.write), #"{"action":"read_resource","uri":"doc://a"}"#, MCPToolSafetyTests.finish],
                                     results: [MCPToolSafetyTests.empty], tools: [MCPToolSafetyTests.tool("write")])
        XCTAssertEqual(resource.result.modelCallCount, 3)
        // A change that failed changed nothing to read.
        let failed = try await run([MCPToolSafetyTests.call(MCPToolSafetyTests.write), MCPToolSafetyTests.finish],
                                   results: [.object(["isError": .bool(true), "content": .array([])])], tools: [MCPToolSafetyTests.tool("write")])
        XCTAssertEqual(failed.result.modelCallCount, 2)
    }

    func testRestrictedReadOnlyToolCountsAsAChangeAndTheLastCallDecides() async throws {
        // Restricted: the read-only hint does not count, so an empty result is an unread change.
        let restricted = try await run([MCPToolSafetyTests.call(MCPToolSafetyTests.lookup), MCPToolSafetyTests.finish, MCPToolSafetyTests.finish], results: [MCPToolSafetyTests.empty],
                                       tools: [MCPToolSafetyTests.tool("lookup", MCPToolAnnotations(readOnlyHint: true))])
        XCTAssertEqual(restricted.result.modelCallCount, 3)
        // A read first does not cover a change after it.
        let order = try await run([MCPToolSafetyTests.call(MCPToolSafetyTests.lookup), MCPToolSafetyTests.call(MCPToolSafetyTests.write), MCPToolSafetyTests.finish, MCPToolSafetyTests.finish],
                                  results: [Server.text("off"), MCPToolSafetyTests.empty],
                                  tools: [MCPToolSafetyTests.tool("write"), MCPToolSafetyTests.tool("lookup", MCPToolAnnotations(readOnlyHint: true))],
                                  trust: .trustAnnotations)
        XCTAssertEqual(order.result.modelCallCount, 4)
    }

    func testNoReminderWithoutModelCallsOrClassification() async throws {
        // The last model call answers as it is.
        let limited = try await run([MCPToolSafetyTests.call(MCPToolSafetyTests.write), MCPToolSafetyTests.finish], results: [MCPToolSafetyTests.empty], tools: [MCPToolSafetyTests.tool("write")],
                                    limits: MCPConversationLimits(maximumModelCalls: 2))
        XCTAssertEqual(limited.result.stopReason, .finished)
        XCTAssertEqual(limited.result.modelCallCount, 2)
        // An executor that does not classify (a bare client) is not checked.
        let command = try MCPConversationChecks.call()
        let model = MCPConversationChecks.Model([command, MCPToolSafetyTests.finish])
        let bare = try await MCPConversationRunner(client: model).run(
            messages: [.init(role: "user", content: "Echo.")], configuration: MCPConversationChecks.configuration,
            apiKey: "fixture-not-a-key", tools: [MCPConversationChecks.tool], executor: MCPConversationChecks.Executor([MCPToolSafetyTests.empty]))
        XCTAssertEqual(bare.modelCallCount, 2)
    }
}

#endif
