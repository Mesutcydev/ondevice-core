import Foundation

// MARK: - Notifications & Delegate

nonisolated enum MCPServerEvent: Sendable {
    case toolsListChanged
    case resourcesListChanged
    case resourceUpdated(uri: String)
    case promptsListChanged
    case progress(MCPProgressUpdate)
    case logMessage(MCPLogEntry)
    case taskStatus(MCPTask)
    case elicitationComplete(id: String)
    /// The only reply channel closed; nothing can be answered until the app reconnects.
    case connectionLost
}

nonisolated protocol MCPClientDelegate: Sendable {
    func mcpClient(_ serverID: UUID, didReceiveEvent event: MCPServerEvent) async
    func mcpClientRootsRequested(_ serverID: UUID) async -> [MCPRoot]?
    func mcpClient(_ serverID: UUID, didRequestElicitation request: MCPElicitationRequest) async -> MCPElicitationResponse
    func mcpClient(_ serverID: UUID, didRequestSampling request: MCPSamplingRequest) async throws -> MCPSamplingResult
    func mcpClientAuthHeaders(_ serverID: UUID) async throws -> [String: String]
    func mcpClientRefreshOAuthIfPossible(_ serverID: UUID) async -> Bool
}

nonisolated struct MCPConnectionSnapshot: Equatable, Sendable {
    let protocolVersion: MCPProtocolVersion
    let serverInfo: MCPImplementation?
    let capabilities: MCPServerCapabilities
    let instructions: String?
    let cacheExpiresAt: Date?
    let usesLegacySSE: Bool
}

// MARK: - MCP Client Session Actor

