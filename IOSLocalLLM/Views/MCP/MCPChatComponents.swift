import SwiftUI
import OnDeviceUI

struct MCPChatIndicator: View {
    let serverCount: Int
    let toolCount: Int
    var availableServerCount: Int = 0
    var disconnectedSummary: String? = nil
    var packs: [MCPCapabilityPack] = []
    var vmStateLabel: String? = nil
    var onOpenVMStage: (() -> Void)? = nil
    var onConnect: (() -> Void)? = nil
    let onTap: () -> Void

    private var summaryText: String {
        if serverCount == 0 {
            let label = availableServerCount == 1 ? "1 server" : "\(availableServerCount) servers"
            return "MCP ready · \(label) — tap to enable"
        }
        if toolCount == 0, let disconnectedSummary {
            return disconnectedSummary
        }
        return "\(serverCount) MCP \(serverCount == 1 ? "server" : "servers") · \(toolCount) \(toolCount == 1 ? "tool" : "tools")"
    }

    var body: some View {
        HStack(spacing: StudioSpacing.s) {
            Button(action: onTap) {
                HStack(spacing: StudioSpacing.s) {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.caption.weight(.medium))
                    Text(summaryText)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("mcp.chat.indicator")

            if serverCount > 0, toolCount == 0, let onConnect {
                Button("Connect", action: onConnect)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(ODPalette.text.opacity(0.09), in: Capsule())
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mcp.chat.connect")
            }

            if packs.contains(.linuxVM), let onOpenVMStage {
                Button(action: onOpenVMStage) {
                    Label(vmStateLabel.map { "Linux VM · \($0)" } ?? "Linux VM", systemImage: "terminal")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(ODPalette.text.opacity(0.09), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("mcp.chat.openLinuxVM")
            }
        }
        .foregroundStyle(ODPalette.secondary)
        .padding(.horizontal, ODLayout.pageInset)
        .padding(.vertical, 6)
        .background(ODPalette.text.opacity(0.04))
    }
}

struct MCPApprovalRetryBanner: View {
    let context: MCPApprovalRetryContext
    let onRetry: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: StudioSpacing.s) {
            Image(systemName: "checkmark.shield")
                .font(.subheadline)
                .foregroundStyle(ODPalette.text)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "Approval ticket \(context.ticket.ticketID)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ODPalette.text)
                    .lineLimit(1)
                Text(verbatim: context.ticket.reason)
                    .font(.caption2)
                    .foregroundStyle(ODPalette.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            Button("Retry", action: onRetry)
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(ODPalette.text)
                .foregroundStyle(ODPalette.background)
                .accessibilityIdentifier("mcp.retry.button")
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ODPalette.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss approval ticket")
            .accessibilityIdentifier("mcp.retry.dismiss")
        }
        .padding(StudioSpacing.m)
        .background(ODPalette.surface, in: RoundedRectangle(cornerRadius: StudioRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: StudioRadius.card, style: .continuous)
                .strokeBorder(ODPalette.line, lineWidth: 1)
        )
        .padding(.horizontal, ODLayout.pageInset)
        .padding(.bottom, StudioSpacing.s)
    }
}

struct MCPChatPickerSheet: View {
    @ObservedObject var store: MCPServerStore
    @ObservedObject var workspace: MCPWorkspaceService
    var onAttachResource: (String, String) -> Void
    var onInsertPrompt: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var consentServer: MCPServerConfiguration?

    var body: some View {
        NavigationStack {
            List {
                if !store.isEnabled {
                    ODSettingsSection(title: "MCP tools are off") {
                        Text("Enable MCP tools in Settings to connect external servers.")
                            .font(.subheadline)
                            .foregroundStyle(ODPalette.secondary)
                            .padding(ODLayout.settingsPageInset)
                    }
                } else if store.servers.isEmpty {
                    ODSettingsSection(title: "No servers configured") {
                        NavigationLink("Open MCP settings") {
                            MCPSettingsView(store: store, workspace: workspace)
                        }
                        .padding(ODLayout.settingsPageInset)
                    }
                } else {
                    ODSettingsSection(
                        title: "Servers for this chat",
                        footer: "Tap the circle to expose a server's tools to the model in this chat only."
                    ) {
                        ForEach(Array(store.servers.enumerated()), id: \.element.id) { index, server in
                            if index > 0 { MCPRule() }
                            let serverState = workspace.state(for: server.id)
                            HStack(spacing: StudioSpacing.m) {
                                Button {
                                    toggle(server)
                                } label: {
                                    Image(systemName: workspace.selectedServerIDs.contains(server.id) ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(ODPalette.text)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("mcp.chat.select.\(server.id)")

                                NavigationLink {
                                    MCPServerDetailView(
                                        store: store,
                                        workspace: workspace,
                                        serverID: server.id,
                                        onAttachResource: onAttachResource,
                                        onInsertPrompt: onInsertPrompt
                                    )
                                } label: {
                                    MCPRowLabel(
                                        title: server.name,
                                        subtitle: serverState.status.isConnected
                                            ? "Connected · \(serverState.tools.count) tools"
                                            : serverState.status.displayLabel(authMode: server.authMode, hasCredentials: store.hasCredentials(for: server.id)),
                                        symbol: "puzzlepiece.extension"
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, ODLayout.settingsPageInset)
                            .padding(.vertical, StudioSpacing.xs)
                        }
                    }

                    ODSettingsSection(title: "Manage") {
                        NavigationLink("Open MCP settings") {
                            MCPSettingsView(store: store, workspace: workspace)
                        }
                        .padding(ODLayout.settingsPageInset)
                    }
                }
            }
            .navigationTitle("MCP servers")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(MCPPageStyle())
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $consentServer) { server in
                MCPServerConsentSheet(server: server) {
                    try? store.acceptConsent(for: server.id, fingerprint: server.privacyFingerprint)
                    consentServer = nil
                    workspace.setServerSelected(server.id, selected: true)
                    Task { await workspace.connect(serverID: server.id) }
                }
            }
        }
    }

    private func toggle(_ server: MCPServerConfiguration) {
        let selected = workspace.selectedServerIDs.contains(server.id)
        if selected {
            workspace.setServerSelected(server.id, selected: false)
        } else if !server.hasConsent {
            consentServer = server
        } else {
            workspace.setServerSelected(server.id, selected: true)
            if !workspace.state(for: server.id).status.isConnected {
                Task { await workspace.connect(serverID: server.id) }
            }
        }
    }
}

struct MCPToolApprovalSheet: View {
    let request: MCPToolApprovalRequest
    var isUnencryptedLAN: Bool = false
    let onDecision: (_ allow: Bool, _ alwaysAllow: Bool) -> Void

    private var pack: MCPCapabilityPack? {
        MCPCapabilityPack.pack(forToolName: request.binding.tool.name)
    }

    private var friendlyTitle: String {
        MCPCapabilityPack.friendlyTitle(forToolName: request.binding.tool.name) ?? request.binding.tool.displayName
    }

    var body: some View {
        NavigationStack {
            List {
                ODSettingsSection(title: "\(request.binding.serverName) · \(friendlyTitle)") {
                    VStack(alignment: .leading, spacing: StudioSpacing.s) {
                        if let description = request.binding.tool.description, !description.isEmpty {
                            Text(description)
                                .font(.subheadline)
                                .foregroundStyle(ODPalette.secondary)
                        }
                        HStack(spacing: 6) {
                            if let pack {
                                Label(pack.title, systemImage: pack.symbol)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(ODPalette.secondary)
                            }
                            if request.binding.tool.annotations?.readOnlyHint == true {
                                Label("Read-only", systemImage: "eye").font(.caption)
                            }
                            if request.binding.tool.annotations?.destructiveHint == true {
                                Label("Destructive", systemImage: "exclamationmark.triangle")
                                    .font(.caption)
                                    .foregroundStyle(ODPalette.red)
                            }
                        }
                        if pack?.isHighImpact == true {
                            Text("This tool interacts with your Mac, Linux VM, or connected phone. Sensitive actions may also pause for approval on the Mac.")
                                .font(.caption)
                                .foregroundStyle(ODPalette.secondary)
                        }
                        if isUnencryptedLAN {
                            Label("Unencrypted local HTTP connection. Use only on a trusted network.", systemImage: "lock.open")
                                .font(.caption)
                                .foregroundStyle(ODPalette.secondary)
                        }
                    }
                    .padding(ODLayout.settingsPageInset)
                }

                ODSettingsSection(title: "Arguments") {
                    Text(MCPJSONValue.object(request.arguments).prettyJSON())
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .padding(ODLayout.settingsPageInset)
                }

                ODSettingsSection(title: "Action") {
                    MCPActionRow(title: "Allow once", symbol: "checkmark") {
                        onDecision(true, false)
                    }
                    .accessibilityIdentifier("mcp.approval.allowOnce")
                    MCPRule()
                    MCPActionRow(title: "Always allow this tool", symbol: "checkmark.shield") {
                        onDecision(true, true)
                    }
                    .accessibilityIdentifier("mcp.approval.alwaysAllow")
                    MCPRule()
                    MCPActionRow(title: "Decline", symbol: "xmark", role: .destructive) {
                        onDecision(false, false)
                    }
                    .accessibilityIdentifier("mcp.approval.decline")
                }
            }
            .navigationTitle("Approve tool call")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(MCPPageStyle())
        }
    }
}

struct MCPElicitationSheet: View {
    let prompt: MCPElicitationPrompt
    let onRespond: (MCPElicitationResponse) -> Void

    @Environment(\.openURL) private var openURL
    @State private var stringValues: [String: String] = [:]
    @State private var boolValues: [String: Bool] = [:]
    @State private var multiValues: [String: Set<String>] = [:]
    @State private var validationError: String?

    private var schemaProperties: [(key: String, schema: MCPJSONValue)] {
        guard let props = prompt.request.requestedSchema?["properties"]?.objectValue else { return [] }
        return props.keys.sorted().compactMap { key in
            props[key].map { (key, $0) }
        }
    }

    private var requiredKeys: Set<String> {
        Set((prompt.request.requestedSchema?["required"]?.arrayValue ?? []).compactMap(\.stringValue))
    }

    var body: some View {
        NavigationStack {
            List {
                ODSettingsSection(title: prompt.serverName) {
                    Text(prompt.request.message)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(ODLayout.settingsPageInset)
                }

                if prompt.request.mode == .url {
                    urlModeSection
                } else {
                    formModeSection
                }

                if let validationError {
                    MCPErrorSection(message: validationError)
                }
            }
            .navigationTitle("Input requested")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(MCPPageStyle())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Decline") {
                        onRespond(MCPElicitationResponse(action: .decline))
                    }
                    .accessibilityIdentifier("mcp.elicitation.decline")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(prompt.request.mode == .url ? "Done" : "Submit") {
                        if prompt.request.mode == .url {
                            onRespond(MCPElicitationResponse(action: .accept))
                        } else {
                            submitForm()
                        }
                    }
                    .accessibilityIdentifier("mcp.elicitation.submit")
                }
            }
        }
    }

    private var urlModeSection: some View {
        ODSettingsSection(
            title: "External link",
            footer: "Opens outside Token AI in your browser. Verify the domain before entering credentials or approving access."
        ) {
            if let raw = prompt.request.url,
               let url = try? MCPValidation.validatedExternalURL(raw) {
                VStack(alignment: .leading, spacing: StudioSpacing.s) {
                    Text(url.host ?? raw).font(.headline)
                    Text(url.absoluteString)
                        .font(.caption.monospaced())
                        .foregroundStyle(ODPalette.secondary)
                        .textSelection(.enabled)
                    Button("Open in Safari") {
                        openURL(url)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ODPalette.text)
                    .foregroundStyle(ODPalette.background)
                }
                .padding(ODLayout.settingsPageInset)
            } else {
                Text("The server supplied an invalid or unsafe URL.")
                    .font(.footnote)
                    .foregroundStyle(ODPalette.secondary)
                    .padding(ODLayout.settingsPageInset)
            }
        }
    }

    private var formModeSection: some View {
        ODSettingsSection(title: "Requested details") {
            ForEach(Array(schemaProperties.enumerated()), id: \.element.key) { index, item in
                if index > 0 { MCPRule() }
                formField(key: item.key, schema: item.schema)
                    .padding(ODLayout.settingsPageInset)
            }
        }
    }

    @ViewBuilder
    private func formField(key: String, schema: MCPJSONValue) -> some View {
        let title = schema["title"]?.stringValue ?? key
        let label = requiredKeys.contains(key) ? "\(title) *" : title
        let type = schema["type"]?.stringValue ?? "string"
        if type == "boolean" {
            Toggle(label, isOn: Binding(
                get: { boolValues[key] ?? schema["default"]?.boolValue ?? false },
                set: { boolValues[key] = $0 }
            ))
            .tint(ODPalette.text)
        } else if let enumValues = schema["enum"]?.arrayValue?.compactMap(\.stringValue), !enumValues.isEmpty {
            Picker(label, selection: Binding(
                get: { stringValues[key] ?? schema["default"]?.stringValue ?? "" },
                set: { stringValues[key] = $0 }
            )) {
                Text("Select…").tag("")
                ForEach(enumValues, id: \.self) { option in
                    Text(option).tag(option)
                }
            }
        } else if type == "array",
                  let options = schema["items"]?["enum"]?.arrayValue?.compactMap(\.stringValue),
                  !options.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(label).font(.subheadline.weight(.medium))
                ForEach(options, id: \.self) { option in
                    Toggle(option, isOn: Binding(
                        get: { multiValues[key]?.contains(option) == true },
                        set: { selected in
                            var set = multiValues[key] ?? []
                            if selected { set.insert(option) } else { set.remove(option) }
                            multiValues[key] = set
                        }
                    ))
                    .tint(ODPalette.text)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.caption.weight(.medium)).foregroundStyle(ODPalette.secondary)
                TextField(schema["description"]?.stringValue ?? label, text: Binding(
                    get: { stringValues[key] ?? schema["default"]?.stringValue ?? "" },
                    set: { stringValues[key] = $0 }
                ))
                .textInputAutocapitalization(schema["format"]?.stringValue == "email" || schema["format"]?.stringValue == "uri" ? .never : .sentences)
                .autocorrectionDisabled(schema["format"]?.stringValue != nil)
                .keyboardType(type == "number" || type == "integer" ? .decimalPad : .default)
                .accessibilityIdentifier("mcp.elicitation.field.\(key)")
            }
        }
    }

