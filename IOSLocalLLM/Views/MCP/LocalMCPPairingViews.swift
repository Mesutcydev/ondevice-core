import LocalMCPKit
import OnDeviceUI
import SwiftUI
#if os(iOS) && !targetEnvironment(macCatalyst)
import VisionKit
#endif

// MARK: - Nearby _mcp._tcp Bonjour Discovery

/// Discovers local MCP hubs advertising `_mcp._tcp.` while the Add Server sheet is visible.
/// Stops automatically on disappear and never runs at app launch.
struct MCPNearbyDiscoverySection: View {
    let onPick: (LocalMCPKit.MCPServerEndpoint) -> Void
    @State private var discovery = MCPBonjourDiscovery()

    var body: some View {
        ODSettingsSection(
            title: "Nearby on Wi-Fi",
            footer: "Discovers local _mcp._tcp hubs such as vzrmcp. Selecting a hub only pre-fills this form; you still review and save before connecting."
        ) {
            HStack(spacing: StudioSpacing.s) {
                if discovery.isSearching {
                    ProgressView().controlSize(.small)
                }
                Text(discovery.discoveredServers.isEmpty
                     ? (discovery.lastError ?? (discovery.isSearching ? "Searching for local MCP hubs…" : "No nearby MCP hubs found."))
                     : "\(discovery.discoveredServers.count) \(discovery.discoveredServers.count == 1 ? "hub" : "hubs") found")
                    .font(.caption)
                    .foregroundStyle(ODPalette.secondary)
                Spacer(minLength: 4)
                Button("Rescan") { discovery.start() }
                    .font(.caption.weight(.semibold))
                    .accessibilityIdentifier("mcp.discovery.rescan")
            }
            .padding(ODLayout.settingsPageInset)

            ForEach(discovery.discoveredServers) { server in
                MCPRule()
                Button {
                    onPick(server)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ODPalette.text)
                            Text(verbatim: server.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ODPalette.text)
                            if let version = server.version, !version.isEmpty {
                                Text(verbatim: "v\(version)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(ODPalette.secondary)
                            }
                        }
                        Text(verbatim: endpointHostPort(server.url))
                            .font(.caption.monospaced())
                            .foregroundStyle(ODPalette.secondary)
                        if !server.packs.isEmpty {
                            Text(verbatim: server.packs.joined(separator: " · "))
                                .font(.caption2)
                                .foregroundStyle(ODPalette.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(ODLayout.settingsPageInset)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("mcp.discovery.server.\(server.name)")
            }
        }
        .onAppear { discovery.start() }
        .onDisappear { discovery.stop() }
    }

    private func endpointHostPort(_ url: URL) -> String {
        let host = url.host ?? url.absoluteString
        if let port = url.port { return "\(host):\(port)" }
        return host
    }
}

// MARK: - QR Pairing Scanner

/// Scans a `vzrmcp` / MCP pairing QR code and passes the validated payload back for review.
/// Never auto-saves or auto-connects.
struct MCPQRScannerSheet: View {
    let onPaired: (LocalMCPKit.MCPPairingPayload, URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var invalidNotice: String?

    static var isAvailable: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        return DataScannerViewController.isSupported && DataScannerViewController.isAvailable
        #else
        return false
        #endif
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                #if os(iOS) && !targetEnvironment(macCatalyst)
                if Self.isAvailable {
                    MCPQRDataScanner { raw in
                        guard let parsed = LocalMCPKitBridge.parsePairing(raw) else {
                            invalidNotice = "Not a valid or allowed MCP pairing code."
                            return
                        }
                        invalidNotice = nil
                        onPaired(parsed.payload, parsed.validatedURL)
                        dismiss()
                    }
                    .ignoresSafeArea()
                } else {
                    ContentUnavailableView(
                        "Camera unavailable",
                        systemImage: "qrcode.viewfinder",
                        description: Text("QR scanning is unavailable on this device. Paste a vzrmcp:// link or QR JSON payload instead.")
                    )
                }
                #else
                ContentUnavailableView(
                    "Camera unavailable",
                    systemImage: "qrcode.viewfinder",
                    description: Text("QR scanning is unavailable on this device. Paste a vzrmcp:// link or QR JSON payload instead.")
                )
                #endif

                if let invalidNotice {
                    Text(verbatim: invalidNotice)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ODPalette.background)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(ODPalette.text, in: Capsule())
                        .padding(.bottom, 28)
                }
            }
            .navigationTitle("Scan pairing QR code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
private struct MCPQRDataScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isPinchToZoomEnabled: true,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: DataScannerViewController, coordinator: Coordinator) {
        uiViewController.stopScanning()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onCode: onCode)
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let onCode: (String) -> Void
        private var lastRejected: String?
        private var lastRejectedAt: Date = .distantPast

        init(onCode: @escaping (String) -> Void) {
            self.onCode = onCode
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard let item = addedItems.first,
                  case .barcode(let barcode) = item,
                  let payload = barcode.payloadStringValue else { return }
            if payload == lastRejected, Date().timeIntervalSince(lastRejectedAt) < 2.0 {
                return
            }
            if LocalMCPKitBridge.parsePairing(payload) == nil {
                lastRejected = payload
                lastRejectedAt = Date()
            }
            onCode(payload)
        }
    }
}
#endif

