import Foundation

nonisolated enum MCPClientIdentity {
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    static let userAgent = "TokenAI/\(version)"
}

// MARK: - SSE Event & Incremental Parser

nonisolated struct MCPSSEEvent: Equatable, Sendable {
    var id: String?
    var event: String?
    var data: String
    var retryMs: Int?
}

/// Incremental UTF-8 Server-Sent Events parser compliant with the HTML SSE spec.
nonisolated struct MCPSSEParser: Sendable {
    private var lineBuffer = ""
    private var lineBytes = 0
    private var dataBytes = 0
    private var pendingCR = false
    private var eventType: String?
    private var dataLines: [String] = []
    private var lastID: String?
    private var retryMs: Int?

    /// Bytes held for the event being assembled. Callers cap this: an event can
    /// span any number of lines, so a per-line limit alone never bounds it.
    var bufferedBytes: Int { lineBytes + dataBytes }

    mutating func feed(chunk: String) -> [MCPSSEEvent] {
        var events: [MCPSSEEvent] = []
        for scalar in chunk.unicodeScalars {
            if pendingCR {
                pendingCR = false
                if scalar == "\n" { continue }
            }
            if scalar == "\r" {
                pendingCR = true
                if let event = processLine(lineBuffer) { events.append(event) }
                lineBuffer.removeAll(keepingCapacity: true)
            } else if scalar == "\n" {
                if let event = processLine(lineBuffer) { events.append(event) }
                lineBuffer.removeAll(keepingCapacity: true)
            } else {
                lineBuffer.unicodeScalars.append(scalar)
                lineBytes += UTF8.width(scalar)
            }
        }
        return events
    }

    mutating func finish() -> [MCPSSEEvent] {
        var events: [MCPSSEEvent] = []
        if !lineBuffer.isEmpty {
            if let event = processLine(lineBuffer) { events.append(event) }
            lineBuffer.removeAll(keepingCapacity: true)
        }
        if let event = dispatchEvent() {
            events.append(event)
        }
        return events
    }

    private mutating func processLine(_ line: String) -> MCPSSEEvent? {
        defer { lineBytes = 0 }
        if line.isEmpty {
            return dispatchEvent()
        }
        if line.hasPrefix(":") {
            return nil // comment / keepalive
        }
        let field: String
        let value: String
        if let colon = line.firstIndex(of: ":") {
            field = String(line[..<colon])
            var rest = line[line.index(after: colon)...]
            if rest.first == " " { rest = rest.dropFirst() }
            value = String(rest)
        } else {
            field = line
            value = ""
        }
        switch field {
        case "event": eventType = value
        case "data":
            dataLines.append(value)
            dataBytes += value.utf8.count + 1
        case "id":
            if !value.contains("\0") { lastID = value }
        case "retry":
            if let ms = Int(value), ms >= 0 { retryMs = ms }
        default:
            break
        }
        return nil
    }

    private mutating func dispatchEvent() -> MCPSSEEvent? {
        defer {
            eventType = nil
            dataLines.removeAll(keepingCapacity: true)
            dataBytes = 0
        }
        guard !dataLines.isEmpty else { return nil }
        return MCPSSEEvent(
            id: lastID,
            event: eventType,
            data: dataLines.joined(separator: "\n"),
            retryMs: retryMs
        )
    }
}

// MARK: - Transport Abstraction

nonisolated struct MCPTransportRequestMetadata: Sendable {
    var method: String?
    var targetName: String?
    var protocolVersion: MCPProtocolVersion?
    var isNotification: Bool = false
    var authHeaders: [String: String] = [:]
}

nonisolated enum MCPTransportResponse: Sendable {
    case accepted
    case json(Data)
    case stream(AsyncThrowingStream<MCPSSEEvent, Error>)
}

protocol MCPTransport: Actor, Sendable {
    func send(body: Data, metadata: MCPTransportRequestMetadata) async throws -> MCPTransportResponse
    func currentSessionID() async -> String?
    func openEventStream(authHeaders: [String: String],
                         protocolVersion: MCPProtocolVersion?) async throws -> AsyncThrowingStream<MCPSSEEvent, Error>?
    func terminateSession(authHeaders: [String: String],
                          protocolVersion: MCPProtocolVersion?) async
    func close() async
}

