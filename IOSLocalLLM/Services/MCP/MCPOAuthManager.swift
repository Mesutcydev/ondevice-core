import Foundation
import CryptoKit
import Security
import AuthenticationServices
import UIKit

// MARK: - OAuth 2.1 Metadata Models

nonisolated struct MCPProtectedResourceMetadata: Codable, Equatable, Sendable {
    let resource: String
    let authorizationServers: [String]?
    let scopesSupported: [String]?
    let bearerMethodsSupported: [String]?

    enum CodingKeys: String, CodingKey {
        case resource
        case authorizationServers = "authorization_servers"
        case scopesSupported = "scopes_supported"
        case bearerMethodsSupported = "bearer_methods_supported"
    }
}

nonisolated struct MCPAuthServerMetadata: Codable, Equatable, Sendable {
    let issuer: String
    let authorizationEndpoint: String
    let tokenEndpoint: String
    let registrationEndpoint: String?
    let scopesSupported: [String]?
    let codeChallengeMethodsSupported: [String]?
    let clientIdMetadataDocumentSupported: Bool?
    let tokenEndpointAuthMethodsSupported: [String]?

    enum CodingKeys: String, CodingKey {
        case issuer
        case authorizationEndpoint = "authorization_endpoint"
        case tokenEndpoint = "token_endpoint"
        case registrationEndpoint = "registration_endpoint"
        case scopesSupported = "scopes_supported"
        case codeChallengeMethodsSupported = "code_challenge_methods_supported"
        case clientIdMetadataDocumentSupported = "client_id_metadata_document_supported"
        case tokenEndpointAuthMethodsSupported = "token_endpoint_auth_methods_supported"
    }
}

nonisolated struct MCPDynamicClientRegistrationResponse: Codable, Equatable, Sendable {
    let clientId: String
    let clientSecret: String?
    let tokenEndpointAuthMethod: String?

    enum CodingKeys: String, CodingKey {
        case clientId = "client_id"
        case clientSecret = "client_secret"
        case tokenEndpointAuthMethod = "token_endpoint_auth_method"
    }
}

nonisolated struct MCPOAuthTokenResponse: Codable, Equatable, Sendable {
    let accessToken: String
    let tokenType: String?
    let expiresIn: Double?
    let refreshToken: String?
    let scope: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
        case scope
    }
}

// MARK: - PKCE & State Helpers

nonisolated enum MCPPKCE {
    static func generateCodeVerifier() -> String {
        randomBase64URL(byteCount: 32)
    }

    static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URL(Data(digest))
    }

    static func generateState() -> String {
        randomBase64URL(byteCount: 24)
    }

    private static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        if status == errSecSuccess {
            return base64URL(Data(bytes))
        }
        return UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Web Authorizer Protocol & Production Implementation

@MainActor
protocol MCPOAuthWebAuthorizer: AnyObject {
    func authorize(url: URL, callbackScheme: String) async throws -> URL
}

@MainActor
final class ASWebAuthenticationMCPAuthorizer: NSObject, MCPOAuthWebAuthorizer, ASWebAuthenticationPresentationContextProviding {
    private var activeSession: ASWebAuthenticationSession?

