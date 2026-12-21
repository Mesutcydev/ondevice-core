import SwiftUI
import OnDeviceUI

struct MCPServerDetailView: View {
    @ObservedObject var store: MCPServerStore
    @ObservedObject var workspace: MCPWorkspaceService
    let serverID: UUID
    var onAttachResource: ((String, String) -> Void)? = nil
    var onInsertPrompt: ((String) -> Void)? = nil

    @State private var selectedSection: DetailSection = .tools
    @State private var editingServer: MCPServerConfiguration?
    @State private var consentServer: MCPServerConfiguration?
    @State private var testingTool: MCPTool?
    @State private var viewingResource: MCPResource?
    @State private var viewingTemplate: MCPResourceTemplate?
    @State private var viewingPrompt: MCPPrompt?
    @State private var newRootURI = ""
    @State private var newRootName = ""
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var showDeleteConfirm = false
    @Environment(\.dismiss) private var dismiss

    enum DetailSection: String, CaseIterable, Identifiable {
        case tools, resources, prompts, tasks, roots, logs
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    private var server: MCPServerConfiguration? { store.server(serverID) }
    private var state: MCPServerState { workspace.state(for: serverID) }

    var body: some View {
        List {
            if let server {
                connectionSection(server)
                MCPPendingApprovalsSection(workspace: workspace, serverID: serverID)
                if state.detectedPacks.contains(.linuxVM) {
                    MCPServerLinuxVMSection(workspace: workspace, serverID: serverID)
                }
                if state.detectedPacks.contains(.modelVM) {
                    MCPServerModelVMsSection(workspace: workspace, serverID: serverID)
                }
                if let statusMessage {
                    ODSettingsSection(title: "Status") {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(ODPalette.secondary)
                            .padding(ODLayout.settingsPageInset)
                    }
                }
                if let errorMessage {
                    MCPErrorSection(message: errorMessage)
                }

                Section {
                    Picker("Section", selection: $selectedSection) {
                        ForEach(DetailSection.allCases) { section in
                            Text(section.label).tag(section)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 6, leading: ODLayout.settingsPageInset, bottom: 6, trailing: ODLayout.settingsPageInset))
                }

                switch selectedSection {
                case .tools: toolsSection(server)
                case .resources: resourcesSection
                case .prompts: promptsSection
                case .tasks: tasksSection
                case .roots: rootsSection(server)
                case .logs: logsSection
                }
            } else {
                ODSettingsSection(title: "Server") {
                    Text("This MCP server was removed.")
                        .padding(ODLayout.settingsPageInset)
                }
            }
        }
        .navigationTitle(server?.name ?? "MCP server")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(MCPPageStyle())
        .toolbar {
            if let server {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Edit server", systemImage: "slider.horizontal.3") { editingServer = server }
                        Button("Delete server", systemImage: "trash", role: .destructive) { showDeleteConfirm = true }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .sheet(item: $editingServer) { config in
            MCPServerEditorView(
                store: store,
                initial: config,
                onSaved: { savedID in
                    workspace.clearAuthRequired(serverID: savedID)
                    errorMessage = nil
                }
            )
        }
        .sheet(item: $consentServer) { config in
            MCPServerConsentSheet(server: config) {
                do {
                    try store.acceptConsent(for: config.id, fingerprint: config.privacyFingerprint)
                    consentServer = nil
                    Task { await workspace.connect(serverID: config.id) }
                } catch {
                    errorMessage = MCPError.safeMessage(error)
                    consentServer = nil
                }
            }
        }
        .sheet(item: $testingTool) { tool in
            MCPToolTesterSheet(workspace: workspace, serverID: serverID, tool: tool)
        }
        .sheet(item: $viewingResource) { resource in
            MCPResourceReaderSheet(
                workspace: workspace,
                serverID: serverID,
                uri: resource.uri,
                title: resource.displayName,
                onAttach: onAttachResource
            )
        }
        .sheet(item: $viewingTemplate) { template in
            MCPTemplateBuilderSheet(
                workspace: workspace,
                serverID: serverID,
                template: template,
                onAttach: onAttachResource
            )
        }
        .sheet(item: $viewingPrompt) { prompt in
            MCPPromptSheet(
                workspace: workspace,
                serverID: serverID,
                prompt: prompt,
                onInsert: onInsertPrompt
            )
        }
        .sheet(item: $workspace.pendingElicitation) { prompt in
            MCPElicitationSheet(prompt: prompt) { response in
                workspace.resolveElicitation(id: prompt.id, response: response)
            }
        }
        .confirmationDialog("Delete MCP server?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                try? store.delete(serverID)
                dismiss()
            }
        } message: {
            Text("Removes the server configuration and deletes its saved Keychain credentials.")
        }
    }

    private func connectionSection(_ server: MCPServerConfiguration) -> some View {
        ODSettingsSection(title: "Connection") {
            VStack(alignment: .leading, spacing: StudioSpacing.s) {
                HStack {
                    Text(state.status.displayLabel(authMode: server.authMode, hasCredentials: store.hasCredentials(for: server.id)))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if let version = state.protocolVersion {
                        Text(version.displayName)
                            .font(.caption.monospaced())
                            .foregroundStyle(ODPalette.secondary)
                    }
                }
                Text(server.endpointURL)
                    .font(.caption.monospaced())
                    .foregroundStyle(ODPalette.secondary)
                    .textSelection(.enabled)
                if let info = state.serverInfo {
                    Text("\(info.displayName) · v\(info.version)")
                        .font(.caption)
                        .foregroundStyle(ODPalette.secondary)
                }
                if !state.detectedPacks.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(state.detectedPacks) { pack in
                                Label(pack.title, systemImage: pack.symbol)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(ODPalette.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(ODPalette.text.opacity(0.08), in: Capsule())
                            }
                        }
                    }
                }
                if let instructions = state.instructions, !instructions.isEmpty {
                    DisclosureGroup("Server instructions (untrusted)") {
                        Text(instructions)
                            .font(.caption)
                            .foregroundStyle(ODPalette.secondary)
                            .padding(.top, 4)
                    }
                    .font(.caption.weight(.medium))
                }
            }
            .padding(ODLayout.settingsPageInset)

            if state.status.isConnected {
                MCPRule()
                MCPActionRow(title: "Refresh capabilities", symbol: "arrow.clockwise") {
                    Task { await workspace.refresh(serverID: serverID) }
                }
                MCPRule()
                MCPActionRow(title: "Ping server", symbol: "dot.radiowaves.left.and.right") {
                    Task {
                        switch await workspace.ping(serverID: serverID) {
                        case .success: statusMessage = "Server responded to ping."
                        case .failure(let err): errorMessage = MCPError.safeMessage(err)
                        }
                    }
                }
                MCPRule()
                MCPActionRow(title: "Disconnect", symbol: "xmark.circle", role: .destructive) {
                    Task { await workspace.disconnect(serverID: serverID) }
                }
            } else {
                MCPRule()
                MCPActionRow(title: "Connect", symbol: "bolt") {
                    if !server.hasConsent {
                        consentServer = server
                    } else {
                        Task { await workspace.connect(serverID: serverID) }
                    }
                }
                .accessibilityIdentifier("mcp.detail.connect")
            }

            if store.isEnabled && server.isEnabled {
                MCPRule()
                Toggle(isOn: Binding(
                    get: { workspace.selectedServerIDs.contains(serverID) },
                    set: { enabled in
                        if enabled && !server.hasConsent {
                            consentServer = server
                        } else {
                            workspace.setServerSelected(serverID, selected: enabled)
                        }
                    }
                )) {
                    Label("Use in current chat", systemImage: "bubble.left.and.text.bubble.right")
                        .font(.subheadline)
                }
                .tint(ODPalette.text)
                .padding(ODLayout.settingsPageInset)
                .accessibilityIdentifier("mcp.detail.useInChat")
            }

            if case .authRequired = state.status, server.authMode != .oauth21 {
                MCPRule()
                MCPActionRow(
                    title: store.hasCredentials(for: serverID) ? "Update Bearer token or scan QR" : "Add Bearer token or scan QR",
                    symbol: "key.fill"
                ) {
                    editingServer = server
                }
                .accessibilityIdentifier("mcp.detail.updateToken")
            }

            if server.authMode == .oauth21 {
                MCPRule()
                let hasToken = store.hasOAuthSession(for: serverID)
                MCPActionRow(title: hasToken ? "Re-authorize OAuth" : "Sign in with OAuth 2.1", symbol: "person.badge.key") {
                    Task {
                        do {
                            let challenge: MCPWWWAuthenticateChallenge? = {
                                if case .authRequired(let c) = state.status { return c }
                                return nil
                            }()
                            try await workspace.authorizeOAuth(serverID: serverID, challenge: challenge)
                            statusMessage = "OAuth authorization completed."
                        } catch {
                            errorMessage = MCPError.safeMessage(error)
                        }
                    }
                }
                .accessibilityIdentifier("mcp.detail.oauth")
                if hasToken {
                    MCPRule()
                    MCPActionRow(title: "Clear OAuth session", symbol: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        try? store.clearOAuthBundle(for: serverID)
                        statusMessage = "Cleared saved OAuth tokens."
                    }
                }
            }
        }
    }

