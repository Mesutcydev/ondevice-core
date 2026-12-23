import SwiftUI
import OnDeviceUI

nonisolated final class MCPReviewCredentials: MCPCredentialStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UUID: MCPServerSecrets] = [:]
    var fails = false

    func secrets(for id: UUID) throws -> MCPServerSecrets? {
        try lock.withLock {
            if fails { throw MCPError.credentialStorage }
            return storage[id]
        }
    }

    func setSecrets(_ secrets: MCPServerSecrets, for id: UUID) throws {
        try lock.withLock {
            if fails { throw MCPError.credentialStorage }
            if secrets.isEmpty { storage.removeValue(forKey: id) }
            else { storage[id] = secrets }
        }
    }

    func deleteSecrets(for id: UUID) throws {
        try lock.withLock {
            if fails { throw MCPError.credentialStorage }
            storage.removeValue(forKey: id)
        }
    }

    func deleteAll() throws {
        try lock.withLock {
            if fails { throw MCPError.credentialStorage }
            storage.removeAll()
        }
    }

    var count: Int { lock.withLock { storage.count } }
}

nonisolated final class MCPReviewHTTPState: @unchecked Sendable {
    struct MockResponse: Sendable {
        var status = 200
        var headers: [String: String] = ["Content-Type": "application/json"]
        var body: Data
        /// Fails like an unreachable host instead of answering.
        var refusesConnection = false
        /// Leaves the response open, like a live event stream, until `closeStreams()`.
        var staysOpen = false
    }

    private let lock = NSLock()
    private var openStreams: [@Sendable () -> Void] = []
    private var handler: (@Sendable (URLRequest) -> MockResponse)?
    private var recorded: [URLRequest] = []

    func reset(_ handler: @escaping @Sendable (URLRequest) -> MockResponse) {
        lock.withLock {
            self.handler = handler
            self.recorded = []
        }
    }

    func handle(_ request: URLRequest) -> MockResponse {
        var copy = request
        if copy.httpBody == nil, let stream = copy.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(contentsOf: buffer.prefix(read))
            }
            copy.httpBody = data
        }
        let fn = lock.withLock {
            recorded.append(copy)
            return handler
        }
        return fn?(copy) ?? MockResponse(status: 404, headers: ["Content-Type": "application/json"], body: Data("{}".utf8))
    }

    var requests: [URLRequest] { lock.withLock { recorded } }

    func addOpenStream(_ close: @escaping @Sendable () -> Void) { lock.withLock { openStreams.append(close) } }

    func closeStreams() {
        let open = lock.withLock { defer { openStreams = [] }; return openStreams }
        open.forEach { $0() }
    }
}