    func authorize(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { [weak self] callbackURL, error in
                Task { @MainActor in
                    self?.activeSession = nil
                    if let callbackURL {
                        continuation.resume(returning: callbackURL)
                    } else if let asError = error as? ASWebAuthenticationSessionError,
                              asError.code == .canceledLogin {
                        continuation.resume(throwing: MCPError.oauthCancelled)
                    } else {
                        continuation.resume(throwing: MCPError.oauthTokenFailed)
                    }
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = true
            self.activeSession = session
            if !session.start() {
                self.activeSession = nil
                continuation.resume(throwing: MCPError.oauthTokenFailed)
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        if let window = activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first {
            return window
        }
        if let activeScene {
            return ASPresentationAnchor(windowScene: activeScene)
        }
        return ASPresentationAnchor()
    }
}

// MARK: - Redirect Policy

/// Never follow redirects on MCP or OAuth requests so credentials cannot leak cross-origin.
nonisolated final class MCPRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// MARK: - OAuth 2.1 Authorization Manager

nonisolated final class MCPOAuthManager: @unchecked Sendable {
    static let callbackScheme = "tokenai"
    static let callbackURLString = "tokenai://mcp-oauth/callback"
    static let defaultClientName = "Token AI"
    private static let maxMetadataBytes = 1_048_576

    private let session: URLSession
    private let urlSafetyValidator: URLSafetyValidator
    private let skipDNSLookup: Bool

    init(configuration: URLSessionConfiguration = .ephemeral,
         urlSafetyValidator: URLSafetyValidator = URLSafetyValidator(),
         skipDNSLookup: Bool = false) {
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        self.urlSafetyValidator = urlSafetyValidator
        self.skipDNSLookup = skipDNSLookup
        session = URLSession(configuration: configuration, delegate: MCPRedirectPolicy(), delegateQueue: nil)
    }

    private func validateOAuthURL(_ raw: String, allowPrivateHost: Bool) async throws -> URL {
        try await MCPValidation.validatedOAuthURL(
            raw,
            allowPrivateHost: allowPrivateHost,
            skipDNSLookup: skipDNSLookup,
            validator: urlSafetyValidator
        )
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: Discovery (RFC 9728 + RFC 8414 + OIDC Discovery 1.0)

    func discoverProtectedResourceMetadata(endpoint: URL,
                                           challengeMetadataURL: URL? = nil) async throws -> MCPProtectedResourceMetadata? {
        let allowPrivateHost = MCPValidation.isPrivateHost(endpoint.host ?? "")
        var candidates: [URL] = []
        if let challengeMetadataURL,
           MCPValidation.isSameOrigin(challengeMetadataURL, endpoint),
           let validated = try? await validateOAuthURL(
               challengeMetadataURL.absoluteString,
               allowPrivateHost: allowPrivateHost
           ) {
            candidates.append(validated)
        }
        if let pathAware = wellKnownURL(for: endpoint, prefix: "/.well-known/oauth-protected-resource", appendPath: true) {
            candidates.append(pathAware)
        }
        if let root = wellKnownURL(for: endpoint, prefix: "/.well-known/oauth-protected-resource", appendPath: false) {
            candidates.append(root)
        }
        for url in uniqueURLs(candidates) {
            try Task.checkCancellation()
            guard (try? await validateOAuthURL(
                url.absoluteString,
                allowPrivateHost: allowPrivateHost
            )) != nil else {
                continue
            }
            if let data = try? await getJSON(url: url),
               let metadata = try? JSONDecoder().decode(MCPProtectedResourceMetadata.self, from: data),
               let resourceURL = try? await validateOAuthURL(
                   metadata.resource,
                   allowPrivateHost: allowPrivateHost
               ),
               MCPValidation.isSameOrigin(resourceURL, endpoint) {
                return metadata
            }
        }
        return nil
    }

    func discoverAuthorizationServerMetadata(issuerURL: URL,
                                             allowPrivateHost: Bool? = nil) async throws -> MCPAuthServerMetadata {
        let allowPrivate = allowPrivateHost ?? MCPValidation.isPrivateHost(issuerURL.host ?? "")
        let validatedIssuer = try await validateOAuthURL(
            issuerURL.absoluteString,
            allowPrivateHost: allowPrivate
        )
        var candidates: [URL] = []
        if let rfc8414 = wellKnownURL(for: validatedIssuer, prefix: "/.well-known/oauth-authorization-server", appendPath: true) {
            candidates.append(rfc8414)
        }
        if let oidcInsert = wellKnownURL(for: validatedIssuer, prefix: "/.well-known/openid-configuration", appendPath: true) {
            candidates.append(oidcInsert)
        }
        if let oidcAppend = appendPath(to: validatedIssuer, suffix: "/.well-known/openid-configuration") {
            candidates.append(oidcAppend)
        }
        if let root8414 = wellKnownURL(for: validatedIssuer, prefix: "/.well-known/oauth-authorization-server", appendPath: false) {
            candidates.append(root8414)
        }
        if let rootOIDC = wellKnownURL(for: validatedIssuer, prefix: "/.well-known/openid-configuration", appendPath: false) {
            candidates.append(rootOIDC)
        }

        for url in uniqueURLs(candidates) {
            try Task.checkCancellation()
            guard let data = try? await getJSON(url: url),
                  let metadata = try? JSONDecoder().decode(MCPAuthServerMetadata.self, from: data) else {
                continue
            }
            // RFC 8414 §3.3: returned issuer must match the queried issuerURL.
            guard MCPValidation.issuersMatch(metadata.issuer, expected: validatedIssuer) else {
                continue
            }
            _ = try await validateOAuthURL(
                metadata.authorizationEndpoint,
                allowPrivateHost: allowPrivate
            )
            _ = try await validateOAuthURL(
                metadata.tokenEndpoint,
                allowPrivateHost: allowPrivate
            )
            if let regEndpoint = metadata.registrationEndpoint {
                _ = try await validateOAuthURL(
                    regEndpoint,
                    allowPrivateHost: allowPrivate
                )
            }
            if let methods = metadata.codeChallengeMethodsSupported,
               !methods.isEmpty,
               !methods.contains("S256") {
                throw MCPError.oauthUnsupportedPKCE
            }
            return metadata
        }
        throw MCPError.oauthDiscoveryFailed
    }

    // MARK: Client Registration (Pre-registered -> CIMD -> RFC 7591 DCR)

    func registerClientIfNeeded(server: MCPServerConfiguration,
                                existingSecret: String?,
                                authMetadata: MCPAuthServerMetadata) async throws -> (clientID: String, clientSecret: String?) {
        let allowPrivateHost = (try? MCPValidation.validatedEndpoint(server.endpointURL))
            .map { MCPValidation.isPrivateHost($0.host ?? "") } ?? false
        if let configuredID = server.oauthClientID, !configuredID.isEmpty {
            return (configuredID, existingSecret)
        }
        if let cimd = server.oauthClientMetadataURL, !cimd.isEmpty,
           authMetadata.clientIdMetadataDocumentSupported == true {
            _ = try await validateOAuthURL(
                cimd,
                allowPrivateHost: allowPrivateHost
            )
            return (cimd, nil)
        }
        guard let registrationRaw = authMetadata.registrationEndpoint else {
            throw MCPError.oauthRegistrationFailed
        }
        let registrationURL = try await validateOAuthURL(
            registrationRaw,
            allowPrivateHost: allowPrivateHost
        )

        let payload: [String: Any] = [
            "client_name": Self.defaultClientName,
            "redirect_uris": [Self.callbackURLString],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none",
        ]
        var request = URLRequest(url: registrationURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let data = try await sendTracked(request)
        guard let registered = try? JSONDecoder().decode(MCPDynamicClientRegistrationResponse.self, from: data),
              !registered.clientId.isEmpty else {
            throw MCPError.oauthRegistrationFailed
        }
        return (registered.clientId, registered.clientSecret)
    }

    // MARK: Interactive Authorization Code + PKCE S256

    @MainActor
    func authorize(server: MCPServerConfiguration,
                   challenge: MCPWWWAuthenticateChallenge?,
                   store: MCPServerStore,
                   authorizer: any MCPOAuthWebAuthorizer) async throws -> MCPOAuthBundle {
        let endpoint = try MCPValidation.validatedEndpoint(server.endpointURL)
        let allowPrivateHost = MCPValidation.isPrivateHost(endpoint.host ?? "")
        let prm = try await discoverProtectedResourceMetadata(
            endpoint: endpoint,
            challengeMetadataURL: challenge?.resourceMetadataURL
        )
        let issuerURL: URL
        if let authServers = prm?.authorizationServers, !authServers.isEmpty {
            issuerURL = try await validateOAuthURL(
                authServers[0],
                allowPrivateHost: allowPrivateHost
            )
        } else {
            guard let origin = originURL(for: endpoint) else { throw MCPError.oauthDiscoveryFailed }
            issuerURL = origin
        }
        let authMetadata = try await discoverAuthorizationServerMetadata(
            issuerURL: issuerURL,
            allowPrivateHost: allowPrivateHost
        )
        let existingSecret = (try? store.secrets(for: server.id))?.oauth?.clientSecret
        let client = try await registerClientIfNeeded(
            server: server,
            existingSecret: existingSecret,
            authMetadata: authMetadata
        )

        let resourceIndicator = prm?.resource ?? canonicalResourceURI(for: endpoint)
        let requestedScope = challenge?.scope
            ?? server.oauthScopes
            ?? prm?.scopesSupported?.joined(separator: " ")

        let verifier = MCPPKCE.generateCodeVerifier()
        let codeChallenge = MCPPKCE.codeChallenge(for: verifier)
        let expectedState = MCPPKCE.generateState()

        guard var authComponents = URLComponents(string: authMetadata.authorizationEndpoint) else {
            throw MCPError.oauthDiscoveryFailed
        }
        var queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: client.clientID),
            URLQueryItem(name: "redirect_uri", value: Self.callbackURLString),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: expectedState),
            URLQueryItem(name: "resource", value: resourceIndicator),
        ]
        if let requestedScope, !requestedScope.isEmpty {
            queryItems.append(URLQueryItem(name: "scope", value: requestedScope))
        }
        authComponents.queryItems = (authComponents.queryItems ?? []) + queryItems
        guard let authorizationURL = authComponents.url else {
            throw MCPError.oauthDiscoveryFailed
        }
        _ = try await validateOAuthURL(
            authorizationURL.absoluteString,
            allowPrivateHost: allowPrivateHost
        )

        let callbackURL = try await authorizer.authorize(url: authorizationURL, callbackScheme: Self.callbackScheme)
        guard let callbackComponents = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            throw MCPError.oauthTokenFailed
        }
        let items = callbackComponents.queryItems ?? []
        if items.contains(where: { $0.name == "error" }) {
            throw MCPError.oauthCancelled
        }
        let returnedState = items.first(where: { $0.name == "state" })?.value
        guard let returnedState, constantTimeEqual(returnedState, expectedState) else {
            throw MCPError.oauthStateMismatch
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw MCPError.oauthTokenFailed
        }

        let tokenURL = try await validateOAuthURL(
            authMetadata.tokenEndpoint,
            allowPrivateHost: allowPrivateHost
        )
        var params: [String: String] = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": Self.callbackURLString,
            "client_id": client.clientID,
            "code_verifier": verifier,
            "resource": resourceIndicator,
        ]
        if let secret = client.clientSecret, !secret.isEmpty {
            params["client_secret"] = secret
        }
        let response = try await exchangeToken(url: tokenURL, parameters: params)
        let bundle = MCPOAuthBundle(
            accessToken: response.accessToken,
            refreshToken: response.refreshToken,
            expiresAt: response.expiresIn.map { Date().addingTimeInterval(max(0, $0)) },
            tokenType: response.tokenType ?? "Bearer",
            scope: response.scope ?? requestedScope,
            clientID: client.clientID,
            clientSecret: client.clientSecret,
            resource: resourceIndicator,
            issuer: authMetadata.issuer,
            tokenEndpoint: authMetadata.tokenEndpoint
        )
        try store.saveOAuthBundle(bundle, for: server.id)
        return bundle
    }

