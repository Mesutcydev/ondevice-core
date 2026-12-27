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

    func testOAuthIssuerValidationPerRFC8414() {
        let issuer = URL(string: "https://auth.example.com/tenant")!
        XCTAssertTrue(MCPValidation.issuersMatch("https://auth.example.com/tenant", expected: issuer))
        XCTAssertTrue(MCPValidation.issuersMatch("https://auth.example.com/tenant/", expected: issuer))
        XCTAssertTrue(MCPValidation.issuersMatch("https://AUTH.EXAMPLE.COM:443/tenant", expected: issuer))
        XCTAssertFalse(MCPValidation.issuersMatch("https://evil.example.com/tenant", expected: issuer))
        XCTAssertFalse(MCPValidation.issuersMatch("http://auth.example.com/tenant", expected: issuer))
        XCTAssertFalse(MCPValidation.issuersMatch("https://auth.example.com/other", expected: issuer))
        XCTAssertFalse(MCPValidation.issuersMatch("https://auth.example.com/tenant?x=1", expected: issuer))
        XCTAssertFalse(MCPValidation.issuersMatch("https://auth.example.com/tenant#frag", expected: issuer))
    }

    func testOAuthURLValidationBlocksRemoteSSRFAndPlainHTTP() async {
        for unsafe in [
            "http://auth.example.com/authorize",
            "http://127.0.0.1:8080/token",
            "https://127.0.0.1/token",
            "https://169.254.169.254/latest/meta-data",
            "https://10.0.0.1/register",
            "https://localhost/authorize",
            "https://printer.local/token",
        ] {
            do {
                _ = try await MCPValidation.validatedOAuthURL(unsafe, allowPrivateHost: false)
                XCTFail("Expected remote OAuth URL to be rejected: \(unsafe)")
            } catch {
                XCTAssertEqual(error as? MCPError, .invalidURL)
            }
        }

        // Private-host MCP servers are allowed to use local OAuth endpoints.
        let localURL = try? await MCPValidation.validatedOAuthURL("http://127.0.0.1:9000/token", allowPrivateHost: true)
        XCTAssertEqual(localURL?.absoluteString, "http://127.0.0.1:9000/token")
    }

    func testAPIProviderBoundedLineReaderRejectsOversizedNewlineLessStream() async throws {
        struct ByteStream: AsyncSequence {
            typealias Element = UInt8
            let bytes: [UInt8]
            struct AsyncIterator: AsyncIteratorProtocol {
                var index = 0
                let bytes: [UInt8]
                mutating func next() async -> UInt8? {
                    guard index < bytes.count else { return nil }
                    defer { index += 1 }
                    return bytes[index]
                }
            }
            func makeAsyncIterator() -> AsyncIterator { AsyncIterator(bytes: bytes) }
        }

        // Normal lines succeed
        var received: [String] = []
        try await APIProviderClient.readBoundedLines(
            from: ByteStream(bytes: Array("line1\r\nline2\n\nline3".utf8)),
            maxLineBytes: 32
        ) { line in
            received.append(line)
            return false
        }
        XCTAssertEqual(received, ["line1", "line2", "", "line3"])

        // Unbounded single line without newline fails immediately at cap
        do {
            try await APIProviderClient.readBoundedLines(
                from: ByteStream(bytes: [UInt8](repeating: 0x41, count: 65)),
                maxLineBytes: 64
            ) { _ in false }
            XCTFail("Expected responseTooLarge")
        } catch let err as APIProviderError {
            XCTAssertEqual(err, .responseTooLarge)
        }
    }
}