nonisolated final class MCPReviewURLProtocol: URLProtocol, @unchecked Sendable {
    static let state = MCPReviewHTTPState()

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host?.lowercased() else { return false }
        return host.hasSuffix(".example.com") || host == "mcp.example.com" || host == "auth.example.com"
            || host == "legacy.example.com" || host == "localhost" || host == "127.0.0.1"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let mock = Self.state.handle(request)
        if mock.refusesConnection {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: mock.status, httpVersion: "HTTP/1.1", headerFields: mock.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !mock.body.isEmpty {
            client?.urlProtocol(self, didLoad: mock.body)
        }
        if mock.staysOpen {
            Self.state.addOpenStream { [self] in client?.urlProtocolDidFinishLoading(self) }
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MCPReviewURLProtocol.self]
        return config
    }

    static func json(_ object: Any, status: Int = 200, headers: [String: String] = [:]) -> MCPReviewHTTPState.MockResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        var allHeaders = ["Content-Type": "application/json"]
        for (k, v) in headers { allHeaders[k] = v }
        return .init(status: status, headers: allHeaders, body: data)
    }

    static func sse(_ events: String, status: Int = 200, headers: [String: String] = [:]) -> MCPReviewHTTPState.MockResponse {
        var allHeaders = ["Content-Type": "text/event-stream"]
        for (k, v) in headers { allHeaders[k] = v }
        return .init(status: status, headers: allHeaders, body: Data(events.utf8))
    }

    static func previewPNGData(width: Int = 320, height: Int = 200) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 24, y: 24, width: width - 48, height: 28))
        }
        return image.pngData() ?? Data()
    }

    static func previewJPEGData(width: Int = 320, height: Int = 200) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor.darkGray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 20, y: 20, width: width - 40, height: 32))
        }
        return image.jpegData(compressionQuality: 0.7) ?? Data()
    }

    static func installPreviewHandler() {
        state.reset { request in
            if request.httpMethod == "GET" {
                switch request.url?.path {
                case "/api/v1/vm":
                    return json([
                        "ok": true,
                        "runtime": ["available": true, "image_present": true, "bridge_port": 9223],
                        "machine": [
                            "name": "Linux VM",
                            "state": "running",
                            "detail": "Linux VM is up — Chromium and the shell are ready.",
                            "os": "Linux arm64 · Debian (Python 3.12)",
                            "runtime": "Apple container",
                            "cpus": 2,
                            "memory_mb": 1024,
                            "browser": "Chromium headless · Playwright",
                            "browser_ready": true,
                            "browser_url": "https://example.com/",
                            "browser_title": "Example Domain",
                            "screen_available": true,
                            "screen_rev": 100,
                            "workspace_path": "/workspace",
                            "history": []
                        ]
                    ])
                case "/api/v1/vm/screen":
                    return .init(
                        status: 200,
                        headers: ["Content-Type": "image/png", "ETag": "\"vm-preview-1\""],
                        body: previewPNGData()
                    )
                case "/api/v1/models":
                    return json([
                        "ok": true,
                        "openai_base_url": "http://127.0.0.1:7755/v1",
                        "runtime": ["available": true, "image_present": true],
                        "models": [
                            [
                                "id": "qwen2.5-1.5b",
                                "name": "Qwen2.5 1.5B Instruct",
                                "params": "1.5B",
                                "quant": "Q4_K_M",
                                "alias": "qwen2.5-1.5b-instruct",
                                "memory_mb": 4096,
                                "context": 8192,
                                "state": "ready",
                                "detail": "Ready — endpoint on port 7755.",
                                "downloaded": true,
                                "ready": true,
                                "running": true
                            ]
                        ]
                    ])
                case "/api/v1/frame.jpg":
                    return .init(
                        status: 200,
                        headers: [
                            "Content-Type": "image/jpeg",
                            "ETag": "\"frame-1\"",
                            "X-Vzrmcp-Device": "iPhone Preview",
                            "X-Vzrmcp-Overlay": "tap:500:500",
                            "X-Vzrmcp-Redactions": "password:100:200:400:280"
                        ],
                        body: previewJPEGData()
                    )
                default:
                    break
                }
            }
            if request.httpMethod == "POST" {
                switch request.url?.path {
                case "/api/v1/vm/control":
                    return json(["ok": true, "token": "vm-ctrl-preview", "expires_in": 120])
                case "/api/v1/vm/input":
                    return json(["ok": true])
                default:
                    break
                }
            }
            guard let body = request.httpBody,
                  let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  let method = obj["method"] as? String else {
                return .init(status: 405, headers: [:], body: Data())
            }
            let id = obj["id"] ?? 1
            switch method {
            case "server/discover":
                return json([
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "resultType": "complete",
                        "supportedVersions": ["2026-07-28"],
                        "capabilities": [
                            "tools": ["listChanged": true],
                            "resources": ["subscribe": true, "listChanged": true],
                            "prompts": ["listChanged": true],
                            "logging": [:],
                            "completions": [:],
                            "tasks": ["list": [:], "cancel": [:]]
                        ],
                        "_meta": [
                            "io.modelcontextprotocol/serverInfo": ["name": "PreviewMCP", "version": "1.0.0"]
                        ],
                        "instructions": "Preview server for Native UI QA.",
                        "ttlMs": 60000
                    ]
                ])
            case "tools/list":
                return json([
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "tools": [
                            [
                                "name": "lookup_doc",
                                "title": "Lookup document",
                                "description": "Fetches a preview documentation snippet.",
                                "inputSchema": [
                                    "type": "object",
                                    "properties": ["query": ["type": "string"]],
                                    "required": ["query"]
                                ],
                                "annotations": ["readOnlyHint": true, "destructiveHint": false]
                            ]
                        ]
                    ]
                ])
            case "tools/call":
                let params = obj["params"] as? [String: Any]
                let args = params?["arguments"] as? [String: Any]
                let query = args?["query"] as? String ?? ""
                return json([
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "resultType": "complete",
                        "content": [["type": "text", "text": "Result for \(query)"]],
                        "structuredContent": ["query": query, "hits": 1]
                    ]
                ])
            case "resources/list":
                return json([
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "resources": [
                            ["uri": "doc://guide", "name": "Guide", "mimeType": "text/plain"]
                        ]
                    ]
                ])
            case "resources/templates/list":
                return json(["jsonrpc": "2.0", "id": id, "result": ["resourceTemplates": []]])
            case "resources/read":
                return json([
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "contents": [["uri": "doc://guide", "mimeType": "text/plain", "text": "Preview guide content."]]
                    ]
                ])
            case "prompts/list":
                return json([
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "prompts": [
                            [
                                "name": "summarize",
                                "title": "Summarize",
                                "description": "Creates a concise summary.",
                                "arguments": [["name": "topic", "required": true]]
                            ]
                        ]
                    ]
                ])
            case "tasks/list":
                return json(["jsonrpc": "2.0", "id": id, "result": ["tasks": []]])
            case "ping":
                return json(["jsonrpc": "2.0", "id": id, "result": [:]])
            default:
                return json(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]])
            }
        }
    }
}