// MARK: - Pending Policy Firewall Approvals

/// Displays tickets paused for review on a connected `vzrmcp` hub (`/api/v1/approvals`).
/// Automatically hides itself when a server responds with HTTP 404 (unsupported).
struct MCPPendingApprovalsSection: View {
    @ObservedObject var workspace: MCPWorkspaceService
    let serverID: UUID
    var onRetryTicket: ((MCPApprovalRetryContext) -> Void)? = nil
    @State private var isChecking = false

    private var state: MCPServerState { workspace.state(for: serverID) }

    var body: some View {
        if state.status.isConnected && state.supportsApprovalsAPI {
            ODSettingsSection(
                title: "Pending approvals (\(state.pendingApprovals.count))",
                footer: "Approve or reject these in vzrmcp → Approvals on your Mac."
            ) {
                if state.pendingApprovals.isEmpty {
                    HStack {
                        Text(isChecking ? "Checking approvals…" : "No pending approval tickets.")
                            .font(.subheadline)
                            .foregroundStyle(ODPalette.secondary)
                        Spacer()
                        Button("Check approvals") {
                            Task { await reload() }
                        }
                        .font(.caption.weight(.semibold))
                        .disabled(isChecking)
                        .accessibilityIdentifier("mcp.approvals.refresh")
                    }
                    .padding(ODLayout.settingsPageInset)
                } else {
                    ForEach(Array(state.pendingApprovals.enumerated()), id: \.element.id) { index, ticket in
                        if index > 0 { MCPRule() }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: ticket.reason)
                                .font(.subheadline.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                            if let action = ticket.action, !action.isEmpty {
                                Text(verbatim: action)
                                    .font(.caption)
                                    .foregroundStyle(ODPalette.secondary)
                            }
                            HStack(spacing: 8) {
                                Text(verbatim: ticket.ticketID)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(ODPalette.secondary)
                                Text(verbatim: ticket.riskLevel)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(ODPalette.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(ODPalette.text.opacity(0.08), in: Capsule())
                            }
                            if let onRetryTicket,
                               let retry = workspace.lastRetryableApproval,
                               retry.ticket.ticketID == ticket.ticketID {
                                Button("Retry approved ticket") {
                                    onRetryTicket(retry)
                                }
                                .font(.caption.weight(.semibold))
                                .padding(.top, 2)
                                .accessibilityIdentifier("mcp.approvals.retry.\(ticket.ticketID)")
                            }
                        }
                        .padding(ODLayout.settingsPageInset)
                    }
                    MCPRule()
                    MCPActionRow(title: isChecking ? "Checking approvals…" : "Check approvals", symbol: "arrow.clockwise") {
                        Task { await reload() }
                    }
                    .disabled(isChecking)
                    .accessibilityIdentifier("mcp.approvals.refresh")
                }
            }
            .task(id: serverID) { await reload() }
        }
    }

    private func reload() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        await workspace.refreshPendingApprovals(serverID: serverID)
    }
}
