import Foundation
import LocalMCPKit

// MARK: - Collision-Free Bridged Models

nonisolated struct MCPPendingApprovalTicket: Identifiable, Equatable, Codable, Sendable {
    var id: String { ticketID }
    let ticketID: String
    let riskLevel: String
    let reason: String
    let action: String?
    let status: String

    init(ticketID: String,
         riskLevel: String = "MEDIUM_RISK_ACTION",
         reason: String = "Approval required in vzrmcp.",
         action: String? = nil,
         status: String = "pending") {
        self.ticketID = ticketID
        self.riskLevel = riskLevel
        self.reason = reason
        self.action = action
        self.status = status
    }

    init(_ raw: LocalMCPKit.MCPPendingApproval) {
        self.ticketID = raw.ticketId
        self.riskLevel = raw.riskLevel
        self.reason = raw.reason
        self.action = raw.action
        self.status = raw.status ?? "pending"
    }
}

nonisolated struct MCPServerDiscoveryInfo: Equatable, Codable, Sendable {
    let name: String
    let version: String
    let mcpPath: String
    let protocolVersions: [String]
    let authRequired: Bool
    let enabledPacks: [String]
    let toolCount: Int

    init(_ raw: LocalMCPKit.MCPDiscoveryMetadata) {
        self.name = raw.name
        self.version = raw.version
        self.mcpPath = raw.mcpPath
        self.protocolVersions = raw.protocolVersions
        self.authRequired = raw.authRequired
        self.enabledPacks = raw.enabledPacks
        self.toolCount = raw.toolCount
    }
}

/// In-memory-only deep-link pairing review request. Never persisted in UserDefaults or transcripts.
nonisolated struct MCPPairingReviewRequest: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let endpointURL: String
    let bearerToken: String?

    init(id: UUID = UUID(), name: String, endpointURL: String, bearerToken: String?) {
        self.id = id
        self.name = name
        self.endpointURL = endpointURL
        self.bearerToken = bearerToken
    }

    init(payload: LocalMCPKit.MCPPairingPayload, validatedURL: URL) {
        self.init(
            name: payload.name,
            endpointURL: validatedURL.absoluteString,
            bearerToken: payload.bearerToken
        )
    }

    var pairingPayload: LocalMCPKit.MCPPairingPayload? {
        guard let url = URL(string: endpointURL) else { return nil }
        return LocalMCPKit.MCPPairingPayload(name: name, url: url, bearerToken: bearerToken)
    }
}

// MARK: - LocalMCPKit Companion Bridge

