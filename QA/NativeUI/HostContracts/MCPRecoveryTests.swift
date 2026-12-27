import XCTest
@testable import NativeUIReview

/// Connection failures a user meets in practice: restarts, edits, double taps, expired sign-ins,
/// dropped streams and unreachable hosts. Each must end in a working or an honestly failed server.
@MainActor
final class MCPRecoveryTests: XCTestCase {
    private typealias Mock = MCPReviewHTTPState.MockResponse

    private nonisolated static func rpc(_ request: URLRequest) -> (method: String, id: Any) {
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        return (body?["method"] as? String ?? "", body?["id"] ?? 1)
    }

    private nonisolated static func ok(_ id: Any, _ result: [String: Any], headers: [String: String] = [:]) -> Mock {
        MCPReviewURLProtocol.json(["jsonrpc": "2.0", "id": id, "result": result], headers: headers)
    }

    private nonisolated static func empty(_ status: Int) -> Mock { .init(status: status, headers: [:], body: Data()) }

    /// A stateful 2025-11-25 server with one tool, `echo`, that answers "pong".
    private nonisolated static func statefulServer(_ request: URLRequest, sessionID: String? = nil) -> Mock {
        if request.httpMethod != "POST" { return empty(405) }
        let call = rpc(request)
        switch call.method {
        case "server/discover": return empty(400)
        case "initialize":
            return ok(call.id, ["protocolVersion": "2025-11-25", "capabilities": ["tools": [String: Any]()],
                                "serverInfo": ["name": "S", "version": "1"]],
                      headers: sessionID.map { ["Mcp-Session-Id": $0] } ?? [:])
        case "tools/list": return ok(call.id, ["tools": [["name": "echo", "inputSchema": ["type": "object"]]]])
        case "tools/call": return ok(call.id, ["content": [["type": "text", "text": "pong"]]])
        default: return empty(202)
        }
    }

    private func makeWorkspace(_ url: String = "https://mcp.example.com/mcp", auth: MCPAuthMode = .none,
                               token: String? = nil) throws -> (MCPServerStore, MCPWorkspaceService, UUID) {
        let defaults = UserDefaults(suiteName: "mcp-recovery-\(UUID().uuidString)")!
        let store = MCPServerStore(defaults: defaults, credentials: MCPReviewCredentials())
        store.setEnabled(true)
        let server = MCPServerConfiguration(name: "Hub", endpointURL: url, authMode: auth, approvalPolicy: .allowAll)
        try store.save(server, bearerToken: token)
        try store.acceptConsent(for: server.id, fingerprint: XCTUnwrap(store.server(server.id)).privacyFingerprint)
        let workspace = MCPWorkspaceService(
            store: store,
            oauth: MCPOAuthManager(configuration: MCPReviewURLProtocol.configuration(), skipDNSLookup: true),
            sessionConfiguration: MCPReviewURLProtocol.configuration()
        )
        workspace.setServerSelected(server.id, selected: true)
        return (store, workspace, server.id)
    }

    private func assertRecoversAfterRestart(_ rejection: @escaping @Sendable (Any) -> Mock,
                                            file: StaticString = #filePath, line: UInt = #line) async throws {
        let restarted = LockedFlag()
        MCPReviewURLProtocol.state.reset { request in
            let live = restarted.value ? "session-2" : "session-1"
            let call = Self.rpc(request)
            if request.httpMethod == "POST", !["server/discover", "initialize"].contains(call.method),
               request.value(forHTTPHeaderField: "Mcp-Session-Id") != live {
                return rejection(call.id)
            }
            return Self.statefulServer(request, sessionID: live)
        }
        let (_, workspace, id) = try makeWorkspace()
        await workspace.connect(serverID: id)
        let echo = try XCTUnwrap(workspace.activeToolBindings.first, file: file, line: line)
        restarted.value = true
        // Two calls at once must share one new handshake.
        async let first = workspace.executeTool(echo, arguments: [:])
        async let second = workspace.executeTool(echo, arguments: [:])
        let replies = await [first, second]
        XCTAssertEqual(replies, ["pong", "pong"], file: file, line: line)
        let handshakes = MCPReviewURLProtocol.state.requests.filter { Self.rpc($0).method == "initialize" }
        XCTAssertEqual(handshakes.count, 2, file: file, line: line)
        XCTAssertNil(handshakes.last?.value(forHTTPHeaderField: "Mcp-Session-Id"), file: file, line: line)
    }

    func testRecoversAfterServerRestart() async throws {
        try await assertRecoversAfterRestart { _ in Self.empty(404) }
    }

    func testRecoversWhenRestartedServerExplainsTheMissingSession() async throws {
        try await assertRecoversAfterRestart { id in
            MCPReviewURLProtocol.json(["jsonrpc": "2.0", "id": id, "error": ["code": -32001, "message": "Session not found"]], status: 404)
        }
        try await assertRecoversAfterRestart { id in
            MCPReviewURLProtocol.json(["jsonrpc": "2.0", "id": id,
                                       "error": ["code": -32000, "message": "Bad Request: No valid session ID provided"]], status: 400)
        }
    }

