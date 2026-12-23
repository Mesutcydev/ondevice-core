import Foundation
import Combine
import Security

nonisolated struct MCPOAuthBundle: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
    var tokenType: String
    var scope: String?
    var clientID: String?
    var clientSecret: String?
    var resource: String?
    var issuer: String?
    var tokenEndpoint: String?

    init(accessToken: String,
         refreshToken: String? = nil,
         expiresAt: Date? = nil,
         tokenType: String = "Bearer",
         scope: String? = nil,
         clientID: String? = nil,
         clientSecret: String? = nil,
         resource: String? = nil,
         issuer: String? = nil,
         tokenEndpoint: String? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.tokenType = tokenType
        self.scope = scope
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.resource = resource
        self.issuer = issuer
        self.tokenEndpoint = tokenEndpoint
    }

    var isExpiredOrExpiringSoon: Bool {
        guard let expiresAt else { return false }
        return Date().addingTimeInterval(60) >= expiresAt
    }
}

nonisolated struct MCPServerSecrets: Codable, Equatable, Sendable {
    var bearerToken: String?
    var customHeaders: [String: String]
    var oauth: MCPOAuthBundle?

    init(bearerToken: String? = nil,
         customHeaders: [String: String] = [:],
         oauth: MCPOAuthBundle? = nil) {
        self.bearerToken = bearerToken
        self.customHeaders = customHeaders
        self.oauth = oauth
    }

    var isEmpty: Bool {
        (bearerToken?.isEmpty != false) && customHeaders.isEmpty && oauth == nil
    }
}

nonisolated protocol MCPCredentialStorage: Sendable {
    func secrets(for id: UUID) throws -> MCPServerSecrets?
    func setSecrets(_ secrets: MCPServerSecrets, for id: UUID) throws
    func deleteSecrets(for id: UUID) throws
    func deleteAll() throws
}

/// Separate Keychain service, non-synchronizing, device-only, no plaintext fallback.
nonisolated struct MCPKeychain: MCPCredentialStorage {
    private let service = "com.token.TokenAI.mcp"

    private func query(_ id: UUID? = nil) -> [String: Any] {
        var value: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let id { value[kSecAttrAccount as String] = id.uuidString }
        return value
    }

    func secrets(for id: UUID) throws -> MCPServerSecrets? {
        var request = query(id)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw MCPError.credentialStorage
        }
        return try JSONDecoder().decode(MCPServerSecrets.self, from: data)
    }

    func setSecrets(_ secrets: MCPServerSecrets, for id: UUID) throws {
        if secrets.isEmpty {
            try deleteSecrets(for: id)
            return
        }
        let encoded = try JSONEncoder().encode(secrets)
        var item = query(id)
        item[kSecValueData as String] = encoded
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let attributes: [String: Any] = [
                kSecValueData as String: encoded,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ]
            guard SecItemUpdate(query(id) as CFDictionary, attributes as CFDictionary) == errSecSuccess else {
                throw MCPError.credentialStorage
            }
        } else if status != errSecSuccess {
            throw MCPError.credentialStorage
        }
    }

    func deleteSecrets(for id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MCPError.credentialStorage
        }
    }

    func deleteAll() throws {
        let status = SecItemDelete(query() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MCPError.credentialStorage
        }
    }
}

/// Persists non-secret MCP server configurations in UserDefaults and all credentials in Keychain.
@MainActor
final class MCPServerStore: ObservableObject {
    static let shared = MCPServerStore()
    static let enabledKey = "mcp.tools.enabled.v1"
    static let serversKey = "mcp.servers.v1"

    @Published private(set) var isEnabled: Bool
    @Published private(set) var servers: [MCPServerConfiguration]
    @Published private(set) var revision = UUID()

    private let defaults: UserDefaults
    private let credentials: any MCPCredentialStorage

    init(defaults: UserDefaults = .standard,
         credentials: any MCPCredentialStorage = MCPKeychain()) {
        self.defaults = defaults
        self.credentials = credentials
        self.isEnabled = defaults.bool(forKey: Self.enabledKey)
        if let data = defaults.data(forKey: Self.serversKey),
           let decoded = try? JSONDecoder().decode([MCPServerConfiguration].self, from: data) {
            self.servers = decoded
        } else {
            self.servers = []
        }
    }