private extension URLSession {
    /// Starting a request on an invalidated session raises an Objective-C exception, and a
    /// request can be on its way to the session while `close()` runs. The session is therefore
    /// only emptied here; the transport invalidates it in `deinit`, when nothing can use it.
    nonisolated func cancelAllRequests() {
        getAllTasks { tasks in tasks.forEach { $0.cancel() } }
    }
}

// MARK: - Streamable HTTP Transport (2025-03-26 through 2026-07-28)

actor MCPStreamableHTTPTransport: MCPTransport {
    private static let maxJSONBytes = 16 * 1_024 * 1_024
    static let maxSSEEventBytes = 16 * 1_024 * 1_024

    let endpoint: URL
    private let session: URLSession
    private var sessionID: String?
    private var lastEventID: String?
    private var isClosed = false

    init(endpoint: URL, configuration: URLSessionConfiguration = .ephemeral) {
        self.endpoint = endpoint
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        if configuration.timeoutIntervalForRequest <= 0 { configuration.timeoutIntervalForRequest = 60 }
        if configuration.timeoutIntervalForResource <= 0 { configuration.timeoutIntervalForResource = 300 }
        self.session = URLSession(configuration: configuration, delegate: MCPRedirectPolicy(), delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func currentSessionID() async -> String? {
        sessionID
    }

    func setLastEventID(_ id: String?) {
        if let id, !id.isEmpty { lastEventID = id }
    }

    func send(body: Data, metadata: MCPTransportRequestMetadata) async throws -> MCPTransportResponse {
        guard !isClosed else { throw MCPError.notConnected }
        // The timeout counts silence, and a tool may work for minutes before its first byte.
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: metadata.method == "tools/call" ? 300 : 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(MCPClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
        if let version = metadata.protocolVersion {
            request.setValue(version.rawValue, forHTTPHeaderField: "MCP-Protocol-Version")
        }
        // `initialize` opens a new session, so it never names the previous one.
        let isInitialize = metadata.method == "initialize"
        let sentSessionID = metadata.protocolVersion?.isStateless == true || isInitialize ? nil : sessionID
        if let sentSessionID {
            request.setValue(sentSessionID, forHTTPHeaderField: "Mcp-Session-Id")
        }
        if let method = metadata.method, !method.isEmpty, MCPValidation.isValidHeaderValue(method) {
            request.setValue(method, forHTTPHeaderField: "Mcp-Method")
        }
        if let target = metadata.targetName, !target.isEmpty, MCPValidation.isValidHeaderValue(target) {
            request.setValue(target, forHTTPHeaderField: "Mcp-Name")
        }
        for (name, value) in metadata.authHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = body

        await MainActor.run { NetworkActivityMonitor.shared.begin(label: "MCP") }
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            guard !isClosed else { throw CancellationError() }   // closed during the hop above
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            await MainActor.run { NetworkActivityMonitor.shared.end(label: "MCP") }
            throw error is CancellationError ? MCPError.cancelled : MCPError.connection
        }

        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            await MainActor.run { NetworkActivityMonitor.shared.end(label: "MCP") }
            throw MCPError.invalidResponse
        }

        if metadata.protocolVersion?.isStateless != true, (200...299).contains(http.statusCode) || !isInitialize {
            let returned = http.value(forHTTPHeaderField: "Mcp-Session-Id") ?? ""
            if !returned.isEmpty { sessionID = returned }
            else if isInitialize { sessionID = nil }
        }

        do {
            try validateHTTPStatus(http, hasSession: sentSessionID != nil)
        } catch MCPError.sessionExpired {
            bytes.task.cancel()
            await MainActor.run { NetworkActivityMonitor.shared.end(label: "MCP") }
            throw MCPError.sessionExpired
        } catch {
            // Allow JSON-RPC error envelopes carried on 400/404/405 responses when probing.
            let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
            if (http.statusCode == 400 || http.statusCode == 404 || http.statusCode == 405),
               contentType.contains("application/json") {
                defer {
                    bytes.task.cancel()
                    Task { @MainActor in NetworkActivityMonitor.shared.end(label: "MCP") }
                }
                let data = try await readBounded(bytes, limit: Self.maxJSONBytes)
                if let message = try? MCPJSONRPCMessage.decode(from: data) {
                    // Common servers answer 400 "No valid session ID provided" after a restart.
                    if http.statusCode == 400, sentSessionID != nil,
                       case .error(_, let detail) = message,
                       detail.message.localizedCaseInsensitiveContains("session id") {
                        throw MCPError.sessionExpired
                    }
                    return .json(data)
                }
            }
            bytes.task.cancel()
            await MainActor.run { NetworkActivityMonitor.shared.end(label: "MCP") }
            throw error
        }

        if http.statusCode == 202 || http.statusCode == 204 {
            bytes.task.cancel()
            await MainActor.run { NetworkActivityMonitor.shared.end(label: "MCP") }
            return .accepted
        }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if contentType.contains("text/event-stream") {
            let stream = makeSSEStream(from: bytes)
            return .stream(stream)
        }

        defer {
            bytes.task.cancel()
            Task { @MainActor in NetworkActivityMonitor.shared.end(label: "MCP") }
        }
        let data = try await readBounded(bytes, limit: Self.maxJSONBytes)
        if data.isEmpty && metadata.isNotification {
            return .accepted
        }
        guard !data.isEmpty else { throw MCPError.invalidResponse }
        return .json(data)
    }

    func openEventStream(authHeaders: [String: String],
                         protocolVersion: MCPProtocolVersion?) async throws -> AsyncThrowingStream<MCPSSEEvent, Error>? {
        guard !isClosed else { return nil }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 300)
        request.httpMethod = "GET"
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(MCPClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
        if let version = protocolVersion {
            request.setValue(version.rawValue, forHTTPHeaderField: "MCP-Protocol-Version")
        }
        if let sessionID, protocolVersion?.isStateless != true {
            request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        }
        if let lastEventID {
            request.setValue(lastEventID, forHTTPHeaderField: "Last-Event-ID")
        }
        for (name, value) in authHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }

        await MainActor.run { NetworkActivityMonitor.shared.begin(label: "MCP") }
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            guard !isClosed else { throw CancellationError() }   // closed during the hop above
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            await MainActor.run { NetworkActivityMonitor.shared.end(label: "MCP") }
            throw error is CancellationError ? MCPError.cancelled : MCPError.connection
        }

        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            await MainActor.run { NetworkActivityMonitor.shared.end(label: "MCP") }
            return nil
        }

        if http.statusCode == 405 {
            bytes.task.cancel()
            await MainActor.run { NetworkActivityMonitor.shared.end(label: "MCP") }
            return nil
        }
        do {
            try validateHTTPStatus(http, hasSession: sessionID != nil)
        } catch {
            bytes.task.cancel()
            await MainActor.run { NetworkActivityMonitor.shared.end(label: "MCP") }
            throw error
        }
        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        guard contentType.contains("text/event-stream") else {
            bytes.task.cancel()
            await MainActor.run { NetworkActivityMonitor.shared.end(label: "MCP") }
            return nil
        }
        return makeSSEStream(from: bytes)
    }

    func terminateSession(authHeaders: [String: String],
                          protocolVersion: MCPProtocolVersion?) async {
        guard let sessionID, protocolVersion?.isStateless != true else { return }
        self.sessionID = nil
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "DELETE"
        request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        if let version = protocolVersion {
            request.setValue(version.rawValue, forHTTPHeaderField: "MCP-Protocol-Version")
        }
        for (name, value) in authHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        await MainActor.run { NetworkActivityMonitor.shared.begin(label: "MCP") }
        defer { Task { @MainActor in NetworkActivityMonitor.shared.end(label: "MCP") } }
        if let (bytes, _) = try? await session.bytes(for: request) {
            bytes.task.cancel()
        }
    }

    func close() async {
        isClosed = true
        session.cancelAllRequests()
    }

    private func validateHTTPStatus(_ http: HTTPURLResponse, hasSession: Bool) throws {
        if (200...299).contains(http.statusCode) { return }
        let challenge = MCPWWWAuthenticateChallenge.parse(header: http.value(forHTTPHeaderField: "WWW-Authenticate"))
        if http.statusCode == 401 {
            throw MCPError.authRequired(challenge)
        }
        if http.statusCode == 403 && challenge?.isInsufficientScope == true {
            throw MCPError.insufficientScope(challenge)
        }
        if http.statusCode == 404 && hasSession {
            throw MCPError.sessionExpired
        }
        throw MCPError.http(http.statusCode)
    }

    private func makeSSEStream(from bytes: URLSession.AsyncBytes) -> AsyncThrowingStream<MCPSSEEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                defer {
                    bytes.task.cancel()
                    Task { @MainActor in NetworkActivityMonitor.shared.end(label: "MCP") }
                }
                var parser = MCPSSEParser()
                var buffer = Data()
                do {
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        buffer.append(byte)
                        if buffer.count + parser.bufferedBytes > Self.maxSSEEventBytes {
                            continuation.finish(throwing: MCPError.responseTooLarge)
                            return
                        }
                        if byte == 0x0A || byte == 0x0D || buffer.count >= 1_024 {
                            if let chunk = String(data: buffer, encoding: .utf8) {
                                buffer.removeAll(keepingCapacity: true)
                                for event in parser.feed(chunk: chunk) {
                                    await self.setLastEventID(event.id)
                                    continuation.yield(event)
                                }
                            } else if buffer.count >= 1_028 {
                                buffer.removeAll(keepingCapacity: true)
                            }
                        }
                    }
                    if !buffer.isEmpty, let tail = String(data: buffer, encoding: .utf8) {
                        for event in parser.feed(chunk: tail) {
                            await self.setLastEventID(event.id)
                            continuation.yield(event)
                        }
                    }
                    for event in parser.finish() {
                        await self.setLastEventID(event.id)
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func readBounded(_ bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            data.append(byte)
            if data.count > limit { throw MCPError.responseTooLarge }
        }
        return data
    }
}