    private func toolsSection(_ server: MCPServerConfiguration) -> some View {
        ODSettingsSection(title: "Tools (\(state.tools.count))") {
            if state.tools.isEmpty {
                Text(state.status.isConnected ? "No tools advertised by this server." : "Connect to discover tools.")
                    .font(.subheadline)
                    .foregroundStyle(ODPalette.secondary)
                    .padding(ODLayout.settingsPageInset)
            } else {
                ForEach(Array(state.tools.enumerated()), id: \.element.id) { index, tool in
                    if index > 0 { MCPRule() }
                    VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tool.displayName).font(.subheadline.weight(.semibold))
                                if tool.displayName != tool.name {
                                    Text(tool.name).font(.caption2.monospaced()).foregroundStyle(ODPalette.secondary)
                                }
                            }
                            Spacer()
                            Toggle("Enable \(tool.name)", isOn: Binding(
                                get: { !server.disabledToolNames.contains(tool.name) },
                                set: { store.setToolEnabled(tool.name, enabled: $0, for: serverID) }
                            ))
                            .labelsHidden()
                            .tint(ODPalette.text)
                        }
                        if let description = tool.description, !description.isEmpty {
                            Text(description).font(.caption).foregroundStyle(ODPalette.secondary)
                        }
                        HStack(spacing: 6) {
                            if tool.annotations?.readOnlyHint == true {
                                MCPBadge(text: "Read-only")
                            }
                            if tool.annotations?.destructiveHint == true {
                                MCPBadge(text: "Destructive")
                            }
                            if tool.annotations?.idempotentHint == true {
                                MCPBadge(text: "Idempotent")
                            }
                            if tool.annotations?.openWorldHint == true {
                                MCPBadge(text: "Open-world")
                            }
                            Spacer()
                            Button("Test") { testingTool = tool }
                                .font(.caption.weight(.semibold))
                                .accessibilityIdentifier("mcp.tool.test.\(tool.name)")
                        }
                    }
                    .padding(ODLayout.settingsPageInset)
                }
            }
        }
    }

    private var resourcesSection: some View {
        Group {
            ODSettingsSection(title: "Resources (\(state.resources.count))") {
                if state.resources.isEmpty {
                    Text(state.status.isConnected ? "No resources advertised." : "Connect to discover resources.")
                        .font(.subheadline)
                        .foregroundStyle(ODPalette.secondary)
                        .padding(ODLayout.settingsPageInset)
                } else {
                    ForEach(Array(state.resources.enumerated()), id: \.element.id) { index, resource in
                        if index > 0 { MCPRule() }
                        HStack {
                            Button { viewingResource = resource } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(resource.displayName).font(.subheadline.weight(.semibold))
                                        if state.updatedResourceURIs.contains(resource.uri) {
                                            MCPBadge(text: "Updated")
                                        }
                                    }
                                    Text(resource.uri).font(.caption2.monospaced()).foregroundStyle(ODPalette.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            if state.capabilities?.supportsResourceSubscriptions == true {
                                let subscribed = state.subscribedURIs.contains(resource.uri)
                                Button(subscribed ? "Subscribed" : "Subscribe") {
                                    Task {
                                        do {
                                            if subscribed {
                                                try await workspace.unsubscribeResource(serverID: serverID, uri: resource.uri)
                                            } else {
                                                try await workspace.subscribeResource(serverID: serverID, uri: resource.uri)
                                            }
                                        } catch {
                                            errorMessage = MCPError.safeMessage(error)
                                        }
                                    }
                                }
                                .font(.caption)
                            }
                        }
                        .padding(ODLayout.settingsPageInset)
                    }
                }
            }
            if !state.resourceTemplates.isEmpty {
                ODSettingsSection(title: "Templates (\(state.resourceTemplates.count))") {
                    ForEach(Array(state.resourceTemplates.enumerated()), id: \.element.id) { index, template in
                        if index > 0 { MCPRule() }
                        Button { viewingTemplate = template } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(template.displayName).font(.subheadline.weight(.semibold))
                                Text(template.uriTemplate).font(.caption2.monospaced()).foregroundStyle(ODPalette.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .padding(ODLayout.settingsPageInset)
                    }
                }
            }
        }
    }

    private var promptsSection: some View {
        ODSettingsSection(title: "Prompts (\(state.prompts.count))") {
            if state.prompts.isEmpty {
                Text(state.status.isConnected ? "No prompts advertised." : "Connect to discover prompts.")
                    .font(.subheadline)
                    .foregroundStyle(ODPalette.secondary)
                    .padding(ODLayout.settingsPageInset)
            } else {
                ForEach(Array(state.prompts.enumerated()), id: \.element.id) { index, prompt in
                    if index > 0 { MCPRule() }
                    Button { viewingPrompt = prompt } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(prompt.displayName).font(.subheadline.weight(.semibold))
                            if let description = prompt.description {
                                Text(description).font(.caption).foregroundStyle(ODPalette.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .padding(ODLayout.settingsPageInset)
                }
            }
        }
    }

    private var tasksSection: some View {
        ODSettingsSection(title: "Tasks (\(state.tasks.count))") {
            if state.status.isConnected {
                MCPActionRow(title: "Refresh tasks", symbol: "arrow.clockwise") {
                    Task {
                        do { try await workspace.refreshTasks(serverID: serverID) }
                        catch { errorMessage = MCPError.safeMessage(error) }
                    }
                }
            }
            if state.tasks.isEmpty {
                MCPRule()
                Text("No active or recent tasks.")
                    .font(.subheadline)
                    .foregroundStyle(ODPalette.secondary)
                    .padding(ODLayout.settingsPageInset)
            } else {
                ForEach(state.tasks) { task in
                    MCPRule()
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.taskId).font(.caption.monospaced())
                            Text(task.statusMessage ?? task.status.rawValue)
                                .font(.caption)
                                .foregroundStyle(ODPalette.secondary)
                        }
                        Spacer()
                        MCPBadge(text: task.status.rawValue)
                        if !task.status.isTerminal {
                            Button("Cancel", role: .destructive) {
                                Task { try? await workspace.cancelTask(serverID: serverID, taskID: task.taskId) }
                            }
                            .font(.caption)
                        }
                    }
                    .padding(ODLayout.settingsPageInset)
                }
            }
        }
    }

    private func rootsSection(_ server: MCPServerConfiguration) -> some View {
        ODSettingsSection(
            title: "Roots",
            footer: "Roots are shared only when enabled in server permissions."
        ) {
            if server.roots.isEmpty {
                Text("No roots configured.")
                    .font(.subheadline)
                    .foregroundStyle(ODPalette.secondary)
                    .padding(ODLayout.settingsPageInset)
            } else {
                ForEach(Array(server.roots.enumerated()), id: \.element.id) { index, root in
                    if index > 0 { MCPRule() }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            if let name = root.name, !name.isEmpty {
                                Text(name).font(.subheadline.weight(.medium))
                            }
                            Text(root.uri).font(.caption2.monospaced()).foregroundStyle(ODPalette.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            let updated = server.roots.filter { $0.uri != root.uri }
                            try? store.updateRoots(updated, for: serverID)
                            Task { await workspace.notifyRootsChanged(serverID: serverID) }
                        } label: {
                            Image(systemName: "trash")
                        }
                    }
                    .padding(ODLayout.settingsPageInset)
                }
            }
            MCPRule()
            VStack(spacing: StudioSpacing.xs) {
                TextField("Name (optional)", text: $newRootName)
                TextField("file:///path/to/workspace", text: $newRootURI)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Add root") {
                    do {
                        let validated = try MCPValidation.validatedRootURI(newRootURI)
                        let updated = server.roots + [MCPRoot(uri: validated, name: newRootName.isEmpty ? nil : newRootName)]
                        try store.updateRoots(updated, for: serverID)
                        newRootURI = ""
                        newRootName = ""
                        Task { await workspace.notifyRootsChanged(serverID: serverID) }
                    } catch {
                        errorMessage = MCPError.safeMessage(error)
                    }
                }
                .disabled(newRootURI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(ODLayout.settingsPageInset)
        }
    }

    private var logsSection: some View {
        ODSettingsSection(title: "Logs") {
            if state.capabilities?.supportsLogging == true && state.status.isConnected {
                Picker("Log level", selection: Binding(
                    get: { state.logLevel },
                    set: { level in
                        Task { try? await workspace.setLogLevel(serverID: serverID, level: level) }
                    }
                )) {
                    ForEach(MCPLogLevel.allCases) { level in
                        Text(level.rawValue).tag(level)
                    }
                }
                .padding(ODLayout.settingsPageInset)
                MCPRule()
            }
            if state.logs.isEmpty {
                Text("No server logs received.")
                    .font(.subheadline)
                    .foregroundStyle(ODPalette.secondary)
                    .padding(ODLayout.settingsPageInset)
            } else {
                ForEach(state.logs) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            MCPBadge(text: entry.level.rawValue.uppercased())
                            if let logger = entry.logger {
                                Text(logger).font(.caption2.monospaced()).foregroundStyle(ODPalette.secondary)
                            }
                        }
                        Text(entry.summary)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                    .padding(ODLayout.settingsPageInset)
                    MCPRule()
                }
            }
        }
    }
}