    func testEditedServerClosesItsSessionAndNeverSendsTheNewTokenToTheOldHost() async throws {
        MCPReviewURLProtocol.state.reset { Self.statefulServer($0) }
        let (store, workspace, id) = try makeWorkspace("https://old.example.com/mcp", auth: .bearerToken, token: "OLD-TOKEN")
        await workspace.connect(serverID: id)
        let echo = try XCTUnwrap(workspace.activeToolBindings.first)

        var edited = try XCTUnwrap(store.server(id))
        edited.endpointURL = "https://new.example.com/mcp"
        try store.save(edited, bearerToken: "NEW-TOKEN")

        XCTAssertEqual(workspace.state(for: id).status, .disconnected)
        XCTAssertTrue(workspace.activeToolBindings.isEmpty)
        let reply = await workspace.executeTool(echo, arguments: [:])
        XCTAssertTrue(reply.hasPrefix("Error:"), reply)
        XCTAssertFalse(MCPReviewURLProtocol.state.requests.contains {
            $0.url?.host == "old.example.com" && $0.value(forHTTPHeaderField: "Authorization")?.contains("NEW") == true
        })

        try store.acceptConsent(for: id, fingerprint: XCTUnwrap(store.server(id)).privacyFingerprint)
        await workspace.connect(serverID: id)
        XCTAssertEqual(workspace.state(for: id).status, .connected)
        XCTAssertEqual(MCPReviewURLProtocol.state.requests.last?.url?.host, "new.example.com")
    }

    func testChangingAToolChoiceKeepsTheSessionOpen() async throws {
        MCPReviewURLProtocol.state.reset { Self.statefulServer($0) }
        let (store, workspace, id) = try makeWorkspace()
        await workspace.connect(serverID: id)
        store.setToolAutoApproved("echo", approved: true, for: id)
        XCTAssertEqual(workspace.state(for: id).status, .connected)
        XCTAssertEqual(workspace.activeToolBindings.count, 1)
    }

    func testDoubleConnectEndsConnectedWithTools() async throws {
        MCPReviewURLProtocol.state.reset { request in
            if Self.rpc(request).method == "server/discover" { Thread.sleep(forTimeInterval: 0.1) }
            return Self.statefulServer(request)
        }
        for delay in [0, 30, 60, 120] {
            let (_, workspace, id) = try makeWorkspace()
            let first = Task { await workspace.connect(serverID: id) }
            try await Task.sleep(for: .milliseconds(delay))
            let second = Task { await workspace.connect(serverID: id) }
            await first.value
            await second.value
            XCTAssertEqual(workspace.state(for: id).status, .connected, "delay \(delay)")
            let echo = try XCTUnwrap(workspace.activeToolBindings.first, "delay \(delay)")
            let reply = await workspace.executeTool(echo, arguments: [:])
            XCTAssertEqual(reply, "pong", "delay \(delay)")
        }
    }