actor MCPClientSession {
    static let clientInfo = MCPImplementation(name: "TokenAI", title: "Token AI", version: MCPClientIdentity.version)
    private static let maxPaginationPages = 50
    private static let maxMRTRRoundTrips = 8
    private static let maxTaskPolls = 120

    private let configuration: MCPServerConfiguration
    private let sessionConfiguration: URLSessionConfiguration
    private let delegate: any MCPClientDelegate

    private var transport: (any MCPTransport)?
    private var negotiatedVersion: MCPProtocolVersion?
    private var serverCapabilities: MCPServerCapabilities = .init()
    private var serverInfo: MCPImplementation?
    private var serverInstructions: String?
    private var discoverCacheExpiry: Date?
    private var usesLegacySSE = false
    private var isConnected = false

    private var nextID: Int64 = 1
    private var pendingResponses: [String: CheckedContinuation<MCPJSONValue, Error>] = [:]
    private var progressHandlers: [String: @Sendable (MCPProgressUpdate) async -> Void] = [:]
    private var backgroundStreamTask: Task<Void, Never>?
    private var subscribedURIs: Set<String> = []
    private var sessionGeneration = 0
    private var reinitializeTask: Task<Void, Error>?

    init(configuration: MCPServerConfiguration,
         sessionConfiguration: URLSessionConfiguration = .ephemeral,
         delegate: any MCPClientDelegate) {
        self.configuration = configuration
        self.sessionConfiguration = sessionConfiguration
        self.delegate = delegate
    }

    // MARK: Connection & Dual-Era Negotiation

    func connect() async throws -> MCPConnectionSnapshot {
        guard configuration.isEnabled else { throw MCPError.disabled }
        guard configuration.hasConsent else { throw MCPError.consentRequired }
        let endpoint = try MCPValidation.validatedEndpoint(configuration.endpointURL)

        await disconnect(terminateSession: false)

        if configuration.transport == .legacySSE {
            return try await connectLegacySSE(endpoint: endpoint)
        }

        let httpTransport = MCPStreamableHTTPTransport(
            endpoint: endpoint,
            configuration: sessionConfiguration.copy() as? URLSessionConfiguration ?? .ephemeral
        )
        self.transport = httpTransport
        self.usesLegacySSE = false

        // Step 1: Attempt 2026-07-28 stateless `server/discover`.
        do {
            let discovered = try await attemptDiscover(using: httpTransport)
            if discovered.supportedVersions.contains(.v2026_07_28) {
                negotiatedVersion = .v2026_07_28
                serverCapabilities = discovered.capabilities
                serverInfo = discovered.serverInfo
                serverInstructions = discovered.instructions
                discoverCacheExpiry = discovered.ttlMs.map { Date().addingTimeInterval(Double($0) / 1_000.0) }
                isConnected = true
                return currentSnapshot()
            }
            // Server answered discover without 2026-07-28 -> fall through to stateful initialize.
        } catch let error as MCPError {
            switch error {
            case .authRequired, .insufficientScope, .cancelled, .connection:
                // A host that cannot be reached will not answer `initialize` either.
                await httpTransport.close()
                self.transport = nil
                throw error
            case .http(let code) where code == 400 || code == 404 || code == 405:
                // Possibly a legacy HTTP+SSE server or a stateful server rejecting `server/discover`.
                break
            case .rpcError(let code, _) where code == MCPJSONRPCError.methodNotFound
                || code == MCPJSONRPCError.invalidParams
                || code == MCPJSONRPCError.unsupportedProtocolVersion:
                break
            case .invalidResponse, .legacyTransportFallback:
                break
            default:
                break
            }
        } catch {
            if error is CancellationError {
                await httpTransport.close()
                self.transport = nil
                throw MCPError.cancelled
            }
        }

        // Step 2: Attempt stateful Streamable HTTP `initialize` (2025-11-25 .. 2024-11-05).
        do {
            try await openStatefulSession(using: httpTransport)
            return currentSnapshot()
        } catch let error as MCPError {
            await httpTransport.close()
            self.transport = nil
            if configuration.transport == .auto,
               case .http(let code) = error,
               code == 400 || code == 404 || code == 405 {
                return try await connectLegacySSE(endpoint: endpoint)
            }
            throw error
        }
    }

    private func openStatefulSession(using httpTransport: any MCPTransport) async throws {
        let initResult = try await performInitialize(using: httpTransport, proposedVersion: .v2025_11_25)
        guard let version = MCPProtocolVersion(rawValue: initResult.protocolVersion) else {
            throw MCPError.unsupportedProtocol(MCPProtocolVersion.allSupported)
        }
        guard transport === httpTransport else { throw MCPError.cancelled }
        negotiatedVersion = version
        serverCapabilities = initResult.capabilities
        serverInfo = initResult.serverInfo
        serverInstructions = initResult.instructions
        isConnected = true
        try await sendNotification(method: "notifications/initialized", params: nil)
        startBackgroundStreamLoop(protocolVersion: version)
    }

    /// Opens a fresh session after the server forgot the old one, for example after a restart.
    /// Calls that fail together share one handshake; `generation` is the session the caller used.
    private func reinitialize(after generation: Int) async throws {
        guard generation == sessionGeneration else { return }
        if let reinitializeTask { return try await reinitializeTask.value }
        guard isConnected, let transport else { throw MCPError.notConnected }
        let task = Task { try await openStatefulSession(using: transport) }
        reinitializeTask = task
        defer { reinitializeTask = nil }
        try await task.value
        sessionGeneration += 1
        for uri in subscribedURIs { try? await subscribeResource(uri: uri) }
        await delegate.mcpClient(configuration.id, didReceiveEvent: .toolsListChanged)
    }

    private func connectLegacySSE(endpoint: URL) async throws -> MCPConnectionSnapshot {
        let legacy = MCPLegacySSETransport(
            endpoint: endpoint,
            configuration: sessionConfiguration.copy() as? URLSessionConfiguration ?? .ephemeral
        )
        self.transport = legacy
        self.usesLegacySSE = true
        let authHeaders = try await delegate.mcpClientAuthHeaders(configuration.id)
        guard let stream = try await legacy.openEventStream(authHeaders: authHeaders, protocolVersion: .v2024_11_05) else {
            await legacy.close()
            self.transport = nil
            throw MCPError.connection
        }
        startSSEConsumer(stream)
        do {
            let initResult = try await performInitialize(using: legacy, proposedVersion: .v2024_11_05)
            guard transport === legacy else { throw MCPError.connection }
            let version = MCPProtocolVersion(rawValue: initResult.protocolVersion) ?? .v2024_11_05
            negotiatedVersion = version
            serverCapabilities = initResult.capabilities
            serverInfo = initResult.serverInfo
            serverInstructions = initResult.instructions
            isConnected = true
            try await sendNotification(method: "notifications/initialized", params: nil)
            return currentSnapshot()
        } catch {
            await disconnect(terminateSession: false)
            throw error
        }
    }

    func disconnect(terminateSession: Bool) async {
        isConnected = false
        backgroundStreamTask?.cancel()
        backgroundStreamTask = nil
        let pending = pendingResponses
        pendingResponses.removeAll()
        progressHandlers.removeAll()
        subscribedURIs.removeAll()
        for continuation in pending.values {
            continuation.resume(throwing: MCPError.cancelled)
        }
        if let transport {
            if terminateSession {
                let authHeaders = (try? await delegate.mcpClientAuthHeaders(configuration.id)) ?? [:]
                await transport.terminateSession(authHeaders: authHeaders, protocolVersion: negotiatedVersion)
            }
            await transport.close()
        }
        transport = nil
        negotiatedVersion = nil
        discoverCacheExpiry = nil
    }

    func snapshot() -> MCPConnectionSnapshot? {
        guard isConnected, negotiatedVersion != nil else { return nil }
        return currentSnapshot()
    }

    private func currentSnapshot() -> MCPConnectionSnapshot {
        MCPConnectionSnapshot(
            protocolVersion: negotiatedVersion ?? .v2025_11_25,
            serverInfo: serverInfo,
            capabilities: serverCapabilities,
            instructions: serverInstructions,
            cacheExpiresAt: discoverCacheExpiry,
            usesLegacySSE: usesLegacySSE
        )
    }

    // MARK: Core RPCs

    func ping() async throws {
        try ensureConnected()
        _ = try await callRPC(method: "ping", params: .object([:]), targetName: nil, progressHandler: nil)
    }

    func listTools() async throws -> [MCPTool] {
        try ensureConnected()
        guard serverCapabilities.supportsTools else { return [] }
        var tools: [MCPTool] = []
        var cursor: String?
        var seenCursors = Set<String>()
        for _ in 0..<Self.maxPaginationPages {
            var params: [String: MCPJSONValue] = [:]
            if let cursor { params["cursor"] = .string(cursor) }
            let result = try await callRPC(method: "tools/list", params: .object(params), targetName: nil, progressHandler: nil)
            if let items = result["tools"]?.arrayValue {
                tools += try decodeList([MCPTool].self, from: .array(items))
            }
            if let next = result["nextCursor"]?.stringValue, !next.isEmpty, seenCursors.insert(next).inserted {
                cursor = next
            } else {
                break
            }
        }
        return tools
    }

    func callTool(name: String,
                  arguments: [String: MCPJSONValue],
                  taskTTL: Int? = nil,
                  onProgress: (@Sendable (MCPProgressUpdate) async -> Void)? = nil) async throws -> MCPToolCallResult {
        try ensureConnected()
        var params: [String: MCPJSONValue] = [
            "name": .string(name),
            "arguments": .object(arguments),
        ]
        if let taskTTL {
            params["task"] = .object(["ttl": .int(Int64(taskTTL))])
            let raw = try await callRPC(method: "tools/call", params: .object(params), targetName: name, progressHandler: onProgress)
            if let created = try? decodeValue(MCPCreateTaskResult.self, from: raw) {
                return try await waitForTaskAndDecodeToolResult(created.task)
            }
            return try decodeValue(MCPToolCallResult.self, from: raw)
        }

        var activeParams = params
        for _ in 0..<Self.maxMRTRRoundTrips {
            let raw = try await callRPC(method: "tools/call", params: .object(activeParams), targetName: name, progressHandler: onProgress)
            let result = try decodeValue(MCPToolCallResult.self, from: raw)
            if result.requiresInput, let inputRequests = result.inputRequests {
                let responses = try await fulfillMRTRRequests(inputRequests)
                activeParams["inputResponses"] = .object(responses)
                if let state = result.requestState {
                    activeParams["requestState"] = .string(state)
                }
                continue
            }
            return result
        }
        throw MCPError.tooManyRoundTrips
    }

    func listResources() async throws -> [MCPResource] {
        try ensureConnected()
        guard serverCapabilities.supportsResources else { return [] }
        var items: [MCPResource] = []
        var cursor: String?
        var seen = Set<String>()
        for _ in 0..<Self.maxPaginationPages {
            var params: [String: MCPJSONValue] = [:]
            if let cursor { params["cursor"] = .string(cursor) }
            let result = try await callRPC(method: "resources/list", params: .object(params), targetName: nil, progressHandler: nil)
            if let list = result["resources"]?.arrayValue {
                items += try decodeList([MCPResource].self, from: .array(list))
            }
            if let next = result["nextCursor"]?.stringValue, !next.isEmpty, seen.insert(next).inserted {
                cursor = next
            } else {
                break
            }
        }
        return items
    }

    func listResourceTemplates() async throws -> [MCPResourceTemplate] {
        try ensureConnected()
        guard serverCapabilities.supportsResources else { return [] }
        var items: [MCPResourceTemplate] = []
        var cursor: String?
        var seen = Set<String>()
        for _ in 0..<Self.maxPaginationPages {
            var params: [String: MCPJSONValue] = [:]
            if let cursor { params["cursor"] = .string(cursor) }
            let result = try await callRPC(method: "resources/templates/list", params: .object(params), targetName: nil, progressHandler: nil)
            if let list = result["resourceTemplates"]?.arrayValue {
                items += try decodeList([MCPResourceTemplate].self, from: .array(list))
            }
            if let next = result["nextCursor"]?.stringValue, !next.isEmpty, seen.insert(next).inserted {
                cursor = next
            } else {
                break
            }
        }
        return items
    }

    func readResource(uri: String) async throws -> MCPResourceReadResult {
        try ensureConnected()
        var params: [String: MCPJSONValue] = ["uri": .string(uri)]
        for _ in 0..<Self.maxMRTRRoundTrips {
            let raw = try await callRPC(method: "resources/read", params: .object(params), targetName: uri, progressHandler: nil)
            let result = try decodeValue(MCPResourceReadResult.self, from: raw)
            if result.requiresInput, let inputRequests = result.inputRequests {
                params["inputResponses"] = .object(try await fulfillMRTRRequests(inputRequests))
                if let state = result.requestState { params["requestState"] = .string(state) }
                continue
            }
            return result
        }
        throw MCPError.tooManyRoundTrips
    }

    func subscribeResource(uri: String) async throws {
        try ensureConnected()
        guard serverCapabilities.supportsResourceSubscriptions else {
            throw MCPError.capabilityUnavailable("resources.subscribe")
        }
        _ = try await callRPC(method: "resources/subscribe", params: .object(["uri": .string(uri)]), targetName: uri, progressHandler: nil)
        subscribedURIs.insert(uri)
    }

    func unsubscribeResource(uri: String) async throws {
        try ensureConnected()
        guard serverCapabilities.supportsResourceSubscriptions else {
            throw MCPError.capabilityUnavailable("resources.subscribe")
        }
        _ = try await callRPC(method: "resources/unsubscribe", params: .object(["uri": .string(uri)]), targetName: uri, progressHandler: nil)
        subscribedURIs.remove(uri)
    }

    func listPrompts() async throws -> [MCPPrompt] {
        try ensureConnected()
        guard serverCapabilities.supportsPrompts else { return [] }
        var items: [MCPPrompt] = []
        var cursor: String?
        var seen = Set<String>()
        for _ in 0..<Self.maxPaginationPages {
            var params: [String: MCPJSONValue] = [:]
            if let cursor { params["cursor"] = .string(cursor) }
            let result = try await callRPC(method: "prompts/list", params: .object(params), targetName: nil, progressHandler: nil)
            if let list = result["prompts"]?.arrayValue {
                items += try decodeList([MCPPrompt].self, from: .array(list))
            }
            if let next = result["nextCursor"]?.stringValue, !next.isEmpty, seen.insert(next).inserted {
                cursor = next
            } else {
                break
            }
        }
        return items
    }

    func getPrompt(name: String, arguments: [String: String]) async throws -> MCPPromptGetResult {
        try ensureConnected()
        var params: [String: MCPJSONValue] = ["name": .string(name)]
        if !arguments.isEmpty {
            params["arguments"] = .object(arguments.mapValues { .string($0) })
        }
        for _ in 0..<Self.maxMRTRRoundTrips {
            let raw = try await callRPC(method: "prompts/get", params: .object(params), targetName: name, progressHandler: nil)
            let result = try decodeValue(MCPPromptGetResult.self, from: raw)
            if result.requiresInput, let inputRequests = result.inputRequests {
                params["inputResponses"] = .object(try await fulfillMRTRRequests(inputRequests))
                if let state = result.requestState { params["requestState"] = .string(state) }
                continue
            }
            return result
        }
        throw MCPError.tooManyRoundTrips
    }

    func complete(ref: MCPCompletionReference,
                  argumentName: String,
                  value: String,
                  contextArguments: [String: String] = [:]) async throws -> MCPCompletionResult {
        try ensureConnected()
        guard serverCapabilities.supportsCompletions else {
            return MCPCompletionResult(completion: .init(values: [], total: 0, hasMore: false))
        }
        var params: [String: MCPJSONValue] = [
            "ref": ref.jsonValue,
            "argument": .object(["name": .string(argumentName), "value": .string(value)]),
        ]
        if !contextArguments.isEmpty {
            params["context"] = .object(["arguments": .object(contextArguments.mapValues { .string($0) })])
        }
        let raw = try await callRPC(method: "completion/complete", params: .object(params), targetName: nil, progressHandler: nil)
        return try decodeValue(MCPCompletionResult.self, from: raw)
    }

    func setLoggingLevel(_ level: MCPLogLevel) async throws {
        try ensureConnected()
        guard serverCapabilities.supportsLogging else {
            throw MCPError.capabilityUnavailable("logging")
        }
        _ = try await callRPC(method: "logging/setLevel", params: .object(["level": .string(level.rawValue)]), targetName: nil, progressHandler: nil)
    }

    func getTask(id: String) async throws -> MCPTask {
        try ensureConnected()
        let raw = try await callRPC(method: "tasks/get", params: .object(["taskId": .string(id)]), targetName: id, progressHandler: nil)
        return try decodeValue(MCPTask.self, from: raw)
    }

    func taskResult(id: String) async throws -> MCPJSONValue {
        try ensureConnected()
        return try await callRPC(method: "tasks/result", params: .object(["taskId": .string(id)]), targetName: id, progressHandler: nil)
    }

    func listTasks() async throws -> [MCPTask] {
        try ensureConnected()
        guard serverCapabilities.supportsTasks else { return [] }
        let raw = try await callRPC(method: "tasks/list", params: .object([:]), targetName: nil, progressHandler: nil)
        guard let list = raw["tasks"]?.arrayValue else { return [] }
        return try decodeList([MCPTask].self, from: .array(list))
    }

    func cancelTask(id: String) async throws -> MCPTask {
        try ensureConnected()
        let raw = try await callRPC(method: "tasks/cancel", params: .object(["taskId": .string(id)]), targetName: id, progressHandler: nil)
        return try decodeValue(MCPTask.self, from: raw)
    }

    func notifyRootsListChanged() async {
        guard isConnected, configuration.exposeRoots else { return }
        try? await sendNotification(method: "notifications/roots/list_changed", params: nil)
    }

    // MARK: Private Handshake & Discovery

    private func attemptDiscover(using transport: MCPStreamableHTTPTransport) async throws -> MCPDiscoverResult {
        let id = allocateID()
        let meta = buildStatelessMeta(protocolVersion: .v2026_07_28)
        let request = MCPJSONRPCRequest(id: id, method: "server/discover", params: .object(["_meta": meta]))
        let data = try JSONEncoder().encode(request)
        let authHeaders = try await delegate.mcpClientAuthHeaders(configuration.id)
        let response = try await transport.send(
            body: data,
            metadata: MCPTransportRequestMetadata(
                method: "server/discover",
                targetName: nil,
                protocolVersion: .v2026_07_28,
                authHeaders: authHeaders
            )
        )
        let value = try await extractSingleResponse(from: response, expectedID: id)
        return try MCPDiscoverResult(json: value)
    }

    private func performInitialize(using transport: any MCPTransport,
                                   proposedVersion: MCPProtocolVersion) async throws -> MCPInitializeResult {
        let capsValue = try encodeToJSONValue(MCPClientCapabilities.forConfiguration(configuration))
        let clientValue = try encodeToJSONValue(Self.clientInfo)
        let params: MCPJSONValue = .object([
            "protocolVersion": .string(proposedVersion.rawValue),
            "capabilities": capsValue,
            "clientInfo": clientValue,
        ])
        let id = allocateID()
        let request = MCPJSONRPCRequest(id: id, method: "initialize", params: params)
        let data = try JSONEncoder().encode(request)
        let authHeaders = try await delegate.mcpClientAuthHeaders(configuration.id)
        let metadata = MCPTransportRequestMetadata(
            method: "initialize",
            targetName: nil,
            protocolVersion: proposedVersion,
            authHeaders: authHeaders
        )
        let value: MCPJSONValue
        if usesLegacySSE {
            value = try await sendAndAwaitViaStream(transport: transport, body: data, id: id, metadata: metadata)
        } else {
            let response = try await transport.send(body: data, metadata: metadata)
            value = try await extractSingleResponse(from: response, expectedID: id)
        }
        return try decodeValue(MCPInitializeResult.self, from: value)
    }

    private func buildStatelessMeta(protocolVersion: MCPProtocolVersion) -> MCPJSONValue {
        let caps = (try? encodeToJSONValue(MCPClientCapabilities.forConfiguration(configuration))) ?? .object([:])
        let info = (try? encodeToJSONValue(Self.clientInfo)) ?? .object([:])
        return .object([
            "io.modelcontextprotocol/protocolVersion": .string(protocolVersion.rawValue),
            "io.modelcontextprotocol/clientInfo": info,
            "io.modelcontextprotocol/clientCapabilities": caps,
        ])
    }

    // MARK: MRTR & Task Polling

    private func fulfillMRTRRequests(_ requests: [String: MCPMRTRInputRequest]) async throws -> [String: MCPJSONValue] {
        var responses: [String: MCPJSONValue] = [:]
        for (key, req) in requests.sorted(by: { $0.key < $1.key }) {
            try Task.checkCancellation()
            switch req.method {
            case "elicitation/create":
                guard configuration.allowElicitation else {
                    responses[key] = try encodeToJSONValue(MCPElicitationResponse(action: .decline))
                    continue
                }
                guard let params = req.params,
                      let elicitation = try? decodeValue(MCPElicitationRequest.self, from: params) else {
                    responses[key] = try encodeToJSONValue(MCPElicitationResponse(action: .cancel))
                    continue
                }
                let answer = await delegate.mcpClient(configuration.id, didRequestElicitation: elicitation)
                responses[key] = try encodeToJSONValue(answer)
            case "sampling/createMessage":
                guard configuration.allowSampling else {
                    throw MCPError.capabilityUnavailable("sampling")
                }
                guard let params = req.params,
                      let sampling = try? decodeValue(MCPSamplingRequest.self, from: params) else {
                    throw MCPError.invalidResponse
                }
                let answer = try await delegate.mcpClient(configuration.id, didRequestSampling: sampling)
                responses[key] = try encodeToJSONValue(answer)
            case "roots/list":
                let roots = configuration.exposeRoots ? (await delegate.mcpClientRootsRequested(configuration.id) ?? []) : []
                responses[key] = .object(["roots": try encodeToJSONValue(roots)])
            default:
                throw MCPError.capabilityUnavailable(req.method)
            }
        }
        return responses
    }

    private func waitForTaskAndDecodeToolResult(_ initial: MCPTask) async throws -> MCPToolCallResult {
        var task = initial
        await delegate.mcpClient(configuration.id, didReceiveEvent: .taskStatus(task))
        for _ in 0..<Self.maxTaskPolls {
            if task.status.isTerminal { break }
            let delayMs = max(200, min(5_000, task.pollInterval ?? 500))
            try await Task.sleep(for: .milliseconds(delayMs))
            try Task.checkCancellation()
            task = try await getTask(id: task.taskId)
            await delegate.mcpClient(configuration.id, didReceiveEvent: .taskStatus(task))
        }
        switch task.status {
        case .completed:
            let raw = try await taskResult(id: task.taskId)
            return try decodeValue(MCPToolCallResult.self, from: raw)
        case .failed:
            throw MCPError.taskFailed(task.statusMessage ?? "Task failed")
        case .cancelled:
            throw MCPError.cancelled
        case .working, .inputRequired:
            throw MCPError.taskFailed("Task did not finish in time")
        }
    }

    // MARK: Core Transport Dispatch

    private func callRPC(method: String,
                         params: MCPJSONValue?,
                         targetName: String?,
                         progressHandler: (@Sendable (MCPProgressUpdate) async -> Void)?,
                         didRefreshAuth: Bool = false,
                         didReinitialize: Bool = false) async throws -> MCPJSONValue {
        guard let transport else { throw MCPError.notConnected }
        let generation = sessionGeneration
        let version = negotiatedVersion ?? .v2025_11_25
        let id = allocateID()

        var mergedParams = params?.objectValue ?? [:]
        if version.isStateless {
            var meta = mergedParams["_meta"]?.objectValue ?? [:]
            if let baseMeta = buildStatelessMeta(protocolVersion: version).objectValue {
                for (k, v) in baseMeta where meta[k] == nil { meta[k] = v }
            }
            mergedParams["_meta"] = .object(meta)
        }
        if progressHandler != nil {
            var meta = mergedParams["_meta"]?.objectValue ?? [:]
            meta["progressToken"] = id.asJSONValue
            mergedParams["_meta"] = .object(meta)
            progressHandlers[id.stringKey] = progressHandler
        }
        defer { progressHandlers.removeValue(forKey: id.stringKey) }

        let request = MCPJSONRPCRequest(id: id, method: method, params: .object(mergedParams))
        let body = try JSONEncoder().encode(request)
        let authHeaders = try await delegate.mcpClientAuthHeaders(configuration.id)
        let metadata = MCPTransportRequestMetadata(
            method: method,
            targetName: targetName,
            protocolVersion: version,
            authHeaders: authHeaders
        )

        do {
            return try await withTaskCancellationHandler {
                if usesLegacySSE {
                    return try await sendAndAwaitViaStream(transport: transport, body: body, id: id, metadata: metadata)
                }
                let response = try await transport.send(body: body, metadata: metadata)
                return try await extractSingleResponse(from: response, expectedID: id)
            } onCancel: {
                Task { [weak self] in
                    await self?.takePending(id.stringKey)?.resume(throwing: MCPError.cancelled)
                    await self?.sendCancellationNotification(requestID: id)
                }
            }
        } catch let error as MCPError {
            if case .authRequired = error, !didRefreshAuth {
                let refreshed = await delegate.mcpClientRefreshOAuthIfPossible(configuration.id)
                if refreshed {
                    return try await callRPC(
                        method: method,
                        params: params,
                        targetName: targetName,
                        progressHandler: progressHandler,
                        didRefreshAuth: true,
                        didReinitialize: didReinitialize
                    )
                }
            }
            // The server refused the call because it no longer knows this session, so
            // nothing ran and sending it again is safe.
            if case .sessionExpired = error, !didReinitialize {
                try await reinitialize(after: generation)
                return try await callRPC(
                    method: method,
                    params: params,
                    targetName: targetName,
                    progressHandler: progressHandler,
                    didRefreshAuth: didRefreshAuth,
                    didReinitialize: true
                )
            }
            throw error
        }
    }

    private func sendAndAwaitViaStream(transport: any MCPTransport,
                                       body: Data,
                                       id: MCPRequestID,
                                       metadata: MCPTransportRequestMetadata) async throws -> MCPJSONValue {
        try await withCheckedThrowingContinuation { continuation in
            pendingResponses[id.stringKey] = continuation
            Task {
                do {
                    let response = try await transport.send(body: body, metadata: metadata)
                    switch response {
                    case .accepted:
                        break // Result arrives on the open SSE event stream.
                    case .json(let data):
                        await self.deliverIncomingJSON(data)
                    case .stream(let stream):
                        for try await event in stream {
                            if let data = event.data.data(using: .utf8) {
                                await self.deliverIncomingJSON(data)
                            }
                        }
                    }
                } catch {
                    if let pending = await self.takePending(id.stringKey) {
                        pending.resume(throwing: error)
                    }
                }
            }
        }
    }

    private func takePending(_ key: String) -> CheckedContinuation<MCPJSONValue, Error>? {
        pendingResponses.removeValue(forKey: key)
    }

    private func extractSingleResponse(from response: MCPTransportResponse,
                                       expectedID: MCPRequestID) async throws -> MCPJSONValue {
        switch response {
        case .accepted:
            return .object([:])
        case .json(let data):
            let message = try MCPJSONRPCMessage.decode(from: data)
            switch message {
            case .response(_, let result):
                return result
            case .error(_, let error):
                throw MCPError.rpcError(code: error.code, message: error.message)
            default:
                throw MCPError.invalidResponse
            }
        case .stream(let stream):
            var matched: Result<MCPJSONValue, Error>?
            for try await event in stream {
                try Task.checkCancellation()
                guard let data = event.data.data(using: .utf8),
                      let message = try? MCPJSONRPCMessage.decode(from: data) else { continue }
                switch message {
                case .response(let id, let result) where id == expectedID || id == nil:
                    matched = .success(result)
                case .error(let id, let error) where id == expectedID || id == nil:
                    matched = .failure(MCPError.rpcError(code: error.code, message: error.message))
                case .notification(let notification):
                    await handleNotification(notification)
                case .request(let serverRequest):
                    await handleServerRequest(serverRequest)
                default:
                    await deliverIncomingMessage(message)
                }
                if matched != nil { break }
            }
            if matched == nil { try Task.checkCancellation() }
            guard let matched else { throw MCPError.invalidResponse }
            return try matched.get()
        }
    }

    private func sendNotification(method: String, params: MCPJSONValue?) async throws {
        guard let transport else { return }
        let version = negotiatedVersion ?? .v2025_11_25
        var merged = params
        if version.isStateless {
            var dict = params?.objectValue ?? [:]
            dict["_meta"] = buildStatelessMeta(protocolVersion: version)
            merged = .object(dict)
        }
        let payload = MCPJSONRPCNotification(method: method, params: merged)
        let data = try JSONEncoder().encode(payload)
        let authHeaders = (try? await delegate.mcpClientAuthHeaders(configuration.id)) ?? [:]
        _ = try? await transport.send(
            body: data,
            metadata: MCPTransportRequestMetadata(
                method: method,
                targetName: nil,
                protocolVersion: version,
                isNotification: true,
                authHeaders: authHeaders
            )
        )
    }

    private func sendCancellationNotification(requestID: MCPRequestID) async {
        guard isConnected else { return }
        try? await sendNotification(
            method: "notifications/cancelled",
            params: .object(["requestId": requestID.asJSONValue, "reason": .string("Cancelled by user")])
        )
    }

    private func sendResponse(id: MCPRequestID, result: MCPJSONValue) async {
        guard let transport else { return }
        let payload = MCPJSONRPCResponse(id: id, result: result, error: nil)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        let authHeaders = (try? await delegate.mcpClientAuthHeaders(configuration.id)) ?? [:]
        _ = try? await transport.send(
            body: data,
            metadata: MCPTransportRequestMetadata(
                method: nil,
                targetName: nil,
                protocolVersion: negotiatedVersion,
                isNotification: true,
                authHeaders: authHeaders
            )
        )
    }

    private func sendErrorResponse(id: MCPRequestID, code: Int, message: String) async {
        guard let transport else { return }
        let payload = MCPJSONRPCResponse(id: id, result: nil, error: MCPJSONRPCError(code: code, message: message))
        guard let data = try? JSONEncoder().encode(payload) else { return }
        let authHeaders = (try? await delegate.mcpClientAuthHeaders(configuration.id)) ?? [:]
        _ = try? await transport.send(
            body: data,
            metadata: MCPTransportRequestMetadata(
                method: nil,
                targetName: nil,
                protocolVersion: negotiatedVersion,
                isNotification: true,
                authHeaders: authHeaders
            )
        )
    }

    // MARK: Background SSE Loop & Incoming Message Dispatch

    private func startBackgroundStreamLoop(protocolVersion: MCPProtocolVersion) {
        guard !protocolVersion.isStateless, let transport else { return }
        backgroundStreamTask?.cancel()
        backgroundStreamTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let authHeaders = (try? await self.delegate.mcpClientAuthHeaders(self.configuration.id)) ?? [:]
                guard let stream = try? await transport.openEventStream(authHeaders: authHeaders, protocolVersion: protocolVersion) else {
                    break // Server returned 405 or closed; standalone GET SSE is optional.
                }
                await self.consumeSSE(stream)
                if Task.isCancelled { break }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func startSSEConsumer(_ stream: AsyncThrowingStream<MCPSSEEvent, Error>) {
        backgroundStreamTask?.cancel()
        backgroundStreamTask = Task { [weak self] in
            await self?.consumeSSE(stream)
            guard !Task.isCancelled else { return }
            await self?.legacyStreamEnded()
        }
    }

    /// Legacy servers answer only on this stream; once it closes, a waiting call would never return.
    private func legacyStreamEnded() async {
        let wasConnected = isConnected
        isConnected = false
        let pending = pendingResponses
        pendingResponses.removeAll()
        for continuation in pending.values { continuation.resume(throwing: MCPError.connection) }
        await transport?.close()
        transport = nil
        if wasConnected { await delegate.mcpClient(configuration.id, didReceiveEvent: .connectionLost) }
    }

    private func consumeSSE(_ stream: AsyncThrowingStream<MCPSSEEvent, Error>) async {
        do {
            for try await event in stream {
                if Task.isCancelled { break }
                if let data = event.data.data(using: .utf8) {
                    await deliverIncomingJSON(data)
                }
            }
        } catch {
            // Stream ended or failed; caller retries if stateful.
        }
    }

    private func deliverIncomingJSON(_ data: Data) async {
        guard let message = try? MCPJSONRPCMessage.decode(from: data) else { return }
        await deliverIncomingMessage(message)
    }

    private func deliverIncomingMessage(_ message: MCPJSONRPCMessage) async {
        switch message {
        case .response(let id, let result):
            if let id, let continuation = pendingResponses.removeValue(forKey: id.stringKey) {
                continuation.resume(returning: result)
            }
        case .error(let id, let error):
            if let id, let continuation = pendingResponses.removeValue(forKey: id.stringKey) {
                continuation.resume(throwing: MCPError.rpcError(code: error.code, message: error.message))
            }
        case .notification(let notification):
            await handleNotification(notification)
        case .request(let request):
            await handleServerRequest(request)
        }
    }

    private func handleNotification(_ notification: MCPJSONRPCNotification) async {
        let params = notification.params
        switch notification.method {
        case "notifications/tools/list_changed":
            await delegate.mcpClient(configuration.id, didReceiveEvent: .toolsListChanged)
        case "notifications/resources/list_changed":
            await delegate.mcpClient(configuration.id, didReceiveEvent: .resourcesListChanged)
        case "notifications/resources/updated":
            if let uri = params?["uri"]?.stringValue {
                await delegate.mcpClient(configuration.id, didReceiveEvent: .resourceUpdated(uri: uri))
            }
        case "notifications/prompts/list_changed":
            await delegate.mcpClient(configuration.id, didReceiveEvent: .promptsListChanged)
        case "notifications/progress":
            if let token = decodeRequestID(params?["progressToken"]),
               let progress = params?["progress"]?.doubleValue {
                let update = MCPProgressUpdate(
                    progressToken: token,
                    progress: progress,
                    total: params?["total"]?.doubleValue,
                    message: params?["message"]?.stringValue
                )
                if let handler = progressHandlers[token.stringKey] {
                    await handler(update)
                }
                await delegate.mcpClient(configuration.id, didReceiveEvent: .progress(update))
            }
        case "notifications/message":
            let level = params?["level"]?.stringValue.flatMap(MCPLogLevel.init(rawValue:)) ?? .info
            let logger = params?["logger"]?.stringValue
            let rawText = params?["data"]?.stringValue ?? params?["data"]?.compactJSON() ?? ""
            let redacted = RepositorySecretScanner.scan(String(rawText.prefix(512))).redacted
            let entry = MCPLogEntry(level: level, logger: logger, summary: redacted)
            await delegate.mcpClient(configuration.id, didReceiveEvent: .logMessage(entry))
        case "notifications/tasks/status":
            if let params, let task = try? decodeValue(MCPTask.self, from: params) {
                await delegate.mcpClient(configuration.id, didReceiveEvent: .taskStatus(task))
            }
        case "notifications/elicitation/complete":
            if let id = params?["elicitationId"]?.stringValue {
                await delegate.mcpClient(configuration.id, didReceiveEvent: .elicitationComplete(id: id))
            }
        default:
            break
        }
    }

    private func handleServerRequest(_ request: MCPJSONRPCRequest) async {
        switch request.method {
        case "ping":
            await sendResponse(id: request.id, result: .object([:]))
        case "roots/list":
            guard configuration.exposeRoots else {
                await sendErrorResponse(id: request.id, code: MCPJSONRPCError.methodNotFound, message: "Roots capability not enabled")
                return
            }
            let roots = await delegate.mcpClientRootsRequested(configuration.id) ?? []
            if let encoded = try? encodeToJSONValue(roots) {
                await sendResponse(id: request.id, result: .object(["roots": encoded]))
            } else {
                await sendResponse(id: request.id, result: .object(["roots": .array([])]))
            }
        case "elicitation/create":
            guard configuration.allowElicitation else {
                await sendErrorResponse(id: request.id, code: MCPJSONRPCError.methodNotFound, message: "Elicitation capability not enabled")
                return
            }
            guard let params = request.params,
                  let elicitation = try? decodeValue(MCPElicitationRequest.self, from: params) else {
                await sendErrorResponse(id: request.id, code: MCPJSONRPCError.invalidParams, message: "Invalid elicitation request")
                return
            }
            let response = await delegate.mcpClient(configuration.id, didRequestElicitation: elicitation)
            if let encoded = try? encodeToJSONValue(response) {
                await sendResponse(id: request.id, result: encoded)
            } else {
                await sendResponse(id: request.id, result: .object(["action": .string("cancel")]))
            }
        case "sampling/createMessage":
            guard configuration.allowSampling else {
                await sendErrorResponse(id: request.id, code: MCPJSONRPCError.methodNotFound, message: "Sampling capability not enabled")
                return
            }
            guard let params = request.params,
                  let sampling = try? decodeValue(MCPSamplingRequest.self, from: params) else {
                await sendErrorResponse(id: request.id, code: MCPJSONRPCError.invalidParams, message: "Invalid sampling request")
                return
            }
            do {
                let result = try await delegate.mcpClient(configuration.id, didRequestSampling: sampling)
                if let encoded = try? encodeToJSONValue(result) {
                    await sendResponse(id: request.id, result: encoded)
                } else {
                    await sendErrorResponse(id: request.id, code: MCPJSONRPCError.internalError, message: "Encoding failed")
                }
            } catch {
                await sendErrorResponse(id: request.id, code: MCPJSONRPCError.internalError, message: MCPError.safeMessage(error))
            }
        default:
            await sendErrorResponse(id: request.id, code: MCPJSONRPCError.methodNotFound, message: "Method not supported")
        }
    }

    // MARK: Helpers

    private func ensureConnected() throws {
        guard isConnected, transport != nil else { throw MCPError.notConnected }
    }

    private func allocateID() -> MCPRequestID {
        let value = nextID
        nextID += 1
        return .int(value)
    }

    private func decodeRequestID(_ value: MCPJSONValue?) -> MCPRequestID? {
        guard let value else { return nil }
        if let int = value.intValue { return .int(int) }
        if let str = value.stringValue { return .string(str) }
        return nil
    }

    private func encodeToJSONValue<T: Encodable>(_ value: T) throws -> MCPJSONValue {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(MCPJSONValue.self, from: data)
    }

    private func decodeValue<T: Decodable>(_ type: T.Type, from value: MCPJSONValue) throws -> T {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(type, from: data)
    }

    private func decodeList<T: Decodable>(_ type: T.Type, from value: MCPJSONValue) throws -> T {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(type, from: data)
    }
}

private extension MCPRequestID {
    nonisolated var asJSONValue: MCPJSONValue {
        switch self {
        case .int(let value): .int(value)
        case .string(let value): .string(value)
        }
    }
}
