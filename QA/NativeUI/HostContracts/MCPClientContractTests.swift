import XCTest
@testable import NativeUIReview

final class MCPClientContractTests: XCTestCase {
    // MARK: - Core Helpers & Validation

    func testSSEParserHandlesMultilineCommentsCRLFAndFinish() {
        var parser = MCPSSEParser()
        let first = parser.feed(chunk: ": keepalive\r\nid: 7\r\nevent: message\r\ndata: {\"a\":1,\r\ndata: \"b\":2}\r\n\r\n")
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].id, "7")
        XCTAssertEqual(first[0].event, "message")
        XCTAssertEqual(first[0].data, "{\"a\":1,\n\"b\":2}")

        let partial = parser.feed(chunk: "data: tail")
        XCTAssertTrue(partial.isEmpty)
        let flushed = parser.finish()
        XCTAssertEqual(flushed.first?.data, "tail")
    }

    func testURITemplateVariablesAndExpansion() {
        let template = "repo://{owner}/{repo}/files{+path}{?ref,limit}"
        XCTAssertEqual(MCPURITemplate.variables(in: template), ["owner", "repo", "path", "ref", "limit"])
        let expanded = MCPURITemplate.expand(template, values: [
            "owner": "apple",
            "repo": "swift",
            "path": "/Sources/App.swift",
            "ref": "main",
            "limit": "10",
        ])
        XCTAssertEqual(expanded, "repo://apple/swift/files/Sources/App.swift?ref=main&limit=10")
    }

    func testJSONSchemaValidationAndToolAliasing() {
        let schema: MCPJSONValue = .object([
            "type": .string("object"),
            "required": .array([.string("query"), .string("limit")]),
            "additionalProperties": .bool(false),
            "properties": .object([
                "query": .object(["type": .string("string"), "minLength": .int(2)]),
                "limit": .object(["type": .string("integer"), "minimum": .int(1), "maximum": .int(20)]),
            ]),
        ])
        XCTAssertTrue(MCPJSONSchemaValidator.validate(.object(["query": .string("hi"), "limit": .int(5)]), against: schema).isEmpty)
        XCTAssertFalse(MCPJSONSchemaValidator.validate(.object(["query": .string("a"), "limit": .int(25), "extra": .bool(true)]), against: schema).isEmpty)

        let first = MCPToolAlias.makeAlias(serverSlug: "My Docs", toolName: "search-items", existing: [])
        let second = MCPToolAlias.makeAlias(serverSlug: "My Docs", toolName: "search-items", existing: [first])
        XCTAssertEqual(first, "mcp_my_docs_search_items")
        XCTAssertEqual(second, "mcp_my_docs_search_items_2")
    }

    func testEndpointAndWWWAuthenticateValidation() throws {
        XCTAssertNotNil(try MCPValidation.validatedEndpoint("https://mcp.example.com/mcp"))
        XCTAssertNotNil(try MCPValidation.validatedEndpoint("http://localhost:8080/mcp"))
        XCTAssertNotNil(try MCPValidation.validatedEndpoint("http://192.168.1.10:3000/mcp"))
        XCTAssertThrowsError(try MCPValidation.validatedEndpoint("http://public.example.com/mcp"))
        XCTAssertThrowsError(try MCPValidation.validatedEndpoint("https://user:pass@mcp.example.com/mcp"))
        XCTAssertThrowsError(try MCPValidation.validatedEndpoint("https://mcp.example.com/mcp#frag"))

        let challenge = MCPWWWAuthenticateChallenge.parse(
            header: #"Bearer realm="mcp", resource_metadata="https://mcp.example.com/.well-known/oauth-protected-resource", scope="read write", error="insufficient_scope""#
        )
        XCTAssertEqual(challenge?.scope, "read write")
        XCTAssertEqual(challenge?.isInsufficientScope, true)
        XCTAssertEqual(challenge?.resourceMetadataURL?.host, "mcp.example.com")
    }

    func testParserLFM3AndUntrustedFraming() {
        let alias = "mcp_docs_search"
        let jsonCall = ToolRunner.extractCall(from: #"{"name":"mcp_docs_search","args":{"q":"swift","limit":5}}"#, extraToolNames: [alias])
        XCTAssertEqual(jsonCall?.name, alias)
        XCTAssertEqual(jsonCall?.args["q"] as? String, "swift")

        let lfmCall = ToolRunner.extractCall(
            from: "<tool_call>\n<function=mcp_docs_search>\n<parameter=limit>\n3\n</parameter>\n<parameter=filter>\n{\"active\":true}\n</parameter>\n</function>\n</tool_call>",
            extraToolNames: [alias]
        )
        XCTAssertEqual(lfmCall?.name, alias)
        XCTAssertEqual(lfmCall?.args["limit"] as? Int, 3)
        XCTAssertEqual((lfmCall?.args["filter"] as? [String: Any])?["active"] as? Bool, true)
    }

    @MainActor
    func testLegacySSE2024FallbackAndTaskPolling() async throws {
        var sawLegacyPost = false
        MCPReviewURLProtocol.state.reset { request in
            if request.httpMethod == "POST", request.url?.path == "/legacy" {
                return .init(status: 405, headers: [:], body: Data())
            }
            if request.httpMethod == "GET", request.url?.path == "/legacy" {
                // The 2024-11-05 transport keeps this stream open for the whole session.
                var stream = MCPReviewURLProtocol.sse("event: endpoint\ndata: /legacy/msg\n\n")
                stream.staysOpen = true
                return stream
            }
            if request.httpMethod == "POST", request.url?.path == "/legacy/msg" {
                sawLegacyPost = true
                guard let body = request.httpBody,
                      let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                      let method = obj["method"] as? String else {
                    return .init(status: 202, headers: [:], body: Data())
                }
                if method == "initialize" {
                    return MCPReviewURLProtocol.json([
                        "jsonrpc": "2.0",
                        "id": obj["id"] ?? 1,
                        "result": [
                            "protocolVersion": "2024-11-05",
                            "capabilities": ["tools": [:]],
                            "serverInfo": ["name": "Legacy", "version": "0.1"]
                        ]
                    ])
                }
                return .init(status: 202, headers: [:], body: Data())
            }
            return .init(status: 404, headers: [:], body: Data())
        }
        let legacySession = MCPClientSession(
            configuration: makeConsentedServer(url: "https://legacy.example.com/legacy"),
            sessionConfiguration: MCPReviewURLProtocol.configuration(),
            delegate: MockMCPDelegate()
        )
        let snap = try await legacySession.connect()
        XCTAssertEqual(snap.protocolVersion, .v2024_11_05)
        XCTAssertTrue(snap.usesLegacySSE)
        XCTAssertTrue(sawLegacyPost)
        await legacySession.disconnect(terminateSession: false)

        var pollCount = 0
        MCPReviewURLProtocol.state.reset { request in
            guard let body = request.httpBody,
                  let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  let method = obj["method"] as? String else {
                return .init(status: 400, headers: [:], body: Data())
            }
            let id = obj["id"] ?? 1
            switch method {
            case "server/discover":
                return MCPReviewURLProtocol.json([
                    "jsonrpc": "2.0", "id": id,
                    "result": [
                        "supportedVersions": ["2026-07-28"],
                        "capabilities": ["tools": [:], "tasks": ["list": [:], "cancel": [:]]]
                    ]
                ])
            case "tools/call":
                return MCPReviewURLProtocol.json([
                    "jsonrpc": "2.0", "id": id,
                    "result": ["task": ["taskId": "task-1", "status": "working", "pollInterval": 200]]
                ])
            case "tasks/get":
                pollCount += 1
                let status = pollCount >= 2 ? "completed" : "working"
                return MCPReviewURLProtocol.json([
                    "jsonrpc": "2.0", "id": id,
                    "result": ["taskId": "task-1", "status": status, "pollInterval": 200]
                ])
            case "tasks/result":
                return MCPReviewURLProtocol.json([
                    "jsonrpc": "2.0", "id": id,
                    "result": ["content": [["type": "text", "text": "Task done"]]]
                ])
            default:
                return MCPReviewURLProtocol.json(["jsonrpc": "2.0", "id": id, "result": [:]])
            }
        }
        let taskSession = MCPClientSession(
            configuration: makeConsentedServer(url: "https://mcp.example.com/tasks"),
            sessionConfiguration: MCPReviewURLProtocol.configuration(),
            delegate: MockMCPDelegate()
        )
        _ = try await taskSession.connect()
        let taskResult = try await taskSession.callTool(name: "long_job", arguments: [:], taskTTL: 5_000)
        XCTAssertEqual(pollCount, 2)
        XCTAssertEqual(taskResult.content.first, .text(text: "Task done", annotations: nil))
        await taskSession.disconnect(terminateSession: false)
    }

    // MARK: - Protocol Negotiation: 2026-07-28 Stateless & MRTR

    @MainActor
    func testStatelessDiscoverAndMRTRElicitationFlow() async throws {
        var seenMethods: [String] = []
        var sawMetaVersion = false
        var sawRequestState = false
        MCPReviewURLProtocol.state.reset { request in
            guard let body = request.httpBody,
                  let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  let method = obj["method"] as? String else {
                return .init(status: 400, headers: [:], body: Data())
            }
            seenMethods.append(request.value(forHTTPHeaderField: "Mcp-Method") ?? "")
            let params = obj["params"] as? [String: Any]
            if let meta = params?["_meta"] as? [String: Any],
               meta["io.modelcontextprotocol/protocolVersion"] as? String == "2026-07-28" {
                sawMetaVersion = true
            }
            let id = obj["id"] ?? 1
            if method == "server/discover" {
                return MCPReviewURLProtocol.json([
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "resultType": "complete",
                        "supportedVersions": ["2026-07-28"],
                        "capabilities": ["tools": [:]],
                        "_meta": ["io.modelcontextprotocol/serverInfo": ["name": "Stateless", "version": "2.0"]],
                        "ttlMs": 120000
                    ]
                ])
            }
            if method == "tools/call" {
                if params?["requestState"] as? String == "state-abc" {
                    sawRequestState = true
                    let answers = (params?["inputResponses"] as? [String: Any])?["confirm"] as? [String: Any]
                    let label = (answers?["content"] as? [String: Any])?["label"] as? String ?? ""
                    return MCPReviewURLProtocol.json([
                        "jsonrpc": "2.0",
                        "id": id,
                        "result": [
                            "resultType": "complete",
                            "content": [["type": "text", "text": "Created \(label)"]]
                        ]
                    ])
                }
                return MCPReviewURLProtocol.json([
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "resultType": "input_required",
                        "requestState": "state-abc",
                        "inputRequests": [
                            "confirm": [
                                "method": "elicitation/create",
                                "params": [
                                    "mode": "form",
                                    "message": "Enter label",
                                    "requestedSchema": ["type": "object"]
                                ]
                            ]
                        ]
                    ]
                ])
            }
            return MCPReviewURLProtocol.json(["jsonrpc": "2.0", "id": id, "result": ["tools": []]])
        }

        let config = makeConsentedServer(url: "https://mcp.example.com/v2", allowElicitation: true)
        let delegate = MockMCPDelegate()
        delegate.elicitationReply = MCPElicitationResponse(action: .accept, content: ["label": .string("alpha")])
        let session = MCPClientSession(
            configuration: config,
            sessionConfiguration: MCPReviewURLProtocol.configuration(),
            delegate: delegate
        )
        let snap = try await session.connect()
        XCTAssertEqual(snap.protocolVersion, .v2026_07_28)
        XCTAssertTrue(sawMetaVersion)
        XCTAssertTrue(seenMethods.contains("server/discover"))

        let result = try await session.callTool(name: "create_item", arguments: [:])
        XCTAssertTrue(sawRequestState)
        XCTAssertEqual(result.content.first, .text(text: "Created alpha", annotations: nil))
    }

    // MARK: - Dual-Era Fallback: 2025-11-25 Stateful Streamable HTTP + Delete

    @MainActor
    func testFallbackTo2025StatefulInitializeAndSessionTerminate() async throws {
        var sawDelete = false
        var sawInitialized = false
        MCPReviewURLProtocol.state.reset { request in
            if request.httpMethod == "DELETE" {
                sawDelete = request.value(forHTTPHeaderField: "Mcp-Session-Id") == "sess-123"
                return .init(status: 204, headers: [:], body: Data())
            }
            if request.httpMethod == "GET" {
                return .init(status: 405, headers: [:], body: Data())
            }
            guard let body = request.httpBody,
                  let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  let method = obj["method"] as? String else {
                return .init(status: 400, headers: [:], body: Data())
            }
            let id = obj["id"] ?? 1
            if method == "server/discover" {
                return MCPReviewURLProtocol.json(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unknown"]])
            }
            if method == "initialize" {
                return MCPReviewURLProtocol.json([
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "protocolVersion": "2025-11-25",
                        "capabilities": ["tools": [:], "resources": ["subscribe": true], "prompts": [:], "logging": [:], "completions": [:]],
                        "serverInfo": ["name": "Stateful", "version": "1.0"]
                    ]
                ], headers: ["Mcp-Session-Id": "sess-123"])
            }
            if method == "notifications/initialized" {
                sawInitialized = request.value(forHTTPHeaderField: "Mcp-Session-Id") == "sess-123"
                return .init(status: 202, headers: [:], body: Data())
            }
            if method == "tools/list" {
                let params = obj["params"] as? [String: Any]
                if params?["cursor"] as? String == "p2" {
                    return MCPReviewURLProtocol.json([
                        "jsonrpc": "2.0", "id": id,
                        "result": ["tools": [["name": "t2", "inputSchema": ["type": "object"]]]]
                    ])
                }
                return MCPReviewURLProtocol.json([
                    "jsonrpc": "2.0", "id": id,
                    "result": ["tools": [["name": "t1", "inputSchema": ["type": "object"]]], "nextCursor": "p2"]
                ])
            }
            return MCPReviewURLProtocol.json(["jsonrpc": "2.0", "id": id, "result": [:]])
        }

        let session = MCPClientSession(
            configuration: makeConsentedServer(url: "https://mcp.example.com/v1"),
            sessionConfiguration: MCPReviewURLProtocol.configuration(),
            delegate: MockMCPDelegate()
        )
        let snap = try await session.connect()
        XCTAssertEqual(snap.protocolVersion, .v2025_11_25)
        XCTAssertTrue(sawInitialized)
        let tools = try await session.listTools()
        XCTAssertEqual(tools.map(\.name), ["t1", "t2"])
        await session.disconnect(terminateSession: true)
        XCTAssertTrue(sawDelete)
    }

    // MARK: - Sampling SEP-1577 Decoding

    func testSamplingMessageDecodesSingleAndToolUseArray() throws {
        let singleJSON = #"{"role":"user","content":{"type":"text","text":"Hi"}}"#
        let single = try JSONDecoder().decode(MCPSamplingMessage.self, from: Data(singleJSON.utf8))
        XCTAssertEqual(single.contentBlocks, [.text("Hi")])

        let toolJSON = #"{"role":"assistant","content":[{"type":"tool_use","id":"c1","name":"lookup","input":{"k":"v"}}]}"#
        let toolMsg = try JSONDecoder().decode(MCPSamplingMessage.self, from: Data(toolJSON.utf8))
        XCTAssertEqual(toolMsg.contentBlocks, [.toolUse(id: "c1", name: "lookup", input: ["k": .string("v")])])
    }

    // MARK: - OAuth 2.1 Discovery, DCR, PKCE S256, State & Refresh

    @MainActor
    func testOAuthAuthorizationAndRefreshRotation() async throws {
        MCPReviewURLProtocol.state.reset { request in
            let path = request.url?.path ?? ""
            if path.contains("oauth-protected-resource") {
                return MCPReviewURLProtocol.json([
                    "resource": "https://mcp.example.com/mcp",
                    "authorization_servers": ["https://auth.example.com"],
                    "scopes_supported": ["mcp:read"]
                ])
            }
            if path.contains("oauth-authorization-server") {
                return MCPReviewURLProtocol.json([
                    "issuer": "https://auth.example.com",
                    "authorization_endpoint": "https://auth.example.com/authorize",
                    "token_endpoint": "https://auth.example.com/token",
                    "registration_endpoint": "https://auth.example.com/register",
                    "code_challenge_methods_supported": ["S256"]
                ])
            }
            if path == "/register" {
                return MCPReviewURLProtocol.json(["client_id": "dyn-client-1"], status: 201)
            }
            if path == "/token" {
                let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
                if body.contains("grant_type=refresh_token") {
                    return MCPReviewURLProtocol.json([
                        "access_token": "mcp-test-refreshed-access-002",
                        "refresh_token": "mcp-test-rotated-refresh-002",
                        "expires_in": 3600,
                        "token_type": "Bearer"
                    ])
                }
                return MCPReviewURLProtocol.json([
                    "access_token": "mcp-test-access-001",
                    "refresh_token": "mcp-test-refresh-001",
                    "expires_in": 3600,
                    "token_type": "Bearer"
                ])
            }
            return .init(status: 404, headers: [:], body: Data())
        }

        let defaults = UserDefaults(suiteName: "mcp-oauth-contract")!
        defaults.removePersistentDomain(forName: "mcp-oauth-contract")
        let creds = MCPReviewCredentials()
        let store = MCPServerStore(defaults: defaults, credentials: creds)
        let server = MCPServerConfiguration(name: "Auth Server", endpointURL: "https://mcp.example.com/mcp", authMode: .oauth21)
        try store.save(server)

        let manager = MCPOAuthManager(configuration: MCPReviewURLProtocol.configuration(), skipDNSLookup: true)
        let authorizer = MockOAuthAuthorizer()
        let bundle = try await manager.authorize(server: server, challenge: nil, store: store, authorizer: authorizer)
        XCTAssertEqual(bundle.accessToken, "mcp-test-access-001")
        XCTAssertEqual(bundle.clientID, "dyn-client-1")

        let rotated = try await manager.refreshToken(bundle: bundle)
        XCTAssertEqual(rotated.accessToken, "mcp-test-refreshed-access-002")
        XCTAssertEqual(rotated.refreshToken, "mcp-test-rotated-refresh-002")

        try store.removeAll()
        XCTAssertEqual(creds.count, 0)
    }

    // MARK: - LocalMCPKit Pairing, Discovery & Policy Firewall Approvals

    func testLocalMCPKitPairingParsingAndSecurityBounds() {
        let qr = #"{"type":"vzrmcp_mcp","version":"1","name":"My Mac","url":"http://192.168.1.42:7740/mcp","token":"vz-pair-token-001"}"#
        let parsedQR = LocalMCPKitBridge.parsePairing(qr)
        XCTAssertEqual(parsedQR?.payload.name, "My Mac")
        XCTAssertEqual(parsedQR?.validatedURL.absoluteString, "http://192.168.1.42:7740/mcp")
        XCTAssertEqual(parsedQR?.payload.bearerToken, "vz-pair-token-001")

        let deepLink = "vzrmcp://pair?url=http%3A%2F%2F127.0.0.1%3A7740%2Fmcp&token=vz-link-002&name=Studio"
        let parsedLink = LocalMCPKitBridge.parsePairing(deepLink)
        XCTAssertEqual(parsedLink?.payload.name, "Studio")
        XCTAssertEqual(parsedLink?.validatedURL.absoluteString, "http://127.0.0.1:7740/mcp")
        XCTAssertEqual(parsedLink?.payload.bearerToken, "vz-link-002")

        let mcpLink = "mcp://pair?url=https%3A%2F%2Fmcp.example.com%2Fmcp&name=CloudHub"
        XCTAssertEqual(LocalMCPKitBridge.parsePairing(mcpLink)?.payload.name, "CloudHub")

        // Reject unsafe schemes and plain HTTP on public hosts.
        XCTAssertNil(LocalMCPKitBridge.parsePairing("file:///etc/passwd"))
        XCTAssertNil(LocalMCPKitBridge.parsePairing("http://public.example.com/mcp"))
    }

    func testLocalMCPKitPendingApprovalExtraction() {
        let structuredResult = MCPToolCallResult(
            content: [.text(text: "{}")],
            structuredContent: .object([
                "executed": .bool(false),
                "verdict": .object([
                    "decision": .string("require_approval"),
                    "ticket_id": .string("appr-000042"),
                    "risk_level": .string("HIGH_RISK_ACTION"),
                    "reason": .string("Run shortcut on Mac"),
                    "action": .string("mac_run_shortcut"),
                ]),
            ])
        )
        let ticket = LocalMCPKitBridge.extractPendingApproval(from: structuredResult)
        XCTAssertEqual(ticket?.ticketID, "appr-000042")
        XCTAssertEqual(ticket?.riskLevel, "HIGH_RISK_ACTION")
        XCTAssertEqual(ticket?.action, "mac_run_shortcut")

        let textJSON = #"{"executed":false,"verdict":{"decision":"require_approval","ticket_id":"appr-99","risk_level":"MEDIUM_RISK_ACTION","reason":"Write file"}}"#
        let textFallback = MCPToolCallResult(content: [.text(text: textJSON)])
        XCTAssertEqual(LocalMCPKitBridge.extractPendingApproval(from: textFallback)?.ticketID, "appr-99")

        let allowed = MCPToolCallResult(
            content: [.text(text: "ok")],
            structuredContent: .object(["executed": .bool(true), "verdict": .object(["decision": .string("allow")])])
        )
        XCTAssertNil(LocalMCPKitBridge.extractPendingApproval(from: allowed))

        let blankTicket = MCPToolCallResult(
            structuredContent: .object(["verdict": .object(["decision": .string("require_approval"), "ticket_id": .string("   ")])])
        )
        XCTAssertNil(LocalMCPKitBridge.extractPendingApproval(from: blankTicket))
    }

    @MainActor
    func testLocalMCPKitDiscoveryApprovalsAndWorkspaceTicketRecording() async throws {
        MCPReviewURLProtocol.state.reset { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/discovery" {
                return MCPReviewURLProtocol.json([
                    "name": "vzrmcp",
                    "version": "1.0.0",
                    "mcp_path": "/mcp",
                    "protocol_versions": ["2025-11-25", "2025-06-18"],
                    "auth_required": true,
                    "enabled_packs": ["web", "mac_workspace"],
                    "tool_count": 10
                ])
            }
            if path == "/api/v1/approvals" {
                guard request.value(forHTTPHeaderField: "Authorization") == "Bearer mcp-local-token-001" else {
                    return MCPReviewURLProtocol.json(["error": "unauthorized"], status: 401)
                }
                return MCPReviewURLProtocol.json([
                    "pending": [[
                        "ticket_id": "appr-77",
                        "risk_level": "MEDIUM_RISK_ACTION",
                        "reason": "Write Notes/todo.md",
                        "status": "pending"
                    ]]
                ])
            }
            guard let body = request.httpBody,
                  let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  let method = obj["method"] as? String else {
                return .init(status: 405, headers: [:], body: Data())
            }
            let id = obj["id"] ?? 1
            switch method {
            case "server/discover":
                return MCPReviewURLProtocol.json([
                    "jsonrpc": "2.0", "id": id,
                    "result": [
                        "supportedVersions": ["2026-07-28"],
                        "capabilities": ["tools": [:]]
                    ]
                ])
            case "tools/list":
                return MCPReviewURLProtocol.json([
                    "jsonrpc": "2.0", "id": id,
                    "result": ["tools": [["name": "mac_write_file", "inputSchema": ["type": "object"]]]]
                ])
            case "tools/call":
                return MCPReviewURLProtocol.json([
                    "jsonrpc": "2.0", "id": id,
                    "result": [
                        "isError": false,
                        "content": [["type": "text", "text": "{}"]],
                        "structuredContent": [
                            "executed": false,
                            "verdict": [
                                "decision": "require_approval",
                                "ticket_id": "appr-77",
                                "risk_level": "MEDIUM_RISK_ACTION",
                                "reason": "Write Notes/todo.md"
                            ]
                        ]
                    ]
                ])
            default:
                return MCPReviewURLProtocol.json(["jsonrpc": "2.0", "id": id, "result": [:]])
            }
        }

        let endpointURL = URL(string: "http://127.0.0.1:7740/mcp")!
        let info = try await LocalMCPKitBridge.fetchDiscovery(
            name: "vzrmcp",
            endpointURL: endpointURL,
            configuration: MCPReviewURLProtocol.configuration()
        )
        XCTAssertEqual(info.name, "vzrmcp")
        XCTAssertEqual(info.toolCount, 10)
        XCTAssertTrue(info.authRequired)

        let defaults = UserDefaults(suiteName: "mcp-local-kit-contract")!
        defaults.removePersistentDomain(forName: "mcp-local-kit-contract")
        let store = MCPServerStore(defaults: defaults, credentials: MCPReviewCredentials())
        store.setEnabled(true)
        let config = MCPServerConfiguration(name: "vzrmcp", endpointURL: endpointURL.absoluteString, authMode: .bearerToken)
        try store.save(config, bearerToken: "mcp-local-token-001")
        try store.acceptConsent(for: config.id, fingerprint: config.privacyFingerprint)

        let workspace = MCPWorkspaceService(
            store: store,
            oauth: MCPOAuthManager(configuration: MCPReviewURLProtocol.configuration()),
            sessionConfiguration: MCPReviewURLProtocol.configuration()
        )
        await workspace.connect(serverID: config.id)
        XCTAssertEqual(workspace.state(for: config.id).status, .connected, "Expected connected status, got: \(workspace.state(for: config.id).status)")
        let tool = try XCTUnwrap(workspace.state(for: config.id).tools.first, "Expected discovered tool from mock server")
        let binding = MCPToolBinding(alias: "mcp_vzrmcp_mac_write_file", serverID: config.id, serverName: "vzrmcp", tool: tool)
        let rendered = await workspace.executeTool(binding, arguments: [:])
        XCTAssertTrue(rendered.contains("appr-77"))
        XCTAssertEqual(workspace.state(for: config.id).pendingApprovals.first?.ticketID, "appr-77")

        await workspace.refreshPendingApprovals(serverID: config.id)
        XCTAssertEqual(workspace.state(for: config.id).pendingApprovals.count, 1)

        // Verify HTTP 404 marks approvals API unsupported cleanly.
        MCPReviewURLProtocol.state.reset { _ in
            MCPReviewURLProtocol.json(["error": "not found"], status: 404)
        }
        await workspace.refreshPendingApprovals(serverID: config.id)
        XCTAssertFalse(workspace.state(for: config.id).supportsApprovalsAPI)
    }

    // MARK: - Workspace Secret Redaction & Approval Policy

    @MainActor
    func testToolFormattingRedactsSecretsAndChecksApprovalPolicy() {
        let tool = MCPTool(name: "fetch", annotations: .init(readOnlyHint: true, destructiveHint: false))
        let result = MCPToolCallResult(content: [.text(text: "access_token=\"my-secret-value-1234\"")])
        let rendered = MCPWorkspaceService.formatToolResult(result, tool: tool)
        XCTAssertFalse(rendered.contains("my-secret-value-1234"))
        XCTAssertTrue(rendered.contains("YOUR_SECRET"))

        let defaults = UserDefaults(suiteName: "mcp-policy-contract")!
        defaults.removePersistentDomain(forName: "mcp-policy-contract")
        let store = MCPServerStore(defaults: defaults, credentials: MCPReviewCredentials())
        XCTAssertFalse(store.isEnabled)
    }

    // MARK: - Audited Capability Packs, Linux VM, Model VM & Companion Bridge

    func testCapabilityPackDetectionAndFriendlyTitles() {
        let tools = [
            MCPTool(name: "vm_status"),
            MCPTool(name: "browser_open"),
            MCPTool(name: "model_vm_start"),
            MCPTool(name: "phone_task"),
            MCPTool(name: "mac_write_file"),
            MCPTool(name: "web_search"),
        ]
        let packs = MCPCapabilityPack.detect(tools: tools)
        XCTAssertEqual(packs, [.linuxVM, .modelVM, .phone, .macWorkspace, .web])

        XCTAssertEqual(MCPCapabilityPack.pack(forToolName: "mcp_vzrmcp_model_vm_start"), .modelVM)
        XCTAssertEqual(MCPCapabilityPack.pack(forToolName: "mcp_vzrmcp_vm_start"), .linuxVM)
        XCTAssertEqual(MCPCapabilityPack.pack(forToolName: "mcp_vzrmcp_browser_eval"), .linuxVM)
        XCTAssertEqual(MCPCapabilityPack.pack(forToolName: "mcp_vzrmcp_phone_observe"), .phone)
        XCTAssertEqual(MCPCapabilityPack.pack(forToolName: "mcp_vzrmcp_mac_run_shortcut"), .macWorkspace)
        XCTAssertEqual(MCPCapabilityPack.pack(forToolName: "mcp_vzrmcp_web_fetch"), .web)
        XCTAssertEqual(MCPCapabilityPack.friendlyTitle(forToolName: "mcp_vzrmcp_vm_exec"), "Run VM command")
        XCTAssertEqual(AssistantActivity.displayName(forTool: "mcp_vzrmcp_browser_open"), "Open VM page")
        XCTAssertEqual(AssistantActivity.symbol(forTool: "mcp_vzrmcp_browser_open"), "safari")
        XCTAssertEqual(AssistantActivity.symbol(forTool: "mcp_vzrmcp_phone_task"), "iphone.gen3.radiowaves.left.and.right")
    }

    @MainActor
    func testPackSpecificPromptAddendumRules() async throws {
        let vmRules = MCPCapabilityPack.promptRules(for: [.linuxVM], compact: false).joined(separator: "\n")
        XCTAssertTrue(vmRules.contains("Apple container"))
        XCTAssertTrue(vmRules.contains("vm_start"))
        XCTAssertTrue(vmRules.contains("vm_task"))
        XCTAssertFalse(vmRules.contains("qwen2.5-1.5b"))

        let modelRules = MCPCapabilityPack.promptRules(for: [.modelVM], compact: false).joined(separator: "\n")
        XCTAssertTrue(modelRules.contains("qwen2.5-1.5b"))
        XCTAssertTrue(modelRules.contains("7755"))

        let phoneRules = MCPCapabilityPack.promptRules(for: [.phone], compact: false).joined(separator: "\n")
        XCTAssertTrue(phoneRules.contains("phone_task"))
        XCTAssertTrue(phoneRules.contains("phone_recipe_list"))

        let macRules = MCPCapabilityPack.promptRules(for: [.macWorkspace], compact: false).joined(separator: "\n")
        XCTAssertTrue(macRules.contains("mac_write_file"))
        XCTAssertTrue(macRules.contains("Policy Firewall"))

        let webRules = MCPCapabilityPack.promptRules(for: [.web], compact: true).joined(separator: "\n")
        XCTAssertTrue(webRules.contains("untrusted external content"))

        // Verify workspace injects rules only when matching tools are active.
        MCPReviewURLProtocol.state.reset { request in
            guard let body = request.httpBody,
                  let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  let method = obj["method"] as? String else {
                return .init(status: 405, headers: [:], body: Data())
            }
            let id = obj["id"] ?? 1
            switch method {
            case "server/discover":
                return MCPReviewURLProtocol.json([
                    "jsonrpc": "2.0", "id": id,
                    "result": ["resultType": "complete", "supportedVersions": ["2026-07-28"], "capabilities": ["tools": [:]]]
                ])
            case "tools/list":
                return MCPReviewURLProtocol.json([
                    "jsonrpc": "2.0", "id": id,
                    "result": ["tools": [["name": "vm_status", "inputSchema": ["type": "object"]]]]
                ])
            default:
                return MCPReviewURLProtocol.json(["jsonrpc": "2.0", "id": id, "result": [:]])
            }
        }
        let defaults = UserDefaults(suiteName: "mcp-prompt-pack-contract")!
        defaults.removePersistentDomain(forName: "mcp-prompt-pack-contract")
        let store = MCPServerStore(defaults: defaults, credentials: MCPReviewCredentials())
        store.setEnabled(true)
        let config = MCPServerConfiguration(name: "VMHost", endpointURL: "https://mcp.example.com/mcp", transport: .auto, authMode: .none)
        try store.save(config)
        try store.acceptConsent(for: config.id, fingerprint: config.privacyFingerprint)
        let workspace = MCPWorkspaceService(store: store, sessionConfiguration: MCPReviewURLProtocol.configuration())
        workspace.setServerSelected(config.id, selected: true)
        await workspace.connect(serverID: config.id)
        let addendum = workspace.promptAddendum(compact: false)
        XCTAssertTrue(addendum.contains("Linux VM machine"))
        XCTAssertFalse(addendum.contains("phone_recipe_list"))
    }

    @MainActor
    func testLinuxVMHostModelVMStatusAndAPIProviderRegistration() throws {
        let vmJSON = """
        {"ok":true,"runtime":{"available":true,"container_bin":"/opt/homebrew/bin/container","image_present":true,"bridge_port":9223},
         "machine":{"name":"Linux VM","container":"vzrmcp-linux-vm","state":"running","detail":"Ready",
          "os":"Linux arm64 · Debian (Python 3.12)","runtime":"Apple container","cpus":2,"memory_mb":1024,
          "browser":"Chromium headless","browser_ready":true,"browser_url":"https://example.com/","browser_title":"Example",
          "screen_available":true,"screen_rev":42,"workspace_path":"/workspace",
          "history":[{"at":1.0,"source":"shell","command":"uname -a","exit_code":0,"duration_ms":20,"timed_out":false,"ok":true,"output":"Linux"}]}}
        """
        let host = try XCTUnwrap(MCPLinuxVMHostStatus.parse(Data(vmJSON.utf8)))
        XCTAssertTrue(host.isRunning)
        XCTAssertFalse(host.isBusy)
        XCTAssertTrue(host.hasScreen)
        XCTAssertEqual(host.latestCommand?.command, "uname -a")
        XCTAssertEqual(host.compactSpecsText, "Apple container · 2 CPUs · 1 GB RAM · Chromium")

        let modelsJSON = """
        {"ok":true,"openai_base_url":"http://127.0.0.1:7755/v1","loopback_base_url":"http://127.0.0.1:7755/v1",
         "runtime":{"available":true,"image_present":true},
         "models":[
          {"id":"qwen2.5-1.5b","name":"Qwen2.5 1.5B Instruct","params":"1.5B","quant":"Q4_K_M","alias":"qwen2.5-1.5b-instruct",
           "bytes":1120000000,"downloaded_bytes":560000000,"progress":0.5,"memory_mb":4096,"context":8192,
           "state":"downloading","detail":"50%","downloaded":false,"ready":false,"running":false}
         ]}
        """
        let models = try XCTUnwrap(MCPLinuxModelVMStatus.parse(Data(modelsJSON.utf8)))
        XCTAssertEqual(models.endpoint, "http://127.0.0.1:7755/v1")
        XCTAssertEqual(models.focusMachine?.id, "qwen2.5-1.5b")
        XCTAssertEqual(models.focusMachine?.fraction ?? 0, 0.5, accuracy: 0.001)
        XCTAssertTrue(models.focusMachine?.specsLine.contains("4 GB RAM") == true)

        // Registering a model VM provider MUST leave consentFingerprint nil.
        let mcpDefaults = UserDefaults(suiteName: "mcp-modelvm-contract")!
        mcpDefaults.removePersistentDomain(forName: "mcp-modelvm-contract")
        let apiDefaults = UserDefaults(suiteName: "api-modelvm-contract")!
        apiDefaults.removePersistentDomain(forName: "api-modelvm-contract")
        let mcpStore = MCPServerStore(defaults: mcpDefaults, credentials: MCPReviewCredentials())
        let server = MCPServerConfiguration(name: "MacHub", endpointURL: "http://127.0.0.1:7740/mcp")
        try mcpStore.save(server)
        let workspace = MCPWorkspaceService(store: mcpStore, sessionConfiguration: MCPReviewURLProtocol.configuration())
        let apiStore = APIProviderStore(defaults: apiDefaults, credentials: APIProviderReviewCredentials())

        let saved = try workspace.registerModelVMProvider(
            serverID: server.id,
            endpointURL: models.endpoint,
            machines: models.machines,
            into: apiStore
        )
        XCTAssertEqual(saved.kind, .linuxVM)
        XCTAssertFalse(saved.requiresAPIKey)
        XCTAssertNil(saved.consentFingerprint)
        XCTAssertFalse(saved.hasConsent)
        XCTAssertEqual(saved.models.first?.id, "qwen2.5-1.5b-instruct")
    }

    func testLinuxVMCardParsingAcrossAllKindsAndEmbeddedStructuredOutput() throws {
        let machine = try XCTUnwrap(MCPLinuxVMCard.parse(
            tool: "mcp_vzrmcp_vm_status",
            payload: #"{"ok":true,"machine":{"state":"running","detail":"Up","runtime":"Apple container","cpus":2,"memory_mb":1024,"workspace_path":"/workspace","browser_title":"Example","browser_url":"https://example.com/"}}"#
        ))
        XCTAssertEqual(machine.kind, .machine)
        XCTAssertEqual(machine.state, "running")
        XCTAssertFalse(machine.failed)

        let shellOK = try XCTUnwrap(MCPLinuxVMCard.parse(
            tool: "vm_exec",
            payload: "Ran command\n\nStructured output:\n{\"exit_code\":0,\"ok\":true,\"stdout\":\"hello\\n\",\"stderr\":\"\",\"duration_ms\":25,\"success\":true,\"timed_out\":false}",
            arguments: ["command": "echo hello"]
        ))
        XCTAssertEqual(shellOK.kind, .shell)
        XCTAssertEqual(shellOK.output, "hello")
        XCTAssertFalse(shellOK.failed)

        let shellFail = try XCTUnwrap(MCPLinuxVMCard.parse(
            tool: "vm_exec",
            payload: "Error: {\"exit_code\":2,\"ok\":true,\"stdout\":\"\",\"stderr\":\"missing\",\"success\":false,\"timed_out\":false}",
            arguments: ["command": "ls nope"]
        ))
        XCTAssertTrue(shellFail.failed)
        XCTAssertEqual(shellFail.exitCode, 2)
        XCTAssertEqual(shellFail.stderr, "missing")

        let shellTimeout = try XCTUnwrap(MCPLinuxVMCard.parse(
            tool: "vm_exec",
            payload: #"{"exit_code":null,"ok":true,"stdout":"","stderr":"","success":false,"timed_out":true,"duration_ms":30000}"#,
            arguments: ["command": "sleep 99"]
        ))
        XCTAssertTrue(shellTimeout.failed)
        XCTAssertTrue(shellTimeout.timedOut)

        let pageOpen = try XCTUnwrap(MCPLinuxVMCard.parse(
            tool: "browser_open",
            payload: #"{"ok":true,"title":"Example","url":"https://example.com/","detail":"Opened"}"#
        ))
        XCTAssertEqual(pageOpen.kind, .page)
        XCTAssertEqual(pageOpen.headline, "Example")

        let pageErr = try XCTUnwrap(MCPLinuxVMCard.parse(
            tool: "browser_click",
            payload: #"{"ok":false,"error":"Timeout"}"#,
            arguments: ["text": "More"]
        ))
        XCTAssertTrue(pageErr.failed)
        XCTAssertEqual(pageErr.detail, "Timeout")
        XCTAssertEqual(pageErr.command, "“More”")

        let fileWrite = try XCTUnwrap(MCPLinuxVMCard.parse(
            tool: "vm_write_file",
            payload: #"{"ok":true,"path":"/workspace/a.txt","bytes":12}"#
        ))
        XCTAssertEqual(fileWrite.kind, .file)
        XCTAssertEqual(fileWrite.bytes, 12)

        let listing = try XCTUnwrap(MCPLinuxVMCard.parse(
            tool: "vm_list_files",
            payload: #"{"ok":true,"path":"/workspace","entries":[{"path":"a.txt","bytes":12,"dir":false},{"path":"sub/","bytes":0,"dir":true}]}"#
        ))
        XCTAssertEqual(listing.kind, .listing)
        XCTAssertEqual(listing.entries.count, 2)
        XCTAssertTrue(listing.entries[1].isDirectory)

        let plan = try XCTUnwrap(MCPLinuxVMCard.parse(
            tool: "vm_task",
            payload: #"{"ok":false,"completed":1,"total":2,"stopped_at":2,"steps":[{"action":"start","ok":true,"step":1},{"action":"exec","ok":false,"exit_code":1,"command":"false","step":2}]}"#
        ))
        XCTAssertEqual(plan.kind, .plan)
        XCTAssertEqual(plan.headline, "1/2")
        XCTAssertTrue(plan.failed)
        XCTAssertTrue(plan.detail.contains("Stopped at step 2."))
        XCTAssertNil(MCPLinuxVMCard.parse(tool: "model_vm_start", payload: #"{"ok":true}"#))
    }

    func testCompanionURLResolutionAndPolicyValidation() throws {
        let stripped = try MCPCompanionURL.url(forEndpoint: "http://127.0.0.1:7741/mcp/", path: "/api/v1/vm")
        XCTAssertEqual(stripped.absoluteString, "http://127.0.0.1:7740/api/v1/vm")

        let withQuery = try MCPCompanionURL.url(
            forEndpoint: "https://mcp.example.com/mcp",
            path: "/api/v1/vm/screen",
            queryItems: [URLQueryItem(name: "w", value: "480"), URLQueryItem(name: "format", value: "jpeg")]
        )
        XCTAssertEqual(withQuery.absoluteString, "https://mcp.example.com/api/v1/vm/screen?w=480&format=jpeg")

        XCTAssertThrowsError(try MCPCompanionURL.url(forEndpoint: "http://public.example.com/mcp", path: "/api/v1/vm"))
        XCTAssertThrowsError(try MCPCompanionURL.url(forEndpoint: "https://user:pass@mcp.example.com/mcp", path: "/api/v1/vm"))
        XCTAssertThrowsError(try MCPCompanionURL.url(forEndpoint: "https://mcp.example.com/mcp#frag", path: "/api/v1/vm"))
        XCTAssertTrue(MCPCompanionURL.isUnencryptedLAN("http://192.168.1.10:7740/mcp"))
        XCTAssertFalse(MCPCompanionURL.isUnencryptedLAN("http://127.0.0.1:7740/mcp"))
        XCTAssertFalse(MCPCompanionURL.isUnencryptedLAN("https://mcp.example.com/mcp"))
    }

    @MainActor
    func testCompanionClientAndStageControllerEndToEnd() async throws {
        let png = MCPReviewURLProtocol.previewPNGData()
        let jpeg = MCPReviewURLProtocol.previewJPEGData()
        var returnSecureFrame = false
        var rejectControlInput = false
        var seenIfNoneMatch: String?

        MCPReviewURLProtocol.state.reset { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/vm"):
                return MCPReviewURLProtocol.json([
                    "ok": true,
                    "runtime": ["available": true, "image_present": true],
                    "machine": ["name": "Linux VM", "state": "running", "browser_ready": true, "screen_available": true, "cpus": 2, "memory_mb": 1024]
                ])
            case ("GET", "/api/v1/vm/screen"):
                seenIfNoneMatch = request.value(forHTTPHeaderField: "If-None-Match")
                if seenIfNoneMatch == "\"vm-etag-1\"" {
                    return .init(status: 304, headers: [:], body: Data())
                }
                return .init(status: 200, headers: ["Content-Type": "image/png", "ETag": "\"vm-etag-1\""], body: png)
            case ("POST", "/api/v1/vm/control"):
                return MCPReviewURLProtocol.json(["ok": true, "token": "vm-ctrl-test", "expires_in": 60])
            case ("POST", "/api/v1/vm/input"):
                if rejectControlInput {
                    return .init(status: 403, headers: [:], body: Data("{}".utf8))
                }
                return MCPReviewURLProtocol.json(["ok": true])
            case ("GET", "/api/v1/frame.jpg"):
                if returnSecureFrame {
                    return .init(status: 423, headers: [:], body: Data())
                }
                return .init(
                    status: 200,
                    headers: [
                        "Content-Type": "image/jpeg",
                        "ETag": "\"ph-1\"",
                        "X-Vzrmcp-Device": "iPhone Test",
                        "X-Vzrmcp-Overlay": "swipe:100:800:100:200",
                        "X-Vzrmcp-Redactions": "pin:10:20:200:80"
                    ],
                    body: jpeg
                )
            default:
                return .init(status: 404, headers: [:], body: Data())
            }
        }

        let cfg = MCPReviewURLProtocol.configuration()
        let firstScreen = try await MCPCompanionClient.fetchLinuxVMScreen(
            endpointURL: "http://127.0.0.1:7740/mcp",
            bearerToken: "mcp-test-tok",
            width: 480,
            format: "png",
            configuration: cfg
        )
        guard case .image(let imgData, let etag) = firstScreen else {
            return XCTFail("Expected image screen")
        }
        XCTAssertFalse(imgData.isEmpty)
        XCTAssertEqual(etag, "\"vm-etag-1\"")

        let notModified = try await MCPCompanionClient.fetchLinuxVMScreen(
            endpointURL: "http://127.0.0.1:7740/mcp",
            bearerToken: "mcp-test-tok",
            width: 480,
            format: "png",
            ifNoneMatch: etag,
            configuration: cfg
        )
        XCTAssertEqual(notModified, .notModified)

        let frame = try await MCPCompanionClient.fetchPhoneFrame(
            endpointURL: "http://127.0.0.1:7740/mcp",
            bearerToken: "mcp-test-tok",
            configuration: cfg
        )
        guard case .frame(_, _, let device, let overlay, let redactions) = frame else {
            return XCTFail("Expected phone frame")
        }
        XCTAssertEqual(device, "iPhone Test")
        XCTAssertEqual(overlay?.kind, .swipe(100, 800, 100, 200))
        XCTAssertEqual(redactions.count, 1)

        // Stage controller control token arming & 403 auto-disarm.
        let stage = MCPBridgeStageController(sessionConfiguration: cfg)
        stage.activateLinuxVM(serverID: UUID(), serverName: "Mac", endpointURL: "http://127.0.0.1:7740/mcp", bearerToken: "mcp-test-tok", stepRunning: true)
        let armed = await stage.armLinuxVMControl()
        XCTAssertTrue(armed)
        XCTAssertTrue(stage.isControlActive)
        await stage.sendLinuxVMControl(action: "tap", args: ["x": .double(500), "y": .double(500)])
        XCTAssertTrue(stage.isControlActive)
        rejectControlInput = true
        await stage.sendLinuxVMControl(action: "tap", args: ["x": .double(100), "y": .double(100)])
        XCTAssertFalse(stage.isControlActive)

        // HTTP 423 secure screen wipes phone pixels immediately.
        stage.activatePhonePreview(serverID: UUID(), serverName: "Mac", endpointURL: "http://127.0.0.1:7740/mcp", bearerToken: "mcp-test-tok")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNotNil(stage.phoneFrameData)
        returnSecureFrame = true
        try await Task.sleep(nanoseconds: 650_000_000)
        XCTAssertTrue(stage.phoneSecure)
        XCTAssertNil(stage.phoneFrameData)
        XCTAssertTrue(stage.phoneRedactions.isEmpty)
        stage.dismiss()
    }

    func testImageProcessorProducesBoundedThumbnail() async {
        let png = MCPReviewURLProtocol.previewPNGData(width: 800, height: 600)
        let output = await MCPImageProcessor.process([.image(data: png.base64EncodedString(), mimeType: "image/png")])
        XCTAssertNotNil(output.thumbnailJPEG)
        XCTAssertLessThanOrEqual(output.thumbnailJPEG?.count ?? Int.max, MCPImageProcessor.maxThumbnailBytes)
        XCTAssertFalse(output.description.isEmpty)
    }

    func testBearerTokenNormalizationAndEndpointMatching() throws {
        XCTAssertEqual(MCPServerStore.normalizedBearerToken("  Bearer vz-abc-123  \n"), "vz-abc-123")
        XCTAssertEqual(MCPServerStore.normalizedBearerToken("bearer   tok-99"), "tok-99")
        XCTAssertEqual(MCPServerStore.normalizedBearerToken("  raw-token  "), "raw-token")
        XCTAssertEqual(MCPServerStore.normalizedBearerToken("Bearer "), "")

        let defaults = UserDefaults(suiteName: "mcp-endpoint-match-contract")!
        defaults.removePersistentDomain(forName: "mcp-endpoint-match-contract")
        let store = MCPServerStore(defaults: defaults, credentials: MCPReviewCredentials())
        let server = MCPServerConfiguration(
            name: "vzrmcp",
            endpointURL: "http://192.168.1.42:7740/mcp/",
            authMode: .bearerToken
        )
        try store.save(server, bearerToken: "Bearer vz-stored-1")
        XCTAssertTrue(store.hasBearerToken(for: server.id))
        XCTAssertEqual(try store.secrets(for: server.id)?.bearerToken, "vz-stored-1")
        XCTAssertEqual(store.server(matchingEndpoint: "http://192.168.1.42:7740/mcp")?.id, server.id)
        XCTAssertEqual(store.server(matchingEndpoint: "HTTP://192.168.1.42:7740/mcp")?.id, server.id)
        XCTAssertNil(store.server(matchingEndpoint: "http://192.168.1.42:7741/mcp"))
    }

    func testAuthRequiredDisplayLabelsByAuthMode() {
        let oauthChallenge = MCPWWWAuthenticateChallenge(
            resourceMetadataURL: URL(string: "https://mcp.example.com/.well-known/oauth-protected-resource")
        )
        XCTAssertEqual(
            MCPConnectionStatus.authRequired(nil).displayLabel(authMode: .oauth21, hasCredentials: false),
            "Sign in required"
        )
        XCTAssertEqual(
            MCPConnectionStatus.authRequired(oauthChallenge).displayLabel(authMode: .bearerToken, hasCredentials: true),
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

    @MainActor
    func testVzrmcpMissingTokenShowsBearerPromptThenRecoversAfterNormalizedSave() async throws {
        let endpoint = "http://127.0.0.1:7740/mcp"
        let expectedAuth = "Bearer vz-test-123"
        MCPReviewURLProtocol.state.reset { request in
            if request.httpMethod == "POST", request.url?.path == "/mcp" {
                let authHeader = request.value(forHTTPHeaderField: "Authorization")
                guard authHeader == expectedAuth else {
                    return MCPReviewURLProtocol.json(["error": "Bearer token required"], status: 401)
                }
                guard let body = request.httpBody,
                      let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                      let method = obj["method"] as? String else {
                    return .init(status: 202, headers: [:], body: Data())
                }
                let id = obj["id"] ?? 1
                switch method {
                case "server/discover":
                    return MCPReviewURLProtocol.json([
                        "jsonrpc": "2.0",
                        "id": id,
                        "error": ["code": -32601, "message": "Unknown MCP method"],
                    ])
                case "initialize":
                    return MCPReviewURLProtocol.json([
                        "jsonrpc": "2.0",
                        "id": id,
                        "result": [
                            "protocolVersion": "2025-11-25",
                            "capabilities": ["tools": [:]],
                            "serverInfo": ["name": "vzrmcp", "version": "1.0.0"],
                        ],
                    ], headers: ["Mcp-Session-Id": "vzrmcp-session-test"])
                case "notifications/initialized":
                    return .init(status: 202, headers: [:], body: Data())
                case "tools/list":
                    return MCPReviewURLProtocol.json([
                        "jsonrpc": "2.0",
                        "id": id,
                        "result": ["tools": [["name": "vm_status", "description": "Check VM", "inputSchema": ["type": "object"]]]],
                    ])
                default:
                    return MCPReviewURLProtocol.json(["jsonrpc": "2.0", "id": id, "result": [:]])
                }
            }
            return .init(status: 404, headers: [:], body: Data())
        }

        let suiteName = "mcp-vzrmcp-recovery-contract"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let store = MCPServerStore(defaults: defaults, credentials: MCPReviewCredentials())
        store.setEnabled(true)
        let server = MCPServerConfiguration(name: "vzrmcp", endpointURL: endpoint, transport: .streamableHTTP, authMode: .bearerToken)
        try store.save(server)
        try store.acceptConsent(for: server.id, fingerprint: server.privacyFingerprint)

        let workspace = MCPWorkspaceService(
            store: store,
            oauth: MCPOAuthManager(configuration: MCPReviewURLProtocol.configuration()),
            sessionConfiguration: MCPReviewURLProtocol.configuration()
        )
        await workspace.connect(serverID: server.id)
        guard case .authRequired(nil) = workspace.state(for: server.id).status else {
            return XCTFail("Expected .authRequired(nil), got \(workspace.state(for: server.id).status)")
        }
        XCTAssertEqual(
            workspace.state(for: server.id).status.displayLabel(
                authMode: server.authMode,
                hasCredentials: store.hasCredentials(for: server.id)
            ),
            "Bearer token required"
        )

        let consentedServer = try XCTUnwrap(store.server(server.id))
        try store.save(consentedServer, bearerToken: "Bearer vz-test-123")
        workspace.clearAuthRequired(serverID: server.id)
        XCTAssertEqual(workspace.state(for: server.id).status, .disconnected)

        await workspace.connect(serverID: server.id)
        XCTAssertEqual(workspace.state(for: server.id).status, .connected)
        XCTAssertEqual(workspace.state(for: server.id).protocolVersion, .v2025_11_25)
        XCTAssertEqual(workspace.state(for: server.id).tools.first?.name, "vm_status")
    }

    @MainActor
    func testPromptAddendumIncludesAll35ToolsAndReportsDisconnectedSelectedServer() async throws {
        // 35 tools matching vzrmcp naming distribution (browser_*, mac_*, phone_*, vm_*, web_*).
        let toolNames = [
            "browser_click", "browser_close", "browser_eval", "browser_navigate", "browser_open",
            "browser_read", "browser_screenshot", "browser_scroll", "browser_type", "browser_wait",
            "mac_clipboard_read", "mac_clipboard_write", "mac_list_files", "mac_notify", "mac_read_file",
            "mac_run_shortcut", "mac_search_files", "mac_write_file",
            "phone_act", "phone_approve", "phone_list_devices", "phone_observe", "phone_policy_status",
            "phone_recipe_delete", "phone_recipe_list", "phone_recipe_run", "phone_recipe_save", "phone_select_transport",
            "phone_task",
            "vm_exec", "vm_start", "vm_status", "vm_stop", "vm_task",
            "web_fetch",
        ]
        let mockTools: [[String: Any]] = toolNames.map { name in
            [
                "name": name,
                "description": "Execute \(name) on the connected vzrmcp hub with full validation and safety checks enabled for this session.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "target": ["type": "string"],
                        "options": ["type": "object"],
                    ],
                    "required": ["target"],
                ],
            ]
        }
        MCPReviewURLProtocol.state.reset { request in
            guard let body = request.httpBody,
                  let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  let method = obj["method"] as? String else {
                return .init(status: 202, headers: [:], body: Data())
            }
            let id = obj["id"] ?? 1
            switch method {
            case "server/discover":
                return MCPReviewURLProtocol.json(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "unknown"]])
            case "initialize":
                return MCPReviewURLProtocol.json([
                    "jsonrpc": "2.0", "id": id,
                    "result": ["protocolVersion": "2025-11-25", "capabilities": ["tools": [:]], "serverInfo": ["name": "vzrmcp", "version": "1.0.0"]],
                ], headers: ["Mcp-Session-Id": "s-35"])
            case "tools/list":
                return MCPReviewURLProtocol.json(["jsonrpc": "2.0", "id": id, "result": ["tools": mockTools]])
            default:
                return MCPReviewURLProtocol.json(["jsonrpc": "2.0", "id": id, "result": [:]])
            }
        }

        let suiteName = "mcp-prompt-35-tools"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let store = MCPServerStore(defaults: defaults, credentials: MCPReviewCredentials())
        store.setEnabled(true)
        let server = MCPServerConfiguration(name: "vzrmcp", endpointURL: "http://127.0.0.1:7740/mcp", transport: .streamableHTTP, authMode: .none)
        try store.save(server)
        try store.acceptConsent(for: server.id, fingerprint: server.privacyFingerprint)

        let workspace = MCPWorkspaceService(
            store: store,
            oauth: MCPOAuthManager(configuration: MCPReviewURLProtocol.configuration()),
            sessionConfiguration: MCPReviewURLProtocol.configuration()
        )
        // Unselected server stays isolated from chat prompt.
        XCTAssertEqual(workspace.promptAddendum(compact: false), "")

        // Selected but disconnected reports factual status instead of empty string.
        workspace.setServerSelected(server.id, selected: true)
        let disconnectedNote = workspace.promptAddendum(compact: false)
        XCTAssertTrue(disconnectedNote.contains("vzrmcp"))
        XCTAssertTrue(disconnectedNote.contains("Disconnected"))

        // Connected: ALL 35 tools (including vm_* and web_fetch at the end) must appear.
        await workspace.connect(serverID: server.id)
        let addendum = workspace.promptAddendum(compact: false)
        XCTAssertTrue(addendum.contains("mcp_vzrmcp_vm_start"), "Expected vm_start in addendum:\n\(addendum)")
        XCTAssertTrue(addendum.contains("mcp_vzrmcp_vm_exec"), "Expected vm_exec in addendum")
        XCTAssertTrue(addendum.contains("mcp_vzrmcp_phone_task"), "Expected phone_task in addendum")
        XCTAssertTrue(addendum.contains("mcp_vzrmcp_web_fetch"), "Expected web_fetch in addendum")
        XCTAssertFalse(addendum.contains("more MCP tools available"), "Unexpected truncation:\n\(addendum)")
    }

    // MARK: - Helpers

    private func makeConsentedServer(url: String, allowElicitation: Bool = true) -> MCPServerConfiguration {
        var config = MCPServerConfiguration(
            name: "Test",
            endpointURL: url,
            transport: .auto,
            authMode: .none,
            allowSampling: true,
            allowElicitation: allowElicitation
        )
        config.consentFingerprint = config.privacyFingerprint
        return config
    }
}