private struct MCPBadge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(ODPalette.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(ODPalette.text.opacity(0.08), in: Capsule())
    }
}

private struct MCPToolTesterSheet: View {
    @ObservedObject var workspace: MCPWorkspaceService
    let serverID: UUID
    let tool: MCPTool
    @Environment(\.dismiss) private var dismiss
    @State private var argumentsJSON = "{}"
    @State private var resultText: String?
    @State private var running = false

    var body: some View {
        NavigationStack {
            List {
                ODSettingsSection(title: tool.displayName) {
                    if let description = tool.description {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(ODPalette.secondary)
                            .padding(ODLayout.settingsPageInset)
                        MCPRule()
                    }
                    TextEditor(text: $argumentsJSON)
                        .font(.callout.monospaced())
                        .frame(minHeight: 120)
                        .padding(ODLayout.settingsPageInset)
                        .accessibilityIdentifier("mcp.tester.args")
                }
                if let resultText {
                    ODSettingsSection(title: "Result (untrusted)") {
                        Text(resultText)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .padding(ODLayout.settingsPageInset)
                            .accessibilityIdentifier("mcp.tester.result")
                    }
                }
            }
            .navigationTitle("Test tool")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(MCPPageStyle())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(running ? "Running…" : "Run") { run() }
                        .disabled(running)
                        .accessibilityIdentifier("mcp.tester.run")
                }
            }
        }
    }

    private func run() {
        guard let data = argumentsJSON.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            resultText = "Error: Enter valid JSON arguments object."
            return
        }
        let converted = MCPJSONValue.object(from: object)
        let issues = MCPJSONSchemaValidator.validate(.object(converted), against: tool.inputSchema)
        if !issues.isEmpty {
            resultText = "Validation error: \(issues.joined(separator: "; "))"
            return
        }
        let binding = MCPToolBinding(
            alias: tool.name,
            serverID: serverID,
            serverName: workspace.store.server(serverID)?.name ?? "MCP",
            tool: tool
        )
        running = true
        Task {
            let output = await workspace.executeTool(binding, arguments: converted)
            resultText = output
            running = false
        }
    }
}

