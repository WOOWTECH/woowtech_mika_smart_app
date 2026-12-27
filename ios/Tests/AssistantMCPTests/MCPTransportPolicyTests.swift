import Foundation
import XCTest
import AssistantModels
@testable import AssistantMCP

/// C3 (owner 12/27, Play parity): with local-network HTTP off, as in the App Store app, an MCP server takes HTTPS
/// anywhere and plain HTTP only to this device (`localhost`, `127.0.0.1`), as Play's PlayTransportPolicy. The checks
/// happen before any request, so nothing here reaches a network.
final class MCPTransportPolicyTests: XCTestCase {
    /// Runs `body` with the process-wide switch set, then puts it back for the other tests.
    private func with(localNetworkHTTP: Bool, _ body: () async throws -> Void) async rethrows {
        let saved = ModelTransportPolicy.allowsLocalNetworkHTTP
        ModelTransportPolicy.allowsLocalNetworkHTTP = localNetworkHTTP
        defer { ModelTransportPolicy.allowsLocalNetworkHTTP = saved }
        try await body()
    }

    func testALocalNetworkHTTPServerIsRefusedBeforeAnyRequestWhenOff() async throws {
        try await with(localNetworkHTTP: false) {
            for address in ["http://192.168.1.10:8123/mcp", "http://10.0.0.2/mcp", "http://nas.local/mcp", "http://[::1]:8123/mcp"] {
                let client = MCPClient(endpoint: try XCTUnwrap(URL(string: address)))
                do {
                    _ = try await client.initialize()
                    XCTFail("\(address) was not refused")
                } catch let error as MCPError {
                    XCTAssertEqual(error, .invalidEndpoint, address)
                }
            }
        }
    }

    func testTheLegacySSEEndpointStaysOnThisDeviceWhenOff() async throws {
        let lan = try XCTUnwrap(URL(string: "http://192.168.1.10:8123/mcp_server/sse"))
        let device = try XCTUnwrap(URL(string: "http://127.0.0.1:8123/mcp_server/sse"))
        let secure = try XCTUnwrap(URL(string: "https://192.168.1.10:8123/mcp_server/sse"))
        await with(localNetworkHTTP: false) {
            XCTAssertNil(MCPLegacySSEChannel.postEndpoint("/mcp_server/messages/abc", base: lan))
            XCTAssertEqual(MCPLegacySSEChannel.postEndpoint("/mcp_server/messages/abc", base: device)?.absoluteString,
                           "http://127.0.0.1:8123/mcp_server/messages/abc")
            XCTAssertEqual(MCPLegacySSEChannel.postEndpoint("/mcp_server/messages/abc", base: secure)?.absoluteString,
                           "https://192.168.1.10:8123/mcp_server/messages/abc", "HTTPS to the local network is fine")
        }
        await with(localNetworkHTTP: true) {
            XCTAssertEqual(MCPLegacySSEChannel.postEndpoint("/mcp_server/messages/abc", base: lan)?.absoluteString,
                           "http://192.168.1.10:8123/mcp_server/messages/abc")
        }
    }
}
