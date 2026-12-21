import XCTest
@testable import IOSLocalLLM

final class MCPClientTests: XCTestCase {
    func testProtocolVersionOrderingAndStatelessFlag() {
        XCTAssertTrue(MCPProtocolVersion.v2026_07_28.isStateless)
        XCTAssertFalse(MCPProtocolVersion.v2025_11_25.isStateless)
        XCTAssertTrue(MCPProtocolVersion.v2025_11_25 > MCPProtocolVersion.v2025_06_18)
        XCTAssertTrue(MCPProtocolVersion.v2025_06_18 > MCPProtocolVersion.v2024_11_05)
    }

    func testSSEParserAndURITemplate() {
        var parser = MCPSSEParser()
        let events = parser.feed(chunk: "event: endpoint\ndata: /messages?sid=1\n\n")
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].event, "endpoint")
        XCTAssertEqual(events[0].data, "/messages?sid=1")

        let expanded = MCPURITemplate.expand("notes://{folder}/{id}", values: ["folder": "work", "id": "42"])
        XCTAssertEqual(expanded, "notes://work/42")
    }

    func testToolCallParserAndUntrustedFraming() {
        let alias = "mcp_demo_lookup"
        let call = ToolRunner.extractCall(
            from: "```tool\n{\"name\":\"mcp_demo_lookup\",\"args\":{\"query\":\"test\"}}\n```",
            extraToolNames: [alias]
        )
        XCTAssertEqual(call?.name, alias)
        XCTAssertEqual(call?.args["query"] as? String, "test")

        let framed = ToolRunner.resultForModelContext(name: alias, result: "payload")
        XCTAssertTrue(framed.contains("MCP SERVER DATA START"))
        XCTAssertTrue(framed.contains("MCP SERVER DATA END"))
    }

    func testEndpointValidationRejectsPublicPlainHTTP() {
        XCTAssertNotNil(try? MCPValidation.validatedEndpoint("https://mcp.example.com/mcp"))
        XCTAssertNotNil(try? MCPValidation.validatedEndpoint("http://127.0.0.1:9000/mcp"))
        XCTAssertNil(try? MCPValidation.validatedEndpoint("http://mcp.example.com/mcp"))
        XCTAssertNil(try? MCPValidation.validatedEndpoint("https://user:pass@mcp.example.com/mcp"))
    }

    func testStoredConversationMCPServerIDsRoundTrip() throws {
        var conversation = StoredConversation(title: "MCP Thread")
        let serverID = UUID()
        conversation.mcpServerIDs = [serverID]
        let data = try JSONEncoder().encode(conversation)
        let decoded = try JSONDecoder().decode(StoredConversation.self, from: data)
        XCTAssertEqual(decoded.mcpServerIDs, [serverID])
    }

    func testLocalMCPKitPairingAndApprovalExtraction() {
        let parsed = LocalMCPKitBridge.parsePairing("vzrmcp://pair?url=http%3A%2F%2F192.168.1.8%3A7740%2Fmcp&token=vz-unit-001&name=Hub")
        XCTAssertEqual(parsed?.payload.name, "Hub")
        XCTAssertEqual(parsed?.validatedURL.absoluteString, "http://192.168.1.8:7740/mcp")
        XCTAssertNil(LocalMCPKitBridge.parsePairing("http://public.example.com/mcp"))

        let result = MCPToolCallResult(
            structuredContent: .object([
                "verdict": .object([
                    "decision": .string("require_approval"),
                    "ticket_id": .string("appr-10"),
                    "risk_level": .string("HIGH_RISK_ACTION"),
                    "reason": .string("Run shortcut"),
                ]),
            ])
        )
        XCTAssertEqual(LocalMCPKitBridge.extractPendingApproval(from: result)?.ticketID, "appr-10")
    }

    func testCapabilityPackDetectionAndLinuxVMCard() throws {
        XCTAssertEqual(MCPCapabilityPack.pack(forToolName: "mcp_vzrmcp_vm_exec"), .linuxVM)
        XCTAssertEqual(MCPCapabilityPack.pack(forToolName: "mcp_vzrmcp_browser_open"), .linuxVM)
        XCTAssertEqual(MCPCapabilityPack.pack(forToolName: "mcp_vzrmcp_model_vm_start"), .modelVM)
        XCTAssertEqual(MCPCapabilityPack.pack(forToolName: "mcp_vzrmcp_phone_task"), .phone)
        XCTAssertEqual(MCPCapabilityPack.pack(forToolName: "mcp_vzrmcp_mac_write_file"), .macWorkspace)
        XCTAssertEqual(MCPCapabilityPack.pack(forToolName: "mcp_vzrmcp_web_fetch"), .web)
        XCTAssertEqual(MCPCapabilityPack.friendlyTitle(forToolName: "mcp_vzrmcp_vm_start"), "Start Linux VM")

        let card = try XCTUnwrap(MCPLinuxVMCard.parse(
            tool: "mcp_vzrmcp_vm_exec",
            payload: #"{"cwd":"/workspace","duration_ms":15,"exit_code":0,"ok":true,"stderr":"","stdout":"ok\n","success":true,"timed_out":false}"#,
            arguments: ["command": "echo ok"]
        ))
        XCTAssertEqual(card.kind, .shell)
        XCTAssertEqual(card.output, "ok")
        XCTAssertFalse(card.failed)
    }

    func testLinuxVMProviderDefaultsAndOverlayParsing() {
        let provider = APIProviderConfiguration(kind: .linuxVM)
        XCTAssertEqual(provider.name, "Linux VM")
        XCTAssertEqual(provider.format, .chatCompletions)
        XCTAssertFalse(provider.requiresAPIKey)
        XCTAssertTrue(provider.kind.hasEditableEndpoint)

        XCTAssertEqual(MCPBridgeOverlay(header: "tap:250:750")?.kind, .tap(250, 750))
        let redactions = MCPBridgeRedaction.list(header: "secret:field:10:20:300:400")
        XCTAssertEqual(redactions.count, 1)
        XCTAssertEqual(redactions[0].kind, "secret:field")
        XCTAssertEqual(redactions[0].x2, 300)
    }

    func testBearerTokenNormalizationAndAuthRequiredLabels() {
        XCTAssertEqual(MCPServerStore.normalizedBearerToken("  Bearer pl-token-1 \n"), "pl-token-1")
        XCTAssertEqual(MCPServerStore.normalizedBearerToken("bearer pl-token-2"), "pl-token-2")
        XCTAssertEqual(MCPServerStore.normalizedBearerToken("pl-token-3"), "pl-token-3")

        XCTAssertEqual(
            MCPConnectionStatus.authRequired(nil).displayLabel(authMode: .oauth21, hasCredentials: false),
            "Sign in required"
        )
        XCTAssertEqual(
            MCPConnectionStatus.authRequired(nil).displayLabel(authMode: .bearerToken, hasCredentials: false),
            "Bearer token required"
        )
        XCTAssertEqual(
            MCPConnectionStatus.authRequired(nil).displayLabel(authMode: .bearerToken, hasCredentials: true),
            "Token rejected — update token"
        )
        XCTAssertEqual(
            MCPConnectionStatus.authRequired(nil).displayLabel(authMode: .none, hasCredentials: false),
            "Authentication required"
        )
    }
}