/// Isolates `LocalMCPKit` imports and enforces Token AI's URL, session, and approval policies.
nonisolated enum LocalMCPKitBridge {
    /// Parses QR JSON, `vzrmcp://pair?...`, `mcp://pair?...`, or plain HTTP(S) URLs
    /// and enforces `MCPValidation.validatedEndpoint` (HTTPS or private-LAN HTTP only).
    static func parsePairing(_ raw: String) -> (payload: LocalMCPKit.MCPPairingPayload, validatedURL: URL)? {
        guard let parsed = LocalMCPKit.MCPPairingPayload.parse(raw),
              let validated = try? MCPValidation.validatedEndpoint(parsed.url.absoluteString) else {
            return nil
        }
        return (parsed, validated)
    }

    /// Queries unauthenticated `/api/v1/discovery` metadata from a local MCP hub.
    static func fetchDiscovery(name: String,
                               endpointURL: URL,
                               configuration: URLSessionConfiguration = .ephemeral) async throws -> MCPServerDiscoveryInfo {
        let endpoint = LocalMCPKit.MCPServerEndpoint(name: name, url: endpointURL)
        return try await fetchDiscovery(endpoint: endpoint, configuration: configuration)
    }

    static func fetchDiscovery(endpoint: LocalMCPKit.MCPServerEndpoint,
                               configuration: URLSessionConfiguration = .ephemeral) async throws -> MCPServerDiscoveryInfo {
        _ = try MCPValidation.validatedEndpoint(endpoint.url.absoluteString)
        let config = sanitizedSessionConfiguration(from: configuration)
        let client = LocalMCPKit.LocalMCPClient(endpoint: endpoint, sessionConfiguration: config)
        await MainActor.run { NetworkActivityMonitor.shared.begin(label: "MCP") }
        defer { Task { @MainActor in NetworkActivityMonitor.shared.end(label: "MCP") } }
        return MCPServerDiscoveryInfo(try await client.fetchDiscovery())
    }

    /// Queries `/api/v1/approvals` for tickets paused in the vzrmcp Policy Firewall.
    static func fetchPendingApprovals(name: String,
                                      endpointURL: URL,
                                      bearerToken: String?,
                                      configuration: URLSessionConfiguration = .ephemeral) async throws -> [MCPPendingApprovalTicket] {
        let endpoint = LocalMCPKit.MCPServerEndpoint(name: name, url: endpointURL)
        return try await fetchPendingApprovals(endpoint: endpoint, bearerToken: bearerToken, configuration: configuration)
    }

    static func fetchPendingApprovals(endpoint: LocalMCPKit.MCPServerEndpoint,
                                      bearerToken: String?,
                                      configuration: URLSessionConfiguration = .ephemeral) async throws -> [MCPPendingApprovalTicket] {
        _ = try MCPValidation.validatedEndpoint(endpoint.url.absoluteString)
        let config = sanitizedSessionConfiguration(from: configuration)
        let client = LocalMCPKit.LocalMCPClient(
            endpoint: endpoint,
            bearerToken: bearerToken,
            sessionConfiguration: config
        )
        await MainActor.run { NetworkActivityMonitor.shared.begin(label: "MCP") }
        defer { Task { @MainActor in NetworkActivityMonitor.shared.end(label: "MCP") } }
        return try await client.fetchPendingApprovals().map(MCPPendingApprovalTicket.init)
    }

    /// Returns true if an error from `fetchPendingApprovals` indicates HTTP 404 (unsupported server).
    static func isApprovalsNotSupportedError(_ error: Error) -> Bool {
        guard let clientError = error as? LocalMCPKit.MCPClientError,
              case .httpStatus(404, _) = clientError else {
            return false
        }
        return true
    }

    /// Extracts a vzrmcp Policy Firewall approval ticket from `structuredContent`
    /// or falls back to JSON inside text content blocks.
    static func extractPendingApproval(from result: MCPToolCallResult) -> MCPPendingApprovalTicket? {
        if let structured = result.structuredContent?.objectValue,
           let ticket = ticket(from: structured) {
            return ticket
        }
        for block in result.content {
            if case .text(let text, _) = block,
               let data = text.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let ticket = ticket(fromFoundation: object) {
                return ticket
            }
        }
        return nil
    }

    private static func ticket(from object: [String: MCPJSONValue]) -> MCPPendingApprovalTicket? {
        guard let verdict = object["verdict"]?.objectValue,
              verdict["decision"]?.stringValue == "require_approval",
              let rawTicketID = verdict["ticket_id"]?.stringValue else {
            return nil
        }
        let ticketID = rawTicketID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ticketID.isEmpty else { return nil }
        return MCPPendingApprovalTicket(
            ticketID: ticketID,
            riskLevel: verdict["risk_level"]?.stringValue ?? "MEDIUM_RISK_ACTION",
            reason: verdict["reason"]?.stringValue ?? "Approval required in vzrmcp.",
            action: verdict["action"]?.stringValue,
            status: verdict["status"]?.stringValue ?? "pending"
        )
    }

    private static func ticket(fromFoundation object: [String: Any]) -> MCPPendingApprovalTicket? {
        guard let verdict = object["verdict"] as? [String: Any],
              verdict["decision"] as? String == "require_approval",
              let rawTicketID = verdict["ticket_id"] as? String else {
            return nil
        }
        let ticketID = rawTicketID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ticketID.isEmpty else { return nil }
        return MCPPendingApprovalTicket(
            ticketID: ticketID,
            riskLevel: verdict["risk_level"] as? String ?? "MEDIUM_RISK_ACTION",
            reason: verdict["reason"] as? String ?? "Approval required in vzrmcp.",
            action: verdict["action"] as? String,
            status: verdict["status"] as? String ?? "pending"
        )
    }

    private static func sanitizedSessionConfiguration(from source: URLSessionConfiguration) -> URLSessionConfiguration {
        let config = (source.copy() as? URLSessionConfiguration) ?? .ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        return config
    }
}