@MainActor
final class MCPReviewFixture: ObservableObject {
    let store: MCPServerStore
    let workspace: MCPWorkspaceService

    init() {
        let defaults = UserDefaults(suiteName: "mcp-review")!
        defaults.removePersistentDomain(forName: "mcp-review")
        let credentials = MCPReviewCredentials()
        let store = MCPServerStore(defaults: defaults, credentials: credentials)
        let args = ProcessInfo.processInfo.arguments
        MCPReviewURLProtocol.installPreviewHandler()
        if args.contains("-mcp-enabled") {
            store.setEnabled(true)
            let server = MCPServerConfiguration(
                name: "Docs MCP",
                endpointURL: "https://mcp.example.com/mcp",
                transport: .auto,
                authMode: .bearerToken
            )
            try? store.save(server, bearerToken: "mcp-preview-token-001")
            try? store.acceptConsent(for: server.id, fingerprint: server.privacyFingerprint)
        }
        self.store = store
        self.workspace = MCPWorkspaceService(
            store: store,
            oauth: MCPOAuthManager(configuration: MCPReviewURLProtocol.configuration()),
            sessionConfiguration: MCPReviewURLProtocol.configuration()
        )
    }
}

struct MCPSettingsReview: View {
    @StateObject private var fixture = MCPReviewFixture()

    var body: some View {
        NavigationStack {
            MCPSettingsView(store: fixture.store, workspace: fixture.workspace)
        }
    }
}

struct MCPChatReview: View {
    @StateObject private var fixture = MCPReviewFixture()
    @State private var showPicker = false
    @State private var approval: MCPToolApprovalRequest?
    @State private var elicitation: MCPElicitationPrompt?
    @State private var sampling: MCPSamplingApprovalPrompt?
    @State private var showLinuxVMZoom = false

    private var previewVMCard: MCPLinuxVMCard {
        MCPLinuxVMCard.parse(
            tool: "vm_exec",
            payload: #"{"cwd":"/workspace","duration_ms":42,"exit_code":0,"ok":true,"stderr":"","stdout":"Python 3.12.0","success":true,"timed_out":false,"truncated":false}"#,
            arguments: ["command": "python3 --version"]
        )!
    }