    // MARK: Token Refresh

    func refreshToken(bundle: MCPOAuthBundle) async throws -> MCPOAuthBundle {
        let allowPrivateHost = bundle.resource
            .flatMap(URL.init(string:))
            .flatMap(\.host)
            .map(MCPValidation.isPrivateHost) ?? false
        guard let refreshToken = bundle.refreshToken, !refreshToken.isEmpty,
              let tokenEndpointRaw = bundle.tokenEndpoint,
              let tokenURL = try? await validateOAuthURL(
                  tokenEndpointRaw,
                  allowPrivateHost: allowPrivateHost
              ),
              let clientID = bundle.clientID, !clientID.isEmpty else {
            throw MCPError.authRequired(nil)
        }
        var params: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": clientID,
        ]
        if let resource = bundle.resource, !resource.isEmpty {
            params["resource"] = resource
        }
        if let secret = bundle.clientSecret, !secret.isEmpty {
            params["client_secret"] = secret
        }
        let response = try await exchangeToken(url: tokenURL, parameters: params)
        return MCPOAuthBundle(
            accessToken: response.accessToken,
            refreshToken: response.refreshToken ?? refreshToken,
            expiresAt: response.expiresIn.map { Date().addingTimeInterval(max(0, $0)) },
            tokenType: response.tokenType ?? bundle.tokenType,
            scope: response.scope ?? bundle.scope,
            clientID: clientID,
            clientSecret: bundle.clientSecret,
            resource: bundle.resource,
            issuer: bundle.issuer,
            tokenEndpoint: tokenEndpointRaw
        )
    }

    // MARK: Private Networking Helpers

    private func exchangeToken(url: URL, parameters: [String: String]) async throws -> MCPOAuthTokenResponse {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let encoded = parameters
            .sorted(by: { $0.key < $1.key })
            .map { "\(formEncode($0.key))=\(formEncode($0.value))" }
            .joined(separator: "&")
        request.httpBody = Data(encoded.utf8)

        let data = try await sendTracked(request)
        guard let token = try? JSONDecoder().decode(MCPOAuthTokenResponse.self, from: data),
              !token.accessToken.isEmpty else {
            throw MCPError.oauthTokenFailed
        }
        return token
    }

    private func getJSON(url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await sendTracked(request)
    }

    private func sendTracked(_ request: URLRequest) async throws -> Data {
        await MainActor.run { NetworkActivityMonitor.shared.begin(label: "MCP Auth") }
        defer { Task { @MainActor in NetworkActivityMonitor.shared.end(label: "MCP Auth") } }
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw MCPError.oauthTokenFailed
        }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > Self.maxMetadataBytes { throw MCPError.responseTooLarge }
        }
        return data
    }

    private func canonicalResourceURI(for endpoint: URL) -> String {
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            return endpoint.absoluteString
        }
        components.fragment = nil
        components.query = nil
        return components.url?.absoluteString ?? endpoint.absoluteString
    }

    private func originURL(for url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.url
    }

    private func wellKnownURL(for url: URL, prefix: String, appendPath: Bool) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let originalPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if appendPath && !originalPath.isEmpty {
            components.path = "\(prefix)/\(originalPath)"
        } else {
            components.path = prefix
        }
        components.query = nil
        components.fragment = nil
        return components.url
    }

    private func appendPath(to url: URL, suffix: String) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let base = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = base + suffix
        components.query = nil
        components.fragment = nil
        return components.url
    }

    private func uniqueURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }

    private func formEncode(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= (x ^ y) }
        return diff == 0
    }
}