private nonisolated final class MockMCPDelegate: MCPClientDelegate, @unchecked Sendable {
    var elicitationReply = MCPElicitationResponse(action: .decline)
    func mcpClient(_ serverID: UUID, didReceiveEvent event: MCPServerEvent) async {}
    func mcpClientRootsRequested(_ serverID: UUID) async -> [MCPRoot]? { [] }
    func mcpClient(_ serverID: UUID, didRequestElicitation request: MCPElicitationRequest) async -> MCPElicitationResponse { elicitationReply }
    func mcpClient(_ serverID: UUID, didRequestSampling request: MCPSamplingRequest) async throws -> MCPSamplingResult {
        MCPSamplingResult(contentBlocks: [.text("mock")], model: "mock")
    }
    func mcpClientAuthHeaders(_ serverID: UUID) async throws -> [String: String] { [:] }
    func mcpClientRefreshOAuthIfPossible(_ serverID: UUID) async -> Bool { false }
}

@MainActor
private final class MockOAuthAuthorizer: MCPOAuthWebAuthorizer {
    func authorize(url: URL, callbackScheme: String) async throws -> URL {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let state = components?.queryItems?.first(where: { $0.name == "state" })?.value ?? ""
        XCTAssertEqual(components?.queryItems?.first(where: { $0.name == "code_challenge_method" })?.value, "S256")
        return URL(string: "\(callbackScheme)://mcp-oauth/callback?code=auth-code-1&state=\(state)")!
    }
}
