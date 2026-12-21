import SwiftUI
import OnDeviceUI

struct MCPSettingsView: View {
    @ObservedObject var store: MCPServerStore = .shared
    @ObservedObject var workspace: MCPWorkspaceService = .shared
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    private struct EditorTarget: Identifiable {
        let id = UUID()
        let server: MCPServerConfiguration
        let autoOpenQR: Bool
    }

    @State private var editing: EditorTarget?
    @State private var error: String?
    @State private var consentTarget: MCPServerConfiguration?

    var body: some View {
        List {
            ODSettingsSection(
                title: "Model Context Protocol",
                footer: "Off by default. MCP lets your assistant connect to remote or local-network tool servers using Streamable HTTP or legacy HTTP+SSE. Server outputs are treated as untrusted external data."
            ) {
                HStack(spacing: StudioSpacing.m) {
                    MCPRowLabel(
                        title: "MCP tools",
                        subtitle: "Connect external tools, resources, and prompts",
                        symbol: "puzzlepiece.extension"
                    )
                    Toggle("MCP tools", isOn: Binding(
                        get: { store.isEnabled },
                        set: { store.setEnabled($0) }
                    ))
                    .labelsHidden()
                    .fixedSize()
                    .tint(ODPalette.text)
                    .accessibilityIdentifier("mcp.tools.enabled")
                }
                .padding(ODLayout.settingsPageInset)
            }

            if store.servers.isEmpty {
                ODSettingsSection(title: "Configured servers") {
                    MCPRowLabel(
                        title: "No MCP servers",
                        subtitle: "Add an HTTPS or local-network MCP endpoint to inspect its tools, resources, and prompts.",
                        symbol: "server.rack"
                    )
                    .padding(ODLayout.settingsPageInset)
                }
            } else {
                ForEach(Array(store.servers.enumerated()), id: \.element.id) { index, server in
                    let serverState = workspace.state(for: server.id)
                    ODSettingsSection(title: index == 0 ? "Configured servers" : "") {
                        NavigationLink {
                            MCPServerDetailView(store: store, workspace: workspace, serverID: server.id)
                        } label: {
                            HStack(spacing: StudioSpacing.m) {
                                MCPRowLabel(
                                    title: server.name,
                                    subtitle: serverSummary(server, state: serverState),
                                    symbol: serverState.status.isConnected ? "checkmark.circle" : "server.rack"
                                )
                                if let version = serverState.protocolVersion {
                                    Text(version.rawValue)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(ODPalette.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(ODPalette.text.opacity(0.08), in: Capsule())
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .padding(ODLayout.settingsPageInset)
                        .accessibilityIdentifier("mcp.server.\(server.id)")
                        .contextMenu {
                            Button("Edit server") { editing = EditorTarget(server: server, autoOpenQR: false) }
                            Button("Delete server", role: .destructive) { delete(server) }
                        }
                    }
                }
            }

            ODSettingsSection(
                title: "",
                footer: "Tokens, custom headers, and OAuth sessions stay exclusively in device-only Keychain. Saving a server never sends a network request."
            ) {
                MCPActionRow(title: "Add MCP server", symbol: "plus") {
                    editing = EditorTarget(server: MCPServerConfiguration(), autoOpenQR: false)
                }
                .accessibilityIdentifier("mcp.servers.add")
                MCPRule()
                MCPActionRow(title: "Scan QR / Pair local hub", symbol: "qrcode.viewfinder") {
                    editing = EditorTarget(
                        server: MCPServerConfiguration(transport: .streamableHTTP, authMode: .bearerToken),
                        autoOpenQR: MCPQRScannerSheet.isAvailable
                    )
                }
                .accessibilityIdentifier("mcp.servers.pair")
            }

            if let error {
                MCPErrorSection(message: error)
            }
        }
        .navigationTitle("MCP servers")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(MCPPageStyle())
        .sheet(item: $editing) { target in
            MCPServerEditorView(
                store: store,
                initial: target.server,
                startWithQRScanner: target.autoOpenQR,
                onSaved: { savedID in
                    workspace.clearAuthRequired(serverID: savedID)
                }
            )
            .dynamicTypeSize(typeSize)
            .preferredColorScheme(colorScheme)
        }
        .sheet(item: $consentTarget) { server in
            MCPServerConsentSheet(server: server) {
                do {
                    try store.acceptConsent(for: server.id, fingerprint: server.privacyFingerprint)
                    consentTarget = nil
                    Task { await workspace.connect(serverID: server.id) }
                } catch {
                    self.error = MCPError.safeMessage(error)
                    consentTarget = nil
                }
            }
            .dynamicTypeSize(typeSize)
            .preferredColorScheme(colorScheme)
        }
    }

    private func serverSummary(_ server: MCPServerConfiguration, state: MCPServerState) -> String {
        if !server.isEnabled { return "Disabled · \(server.endpointHost)" }
        if state.status.isConnected {
            return "Connected · \(state.tools.count) tools · \(state.resources.count) resources · \(state.prompts.count) prompts"
        }
        return "\(state.status.displayLabel(authMode: server.authMode, hasCredentials: store.hasCredentials(for: server.id))) · \(server.endpointHost)"
    }

    private func delete(_ server: MCPServerConfiguration) {
        do {
            try store.delete(server.id)
            error = nil
        } catch {
            self.error = MCPError.safeMessage(error)
        }
    }
}

struct MCPServerEditorView: View {
    @ObservedObject var store: MCPServerStore
    let isNew: Bool
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var endpointURL: String
    @State private var transport: MCPTransportPreference
    @State private var authMode: MCPAuthMode
    @State private var approvalPolicy: MCPToolApprovalPolicy
    @State private var isEnabled: Bool
    @State private var exposeRoots: Bool
    @State private var allowSampling: Bool
    @State private var allowElicitation: Bool
    @State private var bearerToken: String
    @State private var clearBearer = false
    @State private var customHeaders: [HeaderRow]
    @State private var oauthClientID: String
    @State private var oauthClientMetadataURL: String
    @State private var oauthClientSecret = ""
    @State private var oauthScopes: String
    @State private var pairingInput = ""
    @State private var pairingStatus: String?
    @State private var showQRScanner = false
    @State private var didAutoOpenQR = false
    @State private var error: String?

    private let original: MCPServerConfiguration
    private let enableStoreOnSave: Bool
    private let startWithQRScanner: Bool
    private let onSaved: ((UUID) -> Void)?

    private struct HeaderRow: Identifiable, Equatable {
        let id = UUID()
        var name: String
        var value: String
    }

    init(store: MCPServerStore,
         initial: MCPServerConfiguration,
         prefilledPairing: MCPPairingReviewRequest? = nil,
         enableStoreOnSave: Bool = false,
         startWithQRScanner: Bool = false,
         onSaved: ((UUID) -> Void)? = nil) {
        self.store = store
        self.original = initial
        self.isNew = store.server(initial.id) == nil
        self.enableStoreOnSave = enableStoreOnSave
        self.startWithQRScanner = startWithQRScanner
        self.onSaved = onSaved
        _name = State(initialValue: prefilledPairing?.name ?? initial.name)
        _endpointURL = State(initialValue: prefilledPairing?.endpointURL ?? initial.endpointURL)
        _transport = State(initialValue: prefilledPairing != nil ? .streamableHTTP : initial.transport)
        let hasPairingToken = prefilledPairing?.bearerToken?.isEmpty == false
        _authMode = State(initialValue: hasPairingToken ? .bearerToken : initial.authMode)
        _approvalPolicy = State(initialValue: initial.approvalPolicy)
        _isEnabled = State(initialValue: initial.isEnabled)
        _exposeRoots = State(initialValue: initial.exposeRoots)
        _allowSampling = State(initialValue: initial.allowSampling)
        _allowElicitation = State(initialValue: initial.allowElicitation)
        _bearerToken = State(initialValue: prefilledPairing?.bearerToken ?? "")
        let storedSecrets = try? store.secrets(for: initial.id)
        let headerRows = initial.customHeaderNames.map { headerName in
            HeaderRow(name: headerName, value: storedSecrets?.customHeaders[headerName] ?? "")
        }
        _customHeaders = State(initialValue: headerRows.isEmpty ? [HeaderRow(name: "", value: "")] : headerRows)
        _oauthClientID = State(initialValue: initial.oauthClientID ?? "")
        _oauthClientMetadataURL = State(initialValue: initial.oauthClientMetadataURL ?? "")
        _oauthScopes = State(initialValue: initial.oauthScopes ?? "")
    }

    var body: some View {
        NavigationStack {
            List {
                if isNew {
                    MCPNearbyDiscoverySection { endpoint in
                        applyDiscoveredEndpoint(name: endpoint.name, url: endpoint.url, packs: endpoint.packs)
                    }
                }

                ODSettingsSection(
                    title: "Pair via link or QR",
                    footer: "Accepts vzrmcp://pair?…, mcp://pair?…, QR JSON, or a direct HTTP(S) URL. Private-LAN HTTP and HTTPS only."
                ) {
                    HStack(spacing: StudioSpacing.s) {
                        TextField("vzrmcp://pair?… or QR JSON", text: $pairingInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("mcp.editor.pairingInput")
                        Button("Parse") {
                            applyPairingInput(pairingInput)
                        }
                        .font(.caption.weight(.semibold))
                        .disabled(pairingInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("mcp.editor.pairingParse")
                    }
                    .padding(ODLayout.settingsPageInset)
                    MCPRule()
                    MCPActionRow(title: "Scan QR code", symbol: "qrcode.viewfinder") {
                        showQRScanner = true
                    }
                    .accessibilityIdentifier("mcp.editor.scanQR")
                    if let pairingStatus {
                        MCPRule()
                        Text(pairingStatus)
                            .font(.caption)
                            .foregroundStyle(ODPalette.secondary)
                            .padding(ODLayout.settingsPageInset)
                    }
                }

                ODSettingsSection(title: "Server") {
                    TextField("Server name", text: $name)
                        .padding(ODLayout.settingsPageInset)
                        .accessibilityIdentifier("mcp.editor.name")
                    MCPRule()
                    TextField("https://mcp.example.com/mcp", text: $endpointURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .padding(ODLayout.settingsPageInset)
                        .accessibilityIdentifier("mcp.editor.url")
                    MCPRule()
                    Picker("Transport", selection: $transport) {
                        ForEach(MCPTransportPreference.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .padding(.horizontal, ODLayout.settingsPageInset)
                    .padding(.vertical, StudioSpacing.xs)
                    .accessibilityIdentifier("mcp.editor.transport")
                    MCPRule()
                    Toggle("Enabled", isOn: $isEnabled)
                        .tint(ODPalette.text)
                        .padding(ODLayout.settingsPageInset)
                }

                ODSettingsSection(
                    title: "Authentication",
                    footer: "Credentials are stored in device-only Keychain and never forwarded across redirects."
                ) {
                    Picker("Auth mode", selection: $authMode) {
                        ForEach(MCPAuthMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .padding(.horizontal, ODLayout.settingsPageInset)
                    .padding(.vertical, StudioSpacing.xs)
                    .accessibilityIdentifier("mcp.editor.auth")

                    if authMode == .bearerToken {
                        MCPRule()
                        SecureField("Bearer token", text: $bearerToken)
                            .textContentType(.password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(ODLayout.settingsPageInset)
                            .accessibilityIdentifier("mcp.editor.token")
                        if !isNew && store.hasCredentials(for: original.id) {
                            MCPRule()
                            Toggle("Clear saved token", isOn: $clearBearer)
                                .tint(ODPalette.text)
                                .padding(ODLayout.settingsPageInset)
                        }
                    } else if authMode == .customHeaders {
                        ForEach($customHeaders) { $row in
                            MCPRule()
                            VStack(spacing: StudioSpacing.xs) {
                                TextField("Header name (e.g. X-API-Key)", text: $row.name)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                SecureField("Header value", text: $row.value)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }
                            .padding(ODLayout.settingsPageInset)
                        }
                        MCPRule()
                        MCPActionRow(title: "Add header", symbol: "plus") {
                            customHeaders.append(HeaderRow(name: "", value: ""))
                        }
                    } else if authMode == .oauth21 {
                        MCPRule()
                        TextField("OAuth Client ID (optional for DCR)", text: $oauthClientID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(ODLayout.settingsPageInset)
                        MCPRule()
                        TextField("Client ID Metadata URL (CIMD, optional)", text: $oauthClientMetadataURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .padding(ODLayout.settingsPageInset)
                        MCPRule()
                        TextField("Scopes (space-separated, optional)", text: $oauthScopes)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(ODLayout.settingsPageInset)
                        MCPRule()
                        SecureField("Client secret (optional)", text: $oauthClientSecret)
                            .textContentType(.password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(ODLayout.settingsPageInset)
                    }
                }

                ODSettingsSection(
                    title: "Permissions",
                    footer: "Sampling lets a server ask your selected model to generate text and always requires your explicit approval."
                ) {
                    Picker("Tool approval", selection: $approvalPolicy) {
                        ForEach(MCPToolApprovalPolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                    .padding(.horizontal, ODLayout.settingsPageInset)
                    .padding(.vertical, StudioSpacing.xs)
                    .accessibilityIdentifier("mcp.editor.approval")
                    MCPRule()
                    Toggle("Allow elicitation prompts", isOn: $allowElicitation)
                        .tint(ODPalette.text)
                        .padding(ODLayout.settingsPageInset)
                    MCPRule()
                    Toggle("Allow sampling requests", isOn: $allowSampling)
                        .tint(ODPalette.text)
                        .padding(ODLayout.settingsPageInset)
                    MCPRule()
                    Toggle("Expose configured roots", isOn: $exposeRoots)
                        .tint(ODPalette.text)
                        .padding(ODLayout.settingsPageInset)
                }

                if let error {
                    MCPErrorSection(message: error)
                }
            }
            .navigationTitle(isNew ? "Add MCP server" : "Edit MCP server")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(MCPPageStyle())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .accessibilityIdentifier("mcp.editor.save")
                }
            }
            .onAppear {
                if startWithQRScanner && !didAutoOpenQR {
                    didAutoOpenQR = true
                    showQRScanner = true
                }
            }
            .sheet(isPresented: $showQRScanner) {
                MCPQRScannerSheet { payload, validatedURL in
                    name = payload.name
                    endpointURL = validatedURL.absoluteString
                    transport = .streamableHTTP
                    let token = MCPServerStore.normalizedBearerToken(payload.bearerToken ?? "")
                    if !token.isEmpty {
                        authMode = .bearerToken
                        bearerToken = token
                        clearBearer = false
                        pairingStatus = "Loaded pairing code with Bearer token for \(payload.name). Tap Save."
                    } else {
                        pairingStatus = "Loaded \(payload.name) without a token. Enter a Bearer token if your hub requires authentication."
                    }
                    error = nil
                }
            }
        }
    }

    @discardableResult
    private func applyPairingInput(_ raw: String) -> Bool {
        guard let parsed = LocalMCPKitBridge.parsePairing(raw) else {
            error = "Could not parse pairing link or QR payload. Use HTTPS or a trusted private-LAN HTTP URL."
            pairingStatus = nil
            return false
        }
        name = parsed.payload.name
        endpointURL = parsed.validatedURL.absoluteString
        transport = .streamableHTTP
        let token = MCPServerStore.normalizedBearerToken(parsed.payload.bearerToken ?? "")
        if !token.isEmpty {
            authMode = .bearerToken
            bearerToken = token
            clearBearer = false
            pairingStatus = "Loaded pairing payload with Bearer token for \(parsed.payload.name). Tap Save."
        } else {
            pairingStatus = "Loaded \(parsed.payload.name) without a token. Enter a Bearer token if your hub requires authentication."
        }
        pairingInput = ""
        error = nil
        return true
    }

    private func applyDiscoveredEndpoint(name discoveredName: String, url: URL, packs: [String]) {
        guard let validated = try? MCPValidation.validatedEndpoint(url.absoluteString) else {
            error = MCPError.invalidEndpoint.localizedDescription
            return
        }
        name = discoveredName
        endpointURL = validated.absoluteString
        transport = .streamableHTTP
        if discoveredName.lowercased().contains("vzrmcp") && authMode == .none {
            authMode = .bearerToken
        }
        pairingStatus = packs.isEmpty
            ? "Selected \(discoveredName). Probing capabilities…"
            : "Selected \(discoveredName) (\(packs.joined(separator: ", "))). Probing capabilities…"
        error = nil
        Task {
            guard let info = try? await LocalMCPKitBridge.fetchDiscovery(name: discoveredName, endpointURL: validated) else {
                return
            }
            guard endpointURL == validated.absoluteString else { return }
            let hasEnteredToken = !MCPServerStore.normalizedBearerToken(bearerToken).isEmpty
            let hasSavedToken = !isNew && store.hasBearerToken(for: original.id)
            if info.authRequired && authMode == .none {
                authMode = .bearerToken
            } else if !info.authRequired && authMode == .bearerToken && !hasEnteredToken && !hasSavedToken {
                authMode = .none
            }
            let packLabel = info.enabledPacks.isEmpty ? "none" : info.enabledPacks.joined(separator: ", ")
            if info.authRequired {
                pairingStatus = "Found \(info.toolCount) tools (\(packLabel)). Bearer token required — scan the pairing QR code or paste the token from \(discoveredName) before saving."
            } else {
                pairingStatus = "Found \(info.toolCount) tools (\(packLabel)). No token required."
            }
        }
    }

    private func save() {
        if !pairingInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard applyPairingInput(pairingInput) else { return }
        }

        let normalizedToken = MCPServerStore.normalizedBearerToken(bearerToken)
        let validatedEndpointString = try? MCPValidation.validatedEndpoint(endpointURL).absoluteString
        let keepsExistingBearer = !isNew
            && !clearBearer
            && original.authMode == .bearerToken
            && validatedEndpointString == original.endpointURL
            && store.hasBearerToken(for: original.id)
        if authMode == .bearerToken && normalizedToken.isEmpty && !keepsExistingBearer {
            error = "Enter a Bearer token or scan the pairing QR code from your hub before saving."
            return
        }

        var config = original
        config.name = name
        config.endpointURL = endpointURL
        config.transport = transport
        config.authMode = authMode
        config.approvalPolicy = approvalPolicy
        config.isEnabled = isEnabled
        config.exposeRoots = exposeRoots
        config.allowSampling = allowSampling
        config.allowElicitation = allowElicitation
        config.oauthClientID = oauthClientID
        config.oauthClientMetadataURL = oauthClientMetadataURL
        config.oauthScopes = oauthScopes

        var headersMap: [String: String]?
        if authMode == .customHeaders {
            var map: [String: String] = [:]
            for row in customHeaders where !row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                map[row.name] = row.value
            }
            headersMap = map
        }

        do {
            try store.save(
                config,
                bearerToken: authMode == .bearerToken ? normalizedToken : nil,
                customHeaders: headersMap,
                oauthClientSecret: authMode == .oauth21 ? oauthClientSecret : nil,
                clearBearer: clearBearer
            )
            if enableStoreOnSave && !store.isEnabled {
                store.setEnabled(true)
            }
            onSaved?(config.id)
            dismiss()
        } catch {
            self.error = MCPError.safeMessage(error)
        }
    }
}

struct MCPServerConsentSheet: View {
    let server: MCPServerConfiguration
    let onAccept: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ODSettingsSection(title: "Connect to \(server.name)") {
                    VStack(alignment: .leading, spacing: StudioSpacing.m) {
                        Text("Token AI will connect to:")
                            .font(.subheadline)
                            .foregroundStyle(ODPalette.secondary)
                        Text(server.endpointURL)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                        Text("Tool calls send only the arguments you approve or allow. Tool outputs, resources, and server instructions are treated as untrusted external data.")
                            .font(.footnote)
                            .foregroundStyle(ODPalette.secondary)
                        if server.allowSampling {
                            Label("Sampling enabled (always asks before generating)", systemImage: "text.bubble")
                                .font(.footnote)
                        }
                        if server.exposeRoots {
                            Label("Roots enabled (\(server.roots.count) configured)", systemImage: "folder")
                                .font(.footnote)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(ODLayout.settingsPageInset)
                }
            }
            .navigationTitle("Allow server")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(MCPPageStyle())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Allow & Connect") { onAccept() }
                        .accessibilityIdentifier("mcp.consent.allow")
                }
            }
        }
    }
}

struct MCPRowLabel: View {
    let title: String
    var subtitle: String? = nil
    let symbol: String

    var body: some View {
        HStack(spacing: StudioSpacing.m) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(ODPalette.text)
                .frame(width: 34, height: 34)
                .background(ODPalette.text.opacity(0.10), in: RoundedRectangle(cornerRadius: StudioRadius.small))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(ODPalette.text)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(ODPalette.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

struct MCPActionRow: View {
    let title: String
    let symbol: String
    var role: ButtonRole? = nil
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, ODLayout.settingsPageInset)
        .padding(.vertical, StudioSpacing.xs)
    }
}

struct MCPRule: View {
    var body: some View {
        Rectangle().fill(ODPalette.line).frame(height: 1).accessibilityHidden(true)
    }
}

struct MCPErrorSection: View {
    let message: String

    var body: some View {
        ODSettingsSection(title: "Error") {
            Text(message)
                .font(.footnote)
                .foregroundStyle(ODPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(ODLayout.settingsPageInset)
        }
    }
}

struct MCPPageStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background { ODPageBackground().ignoresSafeArea() }
            .foregroundStyle(ODPalette.text)
            .tint(ODPalette.text)
    }
}