    private func submitForm() {
        var content: [String: MCPJSONValue] = [:]
        for (key, schema) in schemaProperties {
            let type = schema["type"]?.stringValue ?? "string"
            if type == "boolean" {
                content[key] = .bool(boolValues[key] ?? schema["default"]?.boolValue ?? false)
            } else if type == "array" {
                content[key] = .array((multiValues[key] ?? []).sorted().map { .string($0) })
            } else if type == "integer" {
                if let raw = stringValues[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                    guard let val = Int64(raw) else {
                        validationError = "\(key) must be an integer."
                        return
                    }
                    content[key] = .int(val)
                }
            } else if type == "number" {
                if let raw = stringValues[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                    guard let val = Double(raw), val.isFinite else {
                        validationError = "\(key) must be a number."
                        return
                    }
                    content[key] = .double(val)
                }
            } else {
                let raw = stringValues[key] ?? schema["default"]?.stringValue ?? ""
                if !raw.isEmpty || requiredKeys.contains(key) {
                    content[key] = .string(raw)
                }
            }
        }
        if let schema = prompt.request.requestedSchema {
            let issues = MCPJSONSchemaValidator.validate(.object(content), against: schema)
            if !issues.isEmpty {
                validationError = issues.joined(separator: "; ")
                return
            }
        }
        validationError = nil
        onRespond(MCPElicitationResponse(action: .accept, content: content))
    }
}