    private var previewVMHost: MCPLinuxVMHostStatus {
        MCPLinuxVMHostStatus.parse(Data(#"""
        {"ok":true,"runtime":{"available":true,"image_present":true,"bridge_port":9223},
         "machine":{"name":"Linux VM","state":"running","detail":"Ready","os":"Linux arm64 · Debian",
          "runtime":"Apple container","cpus":2,"memory_mb":1024,"browser":"Chromium headless",
          "browser_ready":true,"browser_url":"https://example.com/","browser_title":"Example Domain",
          "screen_available":true,"screen_rev":10,"workspace_path":"/workspace","history":[]}}
        """#.utf8))!
    }

    var body: some View {
        NavigationStack {
            List {
                ODSettingsSection(title: "MCP Chat QA") {
                    MCPActionRow(title: "Open server picker", symbol: "puzzlepiece.extension") {
                        showPicker = true
                    }
                    .accessibilityIdentifier("qa.mcp.openPicker")
                    MCPRule()
                    MCPActionRow(title: "Preview approval sheet", symbol: "checkmark.shield") {
                        let tool = MCPTool(
                            name: "delete_item",
                            title: "Delete item",
                            description: "Deletes a remote record.",
                            annotations: .init(destructiveHint: true)
                        )
                        let binding = MCPToolBinding(alias: "mcp_docs_delete_item", serverID: UUID(), serverName: "Docs MCP", tool: tool)
                        approval = MCPToolApprovalRequest(binding: binding, arguments: ["id": .string("42")])
                    }
                    .accessibilityIdentifier("qa.mcp.previewApproval")
                    MCPRule()
                    MCPActionRow(title: "Preview elicitation sheet", symbol: "square.and.pencil") {
                        elicitation = MCPElicitationPrompt(
                            serverID: UUID(),
                            serverName: "Docs MCP",
                            request: MCPElicitationRequest(
                                mode: .form,
                                message: "Provide a workspace label.",
                                requestedSchema: .object([
                                    "type": .string("object"),
                                    "properties": .object(["label": .object(["type": .string("string"), "title": .string("Label")])]),
                                    "required": .array([.string("label")])
                                ])
                            )
                        )
                    }
                    .accessibilityIdentifier("qa.mcp.previewElicitation")
                    MCPRule()
                    MCPActionRow(title: "Preview sampling sheet", symbol: "text.bubble") {
                        sampling = MCPSamplingApprovalPrompt(
                            serverID: UUID(),
                            serverName: "Docs MCP",
                            request: MCPSamplingRequest(
                                messages: [.init(role: "user", contentBlocks: [.text("Summarize the fetched note.")])],
                                modelPreferences: nil,
                                systemPrompt: "Be concise.",
                                includeContext: nil,
                                temperature: nil,
                                maxTokens: 128,
                                stopSequences: nil,
                                metadata: nil,
                                tools: nil,
                                toolChoice: nil
                            )
                        )
                    }
                    .accessibilityIdentifier("qa.mcp.previewSampling")
                    MCPRule()
                    MCPActionRow(title: "Preview Linux VM zoom", symbol: "terminal") {
                        let image = UIImage(data: MCPReviewURLProtocol.previewPNGData())
                        fixture.workspace.bridgeStage.loadPreviewLinuxVM(host: previewVMHost, image: image)
                        showLinuxVMZoom = true
                    }
                    .accessibilityIdentifier("qa.mcp.previewLinuxVMZoom")
                }

                ODSettingsSection(title: "Linux VM Card Preview") {
                    MCPLinuxVMCardView(card: previewVMCard)
                        .padding(ODLayout.settingsPageInset)
                }
            }
            .navigationTitle("MCP chat")
            .modifier(MCPPageStyle())
            .sheet(isPresented: $showPicker) {
                MCPChatPickerSheet(
                    store: fixture.store,
                    workspace: fixture.workspace,
                    onAttachResource: { _, _ in },
                    onInsertPrompt: { _ in }
                )
            }
            .sheet(item: $approval) { req in
                MCPToolApprovalSheet(request: req) { _, _ in approval = nil }
            }
            .sheet(item: $elicitation) { prompt in
                MCPElicitationSheet(prompt: prompt) { _ in elicitation = nil }
            }
            .sheet(item: $sampling) { prompt in
                MCPSamplingApprovalSheet(prompt: prompt, modelName: "Local Model") { _ in sampling = nil }
            }
            .sheet(isPresented: $showLinuxVMZoom) {
                MCPLinuxVMZoomSheet(stage: fixture.workspace.bridgeStage)
            }
        }
    }
}