private struct MCPResourceReaderSheet: View {
    @ObservedObject var workspace: MCPWorkspaceService
    let serverID: UUID
    let uri: String
    let title: String
    var onAttach: ((String, String) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var content: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    MCPErrorSection(message: error)
                } else if let content {
                    ODSettingsSection(title: title) {
                        Text(content)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .padding(ODLayout.settingsPageInset)
                    }
                } else {
                    ProgressView("Reading resource…")
                        .frame(maxWidth: .infinity)
                        .padding()
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .modifier(MCPPageStyle())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                if let content, let onAttach {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Attach") {
                            onAttach(title, content)
                            dismiss()
                        }
                    }
                }
            }
            .task {
                do {
                    let result = try await workspace.readResource(serverID: serverID, uri: uri)
                    content = MCPWorkspaceService.renderResourceContents(result)
                } catch {
                    self.error = MCPError.safeMessage(error)
                }
            }
        }
    }
}

private struct MCPTemplateBuilderSheet: View {
    @ObservedObject var workspace: MCPWorkspaceService
    let serverID: UUID
    let template: MCPResourceTemplate
    var onAttach: ((String, String) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var suggestions: [String: [String]] = [:]
    @State private var resolvedContent: String?
    @State private var error: String?

    private var variables: [String] { MCPURITemplate.variables(in: template.uriTemplate) }
    private var expandedURI: String { MCPURITemplate.expand(template.uriTemplate, values: values) }

    var body: some View {
        NavigationStack {
            List {
                ODSettingsSection(title: template.displayName) {
                    Text(expandedURI)
                        .font(.caption.monospaced())
                        .padding(ODLayout.settingsPageInset)
                    ForEach(variables, id: \.self) { name in
                        MCPRule()
                        VStack(alignment: .leading, spacing: 4) {
                            TextField(name, text: Binding(
                                get: { values[name] ?? "" },
                                set: { newValue in
                                    values[name] = newValue
                                    Task {
                                        if let vals = try? await workspace.complete(
                                            serverID: serverID,
                                            ref: .resource(uri: template.uriTemplate),
                                            argumentName: name,
                                            value: newValue,
                                            contextArguments: values
                                        ) {
                                            suggestions[name] = vals
                                        }
                                    }
                                }
                            ))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            if let vals = suggestions[name], !vals.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack {
                                        ForEach(vals.prefix(8), id: \.self) { suggestion in
                                            Button(suggestion) { values[name] = suggestion }
                                                .font(.caption)
                                                .buttonStyle(.bordered)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(ODLayout.settingsPageInset)
                    }
                }
                if let error { MCPErrorSection(message: error) }
                if let resolvedContent {
                    ODSettingsSection(title: "Content (untrusted)") {
                        Text(resolvedContent)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .padding(ODLayout.settingsPageInset)
                    }
                }
            }
            .navigationTitle("Resource template")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(MCPPageStyle())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if let resolvedContent, let onAttach {
                        Button("Attach") {
                            onAttach(template.displayName, resolvedContent)
                            dismiss()
                        }
                    } else {
                        Button("Read") {
                            Task {
                                do {
                                    let res = try await workspace.readResource(serverID: serverID, uri: expandedURI)
                                    resolvedContent = MCPWorkspaceService.renderResourceContents(res)
                                    error = nil
                                } catch {
                                    self.error = MCPError.safeMessage(error)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct MCPPromptSheet: View {
    @ObservedObject var workspace: MCPWorkspaceService
    let serverID: UUID
    let prompt: MCPPrompt
    var onInsert: ((String) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var suggestions: [String: [String]] = [:]
    @State private var renderedText: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                ODSettingsSection(title: prompt.displayName) {
                    if let description = prompt.description {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(ODPalette.secondary)
                            .padding(ODLayout.settingsPageInset)
                    }
                    ForEach(prompt.arguments ?? []) { arg in
                        MCPRule()
                        VStack(alignment: .leading, spacing: 4) {
                            TextField(arg.required == true ? "\(arg.name) (required)" : arg.name, text: Binding(
                                get: { values[arg.name] ?? "" },
                                set: { newValue in
                                    values[arg.name] = newValue
                                    Task {
                                        if let vals = try? await workspace.complete(
                                            serverID: serverID,
                                            ref: .prompt(name: prompt.name),
                                            argumentName: arg.name,
                                            value: newValue,
                                            contextArguments: values
                                        ) {
                                            suggestions[arg.name] = vals
                                        }
                                    }
                                }
                            ))
                            if let vals = suggestions[arg.name], !vals.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack {
                                        ForEach(vals.prefix(8), id: \.self) { suggestion in
                                            Button(suggestion) { values[arg.name] = suggestion }
                                                .font(.caption)
                                                .buttonStyle(.bordered)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(ODLayout.settingsPageInset)
                    }
                }
                if let error { MCPErrorSection(message: error) }
                if let renderedText {
                    ODSettingsSection(title: "Preview") {
                        Text(renderedText)
                            .font(.caption)
                            .textSelection(.enabled)
                            .padding(ODLayout.settingsPageInset)
                    }
                }
            }
            .navigationTitle(prompt.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .modifier(MCPPageStyle())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if let renderedText, let onInsert {
                        Button("Insert") {
                            onInsert(renderedText)
                            dismiss()
                        }
                    } else {
                        Button("Preview") {
                            Task {
                                do {
                                    let res = try await workspace.getPrompt(serverID: serverID, name: prompt.name, arguments: values)
                                    renderedText = MCPWorkspaceService.renderPromptMessages(res)
                                    error = nil
                                } catch {
                                    self.error = MCPError.safeMessage(error)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