struct MCPSamplingApprovalSheet: View {
    let prompt: MCPSamplingApprovalPrompt
    let modelName: String
    let onDecision: (Bool) -> Void

    var body: some View {
        NavigationStack {
            List {
                ODSettingsSection(
                    title: "\(prompt.serverName) requested model output",
                    footer: "Token AI runs this request using your currently selected model (\(modelName)) only after you approve."
                ) {
                    if let system = prompt.request.systemPrompt, !system.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("System prompt").font(.caption.weight(.semibold)).foregroundStyle(ODPalette.secondary)
                            Text(system).font(.caption)
                        }
                        .padding(ODLayout.settingsPageInset)
                        MCPRule()
                    }
                    ForEach(Array(prompt.request.messages.enumerated()), id: \.offset) { index, message in
                        if index > 0 { MCPRule() }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(message.role.capitalized).font(.caption.weight(.semibold)).foregroundStyle(ODPalette.secondary)
                            Text(message.textSummary).font(.caption)
                        }
                        .padding(ODLayout.settingsPageInset)
                    }
                }
                if let tools = prompt.request.tools, !tools.isEmpty {
                    ODSettingsSection(title: "Requested tools (\(tools.count))") {
                        Text(tools.map(\.name).joined(separator: ", "))
                            .font(.caption.monospaced())
                            .padding(ODLayout.settingsPageInset)
                    }
                }
            }
            .navigationTitle("Approve sampling")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(MCPPageStyle())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Decline") { onDecision(false) }
                        .accessibilityIdentifier("mcp.sampling.decline")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Approve") { onDecision(true) }
                        .accessibilityIdentifier("mcp.sampling.approve")
                }
            }
        }
    }
}