// MARK: - Legacy HTTP+SSE Transport (2024-11-05)

actor MCPLegacySSETransport: MCPTransport {
    let baseEndpoint: URL
    private let session: URLSession
    private var postEndpoint: URL?
    private var streamTask: Task<Void, Never>?
    private var isClosed = false

    init(endpoint: URL, configuration: URLSessionConfiguration = .ephemeral) {
        self.baseEndpoint = endpoint
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        if configuration.timeoutIntervalForRequest <= 0 { configuration.timeoutIntervalForRequest = 60 }
        if configuration.timeoutIntervalForResource <= 0 { configuration.timeoutIntervalForResource = 300 }
        self.session = URLSession(configuration: configuration, delegate: MCPRedirectPolicy(), delegateQueue: nil)
    }

    deinit {
        streamTask?.cancel()
        session.invalidateAndCancel()
    }

    func currentSessionID() async -> String? { nil }

    func openEventStream(authHeaders: [String: String],
                         protocolVersion: MCPProtocolVersion?) async throws -> AsyncThrowingStream<MCPSSEEvent, Error>? {
        guard !isClosed else { return nil }
        // Every reply arrives on this stream, so an idle server must not time it out.
        var request = URLRequest(url: baseEndpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 86_400)
        request.httpMethod = "GET"
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(MCPClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in authHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }

        await MainActor.run { NetworkActivityMonitor.shared.begin(label: "MCP") }
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            guard !isClosed else { throw CancellationError() }   // closed during the hop above
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            await MainActor.run { NetworkActivityMonitor.shared.end(label: "MCP") }
            throw error is CancellationError ? MCPError.cancelled : MCPError.connection
        }

        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            await MainActor.run { NetworkActivityMonitor.shared.end(label: "MCP") }
            throw MCPError.invalidResponse
        }
        if http.statusCode == 401 {
            let challenge = MCPWWWAuthenticateChallenge.parse(header: http.value(forHTTPHeaderField: "WWW-Authenticate"))
            bytes.task.cancel()
            await MainActor.run { NetworkActivityMonitor.shared.end(label: "MCP") }
            throw MCPError.authRequired(challenge)
        }
        guard (200...299).contains(http.statusCode),
              http.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("text/event-stream") == true else {
            bytes.task.cancel()
            await MainActor.run { NetworkActivityMonitor.shared.end(label: "MCP") }
            throw MCPError.http(http.statusCode)
        }

        let (endpointReady, endpointContinuation) = AsyncThrowingStream<URL, Error>.makeStream()
        let eventStream = AsyncThrowingStream<MCPSSEEvent, Error> { continuation in
            let task = Task {
                defer {
                    bytes.task.cancel()
                    endpointContinuation.finish()
                    Task { @MainActor in NetworkActivityMonitor.shared.end(label: "MCP") }
                }
                var parser = MCPSSEParser()
                var buffer = Data()
                var resolvedEndpoint = false
                do {
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        buffer.append(byte)
                        if buffer.count + parser.bufferedBytes > MCPStreamableHTTPTransport.maxSSEEventBytes {
                            throw MCPError.responseTooLarge
                        }
                        if byte == 0x0A || byte == 0x0D || buffer.count >= 1_024 {
                            if let chunk = String(data: buffer, encoding: .utf8) {
                                buffer.removeAll(keepingCapacity: true)
                                for event in parser.feed(chunk: chunk) {
                                    if event.event == "endpoint", !resolvedEndpoint {
                                        if let target = self.resolveEndpoint(event.data) {
                                            resolvedEndpoint = true
                                            await self.setPostEndpoint(target)
                                            endpointContinuation.yield(target)
                                            endpointContinuation.finish()
                                        } else {
                                            endpointContinuation.finish(throwing: MCPError.invalidEndpoint)
                                            continuation.finish(throwing: MCPError.invalidEndpoint)
                                            return
                                        }
                                    } else {
                                        continuation.yield(event)
                                    }
                                }
                            }
                        }
                    }
                    for event in parser.finish() {
                        if event.event == "endpoint", !resolvedEndpoint,
                           let target = self.resolveEndpoint(event.data) {
                            resolvedEndpoint = true
                            await self.setPostEndpoint(target)
                            endpointContinuation.yield(target)
                            endpointContinuation.finish()
                        } else {
                            continuation.yield(event)
                        }
                    }
                    if !resolvedEndpoint {
                        endpointContinuation.finish(throwing: MCPError.invalidResponse)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    if !resolvedEndpoint { endpointContinuation.finish(throwing: error) }
                    continuation.finish(throwing: error)
                }
            }
            Task { await self.storeStreamTask(task) }
            continuation.onTermination = { _ in task.cancel() }
        }

        // Wait up to 10 seconds for the initial `event: endpoint` announcement.
        let waiter = Task<URL, Error> {
            for try await url in endpointReady { return url }
            throw MCPError.invalidResponse
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(10))
            waiter.cancel()
        }
        defer { timeout.cancel() }
        _ = try await waiter.value
        return eventStream
    }

    func send(body: Data, metadata: MCPTransportRequestMetadata) async throws -> MCPTransportResponse {
        guard !isClosed, let postEndpoint else { throw MCPError.notConnected }
        var request = URLRequest(url: postEndpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(MCPClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in metadata.authHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = body

        await MainActor.run { NetworkActivityMonitor.shared.begin(label: "MCP") }
        defer { Task { @MainActor in NetworkActivityMonitor.shared.end(label: "MCP") } }
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            guard !isClosed else { throw CancellationError() }
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw error is CancellationError ? MCPError.cancelled : MCPError.connection
        }
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw MCPError.invalidResponse }
        if http.statusCode == 401 {
            throw MCPError.authRequired(MCPWWWAuthenticateChallenge.parse(header: http.value(forHTTPHeaderField: "WWW-Authenticate")))
        }
        guard (200...299).contains(http.statusCode) else { throw MCPError.http(http.statusCode) }
        if http.statusCode == 202 || http.statusCode == 204 {
            return .accepted
        }
        if http.expectedContentLength > Int64(MCPStreamableHTTPTransport.maxSSEEventBytes) {
            throw MCPError.responseTooLarge
        }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            data.append(byte)
            if data.count > MCPStreamableHTTPTransport.maxSSEEventBytes {
                throw MCPError.responseTooLarge
            }
        }
        if data.isEmpty {
            return .accepted
        }
        return .json(data)
    }

    func terminateSession(authHeaders: [String: String], protocolVersion: MCPProtocolVersion?) async {
        await close()
    }

    func close() async {
        isClosed = true
        streamTask?.cancel()
        streamTask = nil
        session.cancelAllRequests()
    }

    private func setPostEndpoint(_ url: URL) {
        self.postEndpoint = url
    }

    private func storeStreamTask(_ task: Task<Void, Never>) {
        self.streamTask = task
    }

    private nonisolated func resolveEndpoint(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let resolved = URL(string: trimmed, relativeTo: baseEndpoint)?.absoluteURL,
              (try? MCPValidation.validatedEndpoint(resolved.absoluteString)) != nil,
              MCPValidation.isSameOrigin(resolved, baseEndpoint) else {
            return nil
        }
        return resolved
    }
}