    func server(_ id: UUID) -> MCPServerConfiguration? {
        servers.first { $0.id == id }
    }

    func server(matchingEndpoint endpointURL: String) -> MCPServerConfiguration? {
        guard let target = Self.canonicalEndpointKey(endpointURL) else { return nil }
        return servers.first { Self.canonicalEndpointKey($0.endpointURL) == target }
    }

    nonisolated static func normalizedBearerToken(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.caseInsensitiveCompare("bearer") == .orderedSame {
            return ""
        }
        if trimmed.count >= 7, trimmed.prefix(7).caseInsensitiveCompare("bearer ") == .orderedSame {
            trimmed = trimmed.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    nonisolated private static func canonicalEndpointKey(_ raw: String) -> String? {
        let candidate = (try? MCPValidation.validatedEndpoint(raw)) ?? URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let url = candidate,
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased() else {
            return nil
        }
        let defaultPort = (scheme == "https") ? 443 : (scheme == "http" ? 80 : nil)
        let portPart: String
        if let port = url.port, port != defaultPort {
            portPart = ":\(port)"
        } else {
            portPart = ""
        }
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        if path.isEmpty { path = "/" }
        let queryPart = url.query.map { "?\($0)" } ?? ""
        return "\(scheme)://\(host)\(portPart)\(path)\(queryPart)"
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
        revision = UUID()
    }

    func secrets(for id: UUID) throws -> MCPServerSecrets? {
        try credentials.secrets(for: id)
    }

    func hasCredentials(for id: UUID) -> Bool {
        guard let stored = try? credentials.secrets(for: id) else { return false }
        return !stored.isEmpty
    }

    func hasBearerToken(for id: UUID) -> Bool {
        guard let token = try? credentials.secrets(for: id)?.bearerToken else { return false }
        return !token.isEmpty
    }

    func hasOAuthSession(for id: UUID) -> Bool {
        // A saved client secret alone is not a session.
        guard let oauth = try? credentials.secrets(for: id)?.oauth else { return false }
        return !oauth.accessToken.isEmpty
    }

    func authHeaders(for config: MCPServerConfiguration) throws -> [String: String] {
        guard let stored = try credentials.secrets(for: config.id) else { return [:] }
        var headers: [String: String] = [:]
        switch config.authMode {
        case .none:
            break
        case .bearerToken:
            if let token = stored.bearerToken, !token.isEmpty {
                guard MCPValidation.isValidHeaderValue(token) else { throw MCPError.invalidHeader }
                headers["Authorization"] = "Bearer \(token)"
            }
        case .customHeaders:
            for (name, value) in stored.customHeaders {
                guard MCPValidation.isValidHeaderName(name), MCPValidation.isValidHeaderValue(value) else {
                    throw MCPError.invalidHeader
                }
                headers[name] = value
            }
        case .oauth21:
            if let oauth = stored.oauth, !oauth.accessToken.isEmpty {
                guard MCPValidation.isValidHeaderValue(oauth.accessToken) else { throw MCPError.invalidHeader }
                headers["Authorization"] = "\(oauth.tokenType) \(oauth.accessToken)"
            }
        }
        return headers
    }

    func save(_ configuration: MCPServerConfiguration,
              bearerToken: String? = nil,
              customHeaders: [String: String]? = nil,
              oauthClientSecret: String? = nil,
              clearBearer: Bool = false,
              clearOAuth: Bool = false) throws {
        var value = configuration
        value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.name.isEmpty, value.name.count <= 120 else { throw MCPError.invalidName }
        value.endpointURL = try MCPValidation.validatedEndpoint(value.endpointURL).absoluteString
        if let cimd = value.oauthClientMetadataURL?.trimmingCharacters(in: .whitespacesAndNewlines), !cimd.isEmpty {
            value.oauthClientMetadataURL = try MCPValidation.validatedExternalURL(cimd).absoluteString
        } else {
            value.oauthClientMetadataURL = nil
        }
        value.oauthClientID = value.oauthClientID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.oauthClientID?.isEmpty == true { value.oauthClientID = nil }
        value.oauthScopes = value.oauthScopes?.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.oauthScopes?.isEmpty == true { value.oauthScopes = nil }
        value.roots = try value.roots.map {
            MCPRoot(uri: try MCPValidation.validatedRootURI($0.uri), name: $0.name?.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        let existing = server(value.id)
        let originChanged = existing.map { $0.endpointURL != value.endpointURL || $0.authMode != value.authMode } ?? false
        if existing?.privacyFingerprint != value.privacyFingerprint {
            value.consentFingerprint = nil
        }

        var nextSecrets = (try credentials.secrets(for: value.id)) ?? MCPServerSecrets()
        if originChanged {
            nextSecrets = MCPServerSecrets()
        }

        if let bearerToken {
            let trimmed = Self.normalizedBearerToken(bearerToken)
            if !trimmed.isEmpty {
                guard MCPValidation.isValidHeaderValue(trimmed) else { throw MCPError.invalidHeader }
                nextSecrets.bearerToken = trimmed
            }
        }
        if clearBearer { nextSecrets.bearerToken = nil }

        if let customHeaders {
            var validated: [String: String] = [:]
            for (k, v) in customHeaders {
                let name = k.trimmingCharacters(in: .whitespacesAndNewlines)
                let val = v.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                guard MCPValidation.isValidHeaderName(name), MCPValidation.isValidHeaderValue(val) else {
                    throw MCPError.invalidHeader
                }
                validated[name] = val
            }
            nextSecrets.customHeaders = validated
            value.customHeaderNames = validated.keys.sorted()
        }

        if let oauthClientSecret {
            let trimmed = oauthClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                guard MCPValidation.isValidHeaderValue(trimmed) else { throw MCPError.invalidHeader }
                var bundle = nextSecrets.oauth ?? MCPOAuthBundle(accessToken: "")
                bundle.clientSecret = trimmed
                nextSecrets.oauth = bundle
            }
        }
        if clearOAuth { nextSecrets.oauth = nil }

        try credentials.setSecrets(nextSecrets, for: value.id)

        if let index = servers.firstIndex(where: { $0.id == value.id }) {
            servers[index] = value
        } else {
            servers.append(value)
        }
        persist()
    }

    func saveOAuthBundle(_ bundle: MCPOAuthBundle, for id: UUID) throws {
        var nextSecrets = (try credentials.secrets(for: id)) ?? MCPServerSecrets()
        nextSecrets.oauth = bundle
        try credentials.setSecrets(nextSecrets, for: id)
        revision = UUID()
    }

    func clearOAuthBundle(for id: UUID) throws {
        var nextSecrets = (try credentials.secrets(for: id)) ?? MCPServerSecrets()
        nextSecrets.oauth = nil
        try credentials.setSecrets(nextSecrets, for: id)
        revision = UUID()
    }

    func acceptConsent(for id: UUID, fingerprint: String) throws {
        guard let index = servers.firstIndex(where: { $0.id == id }),
              servers[index].privacyFingerprint == fingerprint else {
            throw MCPError.consentRequired
        }
        servers[index].consentFingerprint = fingerprint
        persist()
    }

    func setToolEnabled(_ toolName: String, enabled: Bool, for id: UUID) {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        if enabled {
            servers[index].disabledToolNames.remove(toolName)
        } else {
            servers[index].disabledToolNames.insert(toolName)
        }
        persist()
    }

    func setToolAutoApproved(_ toolName: String, approved: Bool, for id: UUID) {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        if approved {
            servers[index].autoApprovedToolNames.insert(toolName)
        } else {
            servers[index].autoApprovedToolNames.remove(toolName)
        }
        persist()
    }

    func updateRoots(_ roots: [MCPRoot], for id: UUID) throws {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        servers[index].roots = try roots.map {
            MCPRoot(uri: try MCPValidation.validatedRootURI($0.uri), name: $0.name?.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        persist()
    }

    func delete(_ id: UUID) throws {
        try credentials.deleteSecrets(for: id)
        servers.removeAll { $0.id == id }
        persist()
    }

    func removeAll() throws {
        let countError: Error?
        do {
            try credentials.deleteAll()
            countError = nil
        } catch {
            countError = error
        }
        servers = []
        isEnabled = false
        defaults.removeObject(forKey: Self.serversKey)
        defaults.removeObject(forKey: Self.enabledKey)
        revision = UUID()
        if let countError { throw countError }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(servers) {
            defaults.set(data, forKey: Self.serversKey)
        }
        revision = UUID()
    }
}