    func testConnectRenewsAnExpiredSignIn() async throws {
        MCPReviewURLProtocol.state.reset { request in
            if request.url?.path == "/token" {
                return MCPReviewURLProtocol.json(["access_token": "FRESH", "refresh_token": "R2", "expires_in": 3600, "token_type": "Bearer"])
            }
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer FRESH" else {
                return .init(status: 401, headers: ["WWW-Authenticate": "Bearer error=\"invalid_token\""], body: Data())
            }
            return Self.statefulServer(request)
        }
        let (store, workspace, id) = try makeWorkspace(auth: .oauth21)
        try store.saveOAuthBundle(MCPOAuthBundle(accessToken: "STALE", refreshToken: "R1", expiresAt: .now.addingTimeInterval(-600),
                                                 clientID: "c", tokenEndpoint: "https://auth.example.com/token"), for: id)
        await workspace.connect(serverID: id)
        XCTAssertEqual(workspace.state(for: id).status, .connected)
        XCTAssertEqual(MCPReviewURLProtocol.state.requests.filter { $0.url?.path == "/token" }.count, 1)
        XCTAssertEqual(try store.secrets(for: id)?.oauth?.refreshToken, "R2")
    }

    /// Tool calls get an accepted status and no answer, so only the stream could finish them.
    private func connectLegacyServer() async throws -> (MCPWorkspaceService, UUID, MCPToolBinding) {
        MCPReviewURLProtocol.state.reset { request in
            if request.httpMethod == "GET" {
                var stream = MCPReviewURLProtocol.sse("event: endpoint\ndata: /legacy/messages\n\n")
                stream.staysOpen = true
                return stream
            }
            if request.url?.path == "/legacy" { return Self.empty(405) }
            let call = Self.rpc(request)
            return call.method == "tools/call" ? Self.empty(202) : Self.statefulServer(request)
        }
        let (_, workspace, id) = try makeWorkspace("https://legacy.example.com/legacy")
        await workspace.connect(serverID: id)
        XCTAssertEqual(workspace.state(for: id).status, .connected)
        XCTAssertTrue(workspace.state(for: id).usesLegacySSE)
        return (workspace, id, try XCTUnwrap(workspace.activeToolBindings.first))
    }

    /// The first drop reconnects by itself; a server that drops again right away waits for the user.
    func testDroppedLegacyStreamFailsTheWaitingCallAndReconnectsOnce() async throws {
        let (workspace, id, echo) = try await connectLegacyServer()
        let call = Task { await workspace.executeTool(echo, arguments: [:]) }
        try await Task.sleep(for: .milliseconds(300))
        MCPReviewURLProtocol.state.closeStreams()
        let reply = await call.value
        XCTAssertTrue(reply.hasPrefix("Error:"), reply)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(workspace.state(for: id).status, .connected)
        XCTAssertFalse(workspace.activeToolBindings.isEmpty)
        MCPReviewURLProtocol.state.closeStreams()
        try await Task.sleep(for: .milliseconds(600))
        guard case .failed = workspace.state(for: id).status else {
            return XCTFail("a dead stream still shows \(workspace.state(for: id).status)")
        }
    }

    func testStoppingALegacyCallReturns() async throws {
        let (workspace, _, echo) = try await connectLegacyServer()
        let call = Task { await workspace.executeTool(echo, arguments: [:]) }
        try await Task.sleep(for: .milliseconds(300))
        workspace.cancelActiveOperations()
        let reply = await call.value
        XCTAssertTrue(reply.hasPrefix("Error:"), reply)
        MCPReviewURLProtocol.state.closeStreams()
    }

    /// Starting a request on a closed session used to raise an uncatchable exception.
    func testClosingWhileRequestsStartDoesNotCrash() async throws {
        MCPReviewURLProtocol.state.reset { Self.statefulServer($0) }
        for round in 0..<40 {
            let (_, workspace, id) = try makeWorkspace()
            await workspace.connect(serverID: id)
            let echo = try XCTUnwrap(workspace.activeToolBindings.first)
            let calls = (0..<4).map { _ in Task { await workspace.executeTool(echo, arguments: [:]) } }
            try await Task.sleep(for: .microseconds(round * 50))
            await workspace.disconnect(serverID: id, terminateSession: round.isMultiple(of: 2))
            for call in calls { _ = await call.value }
            XCTAssertEqual(workspace.state(for: id).status, .disconnected)
        }
    }

    func testStreamedEventIsBoundedAcrossLines() async throws {
        let line = "data: " + String(repeating: "x", count: 1_000) + "\n"
        let event = String(repeating: line, count: 17_500) + "\n"
        MCPReviewURLProtocol.state.reset { _ in MCPReviewURLProtocol.sse(event) }
        let transport = MCPStreamableHTTPTransport(endpoint: URL(string: "https://mcp.example.com/mcp")!,
                                                   configuration: MCPReviewURLProtocol.configuration())
        guard case .stream(let stream) = try await transport.send(body: Data("{}".utf8), metadata: .init()) else {
            return XCTFail("expected a stream")
        }
        do {
            for try await _ in stream { XCTFail("an oversized event was delivered") }
            XCTFail("an oversized event ended normally")
        } catch {
            XCTAssertEqual(error as? MCPError, .responseTooLarge)
        }
    }

    func testUnreachableHostIsTriedOnce() async throws {
        MCPReviewURLProtocol.state.reset { _ in .init(body: Data(), refusesConnection: true) }
        let (_, workspace, id) = try makeWorkspace()
        await workspace.connect(serverID: id)
        guard case .failed = workspace.state(for: id).status else { return XCTFail("\(workspace.state(for: id).status)") }
        XCTAssertEqual(MCPReviewURLProtocol.state.requests.count, 1)
    }

    func testSimultaneousPromptsWaitTheirTurnAndASwipeAnswersThem() async throws {
        MCPReviewURLProtocol.state.reset { request in
            let call = Self.rpc(request)
            guard call.method == "tools/call" else { return Self.statefulServer(request) }
            let ask = #"{"jsonrpc":"2.0","id":"ask-\#(call.id)","method":"elicitation/create","params":{"message":"Which one?","requestedSchema":{"type":"object","properties":{"name":{"type":"string"}}}}}"#
            let done = #"{"jsonrpc":"2.0","id":\#(call.id),"result":{"content":[{"type":"text","text":"done"}]}}"#
            return MCPReviewURLProtocol.sse("data: \(ask)\n\ndata: \(done)\n\n")
        }
        let (_, workspace, id) = try makeWorkspace()
        await workspace.connect(serverID: id)
        let echo = try XCTUnwrap(workspace.activeToolBindings.first)
        let calls = (0..<2).map { _ in Task { await workspace.executeTool(echo, arguments: [:]) } }

        for expectedRemaining in [1, 0] {
            for _ in 0..<40 where workspace.pendingElicitation == nil { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertNotNil(workspace.pendingElicitation, "\(expectedRemaining) still waiting")
            workspace.pendingElicitation = nil   // what a swipe-dismiss does
        }
        for call in calls {
            let reply = await call.value
            XCTAssertEqual(reply, "done")
        }
    }
}

private nonisolated final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool {
        get { lock.withLock { flag } }
        set { lock.withLock { flag = newValue } }
    }
}
