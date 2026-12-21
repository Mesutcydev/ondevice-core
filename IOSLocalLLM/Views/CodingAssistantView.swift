import SwiftUI
import OnDeviceUI
import PhotosUI
import Vision
import CoreImage
import os

private struct AssistantSharePayload: Identifiable {
    let id = UUID()
    let text: String
    /// Set when the payload is a file (a conversation exported as .md/.json)
    /// rather than a transcript string.
    var fileURL: URL? = nil

    /// What the share sheet actually receives. `text` doubles as the title of
    /// a file payload so a single sheet can present both kinds.
    var shareItems: [Any] { fileURL.map { [$0] } ?? [text] }
}

/// Keeps thermal observation inside the runtime sheet. Thermal and battery
/// changes no longer invalidate the entire 5K-line assistant screen while the
/// sheet is closed.
private struct AssistantRuntimeDetailsSheetHost: View {
    let model: AssistantModel
    let status: String
    let onSwitchModel: () -> Void
    let onToggleFastMode: () -> Void

    @ObservedObject private var safety = DeviceSafetyMonitor.shared
    @ObservedObject private var assistant = CodingAssistantService.shared

    var body: some View {
        AssistantRuntimeDetailsSheet(
            model: model,
            status: status,
            thermalStatus: safety.statusLabel ?? "Nominal",
            liveMoECacheBytes: assistant.liveMoECacheBytes,
            liveMoECacheIsManual: assistant.liveMoECacheIsManual,
            liveAvailableBytes: assistant.liveAvailableBytes,
            liveUsesLESLayout: assistant.liveUsesLESLayout,
            onSwitchModel: onSwitchModel,
            onToggleFastMode: onToggleFastMode
        )
    }
}

// MARK: - CodingAssistantView

struct CodingAssistantView: View {
    /// TabView keeps inactive tabs mounted. Thread the real selection through
    /// so a hidden Assistant cannot reload its model while Lens is taking
    /// ownership of the inference runtime.
    let isActive: Bool
    var onClose: () -> Void = {}

    @MainActor
    init(isActive: Bool, gitHub: GitHubWorkspaceService? = nil, mcp: MCPWorkspaceService? = nil, onClose: @escaping () -> Void = {}) {
        self.isActive = isActive
        self.onClose = onClose
        _gitHub = StateObject(wrappedValue: gitHub ?? GitHubWorkspaceService())
        _mcp = StateObject(wrappedValue: mcp ?? .shared)
    }

    @StateObject private var assistant = CodingAssistantService.shared
    @StateObject private var store = ConversationStore.shared
    @StateObject private var bridge = AppBridge.shared
    @StateObject private var gitHub: GitHubWorkspaceService
    @StateObject private var mcp: MCPWorkspaceService
    @ObservedObject private var mcpStore = MCPServerStore.shared
    @ObservedObject private var gitHubConnection = GitHubConnectionStore.shared
    @ObservedObject private var personaStore = PersonaStore.shared
    @ObservedObject private var legal = LegalAcceptanceManager.shared
    @ObservedObject private var loc = LocalizationService.shared
    @ObservedObject private var imageGen = ImageGenerationService.shared
    @ObservedObject private var appSettings = AppSettings.shared
    @ObservedObject private var modelSettingsStore = AssistantModelSettingsStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.odSidebarPinned) private var sidebarPinned
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var messages: [ChatMessage] = []
    @State private var inputText: String = ""
    @State private var draftRevision: UInt64 = 0
    @State private var operationID = UUID()
    @State private var acceptedSubmission: ChatPresentationRequest?
    @State private var submissionPreparing = false
    @State private var generationFailure: String?
    @State private var readingMessageID: UUID?
    @State private var restoredDraftImages: [ChatMessage.ImageAttachment]?
    @State private var restoredInitialPresentation = false
    @State private var draftSaveTask: Task<Void, Never>?
    @State private var dictationResetID = UUID()
    // Per-send sampler overrides. nil → fall back to AppSettings defaults
    // inside CodingAssistantService.generate(). Cleared after each
    // successful send so the override is genuinely "for the next message
    // only" (matches how cloud assistants like Pi handle one-off tonal
    // knobs). showSamplerControls drives the inline disclosure.
    @State private var nextSendTemperature: Double?
    @State private var nextSendTopP: Double?
    @State private var nextSendTopK: Int?
    @State private var nextSendRepetitionPenalty: Double?
    @State private var nextSendSeed: UInt64?
    @State private var showSamplerControls = false
    @State private var nextSendJSONMode: Bool = false
    @State private var nextSendCollectLogprobs: Bool = false
    @State private var scrollProxy: ScrollViewProxy?
    @State private var showClearConfirm = false
    @State private var showConversationPicker = false
    @State private var showConversationDetails = false
    @State private var pendingConversationDetailAction: ODConversationDetailAction?
    @State private var expandedToolGroupIDs: Set<UUID> = []
    @State private var showPhotoPicker = false
    @State private var showModelPicker = false
    @State private var showRuntimeDetails = false
    @State private var showPersonaPicker = false
    @State private var showSnippetPicker = false
    /// Replaces the five-icon keyboard toolbar — see StudioAddSheet.
    @State private var showAddSheet = false
    /// Message IDs whose reasoning rule is expanded in place.
    @State private var reasoningExpanded: Set<UUID> = []
    @State private var showSettings = false
    @State private var showGitHub = false
    @State private var gitHubReview: GitHubReviewPlan?
    @State private var gitHubManualReviewScope: ChatPresentationRequest?
    @State private var pendingToolGitHub: ToolGitHubApproval?
    @State private var gitHubUploadFiles: [FileAttachmentService.Attachment] = []
    @State private var showMCPPicker = false
    @State private var pendingToolMCP: ToolMCPApproval?
    @State private var showLinuxVMZoom = false
    @State private var startLinuxVMControl = false
    @State private var showBenchmark = false
    @State private var showCompare = false
    @State private var showMacros = false
    @State private var showWebSettings = false
    @State private var showUnsafeModelLoadConfirmation = false
    @State private var sharePayload: AssistantSharePayload?
    @State private var pendingWebPermission: WebPermissionRequest? = nil
    @State private var webPreparationTask: Task<Void, Never>?
    @State private var webPreparationID: UUID?
    @State private var webPreparationPrompt: String?
    /// Consent gate for a web_search the *model* requested via a tool call
    /// while Web Access is "ask every time". Mirrors pendingWebPermission but
    /// resumes a tool follow-up instead of a fresh send.
    @State private var pendingToolWeb: ToolWebApproval? = nil
    /// Consent/UI bridge for a model-initiated `file_read` tool call.
    @State private var pendingToolFile: ToolFileRequest? = nil
    @State private var pendingToolConfirm: ToolConfirmRequest? = nil
    /// Presents the document picker only after the inline file-approval
    /// card is accepted. The generate loop itself does not change.
    @State private var showToolFilePicker = false
    /// Name of the in-flight tool (web_search, file_read, …). Overlay-only;
    /// never persisted into the transcript.
    @State private var runningToolName: String? = nil
    /// Set by Stop. Late tool completions still persist their result card
    /// but must not start another generate.
    @State private var userAbortedToolTurn = false
    /// Assistant message ids that already tried the "final answer only"
    /// recovery pass after ending inside an open reasoning block.
    @State private var reasoningRecoveryMessageIDs: Set<UUID> = []
    /// Calls recognized before generation naturally stops. Detecting a
    /// complete JSON object lets us cancel decoding immediately instead of
    /// making the user wait while a small model rambles after its tool call.
    @State private var detectedStreamingToolCalls: [UUID: ToolCall] = [:]
    /// User-attached files for the next send. Cleared after send completes.
    @State private var pendingAttachments: [FileAttachmentService.Attachment] = []
    @State private var showFilePicker = false
    /// Bounded JPEG of the most-recently-attached photo.
    /// Travels with the next user message as `imageThumbnailData` so the
    /// chat bubble renders the actual picture instead of pretending the
    /// user typed a code block of OCR'd text. Cleared after send.
    @State private var pendingImageThumbnail: Data? = nil
    /// Multiple image thumbnails for interleaved vision (Feature #11).
    /// When non-empty, all images are bundled into the ChatMessage.
    @State private var pendingImageThumbnails: [ChatMessage.ImageAttachment] = []
    /// Text-only chat models temporarily hand attached images to the selected
    /// visual model, then resume with the resulting on-device description.
    @State private var isPreparingImageContext = false
    /// The visual model a text-only Assistant needs to read images, offered
    /// for download when it isn't installed. Nothing downloads until tapped.
    @State private var visualModelOffer: DownloadableModel?
    @State private var imageGroundingTask: Task<Void, Never>?
    @State private var imageGroundingPrompt: String?
    @State private var emptyVisualRecoveryMessageIDs: Set<UUID> = []
    /// Cited indices the LLM emitted in its last reply — used to filter the
    /// citations panel.
    @State private var lastUsedCitedIndices: Set<Int> = []
    @State private var lastWebCitations: [WebSourceCitation] = []
    @State private var draftImageIDs: [UUID] = []
    @State private var legacyDraftImageID = UUID()
    @State private var currentConversationID: UUID? = nil
    /// Persistent summary of turns that have aged out of the model's live
    /// context. The full `messages` transcript remains untouched for the UI.
    @State private var conversationContextMemory: ConversationContextMemory? = nil

    /// Bridge-pill state. Drives the small capsule next to the model
    /// picker that tells the user whether `/mac …` is going to reach
    /// a paired Mac. Updated on tab appear + on tap (manual probe).
    /// No background polling — heartbeat is cheap but not free, and
    /// the user is in control of when to verify.
    @State private var bridgePillState: BridgePillState = .unknown

    enum BridgePillState {
        case unknown                      // first paint, before any probe
        case notPaired                    // no Mac with a bearer in pairing store
        case probing                      // heartbeat in flight
        case connected(latencyMs: Int)    // last probe was ok
        case unreachable(reason: String)  // last probe failed
    }

    /// Wraps the data needed to drive WebPermissionSheet so SwiftUI's
    /// `.sheet(item:)` can identify the request.
    struct WebPermissionRequest: Identifiable {
        let id = UUID()
        let reason: String
        let payload: QueryOrURL
        let originalText: String
    }

    /// Drives the consent sheet for a model-initiated `web_search` tool call.
    struct ToolWebApproval: Identifiable {
        let id = UUID()
        let query: String
        let payload: QueryOrURL
        /// Tool-chain recursion depth captured when consent was requested, so
        /// the consent detour doesn't reset the runaway-loop cap.
        let depth: Int
    }

    struct ToolFileRequest: Identifiable {
        let id = UUID()
        let prompt: String
        let depth: Int
        let scope: ChatPresentationRequest
    }

    struct ToolConfirmRequest: Identifiable {
        let id = UUID()
        let call: ToolCall
        let depth: Int
    }
    struct ToolGitHubApproval {
        let planID: UUID
        let name: String
        let depth: Int
        let scope: ChatPresentationRequest
    }
    struct ToolMCPApproval: Identifiable {
        let request: MCPToolApprovalRequest
        let depth: Int
        let scope: ChatPresentationRequest
        var id: UUID { request.id }
    }
    /// Filter text for in-conversation search. Non-empty value swaps the
    /// scrollview into a filtered view that only shows matching messages.
    @State private var conversationFilter: String = ""
    @State private var showConversationSearch = false
    @FocusState private var inputFocused: Bool
    @State private var isNearConversationBottom = true
    /// Remember whether the user was following the live answer before the
    /// composer left the layout. When it returns, re-anchor only in that case;
    /// someone who deliberately scrolled up should not be pulled away.
    @State private var followsConversation = true
    @State private var documentSearchTask: Task<Void, Never>?
    @State private var documentSearchID: UUID?
    @State private var documentSearchPrompt: String?
    @State private var completionScrollTask: Task<Void, Never>?
    @State private var streamScrollTask: Task<Void, Never>?
    @State private var userIsScrolling = false
    @Environment(\.accessibilityReduceMotion) private var chatReduceMotion
    @Environment(\.koduTheme) private var T
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// A dedicated target after every message and its trailing actions.
    ///
    /// Scrolling to the final message's ID is subtly wrong when that message is
    /// taller than the viewport: SwiftUI may reveal the message view without
    /// placing its actual bottom above the composer. The tail anchor always
    /// represents the true end of the conversation.
    private let conversationBottomAnchorID = "conversation-bottom-anchor"

    var body: some View {
        // The transcript, navigation chrome and dock share one canvas color.
        // The workbench's generic OLED background is black and otherwise
        // creates a conspicuous band around the inset composer.
        NavigationStack {
            VStack(spacing: 0) {
                if gitHubConnection.isEnabled {
                    GitHubRepositoryIndicator(selection: gitHub.draft?.selection,
                        changes: gitHub.draft?.changes.count ?? 0, isAvailable: gitHub.isAvailable,
                        onSelect: { if isGenerating { stopGeneration() }; inputFocused = false; showGitHub = true },
                        onReview: { openGitHubReview() })
                }
                if mcpStore.isEnabled && (!mcp.selectedServerIDs.isEmpty || mcpStore.servers.contains(where: \.isEnabled)) {
                    let selectedEnabled = mcpStore.servers.filter { $0.isEnabled && mcp.selectedServerIDs.contains($0.id) }
                    let disconnectedSelected = selectedEnabled.filter { !mcp.state(for: $0.id).status.isConnected }
                    let disconnectedLabel: String? = {
                        guard !disconnectedSelected.isEmpty else { return nil }
                        if disconnectedSelected.count == 1, let only = disconnectedSelected.first {
                            let status = mcp.state(for: only.id).status.displayLabel(
                                authMode: only.authMode,
                                hasCredentials: mcpStore.hasCredentials(for: only.id)
                            )
                            return "\(only.name) · \(status)"
                        }
                        return "\(disconnectedSelected.count) MCP servers · Disconnected"
                    }()
                    let canQuickConnect = disconnectedSelected.contains { server in
                        guard server.hasConsent else { return false }
                        switch mcp.state(for: server.id).status {
                        case .disconnected, .failed: return true
                        case .connecting, .connected, .authRequired: return false
                        }
                    }
                    MCPChatIndicator(
                        serverCount: mcp.selectedServerIDs.count,
                        toolCount: mcp.activeToolBindings.count,
                        availableServerCount: mcpStore.servers.filter(\.isEnabled).count,
                        disconnectedSummary: disconnectedLabel,
                        packs: mcp.activePacks,
                        vmStateLabel: mcp.bridgeStage.surface == .linuxVM ? mcp.bridgeStage.vmHost?.stateLabel : nil,
                        onOpenVMStage: openActiveLinuxVMStage,
                        onConnect: canQuickConnect ? {
                            for server in disconnectedSelected where server.hasConsent {
                                let status = mcp.state(for: server.id).status
                                if case .authRequired = status { continue }
                                if case .connecting = status { continue }
                                Task { await mcp.connect(serverID: server.id) }
                            }
                        } : nil,
                        onTap: { if isGenerating { stopGeneration() }; inputFocused = false; showMCPPicker = true }
                    )
                }
                if showConversationSearch {
                    conversationSearchBar
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            LazyVStack(alignment: .leading, spacing: StudioSpacing.m) {
                                if filteredMessages.isEmpty {
                                    ChatThreadEmptyState(
                                        isFiltering: showConversationSearch
                                            && !conversationFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                        attachedFilename: draftAttachmentNames.first,
                                        attachedFileCount: draftAttachmentNames.count,
                                        modelName: assistant.activeDisplayName,
                                        modelStatus: modelStatusDescriptor.title,
                                        loadFailure: modelLoadFailure,
                                        failureCanRetry: !cannotRetryModelLoad,
                                        canGenerate: assistant.canGenerateSelectedTarget,
                                        onRetry: {
                                            Task { await ensureModelReady() }
                                        },
                                        onSwitchModel: {
                                            showModelPicker = true
                                        },
                                        onTryAnyway: hasPermanentModelCapacityFailure
                                            ? { showUnsafeModelLoadConfirmation = true }
                                            : nil,
                                        compact: inputFocused,
                                        onSelectPrompt: { prompt in
                                            inputText = prompt
                                            inputFocused = true
                                        }
                                    )
                                }
                                ForEach(AssistantActivity.transcriptRows(filteredMessages)) { row in
                                    Group {
                                        if row.isToolGroup {
                                            AssistantToolResultStrip(messages: row.messages, isExpanded: Binding(
                                                get: { expandedToolGroupIDs.contains(row.id) },
                                                set: { expanded in
                                                    if expanded { expandedToolGroupIDs.insert(row.id) }
                                                    else { expandedToolGroupIDs.remove(row.id) }
                                                    schedulePresentationSave()
                                                }))
                                        } else if let message = row.messages.first {
                                            transcriptRow(message)
                                        }
                                    }
                                    .id(row.id)
                                }
                                activityCards
                            }
                            .padding(.top, StudioSpacing.m)
                            .scrollTargetLayout()
                            // The composer already owns the safe-area inset.
                            // Keep one small scroll target outside the turn
                            // spacing so the final bubble sits near the dock.
                            Color.clear
                                .frame(height: ODLayout.chatThreadBottomClearance)
                                .id(conversationBottomAnchorID)
                        }
                    }
                    // Observe the reading position without asking SwiftUI to
                    // keep a second, top-anchored scroll position while the
                    // streaming reply is following the bottom.
                    .onScrollTargetVisibilityChange(idType: UUID.self, threshold: 0.01) { visibleIDs in
                        let visible = Set(visibleIDs)
                        if let first = AssistantActivity.transcriptRows(filteredMessages).first(where: { visible.contains($0.id) }) {
                            readingMessageID = first.id
                        }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    // Tap empty space in the chat area to dismiss the keyboard
                    .simultaneousGesture(
                        TapGesture().onEnded { inputFocused = false }
                    )
                    .onAppear { scrollProxy = proxy }
                    // Wait for the next layout and coalesce bursts of tokens.
                    .onChange(of: messages.last?.content.utf8.count) { _, _ in
                        guard followsConversation, streamScrollTask == nil else { return }
                        streamScrollTask = Task { @MainActor in
                            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                            streamScrollTask = nil
                            guard !Task.isCancelled, followsConversation else { return }
                            var transaction = Transaction()
                            transaction.disablesAnimations = true
                            withTransaction(transaction) {
                                proxy.scrollTo(conversationBottomAnchorID, anchor: .bottom)
                            }
                        }
                    }
                    .onScrollPhaseChange { _, phase in
                        if phase == .interacting {
                            userIsScrolling = true
                            followsConversation = false
                            streamScrollTask?.cancel()
                            streamScrollTask = nil
                            completionScrollTask?.cancel()
                        } else if phase == .idle, userIsScrolling {
                            userIsScrolling = false
                            followsConversation = isNearConversationBottom
                        }
                    }
                    .onChange(of: pendingToolWeb?.id) { _, _ in
                        guard followsConversation else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                            proxy.scrollTo(conversationBottomAnchorID, anchor: .bottom)
                        }
                    }
                    .onChange(of: pendingToolFile?.id) { _, _ in
                        guard followsConversation else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                            proxy.scrollTo(conversationBottomAnchorID, anchor: .bottom)
                        }
                    }
                    .onChange(of: runningToolName) { _, _ in
                        if followsConversation {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                                proxy.scrollTo(conversationBottomAnchorID, anchor: .bottom)
                            }
                        }
                    }
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        let visibleBottom = geometry.contentOffset.y + geometry.containerSize.height
                        return visibleBottom >= geometry.contentSize.height - 96
                    } action: { _, nearBottom in
                        isNearConversationBottom = nearBottom
                    }
                    .onChange(of: inputFocused) { _, focused in
                        // Focusing a draft must not discard a deliberately
                        // detached reading position. The inset reserves room.
                        if focused, followsConversation, !messages.isEmpty {
                            isNearConversationBottom = true
                            followsConversation = true
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                proxy.scrollTo(conversationBottomAnchorID, anchor: .bottom)
                            }
                        }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !isNearConversationBottom, !messages.isEmpty {
                        Button {
                            isNearConversationBottom = true
                            followsConversation = true
                            if !messages.isEmpty {
                                withAnimation(reduceMotion ? nil : AppAnimation.state) {
                                    scrollProxy?.scrollTo(conversationBottomAnchorID, anchor: .bottom)
                                }
                            }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 44, height: 44)
                                .background(.adaptiveMaterial(reduceTransparency: reduceTransparency,
                                                              opaque: T.studio.surfaceRaised),
                                            in: RoundedRectangle(cornerRadius: StudioRadius.glyph, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: StudioRadius.glyph, style: .continuous).stroke(T.rule, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Jump to latest message")
                        .padding(.trailing, StudioSpacing.l)
                        .padding(.bottom, StudioSpacing.m)
                    }
                }
            }
            // Flat paper page. The thread is the surface; the composer card is
            // the only thing that sits above it, which is what gives the page
            // its one clear layer boundary.
            .background(T.studio.paper.ignoresSafeArea())
            // Pin the composer above the keyboard.
            //
            //   [ chat content        ]
            //   [ composer card       ]
            //   [ keyboard / tab bar  ]
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // Stays mounted while generating — the field remains editable
                // and the metrics row appears above the card instead of the
                // whole bar swapping out. The dismiss key shares this one
                // bottom stack so iOS cannot insert a detached keyboard
                // toolbar between the composer and the keys.
                ODWorkspaceBottomBar(backgroundColor: .clear) {
                    VStack(spacing: 0) {
                        if let retry = mcp.lastRetryableApproval {
                            MCPApprovalRetryBanner(
                                context: retry,
                                onRetry: { retryApprovedMCPTicket(retry) },
                                onDismiss: { mcp.dismissRetryableApproval() }
                            )
                        }
                        if mcp.bridgeStage.surface != .none {
                            MCPLinuxVMStageCard(
                                stage: mcp.bridgeStage,
                                onExpand: {
                                    startLinuxVMControl = false
                                    showLinuxVMZoom = true
                                },
                                onControl: {
                                    startLinuxVMControl = true
                                    showLinuxVMZoom = true
                                }
                            )
                        }
                        inputBar
                        if inputFocused {
                            HStack {
                                KeyboardDismissKey(focus: $inputFocused)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, ODLayout.pageInset)
                            .frame(minHeight: ODLayout.minimumHit)
                        }
                    }
                    .background {
                        LinearGradient(
                            stops: [
                                .init(color: T.studio.paper.opacity(0), location: 0.0),
                                .init(color: T.studio.paper.opacity(0.92), location: 0.22),
                                .init(color: T.studio.paper, location: 0.42),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .ignoresSafeArea(edges: .bottom)
                        .allowsHitTesting(false)
                    }
                }
            }
            // Leading chat apps dismiss entry focus when a request starts and
            // retain a dedicated Stop action. Our Stop remains in the top
            // toolbar, so the large composer can get out of the answer's way.
            .onChange(of: isGenerating) { wasGenerating, generating in
                completionScrollTask?.cancel()
                if !generating {
                    streamScrollTask?.cancel()
                    streamScrollTask = nil
                }
                guard wasGenerating, !generating, followsConversation else { return }
                let lastMessageID = messages.last?.id
                completionScrollTask = Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                    guard !Task.isCancelled, followsConversation, !isGenerating,
                          messages.last?.id == lastMessageID else { return }
                    scrollProxy?.scrollTo(conversationBottomAnchorID, anchor: .bottom)
                }
            }
            .onDisappear {
                completionScrollTask?.cancel()
                streamScrollTask?.cancel()
                streamScrollTask = nil
                cancelDocumentSearch()
                mcp.bridgeStage.setBackgrounded(true)
                savePresentation()
            }
            .navigationTitle(currentConversationTitle ?? "Token AI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                if !sidebarPinned {
                    ToolbarItem(placement: .topBarLeading) {
                        ODAppMenuButton {
                            inputFocused = false
                            ODBridge.shared.store.conversationsPresented = true
                        }
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("Open conversations and app menu")
                        .accessibilityIdentifier("navigation.menu")
                    }
                }
                ToolbarItem(placement: .principal) {
                    chatModelMenu
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    chatOptionsMenu
                }
            }
            .confirmationDialog("Delete this conversation?", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("Delete conversation", role: .destructive) { deleteCurrentConversation() }
            } message: {
                Text("Its messages are removed from this iPhone.")
            }
            .sheet(isPresented: $showConversationDetails, onDismiss: performConversationDetailAction) {
                ODConversationDetails(
                    title: currentConversationTitle ?? loc.t("New chat"),
                    modelName: assistant.activeModelName,
                    executionLabel: conversationExecutionLabel,
                    workspace: gitHub.draft?.selection.label,
                    isPinned: currentStoredConversation?.isPinned == true,
                    hasConversation: currentConversationID != nil,
                    hasTranscript: !messages.isEmpty
                ) { action in
                    if action == .pin, let id = currentConversationID {
                        store.setPinned(!(currentStoredConversation?.isPinned ?? false), for: id)
                    } else {
                        pendingConversationDetailAction = action
                        showConversationDetails = false
                    }
                }
            }
            .sheet(isPresented: $showConversationPicker) {
                ConversationPickerView(
                    store: store,
                    onSelect: { conv in
                        loadConversation(conv)
                        showConversationPicker = false
                    },
                    // Dismiss first, then present: presenting the share sheet
                    // while this one is closing is the stacked-modal case.
                    onShareFile: { url in
                        showConversationPicker = false
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(260))
                            sharePayload = AssistantSharePayload(text: url.lastPathComponent,
                                                                 fileURL: url)
                        }
                    }
                )
            }
            .sheet(isPresented: $showPhotoPicker) {
                PhotoPickerView(onResult: { picked in
                    handlePickedPhoto(picked)
                }, onVideo: omniVideoPick)
            }
            .sheet(isPresented: $showModelPicker) {
                AssistantModelPickerView(downloadedOnly: true)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationContentInteraction(.scrolls)
            }
            .sheet(isPresented: $showRuntimeDetails) {
                if assistant.activeExecutionLocation == .externalCloud, let target = assistant.selectedAPITarget {
                    NavigationStack {
                        APIProviderModelsView(store: .shared, providerID: target.provider.id,
                                              selectedID: assistant.activeSelectionID) { id in
                            Task {
                                if await assistant.selectAPIModel(id, persistAsDefault: true) { showRuntimeDetails = false }
                            }
                        }
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showRuntimeDetails = false } } }
                    }
                } else {
                AssistantRuntimeDetailsSheetHost(
                    model: assistant.activeModel,
                    status: modelStatusDescriptor.title,
                    onSwitchModel: { showModelPicker = true },
                    onToggleFastMode: {
                        HapticManager.impact(.medium)
                        Task { await assistant.toggleQwen4FastMode() }
                    }
                )
                }
            }
            .sheet(isPresented: $showSamplerControls) {
                SamplingSettingsSheet(
                    temperature: $nextSendTemperature,
                    topP: $nextSendTopP,
                    topK: $nextSendTopK,
                    repetitionPenalty: $nextSendRepetitionPenalty,
                    defaults: assistant.effectiveGenerationSettings
                )
            }
            .sheet(item: $sharePayload) { payload in
                ShareSheet(items: payload.shareItems)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(assistant: CodingAssistantService.shared)
            }
            .sheet(isPresented: $showGitHub) {
                NavigationStack {
                    GitHubRepositoryPicker(workspace: gitHub)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showGitHub = false } } }
                }
            }
            .sheet(item: $gitHubReview) { plan in
                GitHubReviewView(workspace: gitHub, plan: plan) { result, approved in
                    finishGitHubReview(plan: plan, result: result, approved: approved)
                }
            }
            .sheet(isPresented: $showMCPPicker) {
                MCPChatPickerSheet(
                    store: mcpStore,
                    workspace: mcp,
                    onAttachResource: { title, content in
                        attachMCPResource(title: title, content: content)
                    },
                    onInsertPrompt: { text in
                        inputText = inputText.isEmpty ? text : inputText + "\n\n" + text
                        inputFocused = true
                    }
                )
            }
            .sheet(item: $pendingToolMCP) { approval in
                MCPToolApprovalSheet(
                    request: approval.request,
                    isUnencryptedLAN: mcpStore.server(approval.request.binding.serverID)
                        .map { MCPCompanionURL.isUnencryptedLAN($0.endpointURL) } ?? false
                ) { allow, alwaysAllow in
                    finishMCPApproval(approval, allow: allow, alwaysAllow: alwaysAllow)
                }
            }
            .sheet(isPresented: $showLinuxVMZoom) {
                MCPLinuxVMZoomSheet(stage: mcp.bridgeStage, startControl: startLinuxVMControl)
            }
            .sheet(item: $mcp.pendingElicitation) { prompt in
                MCPElicitationSheet(prompt: prompt) { response in
                    mcp.resolveElicitation(id: prompt.id, response: response)
                }
            }
            .sheet(item: $mcp.pendingSampling) { prompt in
                MCPSamplingApprovalSheet(prompt: prompt, modelName: assistant.activeDisplayName) { approved in
                    mcp.resolveSampling(id: prompt.id, approved: approved)
                }
            }
            .sheet(isPresented: $showBenchmark) {
                BenchmarkView()
            }
            .sheet(isPresented: $showCompare) {
                CompareView()
            }
            .sheet(isPresented: $showMacros) {
                MacroChainView()
            }
            .sheet(isPresented: $showWebSettings) {
                WebSettingsView()
            }
            .sheet(isPresented: $showUnsafeModelLoadConfirmation) {
                UnsafeModelLoadConfirmationSheet(
                    modelName: assistant.activeModel.displayName
                ) {
                    Task {
                        await assistant.load(allowUnsafeMemoryLoad: true)
                    }
                }
            }
            .sheet(isPresented: $showFilePicker) {
                FileAttachmentPicker(
                    existing: pendingAttachments,
                    onPick: { added, errors in
                        pendingAttachments.append(contentsOf: added)
                        if !added.isEmpty { HapticManager.impact(.medium) }
                        for err in errors {
                            ToastCenter.shared.error("Couldn't attach", detail: err)
                        }
                        showFilePicker = false
                    },
                    onCancel: { showFilePicker = false },
                    onImagePick: { photos in
                        photos.forEach(handlePickedPhoto)
                    },
                    onVideoPick: omniVideoPick
                )
            }
            .sheet(isPresented: $showToolFilePicker) {
                let request = pendingToolFile
                FileAttachmentPicker(
                    existing: [],
                    onPick: { added, errors in
                        guard let request, accepts(request.scope) else { return }
                        for err in errors {
                            ToastCenter.shared.error("Couldn't read file", detail: err)
                        }
                        let result: String
                        if added.isEmpty {
                            result = errors.isEmpty
                                ? "The user did not choose a readable file."
                                : "File read failed:\n" + errors.joined(separator: "\n")
                        } else {
                            result = FileAttachmentService.renderForPrompt(
                                added,
                                byteBudget: FileAttachmentService.promptByteBudget(
                                    forInputTokens: assistant.currentInputBudget
                                ),
                                relevanceQuery: request.prompt
                            )
                        }
                        let depth = request.depth
                        pendingToolFile = nil
                        showToolFilePicker = false
                        feedToolResultAndFollowUp(name: "file_read", result: result, depth: depth)
                    },
                    onCancel: {
                        guard let request, accepts(request.scope) else { return }
                        let depth = request.depth
                        pendingToolFile = nil
                        showToolFilePicker = false
                        feedToolResultAndFollowUp(
                            name: "file_read",
                            result: "The user cancelled file selection.",
                            depth: depth
                        )
                    }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showPersonaPicker) {
                PersonaPickerView()
            }
            .sheet(isPresented: $showAddSheet) {
                StudioAddSheet(
                    draft: $inputText,
                    thinkingEnabled: thinkingEnabledBinding,
                    webLookupsAllowed: webLookupsBinding,
                    temperature: $nextSendTemperature,
                    topP: $nextSendTopP,
                    topK: $nextSendTopK,
                    repetitionPenalty: $nextSendRepetitionPenalty,
                    samplerDefaults: assistant.effectiveGenerationSettings,
                    snippetCount: SnippetStore.shared.snippets.count,
                    onPhoto: { handOffFromAddSheet { showPhotoPicker = true } },
                    onFile: { handOffFromAddSheet { showFilePicker = true } },
                    onPaste: { handOffFromAddSheet { pasteFromClipboard() } },
                    onSnippets: { handOffFromAddSheet { showSnippetPicker = true } }
                )
            }
            .alert(
                "Download a visual model?",
                isPresented: Binding(get: { visualModelOffer != nil }, set: { if !$0 { visualModelOffer = nil } }),
                presenting: visualModelOffer
            ) { model in
                Button(model.sizeLabel.isEmpty ? "Download" : "Download (\(model.sizeLabel))") { model.start() }
                Button("Not now", role: .cancel) {}
            } message: { model in
                Text("\(assistant.activeDisplayName) reads images through \(model.displayName), which runs on this device. The image stays attached; send it again when the download finishes.")
            }
            .sheet(isPresented: $showSnippetPicker) {
                SnippetPickerView { text in
                    if inputText.isEmpty {
                        inputText = text
                    } else {
                        inputText += (inputText.hasSuffix("\n") ? "" : "\n") + text
                    }
                    inputFocused = true
                }
            }
        }
        .background(T.studio.paper.ignoresSafeArea())
        // Auto-prepare the model when the assistant tab appears.
        //
        // The "Jetsam at 6 GB" concern that drove an earlier lazy-load
        // pattern is now addressed by the cross-tab unload in
        // ContentView.onChange(of: selectedTab) — switching to the lens
        // drops the LLM, so only one model is ever resident.
        //
        // The "Downloading on every launch" complaint was a labelling bug
        // that's already fixed: when the weights are cached, modelConfig
        // routes through `ModelConfiguration(directory:)` which bypasses
        // HubApi entirely (no progress callback), and the load progress
        // pill reads "Preparing X" instead of "Downloading X%".
        //
        // The 250 ms sleep is just to let SwiftUI complete its initial
        // layout pass before MLX starts uploading weights to Metal — a
        // small concession that keeps the assistant tab feeling instant
        // on appear.
        .task(id: isActive) {
            guard isActive else { return }
            // Simulator UI verification must not initialize MLX/Metal. The
            // simulated GPU aborts before SwiftUI can present the chat, which
            // makes ordinary simulator navigation and deterministic layout
            // checks impossible. Physical-device builds still prepare the
            // model normally.
#if targetEnvironment(simulator)
            return
#else
#if DEBUG
            guard !ProcessInfo.processInfo.arguments.contains("-assistantUITestMode") else {
                return
            }
#endif
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, isActive else { return }
            await ensureModelReady()
#endif
        }
        .onChange(of: legal.needsAcceptance) { _, needsAcceptance in
            if !needsAcceptance, isActive {
                Task { await ensureModelReady() }
                consumeSharedText()
                consumeNewChat()
                consumeBridge()
                consumeOpenConversation()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .onDeviceDataWiped)) { _ in
            // Discard, never persist: the store was just emptied on purpose.
            stopGeneration()
            messages = []
            currentConversationID = nil
            conversationContextMemory = nil
            gitHub.restore(nil)
            gitHubUploadFiles = []
            mcp.restore(serverIDs: nil)
            restorePresentation(nil)
        }
        .onChange(of: scenePhase) { _, phase in
            mcp.bridgeStage.setBackgrounded(phase != .active)
            if phase == .background || phase == .inactive {
                if gitHub.isRunning || pendingToolGitHub != nil || mcp.isRunning || pendingToolMCP != nil {
                    stopGeneration()
                } else if phase == .background,
                          webPreparationTask != nil || documentSearchTask != nil
                            || isPreparingImageContext || submissionPreparing {
                    // A lookup still in flight would finish in the background
                    // and then send, loading the model after cleanup unloaded
                    // it. Stopping keeps the prompt as a draft.
                    stopGeneration()
                }
                persistCurrentConversation()
                savePresentation()
                store.flush()
            }
        }
        .onChange(of: gitHub.draft) { _, draft in
            guard draft != nil || currentConversationID != nil else { return }
            if currentConversationID == nil {
                currentConversationID = store.create().id
                UserDefaults.standard.set(currentConversationID!.uuidString, forKey: "chat.lastConversationID")
            }
            if let id = currentConversationID { store.setGitHubWorkspace(draft, for: id) }
            assistant.refreshGGUFSystemPrewarmIfIdle()
        }
        .onChange(of: gitHubConnection.revision) { _, _ in
            if pendingToolGitHub != nil || runningToolName.map(GitHubWorkspaceService.toolNames.contains) == true { stopGeneration() }
            gitHubReview = nil
        }
        .onChange(of: mcp.selectedServerIDs) { _, ids in
            guard !ids.isEmpty || currentConversationID != nil else { return }
            if currentConversationID == nil {
                currentConversationID = store.create().id
                UserDefaults.standard.set(currentConversationID!.uuidString, forKey: "chat.lastConversationID")
            }
            if let id = currentConversationID {
                store.setMCPServerIDs(ids.isEmpty ? nil : Array(ids).sorted(by: { $0.uuidString < $1.uuidString }), for: id)
            }
            assistant.refreshGGUFSystemPrewarmIfIdle()
        }
        .onChange(of: mcpStore.revision) { _, _ in
            if pendingToolMCP != nil || runningToolName?.hasPrefix("mcp_") == true {
                stopGeneration()
            }
        }
        .onChange(of: mcp.activeToolNames) { _, _ in
            assistant.refreshGGUFSystemPrewarmIfIdle()
        }
        // Consume bridge code from camera capture
        .onAppear {
            let gitHubService = gitHub
            let mcpService = mcp
            let assistantService = assistant
            assistantService.ggufSystemPromptAddendumProvider = { [weak gitHubService, weak mcpService, weak assistantService] in
                guard let assistantService else { return "" }
                let compact = assistantService.currentInputBudget <= 2_048
                var sections: [String] = []
                if let gh = gitHubService?.promptAddendum(compact: compact), !gh.isEmpty {
                    sections.append(gh)
                }
                if let mcpText = mcpService?.promptAddendum(compact: compact, usesLFM3Format: false), !mcpText.isEmpty {
                    sections.append(mcpText)
                }
                return sections.joined(separator: "\n\n")
            }
            mcp.samplingHandler = { [weak assistantService] request in
                guard let assistantService else { throw MCPError.cancelled }
                return try await Self.runMCPSampling(request, assistant: assistantService)
            }
            if !restoredInitialPresentation {
                restoredInitialPresentation = true
                if let raw = UserDefaults.standard.string(forKey: "chat.lastConversationID"),
                   let id = UUID(uuidString: raw), let conversation = store.conversations.first(where: { $0.id == id }) {
                    loadConversation(conversation)
                }
            }
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-assistantUITestMode"),
               messages.isEmpty {
                messages = [
                    ChatMessage(
                        role: .assistant,
                        content: """
                        I reviewed the attached file and organized the important details into a clean summary.

                        The document contains several practical steps, a list of services to review, and guidance for keeping records. It also explains which actions need confirmation and which parts can be completed directly on the device.

                        Here are the next steps:

                        1. Review the collected information.
                        2. Choose the service you want to handle first.
                        3. Keep the confirmation message for your records.

                        I can also turn this into a shorter checklist or explain any section in more detail.
                        """,
                        generationTokensPerSecond: 11.2,
                        generationDuration: 31
                    )
                ]
            }
#endif
            consumeBridge()
            consumeSharedText()
            consumeNewChat()
            consumeOpenConversation()
        }
        .onChange(of: bridge.pendingNewChat) { _, _ in consumeNewChat() }
        .onChange(of: bridge.pendingOpenConversationID) { _, _ in consumeOpenConversation() }
        .onChange(of: bridge.pendingCode) { _, _ in consumeBridge() }
        // Text/URL handoff from the share extension. AppBridge sets
        // `pendingSharedText` and flips `requestedTab` to assistant; we pull
        // the payload here and prefill the composer so the user lands directly
        // on the message they're about to send.
        .onChange(of: bridge.pendingSharedText) { _, _ in consumeSharedText() }
        .onChange(of: isActive) { _, active in
            if active, !legal.needsAcceptance {
                consumeSharedText()
                consumeNewChat()
                consumeBridge()
                consumeOpenConversation()
            }
            if !active {
                if gitHub.isRunning || pendingToolGitHub != nil || mcp.isRunning || pendingToolMCP != nil { stopGeneration() }
                dictationResetID = UUID()
                inputFocused = false
                KeyboardDismiss.now()
                savePresentation()
            }
        }
        .onReceive(ODBridge.shared.store.$conversationsPresented.removeDuplicates()) { presented in
            if presented && inputFocused { inputFocused = false }
        }
    }

    // MARK: - In-conversation search

    /// Filters `messages` by `conversationFilter`. When search is off or
    /// the query is empty, returns everything.
    private var filteredMessages: [ChatMessage] {
        // Protocol-only tool calls stay in model history but have no visible
        // assistant prose. Their associated result is shown as the tool chip.
        let visibleMessages = messages.filter {
            !($0.role == .assistant && $0.content.isEmpty && $0.modelContent != nil)
        }
        let q = conversationFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard showConversationSearch, !q.isEmpty else { return visibleMessages }
        return visibleMessages.filter { $0.content.lowercased().contains(q) }
    }

    private var conversationSearchBar: some View {
        HStack(spacing: StudioSpacing.s) {
            Image(systemName: "magnifyingglass")
                .font(.system(.caption))
                .foregroundColor(T.ink3)
            TextField("filter messages…", text: $conversationFilter)
                .font(T.mono(12))
                .foregroundColor(T.ink)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !conversationFilter.isEmpty {
                Button {
                    conversationFilter = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(.footnote))
                        .foregroundColor(T.ink3)
                }
                .buttonStyle(.plain)
            }
            Text("\(filteredMessages.count)/\(messages.count)")
                .font(T.mono(10))
                .foregroundColor(T.ink3)
        }
        .padding(.horizontal, StudioSpacing.m)
        .padding(.vertical, StudioSpacing.s)
        .kClearGlass(in: Rectangle(), fallbackFill: T.surface)
        .overlay(Rectangle().fill(T.rule).frame(height: 1), alignment: .bottom)
    }

    // MARK: - Bridge consumption

    private func consumeBridge() {
        guard isActive, !legal.needsAcceptance else { return }
        guard let pending = bridge.consume() else { return }
        inputText = pending.prefillPrompt
        inputFocused = true
        HapticManager.impact(.medium)
    }

    /// Drains a pending share-extension text/URL payload into the
    /// composer. For URLs we wrap in a brief framing line so the offline
    /// model has clear instructions ("summarise this link") rather than
    /// receiving a bare URL with no context — local LLMs without web
    /// access otherwise tend to either hallucinate page content or
    /// refuse outright. The user can still edit the framing before
    /// hitting send.
    private func consumeSharedText() {
        guard isActive, !legal.needsAcceptance else { return }
        guard let payload = bridge.pendingSharedText else { return }
        bridge.pendingSharedText = nil

        let prefill: String
        switch payload.kind {
        case .text:
            prefill = payload.body
        case .url:
            prefill = "Help me with this link (I can't fetch it for you — just react to the URL itself):\n\n\(payload.body)"
        }

        inputText = payload.appendToDraft && !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? inputText + "\n\n" + prefill : prefill

        // "Ask Token AI" App Intent path: fire the prompt automatically so a
        // Siri/Shortcuts request actually produces an answer. Defer one run
        // loop so the @State write above is committed before sendMessage()
        // reads `inputText`, and give ensureModelReady() a beat to kick in.
        if payload.autoSend {
            inputFocused = false
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard isActive, !legal.needsAcceptance else { return }
                await ensureModelReady()
                guard isActive, !legal.needsAcceptance else { return }
                sendMessage()
            }
        } else {
            inputFocused = true
        }
        HapticManager.impact(.medium)
    }

    /// Drains a pending "New Chat" request set by the App Intent.
    private func consumeNewChat() {
        guard isActive, !legal.needsAcceptance else { return }
        guard bridge.pendingNewChat else { return }
        bridge.pendingNewChat = false
        clearConversation()
        inputText = ""
        inputFocused = true
        HapticManager.impact(.light)
    }

    /// Drains a pending "open this conversation" request from a Spotlight tap.
    private func consumeOpenConversation() {
        guard isActive, !legal.needsAcceptance else { return }
        guard let id = bridge.pendingOpenConversationID else { return }
        bridge.pendingOpenConversationID = nil
        guard let conv = store.conversations.first(where: { $0.id == id }) else { return }
        loadConversation(conv)
        HapticManager.impact(.light)
    }

    // MARK: - Conversation management

    private func clearConversation() {
        completionScrollTask?.cancel()
        stopGeneration()
        persistCurrentConversation()
        savePresentation()
        if let id = currentConversationID {
            store.saveConversation(
                id: id,
                messages: messages,
                contextMemory: conversationContextMemory,
                assistantModelID: assistant.activeSelectionID
            )
        }
        messages = []
        currentConversationID = nil
        conversationContextMemory = nil
        gitHub.restore(nil)
        gitHubUploadFiles = []
        mcp.restore(serverIDs: nil)
        restorePresentation(nil)
        UserDefaults.standard.removeObject(forKey: "chat.lastConversationID")
        restoreDefaultModelForNewConversation()
    }

    /// "Delete conversation" used to call `clearConversation()`, which saves the
    /// chat to history and starts a new one — the confirmed destructive action
    /// removed nothing. Delete the stored conversation, then start fresh.
    private func deleteCurrentConversation() {
        completionScrollTask?.cancel()
        stopGeneration()
        let id = currentConversationID
        messages = []
        currentConversationID = nil
        conversationContextMemory = nil
        gitHub.restore(nil)
        gitHubUploadFiles = []
        mcp.restore(serverIDs: nil)
        restorePresentation(nil)
        UserDefaults.standard.removeObject(forKey: "chat.lastConversationID")
        if let id { store.delete(id: id) }
        restoreDefaultModelForNewConversation()
        HapticManager.impact(.medium)
    }

    private func loadConversation(_ conv: StoredConversation) {
        guard conv.id != currentConversationID else { return }
        stopGeneration()
        cancelDocumentSearch()
        savePresentation()
        completionScrollTask?.cancel()
        followsConversation = true
        if !messages.isEmpty, let id = currentConversationID {
            store.saveConversation(
                id: id,
                messages: messages,
                contextMemory: conversationContextMemory,
                assistantModelID: assistant.activeSelectionID
            )
        }
        messages = conv.messages.map { $0.chatMessage }
        currentConversationID = conv.id
        conversationContextMemory = conv.contextMemory
        gitHub.restore(conv.gitHubWorkspace)
        gitHubUploadFiles = []
        mcp.restore(serverIDs: conv.mcpServerIDs)
        restorePresentation(conv.presentation)
        UserDefaults.standard.set(conv.id.uuidString, forKey: "chat.lastConversationID")
        if let id = conv.assistantModelID, id.hasPrefix("api:") {
            guard id != assistant.activeSelectionID else { return }
            Task { await assistant.selectAPIModel(id, persistAsDefault: false, restoring: true) }
            return
        }
        if conv.assistantModelID == ApplePrivateCloud.modelID,
           ApplePrivateCloud.isSupportedOnCurrentOS {
            guard assistant.activeSelectionID != ApplePrivateCloud.modelID else {
                return
            }
            Task {
                await assistant.selectApplePrivateCloud(persistAsDefault: false)
            }
            return
        }
        let storedModel = conv.assistantModelID.flatMap {
            AssistantModelCatalog.selection(forStoredID: $0)
        }
        let targetModel = storedModel ?? AssistantModelCatalog.currentSelection()
        guard targetModel.id != assistant.activeSelectionID else { return }
        selectWithoutLoading(targetModel)
    }

    /// Reading a chat needs no weights: select its model now and let the next
    /// send load it. A load or download already underway keeps the switch
    /// path, which leaves it running instead of cancelling it.
    private func selectWithoutLoading(_ model: AssistantModel) {
        if case .loading = assistant.state {
            Task { await assistant.switchTo(model, persistAsDefault: false) }
        } else {
            Task { await assistant.adoptSelectionWithoutLoading(model) }
        }
    }

    private var currentDraft: ConversationPresentation {
        ConversationPresentation(
            text: inputText, files: pendingAttachments, images: pendingImageThumbnails,
            imageIDs: draftImageIDs, legacyImage: pendingImageThumbnail,
            legacyImageID: legacyDraftImageID, readingMessageID: readingMessageID,
            followsLatest: followsConversation,
            expandedToolGroupIDs: expandedToolGroupIDs.isEmpty ? nil : expandedToolGroupIDs
        )
    }

    private func captureRequest() -> ChatPresentationRequest {
        if currentConversationID == nil { currentConversationID = store.create().id }
        return ChatPresentationRequest(id: operationID, conversationID: currentConversationID!,
            draftRevision: draftRevision, modelID: assistant.activeSelectionID,
            draft: currentDraft, attachmentIDs: draftAttachmentMetadata.map(\.id))
    }

    private func accepts(_ request: ChatPresentationRequest) -> Bool {
        request.belongsTo(requestID: operationID, conversationID: currentConversationID,
                          modelID: assistant.activeSelectionID)
    }

    private func preserveUnsentSubmission() {
        guard submissionPreparing, let request = acceptedSubmission,
              request.id == operationID, request.conversationID == currentConversationID else { return }
        if inputText.isEmpty { inputText = request.draft.text }
        else if inputText != request.draft.text {
            store.preserveUnsentDraft(id: request.conversationID, draft: request.draft)
        }
    }

    private func restoreUnsentDraft(at index: Int) {
        guard !isGenerating, let id = currentConversationID,
              var recovered = store.takeUnsentDraft(id: id, at: index) else { return }
        if currentDraft.hasDraft { store.preserveUnsentDraft(id: id, draft: currentDraft) }
        recovered.readingMessageID = readingMessageID
        recovered.followsLatest = followsConversation
        recovered.expandedToolGroupIDs = expandedToolGroupIDs.isEmpty ? nil : expandedToolGroupIDs
        restorePresentation(recovered)
        savePresentation()
        inputFocused = true
    }

    private func consumeSubmittedAttachments() {
        guard let request = acceptedSubmission, accepts(request) else { return }
        let ids = Set(request.draft.files.map(\.id))
        pendingAttachments.removeAll { ids.contains($0.id) }
        if pendingImageThumbnails == request.draft.images { pendingImageThumbnails = []; draftImageIDs = [] }
        if pendingImageThumbnail == request.draft.legacyImage { pendingImageThumbnail = nil }
    }

    private func savePresentation() {
        draftSaveTask?.cancel()
        let presentation = currentDraft
        if currentConversationID == nil, presentation.hasDraft {
            currentConversationID = store.create().id
        }
        guard let id = currentConversationID else { return }
        store.savePresentation(id: id, presentation: presentation)
        UserDefaults.standard.set(id.uuidString, forKey: "chat.lastConversationID")
    }

    private func schedulePresentationSave() {
        draftSaveTask?.cancel()
        draftSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            savePresentation()
        }
    }

    private func restorePresentation(_ saved: ConversationPresentation?) {
        draftSaveTask?.cancel()
        dictationResetID = UUID()
        let presentation = saved ?? ConversationPresentation()
        inputText = presentation.text
        pendingAttachments = presentation.files
        restoredDraftImages = presentation.images
        pendingImageThumbnails = presentation.images
        pendingImageThumbnail = presentation.legacyImage
        draftImageIDs = presentation.imageIDs
        legacyDraftImageID = presentation.legacyImageID
        followsConversation = presentation.followsLatest
        expandedToolGroupIDs = presentation.expandedToolGroupIDs ?? []
        readingMessageID = presentation.readingMessageID.map {
            AssistantActivity.transcriptRowID(for: $0, in: filteredMessages)
        }
        if let id = readingMessageID, !presentation.followsLatest {
            Task { @MainActor in
                await Task.yield()
                scrollProxy?.scrollTo(id, anchor: .top)
            }
        }
    }

    /// A new thread always starts from the explicit default. Switching a
    /// model inside another conversation must not leak into future chats.
    private func restoreDefaultModelForNewConversation() {
        if AppSettings.shared.assistantModelID.hasPrefix("api:") {
            let id = AppSettings.shared.assistantModelID
            guard id != assistant.activeSelectionID else { return }
            Task { await assistant.selectAPIModel(id, persistAsDefault: false, restoring: true) }
            return
        }
        if AppSettings.shared.assistantModelID == ApplePrivateCloud.modelID,
           ApplePrivateCloud.isSupportedOnCurrentOS {
            guard assistant.activeSelectionID != ApplePrivateCloud.modelID else {
                return
            }
            Task {
                await assistant.selectApplePrivateCloud(persistAsDefault: false)
            }
            return
        }
        let defaultModel = AssistantModelCatalog.currentSelection()
        guard defaultModel.id != assistant.activeSelectionID else { return }
        selectWithoutLoading(defaultModel)
    }

    private func persistCurrentConversation() {
        guard !messages.filter({ $0.role != .system }).isEmpty else { return }
        let id = currentConversationID ?? UUID()
        let isFirstAssistantTurn =
            currentConversationID == nil ||
            messages.filter { $0.role == .assistant && !$0.content.isEmpty }.count == 1
        currentConversationID = id
        store.saveConversation(
            id: id,
            messages: messages,
            contextMemory: conversationContextMemory,
            assistantModelID: assistant.activeSelectionID
        )

        // Auto-title once after the first complete assistant reply. Runs as
        // a small follow-up generate() with maxTokens=16 — costs ~200ms but
        // makes the conversation picker actually scannable instead of being
        // a list of dates.
        if isFirstAssistantTurn,
           generationFailure == nil,
           !messages.contains(where: \.isStreaming),
           messages.last(where: { $0.role == .assistant })?.wasInterrupted != true,
           let firstUser = messages.first(where: { $0.role == .user })?.content,
           !firstUser.isEmpty {
            Task { await ConversationTitler.titleIfNeeded(
                conversationID: id,
                firstUserMessage: firstUser
            ) }
        }
    }

    // MARK: - Model status bar

    /// Quiet collapsed runtime status. Technical metrics live in the details
    /// sheet so the conversation keeps visual priority.
    private var modelStatusBar: some View {
        Button {
            if assistant.activeExecutionLocation.isCloud {
                showModelPicker = true
                Task { await assistant.refreshApplePrivateCloudStatus() }
                HapticManager.impact(.light)
            } else if cannotRetryModelLoad {
                showModelPicker = true
                HapticManager.impact(.light)
            } else if canLoadSelectedModel {
                // Load the model this bar names, which may be the chat's own.
                Task { await assistant.load(reselectFromSettings: false) }
                HapticManager.impact(.medium)
            } else {
                showRuntimeDetails = true
                HapticManager.impact(.light)
            }
        } label: {
            HStack(spacing: AppSpacing.small) {
                if isModelPreparing {
                    ODBrandMark(height: 9, motion: .live).foregroundStyle(statusColor)
                } else {
                    Image(systemName: modelStatusDescriptor.title == "Ready"
                          ? "checkmark.circle.fill"
                          : modelStatusDescriptor.symbol)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(statusColor)
                        .accessibilityHidden(true)
                }
                Text(
                    modelStatusDescriptor.title == "Ready"
                        ? {
                            switch assistant.activeExecutionLocation {
                            case .externalCloud: return "Ready via API provider"
                            case .applePrivateCloud: return "Ready via Apple Private Cloud"
                            case .localCoreAI:       return "Ready via Apple Core AI"
                            default:                 return "Ready on device"
                            }
                        }()
                        : (isModelPreparing ? modelProgressTitle : modelStatusDescriptor.title)
                )
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(T.ink2)
                if modelStatusDescriptor.title != "Ready" {
                    Text(ODPresentation.modelName(assistant.activeDisplayName, compact: true))
                        .font(.caption)
                        .foregroundStyle(T.ink3)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: AppSpacing.small)
                if canLoadSelectedModel {
                    Label(
                        cannotRetryModelLoad ? "Choose" : "Load",
                        systemImage: cannotRetryModelLoad
                            ? "square.stack.3d.up.fill"
                            : "arrow.down.circle.fill"
                    )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(T.accent)
                        .padding(.horizontal, StudioSpacing.s)
                        .padding(.vertical, StudioSpacing.xs)
                        .background(
                            RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous)
                                .fill(T.accent.opacity(T.isDark ? 0.18 : 0.10))
                        )
                } else {
                    Image(systemName: "info.circle")
                        .foregroundStyle(T.ink3)
                }
            }
            .padding(.horizontal, AppSpacing.large)
            .frame(minHeight: ODLayout.minimumHit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Runtime status: \(modelStatusDescriptor.title)")
        .accessibilityHint(
            canLoadSelectedModel
                ? (cannotRetryModelLoad
                    ? "Shows compatible on-device models"
                    : "Loads the selected on-device model")
                : "Shows on-device model and performance details"
        )
        .accessibilityValue(isModelPreparing ? "In progress" : modelStatusDescriptor.title)
    }

    private var canLoadSelectedModel: Bool {
        guard !assistant.activeExecutionLocation.isCloud else {
            return false
        }
        return switch assistant.state {
        case .unloaded, .failed: true
        default: false
        }
    }

    private var modelProgressTitle: String {
        guard !assistant.activeExecutionLocation.isCloud else { return modelStatusDescriptor.title }
        if case .loading(let detail) = assistant.state, detail.localizedCaseInsensitiveContains("downloading") {
            return "Downloading model"
        }
        return "Preparing model"
    }

    private var isModelPreparing: Bool {
        if assistant.activeExecutionLocation == .externalCloud { return false }
        if assistant.activeExecutionLocation == .applePrivateCloud {
            return assistant.applePrivateCloudGenerationState == .generating
        }
        return switch assistant.state {
        case .loading: true
        default: false
        }
    }

    private var modelLoadFailure: String? {
        if assistant.activeExecutionLocation == .externalCloud {
            if case .failed(let message) = assistant.apiProviderGenerationState { return message }
            return nil
        }
        if assistant.activeExecutionLocation == .applePrivateCloud,
           case .failed(let error) = assistant.applePrivateCloudGenerationState {
            return error.localizedDescription
        }
        guard case .failed(let message) = assistant.state else { return nil }
        return message
    }

    private var hasPermanentModelCapacityFailure: Bool {
        guard let modelLoadFailure else { return false }
        return MemoryAdvisor.isHardCapacityFailure(modelLoadFailure)
    }

    private var isMissingModelFailure: Bool {
        modelLoadFailure?.hasSuffix(CodingAssistantService.missingModelSuffix) == true
    }

    /// Retrying cannot fix these, so the chat points at the model picker.
    private var cannotRetryModelLoad: Bool {
        hasPermanentModelCapacityFailure || isMissingModelFailure
    }

    // Legacy status implementation retained temporarily for source-level
    // compatibility with its helper views; it is no longer rendered.
    @ViewBuilder
    private var legacyModelStatusBar: some View {
        let safety = DeviceSafetyMonitor.shared
        let descriptor = modelStatusDescriptor
        HStack(spacing: StudioSpacing.s) {
            // Tappable model name → Models tab (the unified hub owns
            // assistant-model selection now).
            Button {
                AppBridge.shared.requestTab(.models)
                HapticManager.impact(.light)
            } label: {
                HStack(spacing: StudioSpacing.s) {
                    RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous)
                        .fill(descriptor.color.opacity(T.isDark ? 0.24 : 0.14))
                        .frame(width: 30, height: 30)
                        .overlay {
                            Image(systemName: descriptor.symbol)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(descriptor.color)
                        }
                    VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                        Text(ODPresentation.modelName(assistant.activeDisplayName, compact: true))
                            .font(T.sans(12, .semibold))
                            .foregroundColor(T.ink)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .minimumScaleFactor(0.85)
                        HStack(spacing: StudioSpacing.xs) {
                            Text(descriptor.title)
                                .font(T.mono(9, .semibold))
                                .tracking(0)
                                .foregroundColor(descriptor.color)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            if let badge = descriptor.badge {
                                Text(badge)
                                    .font(T.mono(8, .semibold))
                                    .foregroundColor(descriptor.color)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, StudioSpacing.xs)
                                    .padding(.vertical, StudioSpacing.xs)
                                    .background(
                                        RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous)
                                            .fill(descriptor.color.opacity(T.isDark ? 0.22 : 0.12))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous)
                                            .stroke(descriptor.color.opacity(0.25), lineWidth: 0.5)
                                    )
                            }
                        }
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(.caption2, weight: .semibold))
                        .foregroundColor(T.ink3)
                }
                .padding(.horizontal, StudioSpacing.s)
                .padding(.vertical, StudioSpacing.s)
                // Fill only the space the row offers. Intrinsic fixed sizing
                // let long imported filenames extend beyond the screen and
                // push Retry/status controls off the trailing edge.
                .frame(maxWidth: .infinity, alignment: .leading)
                .kGlassCapsule(tint: descriptor.color.opacity(T.isDark ? 0.10 : 0.05),
                               fallbackFill: T.surface)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            .accessibilityLabel("Change model")

            Spacer(minLength: 2)
            // Web Tool badge — appears when the Web Tool is active or paused.
            WebStatusBadge()
            // Memory chip — shows how many facts are in scope for the active
            // persona. Tap to navigate to the memory editor (Settings sheet).
            memoryChip
            // Network activity dot — red glow when ANY URLSession request is
            // in flight (model download, HF search). Reinforces local-first
            // promise: when the dot is dark, nothing is leaving the device.
            networkActivityDot
            // Thermal / low-power pill — only visible when the device is
            // noticeably warm or in low-power mode. Helps the user understand
            // why responses are shorter or paused.
            if let label = safety.statusLabel {
                let color: Color = {
                    switch safety.statusColor {
                    case "red":    return T.bad
                    case "orange": return T.warn
                    default:       return T.ink2
                    }
                }()
                HStack(spacing: StudioSpacing.xs) {
                    Image(systemName: "thermometer.medium")
                        .font(.system(.caption2))
                    Text(label).font(T.mono(10, .semibold))
                }
                .foregroundColor(color)
                .padding(.horizontal, StudioSpacing.xs).padding(.vertical, StudioSpacing.xs)
                .kGlass(cornerRadius: StudioRadius.spine,
                        tint: color.opacity(0.4),
                        fallbackFill: color.opacity(0.12),
                        fallbackStroke: color.opacity(0.4))
            }
            if case .generating = assistant.state {
                KMono(text: String(format: "%.1f t/s", assistant.tokenRate),
                       size: 11, weight: .semibold, color: T.ink)
            }
            // Token-cap chip — thermal advisor or the compact GGUF profile
            // (128) is holding the reply below the user's setting.
            let configuredMaxTokens = assistant.effectiveGenerationSettings.maxTokens
            let effectiveMax = assistant.effectiveOutputTokenCap
            if effectiveMax < configuredMaxTokens {
                HStack(spacing: StudioSpacing.xs) {
                    Image(systemName: "arrow.down")
                        .font(.system(.caption2, weight: .semibold))
                    Text("\(effectiveMax) tok")
                        .font(T.mono(10, .semibold))
                }
                .foregroundColor(T.warn)
                .padding(.horizontal, StudioSpacing.xs).padding(.vertical, StudioSpacing.xs)
                .background(T.warn.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: StudioRadius.panel))
                .overlay(RoundedRectangle(cornerRadius: StudioRadius.panel).stroke(T.warn.opacity(0.3), lineWidth: 0.5))
                .accessibilityLabel("Reply length capped at \(effectiveMax) tokens")
            }
            if assistant.lastGenerationHitTokenLimit, assistant.state != .generating {
                Button {
                    continueTruncatedReply()
                } label: {
                    HStack(spacing: StudioSpacing.xs) {
                        Image(systemName: "text.append")
                            .font(.system(.caption2, weight: .semibold))
                        Text("cut off")
                            .font(T.mono(10, .semibold))
                    }
                    .foregroundColor(T.warn)
                    .padding(.horizontal, StudioSpacing.xs).padding(.vertical, StudioSpacing.xs)
                    .background(T.warn.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: StudioRadius.panel))
                    .overlay(RoundedRectangle(cornerRadius: StudioRadius.panel).stroke(T.warn.opacity(0.3), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Reply reached the token limit. Continue from here.")
            }
            if case .loading = assistant.state {
                ProgressView().progressViewStyle(.circular).scaleEffect(0.6).tint(T.accent)
            }
            if case .failed = assistant.state {
                Button {
                    Task { await assistant.load() }
                } label: {
                    HStack(spacing: StudioSpacing.xs) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(.caption2))
                        Text("retry")
                            .font(T.mono(10, .semibold))
                    }
                    .foregroundColor(T.warn)
                    .padding(.horizontal, StudioSpacing.s).padding(.vertical, StudioSpacing.xs)
                    .kGlass(cornerRadius: StudioRadius.spine,
                            tint: T.warn.opacity(0.3),
                            fallbackFill: T.warn.opacity(0.12),
                            fallbackStroke: T.warn.opacity(0.3))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, StudioSpacing.m)
        .padding(.vertical, StudioSpacing.s)
        .kClearGlass(in: Rectangle(), fallbackFill: T.bg)
        .overlay(alignment: .bottom) {
            Rectangle().fill(T.rule).frame(height: 0.5)
        }
    }

    // Memory chip — reflects how many facts are in scope for the active persona.
    @ViewBuilder
    private var memoryChip: some View {
        let active = PersonaStore.shared.active
        let count = MemoryStore.shared.countInScope(forPersonaID: active.id)
        if count > 0 {
            Button {
                showSettings = true
                HapticManager.impact(.light)
            } label: {
                HStack(spacing: StudioSpacing.xs) {
                    Image(systemName: "brain.head.profile")
                        .font(.system(.caption2))
                    Text("\(count)")
                        .font(T.mono(10, .semibold))
                }
                .foregroundColor(T.accent)
                .padding(.horizontal, StudioSpacing.xs).padding(.vertical, StudioSpacing.xs)
                .kGlass(cornerRadius: StudioRadius.spine,
                        tint: T.accent.opacity(0.3),
                        fallbackFill: T.accentSoft,
                        fallbackStroke: .clear)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(count) memory facts active")
        }
    }

    // Network activity dot — green when idle, red glow when ≥1 request is in flight.
    @ViewBuilder
    private var networkActivityDot: some View {
        let mon = NetworkActivityMonitor.shared
        RoundedRectangle(cornerRadius: StudioRadius.glyph, style: .continuous)
            .fill(mon.isActive ? T.bad : T.good.opacity(0.65))
            .frame(width: 6, height: 6)
            .shadow(color: mon.isActive ? T.bad.opacity(0.7) : .clear, radius: 3)
            .accessibilityLabel(mon.isActive ? "Network active" : "No network activity")
            .help(mon.topLabel ?? (mon.isActive ? "Network in use" : "Local-only"))
    }

    private var statusGlyph: String {
        if assistant.activeExecutionLocation == .externalCloud {
            return assistant.isGeneratingSelectedTarget ? "◐" : assistant.canGenerateSelectedTarget ? "●" : "○"
        }
        if assistant.activeExecutionLocation == .applePrivateCloud {
            return assistant.applePrivateCloudGenerationState == .generating ? "◐" : "●"
        }
        switch assistant.state {
        case .ready:      return "●"
        case .generating: return "◐"
        case .loading:    return "◐"
        case .failed:     return "✕"
        case .unloaded:   return "○"
        }
    }
    private var statusColor: Color {
        if assistant.activeExecutionLocation == .externalCloud {
            if case .failed = assistant.apiProviderGenerationState { return T.bad }
            return assistant.isGeneratingSelectedTarget ? T.accent : assistant.canGenerateSelectedTarget ? T.good : T.ink3
        }
        if assistant.activeExecutionLocation == .applePrivateCloud {
            if assistant.applePrivateCloudGenerationState == .generating {
                return T.accent
            }
            switch assistant.applePrivateCloudStatus {
            case .ready: return T.good
            case .approachingLimit: return T.warn
            case .limitReached: return T.bad
            default: return T.ink3
            }
        }
        switch assistant.state {
        case .ready:      return T.good
        case .generating: return T.accent
        case .loading:    return T.warn
        case .failed:     return T.bad
        case .unloaded:   return T.ink3
        }
    }

    private var modelStatusDescriptor: (symbol: String, title: String, badge: String?, color: Color) {
        if assistant.activeExecutionLocation == .externalCloud {
            if assistant.isGeneratingSelectedTarget { return ("network", "Generating", "API", T.accent) }
            if case .failed = assistant.apiProviderGenerationState { return ("exclamationmark.circle", "Request failed", "API", T.bad) }
            return assistant.canGenerateSelectedTarget ? ("network", "Ready", "API", T.good)
                : ("network", "Configure API provider", "API", T.ink3)
        }
        if assistant.activeExecutionLocation == .applePrivateCloud {
            if assistant.applePrivateCloudGenerationState == .generating {
                return ("sparkles", "Generating", "cloud", T.accent)
            }
            switch assistant.applePrivateCloudStatus {
            case .ready:
                return ("checkmark.circle.fill", "Ready", "cloud", T.good)
            case .approachingLimit:
                return ("exclamationmark.circle.fill", "Nearing daily limit", "cloud", T.warn)
            case .limitReached:
                return ("hourglass.circle.fill", "Daily limit reached", nil, T.bad)
            case .offline:
                return ("wifi.slash", "Offline", nil, T.bad)
            case .unsupportedOS:
                return ("info.circle.fill", "Requires iOS 27", nil, T.ink3)
            case .unsupportedDevice:
                return ("info.circle.fill", "Device not eligible", nil, T.ink3)
            case .appleIntelligenceUnavailable:
                return ("info.circle.fill", "Apple Intelligence unavailable", nil, T.ink3)
            case .temporarilyUnavailable, .entitlementUnavailable, .unknown:
                return ("exclamationmark.circle.fill", "Cloud unavailable", nil, T.ink3)
            }
        }
        switch assistant.state {
        case .ready:
            return ("checkmark.circle.fill", "Ready", nil, T.good)
        case .generating:
            let rate = assistant.tokenRate > 0 ? String(format: "%.1f t/s", assistant.tokenRate) : nil
            return ("sparkles", "Generating", rate, T.accent)
        case .loading(let raw):
            let stripped = raw
                .replacingOccurrences(of: assistant.activeModel.displayName, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let percent = Self.percentage(in: stripped).map { "\(Int($0 * 100))%" }
            let isDownloading = stripped.lowercased().hasPrefix("downloading")
            let title = titleCaseStatus(
                stripped.replacingOccurrences(
                    of: #"\s+\d+%$"#,
                    with: "",
                    options: .regularExpression
                )
            )
            return (
                isDownloading ? "arrow.down.circle.fill" : "bolt.circle.fill",
                title.isEmpty ? (isDownloading ? "Downloading" : "Preparing") : title,
                percent,
                isDownloading ? T.warn : T.accent
            )
        case .failed:
            return ("exclamationmark.triangle.fill", "Load failed", nil, T.bad)
        case .unloaded:
            return ("circle.dashed", "Not loaded", nil, T.ink3)
        }
    }

    private func titleCaseStatus(_ text: String) -> String {
        let trimmed = text
            .replacingOccurrences(of: "…", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "" }
        return first.uppercased() + trimmed.dropFirst()
    }

    /// Nav row identity. Empty thread: a 6pt state dot + the model name + a
    /// small chevron — not a pill, no background. Once a conversation exists
    /// it becomes a two-line title with the mode summary underneath.
    private var assistantPickerPill: some View {
        let S = T.studio
        return Button {
            showModelPicker = true
            HapticManager.impact(.light)
        } label: {
            Group {
                if let title = currentConversationTitle {
                    VStack(spacing: StudioSpacing.xs) {
                        // The thread's proper name — editorial content, so it
                        // carries the serif like the model name on SYS and the
                        // voice names on VOX. The machine facts under it stay
                        // mono.
                        Text(title)
                            .font(S.serif(15, .semibold))
                            .foregroundStyle(S.ink)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        StudioMonoLabel(text: navModeSummary, size: 11)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: 230)
                } else {
                    HStack(spacing: StudioSpacing.xs) {
                        RoundedRectangle(cornerRadius: StudioRadius.glyph, style: .continuous)
                            .fill(assistant.state == .ready ? S.accent : S.ink4)
                            .frame(width: 6, height: 6)
                        Text(ODPresentation.modelName(assistant.activeDisplayName, compact: true))
                            .font(S.sans(14, .medium))
                            .foregroundStyle(S.ink)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.down")
                            .font(.system(.caption2, weight: .medium))
                            .foregroundStyle(S.ink3)
                    }
                    .frame(maxWidth: 230)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Assistant, \(assistant.activeDisplayName)")
        .accessibilityHint("Shows available assistant models")
    }

    /// Title of the conversation being viewed, if it has been named yet.
    private var currentConversationTitle: String? {
        guard !messages.isEmpty,
              let id = currentConversationID,
              let title = store.conversations.first(where: { $0.id == id })?.title,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return title
    }

    private var currentStoredConversation: StoredConversation? {
        currentConversationID.flatMap { id in store.conversations.first { $0.id == id } }
    }

    private var conversationExecutionLabel: String {
        switch assistant.activeExecutionLocation {
        case .localDownloaded, .localCoreAI, .localSystem: return "On-device"
        case .applePrivateCloud: return "Apple Private Cloud"
        case .externalCloud: return "API provider"
        }
    }

    private func performConversationDetailAction() {
        guard let action = pendingConversationDetailAction else { return }
        pendingConversationDetailAction = nil
        switch action {
        case .model:
            ODBridge.shared.store.requestExclusiveOperation("Changing the active model") { showModelPicker = true }
        case .search: showConversationSearch = true
        case .share: shareCurrentConversation()
        case .delete: showClearConfirm = true
        case .pin: break
        }
    }

    /// "qwen3 · thinks first" — the machine facts under the nav title.
    private var navModeSummary: String {
        var parts = [assistant.activeDisplayName]
        if assistant.activeModel.supportsThinking {
            parts.append(thinkingEnabledBinding.wrappedValue ? "thinks first" : "answers directly")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Bridge status pill
    //
    // Compact secondary pill that sits to the right of the model
    // picker. Communicates one thing: will `/mac …` reach the Mac?
    // Tap = probe. No background polling — the user knows when they
    // care about bridge state (typically right before they type
    // `/mac`), and a heartbeat per appearance is wasted battery on
    // the 99% of sessions that never use the bridge.
    //
    // States map to colors:
    //   .unknown      — neutral, "mac?"
    //   .notPaired    — gray, "no mac" (tap routes to Mac tab via the
    //                   bottom bar — the chat view doesn't own that
    //                   navigation, so we just toast the instruction)
    //   .probing      — accent, "checking…", spinner
    //   .connected    — green, "mac ✓ NNms"
    //   .unreachable  — red,   "mac ✗"

    @ViewBuilder
    private var bridgeStatusPill: some View {
        Button {
            HapticManager.impact(.light)
            probeBridge()
        } label: {
            HStack(spacing: StudioSpacing.xs) {
                bridgePillIcon
                Text(bridgePillLabel)
                    .font(T.mono(9, .semibold))
                    .foregroundColor(bridgePillColor)
                    .lineLimit(1)
            }
            .padding(.horizontal, StudioSpacing.s)
            .padding(.vertical, StudioSpacing.xs)
            .background(
                RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).fill(bridgePillColor.opacity(T.isDark ? 0.18 : 0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).stroke(bridgePillColor.opacity(0.35), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Mac bridge: \(bridgePillLabel). Tap to test connection.")
        .onAppear { refreshBridgeStateFromStore() }
    }

    @ViewBuilder
    private var bridgePillIcon: some View {
        switch bridgePillState {
        case .probing:
            ProgressView()
                .scaleEffect(0.5)
                .frame(width: 10, height: 10)
        case .connected:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(bridgePillColor)
        case .unreachable:
            Image(systemName: "xmark.circle.fill")
                .font(.system(.caption2, weight: .semibold))
                .foregroundColor(bridgePillColor)
        case .notPaired, .unknown:
            RoundedRectangle(cornerRadius: StudioRadius.glyph, style: .continuous)
                .fill(bridgePillColor)
                .frame(width: 6, height: 6)
        }
    }

    /// SF Symbol name for the bridge state when shown inside the overflow
    /// menu (where SwiftUI's `Label(_:systemImage:)` only accepts a
    /// string). Mirrors the colors/icons of `bridgePillIcon` but without
    /// the embedded ProgressView for the .probing case — Menu items
    /// don't render arbitrary views inside their leading icon slot.
    private var bridgePillMenuIcon: String {
        switch bridgePillState {
        case .unknown, .notPaired:  return "desktopcomputer"
        case .probing:              return "arrow.triangle.2.circlepath"
        case .connected:            return "checkmark.circle.fill"
        case .unreachable:          return "xmark.circle.fill"
        }
    }

    private var bridgePillLabel: String {
        switch bridgePillState {
        case .unknown:                 return "mac?"
        case .notPaired:               return "no mac"
        case .probing:                 return "checking…"
        case .connected(let ms):       return "mac ✓ \(ms)ms"
        case .unreachable:             return "mac ✗"
        }
    }

    private var bridgePillColor: Color {
        switch bridgePillState {
        case .unknown:        return T.ink3
        case .notPaired:      return T.ink3
        case .probing:        return T.accent
        case .connected:      return .green
        case .unreachable:    return .red
        }
    }

    /// Cheap synchronous refresh: just check the pairing store. If
    /// there's no paired Mac with a bearer, the pill renders gray
    /// "no mac" without firing a network probe. Real reachability
    /// requires a tap (or a `/mac …` send).
    private func refreshBridgeStateFromStore() {
        let hasPaired = BridgePairingStore.shared.firstAgentClient() != nil
        switch bridgePillState {
        // Don't clobber a fresh probe result — only refresh when we
        // haven't probed yet OR the previous result is stale.
        case .unknown:
            bridgePillState = hasPaired ? .unknown : .notPaired
        case .notPaired:
            if hasPaired { bridgePillState = .unknown }
        case .connected, .unreachable, .probing:
            if !hasPaired { bridgePillState = .notPaired }
        }
    }

    /// Tap handler. Pairing absent → toast a hint instead of probing
    /// the wire (nothing to hit). Pairing present → heartbeat with a
    /// generous timeout and show the round-trip ms on success.
    private func probeBridge() {
        guard BridgePairingStore.shared.firstAgentClient() != nil else {
            bridgePillState = .notPaired
            ToastCenter.shared.info("No paired Mac. Open the Mac tab to pair.")
            return
        }
        bridgePillState = .probing
        Task { @MainActor in
            let start = Date()
            do {
                _ = try await BridgeAgentClient.shared.heartbeat()
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                bridgePillState = .connected(latencyMs: ms)
            } catch {
                bridgePillState = .unreachable(reason: error.localizedDescription)
                ToastCenter.shared.error(
                    "Mac unreachable",
                    detail: error.localizedDescription
                )
            }
        }
    }

    private var statusLabel: String {
        let name = assistant.activeDisplayName.lowercased()
        if assistant.activeExecutionLocation == .externalCloud {
            return "\(name) · \(modelStatusDescriptor.title.lowercased())"
        }
        if assistant.activeExecutionLocation == .applePrivateCloud {
            if assistant.applePrivateCloudGenerationState == .generating {
                return "\(name) · generating…"
            }
            switch assistant.applePrivateCloudStatus {
            case .ready: return "\(name) · ready"
            case .approachingLimit: return "\(name) · nearing daily limit"
            case .limitReached: return "\(name) · daily limit reached"
            case .offline: return "\(name) · offline"
            default: return "\(name) · unavailable"
            }
        }
        switch assistant.state {
        case .ready:             return "\(name) · ready"
        case .generating:        return "\(name) · generating…"
        case .loading(let msg):  return msg.lowercased()
        case .failed:            return "\(name) · load failed — tap to switch"
        case .unloaded:          return "\(name) · not loaded"
        }
    }

    // MARK: - Input bar

    /// The composer card. Attachments, recents, mode readouts and the
    /// generating rule all live inside it; the old keyboard toolbar's actions
    /// moved to the Add sheet.
    private func transcriptRow(_ msg: ChatMessage) -> some View {
                                VStack(spacing: 0) {
                                    MessageBubble(
                                        message: msg,
                                        onAnalyzeImage: { imgData in
                                            analyzeImageWithVLM(imageData: imgData)
                                        },
                                        onContinue: continueAction(for: msg),
                                        onSendFromUser: (assistant.canGenerateSelectedTarget && !isGenerating)
                                            ? { sendCardResponse($0) }
                                            : nil
                                    )
                                        .equatable()
                                        .contextMenu {
                                            Button {
                                                // Cards copy as Markdown so the
                                                // transcript stays lossless.
                                                UIPasteboard.general.string = msg.role == .assistant
                                                    ? AnswerComponents.markdown(msg.content)
                                                    : msg.content
                                                HapticManager.impact(.light)
                                                ToastCenter.shared.info(loc.t("Copied"))
                                            } label: {
                                                Label(loc.t("Copy text"), systemImage: "doc.on.doc")
                                            }
                                            if msg.role == .user {
                                                Button {
                                                    inputText = msg.content
                                                    inputFocused = true
                                                } label: {
                                                    Label(loc.t("Edit & resend"),
                                                          systemImage: "pencil.line")
                                                }
                                            }
                                            if msg.role == .assistant && !msg.isStreaming,
                                               messages.last(where: { $0.role == .assistant })?.id == msg.id {
                                                Button {
                                                    regenerateLastResponse()
                                                    HapticManager.impact(.medium)
                                                } label: {
                                                    Label(loc.t("Regenerate"), systemImage: "arrow.clockwise")
                                                }
                                            }
                                        }
                                    // Keep reply commands together under the latest answer.
                                    // Follow-up prompts live in More, leaving prose uncluttered.
                                    if msg.role == .assistant, !msg.isStreaming,
                                       !msg.content.isEmpty,
                                       messages.last(where: { $0.role == .assistant })?.id == msg.id {
                                        StudioAnswerActionRow(
                                            provenance: answerProvenance,
                                            footnote: answerFootnote(for: msg),
                                            canRegenerate: assistant.canGenerateSelectedTarget,
                                            onCopy: {
                                                UIPasteboard.general.string = AnswerComponents.markdown(msg.content)
                                                ToastCenter.shared.info(loc.t("Copied"))
                                            },
                                            onRegenerate: { regenerateLastResponse() },
                                            onShare: {
                                                sharePayload = AssistantSharePayload(text: AnswerComponents.markdown(msg.content))
                                            },
                                            onSpeak: {
                                                ODBridge.shared.store.requestExclusiveOperation("Reading this reply aloud") {
                                                    VoiceService.shared.speak(AnswerComponents.markdown(msg.content))
                                                }
                                            },
                                            onQuickAction: assistant.canGenerateSelectedTarget
                                                ? { sendQuickAction($0) } : nil
                                        )
                                        .padding(.horizontal, StudioSpacing.l)
                                        .padding(.bottom, StudioSpacing.xs)
                                    }
                                }
    }

    /// Non-nil only for the newest reply, and only while it can be resumed.
    private func continueAction(for msg: ChatMessage) -> (() -> Void)? {
        guard msg.hitTokenLimit == true, !isGenerating, assistant.canGenerateSelectedTarget,
              let index = AssistantActivity.continuationMessageIndex(in: messages),
              messages[index].id == msg.id
        else { return nil }
        return { continueTruncatedReply() }
    }

    /// Chat options. Everyday actions form the compact row at the top;
    /// workspace navigation (history, Device, Image studio) lives in the sidebar.
    private var chatOptionsMenu: some View {
        let persona = PersonaStore.shared.active
        let webMode = WebToolService.shared.settings.mode
        let hasTranscript = messages.contains {
            ($0.role == .user || $0.role == .assistant)
                && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return Menu {
            ControlGroup {
                Button(loc.t("New chat"), systemImage: "square.and.pencil") {
                    clearConversation()
                    HapticManager.impact(.medium)
                }
                Button(loc.t(showConversationSearch ? "Hide search" : "Search"), systemImage: "magnifyingglass") {
                    showConversationSearch.toggle()
                    if !showConversationSearch { conversationFilter = "" }
                    HapticManager.impact(.light)
                }
                Button(loc.t("Share"), systemImage: "square.and.arrow.up") {
                    shareCurrentConversation()
                }
                .disabled(!hasTranscript)
            }
            .controlGroupStyle(.compactMenu)

            Section(loc.t("This chat")) {
                Button(loc.t("Conversation details"), systemImage: "info.circle") {
                    inputFocused = false
                    savePresentation()
                    showConversationDetails = true
                }
                .accessibilityIdentifier("chat.session.open")
                Button {
                    if isGenerating { stopGeneration() }
                    inputFocused = false
                    showGitHub = true
                } label: {
                    Label("GitHub repository", systemImage: "arrow.triangle.branch")
                    Text(gitHubConnection.isEnabled ? gitHub.draft?.selection.label ?? "Choose repository" : "Off")
                }
                Button {
                    if isGenerating { stopGeneration() }
                    inputFocused = false
                    showMCPPicker = true
                } label: {
                    Label("MCP servers", systemImage: "puzzlepiece.extension")
                    Text(mcpStore.isEnabled
                         ? (mcp.selectedServerIDs.isEmpty ? "Choose servers" : "\(mcp.selectedServerIDs.count) selected")
                         : "Off")
                }
                .accessibilityIdentifier("chat.menu.mcp")
                Button {
                    showPersonaPicker = true
                    HapticManager.impact(.light)
                } label: {
                    Label(loc.t("Persona"), systemImage: persona.icon)
                    Text(persona.name)
                }
                Button {
                    showWebSettings = true
                    HapticManager.impact(.light)
                } label: {
                    Label(loc.t("Web access"), systemImage: webMode == .off ? "globe.slash" : "globe")
                    Text(loc.t(webMode == .off ? "Off" : webMode == .askEveryTime ? "Asks before each search" : "Always allowed"))
                }
                Button {
                    ODBridge.shared.store.selectedTab = .voice
                    ODBridge.shared.store.send(.beginVoiceSession)
                    HapticManager.impact(.light)
                } label: {
                    Label(loc.t("Voice conversation"), systemImage: "waveform")
                }
            }

            Section {
                Menu {
                    Button(loc.t(assistant.activeExecutionLocation == .externalCloud ? "API provider details" : "Runtime details"),
                           systemImage: assistant.activeExecutionLocation == .externalCloud ? "network" : "cpu") {
                        if assistant.activeExecutionLocation == .externalCloud && assistant.selectedAPITarget == nil { showModelPicker = true }
                        else { showRuntimeDetails = true }
                    }
                    Button(loc.t("Benchmark model"), systemImage: "speedometer") { showBenchmark = true }
                    // A/B compare — heavier workflow, max-tier only.
                    if !DeviceTierAdvisor.shouldHideHeavyFeatures {
                        Button(loc.t("Compare models"), systemImage: "rectangle.split.2x1") { showCompare = true }
                    }
                    Button(loc.t("Run macro"), systemImage: "arrow.triangle.branch") { showMacros = true }
                    Button(loc.t("Diagnose app errors"), systemImage: "stethoscope") { diagnoseAppErrors() }
                } label: {
                    Label(loc.t("Tools"), systemImage: "wrench.and.screwdriver")
                    Text(loc.t("Benchmark, compare, macros"))
                }
                Button(loc.t("Chat guide"), systemImage: "book.closed") {
                    inputFocused = false
                    ODBridge.shared.store.send(.openUserGuide(topic: "chat"))
                    HapticManager.impact(.light)
                }
                .accessibilityIdentifier("guidance.help.chat")
                Button(loc.t("Settings"), systemImage: "gearshape") {
                    showSettings = true
                    HapticManager.impact(.light)
                }
            }

            if !messages.isEmpty {
                Section {
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label(loc.t("Delete conversation"), systemImage: "trash")
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .foregroundColor(.secondary)
        }
        .menuOrder(.fixed)
        .accessibilityLabel(loc.t("More options"))
    }

    private var inputBar: some View {
        ODComposer(
            text: $inputText, focus: $inputFocused,
            attachments: draftAttachmentMetadata,
            isResponding: isGenerating || isPreparingImageContext || documentSearchID != nil,
            canSend: canSendMessage,
            canStop: true,
            canAdd: !isGenerating && !isPreparingImageContext && documentSearchID == nil,
            canRemove: !isGenerating && !isPreparingImageContext && documentSearchID == nil,
            microphone: AnyView(MicDictationButton(text: $inputText, compact: true, resetID: dictationResetID)),
            notice: composerNotice,
            onVoice: (assistant.canGenerateSelectedTarget || ODBridge.shared.store.voiceSessionActive) ? {
                inputFocused = false
                dictationResetID = UUID()
                let ui = ODBridge.shared.store
                if ui.voiceSessionActive {
                    ui.voiceSessionPresented = true
                } else if ui.capabilities.canStartVoice {
                    ui.selectedTab = .voice
                    ui.send(.beginVoiceSession)
                }
            } : nil,
            thinking: assistant.activeThinkingSwitch ? thinkingEnabledBinding.wrappedValue : nil,
            onThinking: assistant.activeThinkingSwitch ? { thinkingEnabledBinding.wrappedValue = $0 } : nil,
            onAdd: { showAddSheet = true },
            onRemove: removeDraftAttachment,
            onSend: { text, ids in
                // Resolve the immutable metadata snapshot against the host's current files.
                guard text == inputText, ids == draftAttachmentMetadata.map(\.id), canSendMessage else { return }
                sendMessage()
            },
            onStop: stopGeneration
        )
        .onAppear {
            ODBridge.shared.chatAction = { action in
                switch action {
                case .addAttachment: showAddSheet = true
                case .removeAttachment(let id): removeDraftAttachment(id)
                case .stopGeneration: stopGeneration()
                case .sendMessage(let text):
                    guard inputText == text, draftAttachmentMetadata.isEmpty else { return }
                    sendMessage()
                case .sendMessageWithAttachments(let text, let ids):
                    guard text == inputText, ids == draftAttachmentMetadata.map(\.id) else { return }
                    sendMessage()
                default: break
                }
            }
            ODBridge.shared.refresh()
        }
        .onChange(of: inputText, initial: true) { _, value in
            draftRevision &+= 1
            ODBridge.shared.store.composerText = value
            schedulePresentationSave()
        }
        .onChange(of: readingMessageID) { _, _ in schedulePresentationSave() }
        .onChange(of: pendingImageThumbnails, initial: true) { old, new in
            draftRevision &+= 1
            if restoredDraftImages == new {
                restoredDraftImages = nil
                syncComposerMetadata()
                return
            }
            restoredDraftImages = nil
            var used = Set<Int>()
            draftImageIDs = new.map { image in
                if let i = old.indices.first(where: { !used.contains($0) && old[$0] == image }),
                   draftImageIDs.indices.contains(i) {
                    used.insert(i)
                    return draftImageIDs[i]
                }
                return UUID()
            }
            syncComposerMetadata()
        }
        .onChange(of: pendingAttachments) { _, _ in draftRevision &+= 1; syncComposerMetadata() }
        .onChange(of: pendingImageThumbnail) { _, _ in draftRevision &+= 1; syncComposerMetadata() }
        .onChange(of: assistant.activeSelectionID) { _, _ in
            if let request = acceptedSubmission, !accepts(request), isGenerating { stopGeneration() }
        }
        .onChange(of: currentConversationID, initial: true) { _, id in
            ODBridge.shared.store.selectedConversationID = id?.uuidString
        }
        .onChange(of: isGenerating, initial: true) { _, value in
            ODBridge.shared.store.isResponding = value
        }
    }

    private var draftAttachmentNames: [String] {
        draftAttachmentMetadata.map(\.name).filter { !$0.isEmpty }
    }

    private var draftAttachmentMetadata: [ODAttachment] {
        var result = pendingAttachments.map {
            ODAttachment(id: $0.id.uuidString, name: $0.displayName, kind: .file)
        }
        for index in pendingImageThumbnails.indices {
            guard draftImageIDs.indices.contains(index) else { continue }
            result.append(ODAttachment(id: draftImageIDs[index].uuidString,
                                       name: "Image \(index + 1)", kind: .image, previewData: pendingImageThumbnails[index].data))
        }
        if pendingImageThumbnails.isEmpty, pendingImageThumbnail != nil {
            result.append(ODAttachment(id: legacyDraftImageID.uuidString, name: "Image", kind: .image, previewData: pendingImageThumbnail))
        }
        return result
    }

    private func syncComposerMetadata() {
        schedulePresentationSave()
        ODBridge.shared.store.draftAttachments = draftAttachmentMetadata
    }

    private func removeDraftAttachment(_ id: String) {
        guard !isGenerating, !isPreparingImageContext, documentSearchID == nil else { return }
        if let index = pendingAttachments.firstIndex(where: { $0.id.uuidString == id }) {
            pendingAttachments.remove(at: index)
        } else if let index = draftImageIDs.firstIndex(where: { $0.uuidString == id }),
                  pendingImageThumbnails.indices.contains(index) {
            pendingImageThumbnails.remove(at: index)
            pendingImageThumbnail = pendingImageThumbnails.first?.data
        } else if id == legacyDraftImageID.uuidString {
            pendingImageThumbnail = nil
        }
    }

    private var chatModelMenu: some View {
        Button {
            inputFocused = false
            ODBridge.shared.store.requestExclusiveOperation("Changing the active model") {
                showModelPicker = true
            }
        } label: {
            let menuVendor: String? = switch assistant.activeExecutionLocation {
            case .applePrivateCloud, .localSystem:
                "apple"
            case .externalCloud:
                assistant.selectedAPITarget?.provider.kind.rawValue
            case .localDownloaded, .localCoreAI:
                ModelVendor.infer(from: assistant.activeModel.repoID).rawValue
            }
            let menuModelID: String? = switch assistant.activeExecutionLocation {
            case .applePrivateCloud:
                ApplePrivateCloud.modelID
            case .localSystem:
                "apple-system"
            case .externalCloud:
                assistant.selectedAPITarget?.model.id
            case .localDownloaded, .localCoreAI:
                assistant.activeModel.repoID
            }
            ODModelMenuLabel(displayName: assistant.activeModelName,
                             preservesName: assistant.activeExecutionLocation == .externalCloud,
                             conversationTitle: currentConversationTitle,
                             status: isGenerating ? .working : assistant.isModelLoaded ? .ready : .idle,
                             vendor: menuVendor,
                             modelIdentifier: menuModelID)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Choose chat model")
        .accessibilityValue(assistant.activeExecutionLocation == .externalCloud
                            ? assistant.activeModelName : ODPresentation.modelName(assistant.activeModelName))
        .accessibilityIdentifier("chat.modelPicker")
    }

    // MARK: - Slash command popup

    struct SlashAction: Identifiable {
        let command: String
        /// nil for commands that are not card triggers (/mac).
        let kind: String?
        let glyph: String
        let detail: String
        var id: String { command }
    }

    /// Mirrors `cardSlashCommand(in:)` — keep the two lists in sync. `/mac` is
    /// included too so every slash command is discoverable from one place.
    static let slashActionsCatalog: [SlashAction] = [
        .init(command: "/diagram", kind: "diagram", glyph: "arrow.triangle.branch", detail: "Node-and-edge flow diagram"),
        .init(command: "/flowchart", kind: "diagram", glyph: "arrow.triangle.branch", detail: "Flowchart of a process"),
        .init(command: "/mindmap", kind: "diagram", glyph: "brain", detail: "Mindmap branching from a topic"),
        .init(command: "/graph", kind: "chart", glyph: "chart.bar.fill", detail: "Bar or line chart of figures"),
        .init(command: "/chart", kind: "chart", glyph: "chart.line.uptrend.xyaxis", detail: "Chart of figures over labels"),
        .init(command: "/table", kind: "table", glyph: "tablecells", detail: "Table with columns and rows"),
        .init(command: "/timeline", kind: "timeline", glyph: "clock", detail: "Events ordered in time"),
        .init(command: "/checklist", kind: "checklist", glyph: "list.checkmark", detail: "Tickable checklist"),
        .init(command: "/compare", kind: "compare", glyph: "square.split.1x2", detail: "Two-sided comparison"),
        .init(command: "/steps", kind: "steps", glyph: "list.number", detail: "Numbered how-to steps"),
        .init(command: "/mac", kind: nil, glyph: "desktopcomputer", detail: "Run on a paired Mac"),
    ]

    /// Suggested commands while the user is typing a slash prefix: shown from
    /// "/" until the command word is finished (a space means the prompt is
    /// being typed and the popup steps aside).
    private var slashSuggestions: [SlashAction]? {
        guard !isGenerating, inputText.hasPrefix("/"), !inputText.dropFirst().contains(" ") else { return nil }
        let query = inputText.lowercased()
        let actions = query == "/"
            ? Self.slashActionsCatalog
            : Self.slashActionsCatalog.filter { $0.command.hasPrefix(query) }
        return actions.isEmpty ? nil : actions
    }

    private func slashCommandPopup(_ actions: [SlashAction]) -> some View {
        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
            Text("COMMANDS")
                .font(T.sans(11, .semibold))
                .tracking(0.6)
                .foregroundColor(T.ink3)
                .padding(.horizontal, ODLayout.labelGap)
                .padding(.top, StudioSpacing.s)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                        Button {
                            HapticManager.impact(.light)
                            inputText = action.command + " "
                            inputFocused = true
                        } label: {
                            HStack(spacing: StudioSpacing.s) {
                                Image(systemName: action.glyph)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(T.accent)
                                    .frame(width: 20, alignment: .center)
                                Text(verbatim: action.command)
                                    .font(T.mono(13, .medium))
                                    .foregroundColor(T.ink)
                                    .fixedSize(horizontal: true, vertical: false)
                                Text(action.detail)
                                    .font(T.sans(12))
                                    .foregroundColor(T.ink3)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, ODLayout.labelGap)
                            .frame(minHeight: ODLayout.minimumHit)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(StudioPressStyle())
                        .accessibilityLabel("\(action.command), \(action.detail)")
                        if index < actions.count - 1 {
                            Rectangle()
                                .fill(T.rule.opacity(0.6))
                                .frame(height: 0.5)
                                .padding(.leading, ODLayout.labelGap + 28)
                        }
                    }
                }
            }
            .frame(maxHeight: 224)
            .padding(.bottom, StudioSpacing.xs)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            reduceTransparency
                ? AnyShapeStyle(T.studio.surfaceRaised)
                : AnyShapeStyle(.regularMaterial),
            in: RoundedRectangle(cornerRadius: ODLayout.cornerLarge, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ODLayout.cornerLarge, style: .continuous)
                .stroke(T.rule, lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.slashPopup")
    }

    private var composerNotice: AnyView? {
        let slash = slashSuggestions
        let state = composerStateNotice
        let memory = conversationContextMemory
        guard slash != nil || state != nil || memory != nil else { return nil }
        return AnyView(VStack(alignment: .leading, spacing: ODLayout.elementGap) {
            if let slash {
                slashCommandPopup(slash)
            }
            if let state {
                state
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, ODLayout.labelGap)
                    .padding(.vertical, 4)
                    .background(
                        reduceTransparency
                            ? AnyShapeStyle(T.studio.surfaceRaised)
                            : AnyShapeStyle(.regularMaterial),
                        in: RoundedRectangle(cornerRadius: ODLayout.cornerLarge, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ODLayout.cornerLarge, style: .continuous)
                            .stroke(T.rule, lineWidth: 0.5)
                    )
            }
            if let memory {
                ODContextCompactionBanner(message: memory.compactionNotice)
            }
        })
    }

    private var composerStateNotice: AnyView? {
        if isPreparingImageContext {
            return AnyView(Label("Reading image", systemImage: "photo").font(.footnote).foregroundStyle(.secondary).odShimmer())
        }
        if isModelPreparing && !isGenerating {
            return AnyView(Text(modelProgressTitle).font(.footnote).foregroundStyle(.secondary).odShimmer())
        }
        if let warning = DeviceSafetyMonitor.shared.statusLabel {
            return AnyView(Text(warning).font(.footnote).foregroundStyle(T.warn))
        }
        if let generationFailure {
            return AnyView(ChatReplyFailureNotice(detail: generationFailure,
                canRetry: !isGenerating && (assistant.canGenerateSelectedTarget || canLoadSelectedModel),
                onRetry: retryFailedResponse))
        }
        if !isGenerating, let drafts = store.conversations.first(where: { $0.id == currentConversationID })?.unsentDrafts,
           !drafts.isEmpty {
            return AnyView(Menu("Unsent drafts", systemImage: "arrow.uturn.backward") {
                ForEach(Array(drafts.enumerated()), id: \.offset) { index, draft in
                    Button(draft.text.isEmpty ? "Restore attached files" : String(draft.text.prefix(80))) {
                        restoreUnsentDraft(at: index)
                    }
                }
            }.font(.footnote).buttonStyle(.glass).frame(minHeight: ODLayout.minimumHit))
        }
        if !assistant.canGenerateSelectedTarget && !isGenerating && !isModelPreparing {
            return AnyView(HStack(alignment: .center, spacing: ODLayout.labelGap) {
                Text(isMissingModelFailure ? (modelLoadFailure ?? "")
                     : modelLoadFailure != nil ? "The model couldn’t load. Try again or choose another model."
                     : "Choose or load a model to send your message.")
                    .font(.footnote)
                    .foregroundStyle(ODPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(canLoadSelectedModel && !cannotRetryModelLoad
                       ? (modelLoadFailure == nil ? "Load model" : "Retry loading") : "Choose model") {
                    if canLoadSelectedModel && !cannotRetryModelLoad { Task { await assistant.load() } }
                    else { showModelPicker = true }
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .frame(minHeight: ODLayout.minimumHit)
            })
        }
        return nil
    }

    /// Reasoning toggle — honours per-model overrides, publisher defaults
    /// (such as Qwen4's default thinking mode), and the app-wide preference.
    private var thinkingEnabledBinding: Binding<Bool> {
        Binding(
            get: {
                _ = appSettings.assistantThinking
                _ = modelSettingsStore.overrides
                return assistant.effectiveGenerationSettings.thinkingEnabled
            },
            set: { newValue in
                let repoID = assistant.activeModel.repoID
                let supportsThinking = assistant.activeThinkingSwitch
                if var override = modelSettingsStore.settings(for: repoID) {
                    override.thinkingEnabled = newValue
                    modelSettingsStore.save(
                        override, for: repoID, supportsThinking: supportsThinking
                    )
                } else if var publisher = AssistantModelGenerationSettings.publisherDefaults(
                    for: repoID,
                    from: appSettings,
                    supportsThinking: supportsThinking
                ) {
                    publisher.thinkingEnabled = newValue
                    modelSettingsStore.save(
                        publisher, for: repoID, supportsThinking: supportsThinking
                    )
                } else {
                    appSettings.assistantThinking = newValue
                }
                assistant.refreshGGUFSystemPrewarmIfIdle()
            }
        )
    }

    /// "Allow web lookups" — on means the tool asks before every search.
    private var webLookupsBinding: Binding<Bool> {
        Binding(
            get: { WebToolService.shared.settings.mode != .off },
            set: { WebToolService.shared.settings.mode = $0 ? .askEveryTime : .off }
        )
    }

    /// Web-use provenance under the last answer: what left the device and how
    /// much came back. `nil` keeps the provenance line hidden entirely.
    private var answerProvenance: String? {
        let pages = lastWebCitations.count
        guard pages > 0 else { return nil }
        return "searched once · \(pages) page\(pages == 1 ? "" : "s") · nothing stored"
    }

    /// Mono footnote right-aligned in the answer action row: model · time or
    /// model · duration once generation finishes.
    private func answerFootnote(for msg: ChatMessage) -> String {
        let model = msg.generationModelID ?? "Model not recorded"
        if msg.isStreaming {
            if msg.content.isEmpty { return model }
            return "\(model) · writing"
        }
        if let duration = msg.generationDuration, duration > 0 {
            return "\(model) · \(formattedDuration(duration))"
        }
        return msg.timestamp.formatted(date: .omitted, time: .shortened)
    }

    /// Throughput of the reply currently being written, when the runtime has
    /// reported one. `nil` keeps the generating rule's metric slot empty
    /// rather than showing a made-up zero.
    private var liveTokensPerSecond: Double? {
        messages.last(where: { $0.role == .assistant })?.generationTokensPerSecond
    }

    private func shareCurrentConversation() {
        let title = currentConversationID.flatMap { id in
            store.conversations.first(where: { $0.id == id })?.title
        } ?? ""
        let transcript = ConversationShareFormatter.markdown(
            title: title,
            messages: messages
        )
        sharePayload = AssistantSharePayload(text: transcript)
        HapticManager.impact(.light)
    }

    @ViewBuilder
    private var activityCards: some View {
        if documentSearchID != nil {
            AssistantLiveStatusRow(title: "Searching your documents", symbol: "doc.text.magnifyingglass")
        }
        if let last = messages.last(where: { $0.role == .assistant }),
           last.isStreaming,
           pendingToolWeb == nil,
           pendingToolFile == nil,
           pendingToolConfirm == nil,
           runningToolName == nil,
           let name = detectedStreamingToolCalls[last.id]?.name {
            AssistantLiveStatusRow(
                title: AssistantActivity.statusTitle(.preparingTool(name)),
                symbol: AssistantActivity.symbol(forTool: name)
            )
        }
        // Web consent — asked in the thread, not in a sheet, so the question
        // sits where the answer will. Both the model-initiated tool call and
        // the pre-send check use the same card.
        if let req = pendingWebPermission {
            StudioWebPermissionCard(
                query: webPermissionQueryText(req.payload),
                reason: req.reason,
                onAllowOnce: {
                    pendingWebPermission = nil
                    beginWebPreparation(payload: req.payload, originalText: req.originalText)
                },
                onAlwaysAllow: {
                    WebToolService.shared.settings.mode = .alwaysAllow
                    pendingWebPermission = nil
                    beginWebPreparation(payload: req.payload, originalText: req.originalText)
                },
                onDeny: {
                    let text = req.originalText
                    pendingWebPermission = nil
                    // Declined — answer offline instead of dropping the turn.
                    sendOffline(text: text)
                }
            )
            .padding(.horizontal, StudioSpacing.l)
            .padding(.vertical, StudioSpacing.xs)
        }
        if let req = pendingToolWeb {
            StudioWebPermissionCard(
                query: webPermissionQueryText(req.payload),
                onAllowOnce: {
                    pendingToolWeb = nil
                    Task { await runToolWebAndFollowUp(query: req.query, payload: req.payload, depth: req.depth) }
                },
                onAlwaysAllow: {
                    WebToolService.shared.settings.mode = .alwaysAllow
                    pendingToolWeb = nil
                    Task { await runToolWebAndFollowUp(query: req.query, payload: req.payload, depth: req.depth) }
                },
                onDeny: {
                    pendingToolWeb = nil
                    declineToolWebAndFollowUp(depth: req.depth)
                }
            )
            .padding(.horizontal, StudioSpacing.l)
            .padding(.vertical, StudioSpacing.xs)
        }
        if let req = pendingToolFile {
            AssistantFileApprovalCard(
                prompt: req.prompt,
                onChoose: { showToolFilePicker = true },
                onDecline: {
                    let depth = req.depth
                    pendingToolFile = nil
                    feedToolResultAndFollowUp(
                        name: "file_read",
                        result: "The user cancelled file selection.",
                        depth: depth
                    )
                }
            )
        }
        if let req = pendingToolConfirm {
            AssistantApprovalCard(
                toolName: req.call.name,
                reason: req.call.name == "generate_image"
                    ? "The assistant wants to generate an image on this device. That uses the GPU and battery."
                    : "The assistant wants to save this text into your on-device Knowledge Base.",
                detail: toolConfirmDetail(req.call),
                onAllowOnce: {
                    let call = req.call
                    let depth = req.depth
                    pendingToolConfirm = nil
                    Task { await runConfirmedTool(call, depth: depth) }
                },
                onAlwaysAllow: nil,
                onDecline: {
                    let name = req.call.name
                    let depth = req.depth
                    pendingToolConfirm = nil
                    feedToolResultAndFollowUp(
                        name: name,
                        result: "The user declined this \(name) request.",
                        depth: depth
                    )
                }
            )
        }
        if let name = runningToolName, pendingToolWeb == nil, pendingToolFile == nil, pendingToolConfirm == nil {
            AssistantRunningToolCard(name: name).id(name)
        }
        if let status = imageActivityStatus {
            AssistantImageGenerationCard(status: status, detail: imageGen.statusMessage)
        }
        if !lastUsedCitedIndices.isEmpty {
            AssistantCitationCard(
                citations: lastWebCitations,
                citedIndices: lastUsedCitedIndices
            )
        }
    }

    private var imageActivityStatus: AssistantActivity.ImageStatus? {
        switch imageGen.state {
        case .downloading(let p): return .downloading(p)
        case .loading: return .loading
        case .generating(let p): return .generating(p)
        case .failed(let msg): return .failed(msg)
        case .idle, .ready: return nil
        }
    }

    private func webApprovalDetail(_ payload: QueryOrURL) -> String {
        switch payload {
        case .query(let q): return "Query: \(q)"
        case .url(let u): return "URL: \(u.absoluteString)"
        }
    }

    /// Exactly what would leave the device, quoted back to the user.
    private func webPermissionQueryText(_ payload: QueryOrURL) -> String {
        switch payload {
        case .query(let q): return q
        case .url(let u): return u.absoluteString
        }
    }

    private var isGenerating: Bool {
        if submissionPreparing { return true }
        if messages.contains(where: \.isStreaming) { return true }
        if isPreparingImageContext || documentSearchID != nil || pendingWebPermission != nil || webPreparationID != nil { return true }
        if pendingToolWeb != nil || pendingToolFile != nil || pendingToolGitHub != nil || pendingToolMCP != nil
            || runningToolName != nil || gitHub.isRunning || mcp.isRunning
            || mcp.pendingElicitation != nil || mcp.pendingSampling != nil {
            return true
        }
        return assistant.isGeneratingSelectedTarget
    }

    private var canSendMessage: Bool {
        guard !isGenerating, pendingWebPermission == nil, documentSearchID == nil, assistant.canGenerateSelectedTarget else { return false }
        let hasText = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasFile = !pendingAttachments.isEmpty
        let hasSupportedImage = !pendingImageThumbnails.isEmpty || pendingImageThumbnail != nil
        return hasText || hasFile || hasSupportedImage
    }

    private func stopGeneration() {
        preserveUnsentSubmission()
        streamScrollTask?.cancel()
        streamScrollTask = nil
        generationFailure = nil
        operationID = UUID()
        submissionPreparing = false
        webPreparationTask?.cancel()
        webPreparationTask = nil
        webPreparationID = nil
        if inputText.isEmpty, let prompt = webPreparationPrompt { inputText = prompt }
        webPreparationPrompt = nil
        if let request = pendingWebPermission {
            if inputText.isEmpty { inputText = request.originalText }
            pendingWebPermission = nil
        }
        if isPreparingImageContext {
            imageGroundingTask?.cancel()
            imageGroundingTask = nil
            MLXVisionService.shared.cancelCurrentInference()
            FastVLMService.shared.stopGeneration()
            LlamaCppVLMService.shared.cancelCurrentInference()
            isPreparingImageContext = false
            if inputText.isEmpty, let prompt = imageGroundingPrompt { inputText = prompt }
            imageGroundingPrompt = nil
        }
        cancelDocumentSearch()
        userAbortedToolTurn = true
        pendingToolWeb = nil
        pendingToolFile = nil
        pendingToolConfirm = nil
        gitHub.cancel()
        pendingToolGitHub = nil
        gitHubReview = nil
        gitHubManualReviewScope = nil
        mcp.cancelActiveOperations()
        pendingToolMCP = nil
        showToolFilePicker = false
        runningToolName = nil
        if let idx = messages.lastIndex(where: { $0.isStreaming }) {
            AssistantActivity.normalizeCompletedReply(&messages[idx],
                expectsImplicitThinking: assistant.replyStartsInsideThinking)
            AssistantActivity.finishReasoningTiming(&messages[idx])
            messages[idx].wasInterrupted = true
            messages[idx].isStreaming = false
        }
        assistant.stopGeneration()
        HapticManager.impact(.medium)
    }

    private func assistantStreamingMessage() -> ChatMessage {
        ChatMessage(
            role: .assistant,
            content: "",
            isStreaming: true,
            generationModelID: assistant.activeSelectionID,
            generationExecutionLocation: assistant.activeExecutionLocation
        )
    }

    @MainActor
    private func appendAssistantToken(_ token: String, at index: Int, allowsThinking: Bool = true) {
        messages[index].content += token
        AssistantActivity.updateReasoningTiming(&messages[index],
            expectsImplicitThinking: allowsThinking && assistant.replyStartsInsideThinking)
    }

    @MainActor
    private func recordGenerationMetrics(messageID: UUID, tokensPerSecond: Double) {
        guard let idx = messages.firstIndex(where: { $0.id == messageID }) else { return }
        AssistantActivity.normalizeCompletedReply(&messages[idx],
            expectsImplicitThinking: assistant.replyStartsInsideThinking)
        AssistantActivity.finishReasoningTiming(&messages[idx])
        if tokensPerSecond > 0 {
            messages[idx].generationTokensPerSecond = tokensPerSecond
        }
        messages[idx].generationDuration = max(
            0,
            Date().timeIntervalSince(messages[idx].timestamp)
        )
        if assistant.lastGenerationHitTokenLimit {
            messages[idx].hitTokenLimit = true
        }
    }

    /// Closes the Add sheet, then runs the follow-up on the next beat.
    /// Presenting a second sheet while the first is still animating out is
    /// silently dropped by SwiftUI.
    private func handOffFromAddSheet(_ next: @escaping () -> Void) {
        showAddSheet = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: next)
    }

    /// Pastes clipboard text into the composer (Add sheet → Paste clipboard).
    private func pasteFromClipboard() {
        if let text = UIPasteboard.general.string, !text.isEmpty {
            inputText = text
            inputFocused = true
            HapticManager.impact(.light)
        }
    }

    @available(*, deprecated, message: "Moved to KeyboardToolbar")
    private var sendButton: some View {
        let canSend = (!inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (assistant.isVisionChatCapable
                && (!pendingImageThumbnails.isEmpty || pendingImageThumbnail != nil)))
            && assistant.state == .ready

        return Button { sendMessage() } label: {
            Image(systemName: "arrow.up").accessibilityLabel("Send")
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(canSend ? T.onAccentFill : .white)
                .frame(width: 36, height: 36)
                .background(
                    RoundedRectangle(cornerRadius: StudioRadius.glyph, style: .continuous).fill(
                        canSend ? AnyShapeStyle(T.accentStrong) : AnyShapeStyle(T.ink3)
                    )
                )
        }
        .buttonStyle(.plain)
        .disabled(!canSend)
        .animation(.easeInOut(duration: 0.18), value: canSend)
    }

    // MARK: - Web Tool send path

    /// Runs the Web Tool, then sends the augmented user message through the
    /// existing offline path. On any Web Tool failure, falls back to a plain
    /// offline send so the user always gets an answer.
    private func beginWebPreparation(payload: QueryOrURL, originalText: String) {
        let requestID = UUID()
        webPreparationID = requestID
        webPreparationPrompt = originalText
        webPreparationTask = Task {
            await runWithWebTool(payload: payload, originalText: originalText, requestID: requestID)
        }
    }

    private func runWithWebTool(payload: QueryOrURL, originalText: String, requestID: UUID) async {
        let scope = captureRequest()
        let result = await WebToolService.shared.runWebTool(
            for: payload, originalMessage: originalText
        )
        guard !Task.isCancelled, webPreparationID == requestID, accepts(scope) else { return }
        webPreparationID = nil
        webPreparationPrompt = nil
        webPreparationTask = nil
        switch result {
        case .success(let pkg):
            lastWebCitations = pkg.citations
            // Append a one-time system addition + the user message wrapped
            // with the WEB CONTEXT block. The local LLM uses [n] markers we
            // post-process below.
            if messages.isEmpty {
                let persona = PersonaStore.shared.active
                var prompt = persona.systemPrompt
                prompt += "\n\n" + CodingAssistantService.groundingPrompt
                prompt += "\n\n" + CodingAssistantService.responseFormattingPrompt
                let memory = MemoryStore.shared.contextBlock(forPersonaID: persona.id)
                if !memory.isEmpty { prompt += "\n\n" + memory }
                if activeModelToolsEnabled {
                    prompt += ToolRunner.systemPromptAddendum
                } else if AppSettings.shared.toolsEnabled,
                          assistant.activeModel.runtime == .coreAI {
                    prompt += ToolRunner.unavailablePromptAddendum
                }
                prompt += WebToolPromptBuilder.systemAddition()
                messages.append(ChatMessage(role: .system, content: prompt))
            } else {
                // Add a transient system-style note to existing convo so the
                // model knows web context follows.
                messages.append(ChatMessage(
                    role: .system,
                    content: WebToolPromptBuilder.systemAddition()
                ))
            }
            let userPayload = WebToolPromptBuilder.userMessageWithContext(
                originalMessage: originalText, pkg: pkg
            )
            sendAfterPromptBuild(text: userPayload, displayText: originalText,
                                  validCitations: Set(pkg.citations.map(\.index)))
        case .failure(let err):
            ToastCenter.shared.error(
                "Web Tool failed",
                detail: err.localizedDescription + " — answering offline."
            )
            sendOffline(text: originalText)
        }
    }

    /// Same as `sendOffline` but lets us substitute the display vs the prompt
    /// text (we don't want the giant WEB CONTEXT block visible in the chat
    /// bubble — only the model sees it).
    private func sendAfterPromptBuild(text promptText: String,
                                       displayText: String,
                                       validCitations: Set<Int>) {
        guard let submission = acceptedSubmission, accepts(submission) else { return }
        let attachmentBlock = FileAttachmentService.renderForPrompt(
            submission.draft.files,
            byteBudget: FileAttachmentService.promptByteBudget(
                forInputTokens: assistant.currentInputBudget
            ),
            relevanceQuery: displayText
        )
        let resolvedPrompt = attachmentBlock.isEmpty ? promptText : attachmentBlock + "\n" + promptText
        if !submission.draft.files.isEmpty {
            messages.append(ChatMessage(role: .system, content: FileAttachmentService.systemPromptAddendum))
        }
        let pendingImage = submission.draft.legacyImage
        let pendingImages = submission.draft.images
        let imageAttachments: [ChatMessage.ImageAttachment] = {
            var imgs = pendingImages
            if imgs.isEmpty, let pi = pendingImage {
                imgs.insert(ChatMessage.ImageAttachment(data: pi, caption: nil), at: 0)
            }
            return imgs
        }()
        messages.append(ChatMessage(
            role: .user,
            content: displayText,
            modelContent: resolvedPrompt,
            imageThumbnailData: pendingImage,
            imageThumbnails: imageAttachments
        ))
        consumeSubmittedAttachments()
        let assistantMsg = assistantStreamingMessage()
        messages.append(assistantMsg)
        let msgID = assistantMsg.id

        // The visible turn keeps `displayText`; its persisted model-facing
        // content keeps the web excerpts available to later follow-ups.
        let llmMessages = messages.filter { $0.id != msgID }
        streamAssistantReply(
            messages: llmMessages,
            msgID: msgID,
            validCitations: validCitations,
            samplerConfig: buildSamplerConfig(),
            jsonMode: nextSendJSONMode,
            collectLogprobs: nextSendCollectLogprobs
        )
    }

    /// Runs diagnostics through the dedicated safe-analysis route instead of
    /// the selected chat model. This prevents a heavyweight selection such as
    /// Bonsai 27B from being loaded merely to inspect a small diagnostics log.
    private func diagnoseAppErrors() {
        inputFocused = false
        let instructions = "You are analyzing diagnostics from Token AI, an on-device iOS AI app that runs local models (MLX / Core ML). Identify the most likely root cause(s), ranked, and give concrete prioritized fixes or user actions. Be concise and specific. If nothing looks wrong, say the device looks healthy. Do not invent log lines that are not present."
        let displayText = loc.t("Diagnose my app's recent errors and suggest fixes.")
        messages.append(ChatMessage(role: .user, content: displayText))
        let reply = ChatMessage(role: .assistant, content: "", isStreaming: true)
        messages.append(reply)
        let messageID = reply.id

        let responseScope = captureRequest()
        submissionPreparing = false
        SafeOnDeviceAnalysisCoordinator.shared.analyze(
            prompt: Diagnostics.shared.analysisContext(),
            instructions: instructions,
            maxTokens: 700,
            onToken: { token in
                Task { @MainActor in
                    guard self.accepts(responseScope) else { return }
                    if let idx = self.messages.firstIndex(where: { $0.id == messageID }) {
                        self.appendAssistantToken(token, at: idx)
                    }
                }
            },
            onComplete: { routeError in
                Task { @MainActor in
                    guard self.accepts(responseScope) else { return }
                    if let idx = self.messages.firstIndex(where: { $0.id == messageID }) {
                        if self.messages[idx].content.isEmpty, let routeError {
                            self.messages[idx].content = "Analysis unavailable: \(routeError)"
                        }
                        self.messages[idx].isStreaming = false
                        self.recordGenerationMetrics(
                            messageID: messageID,
                            tokensPerSecond: 0
                        )
                    }
                    self.persistCurrentConversation()
                    HapticManager.analysisComplete()
                }
            }
        )
    }

    /// Build a SamplerConfig from the current per-send override state.
    private func buildSamplerConfig() -> SamplerConfig {
        SamplerConfig(
            temperature: nextSendTemperature,
            topP: nextSendTopP,
            topK: nextSendTopK,
            minP: nil,
            repetitionPenalty: nextSendRepetitionPenalty,
            frequencyPenalty: nil,
            presencePenalty: nil,
            seed: nextSendSeed
        )
    }

    /// Builds the bounded context sent to the runtime. Old completed turns are
    /// replaced with persistent memory while `messages` remains the complete
    /// user-visible transcript.
    @MainActor
    private func preparedRuntimeContext(_ source: [ChatMessage]) -> [ChatMessage] {
        let rebuilt = withCurrentSystemPrompt(source)
        let policyAdjustedSource: [ChatMessage]
        if assistant.activeExecutionLocation != .externalCloud && assistant.activeModel.runtime == .coreAI {
            policyAdjustedSource = CoreAIConversationPlanner.applyingCompactPromptPolicy(
                to: rebuilt,
                toolsEnabled: activeModelToolsEnabled
            )
        } else {
            policyAdjustedSource = rebuilt
        }
        let previous = conversationContextMemory
        let prepared = ConversationContextCompactor.prepare(
            messages: policyAdjustedSource,
            existingMemory: previous,
            maxTokens: assistant.currentInputBudget,
            modelDisplayName: assistant.activeDisplayName,
            retainingRecentSource: assistant.usesMiniCPMStreamingText
        )
        conversationContextMemory = prepared.memory
        if prepared.memory != previous, let id = currentConversationID {
            store.setContextMemory(prepared.memory, for: id)
        }
        return prepared.messages
    }

    /// Replaces the conversation's stored system notes with the prompt built
    /// for this reply, so a persona switch, a new day, new memories or newly
    /// attached material take effect on the very next answer.
    private func withCurrentSystemPrompt(_ source: [ChatMessage]) -> [ChatMessage] {
        let dialog = AssistantActivity.collapsingFinishedImageTurns(
            source.filter { $0.role != .system }
        ).map { message in
            guard usesLFM3NativeTools, message.role == .user,
                  let result = AssistantActivity.parseToolResult(message.content) else { return message }
            return ChatMessage(id: message.id, role: .tool,
                content: ToolRunner.resultForModelContext(name: result.name, result: result.result),
                timestamp: message.timestamp)
        }
        let persona = PersonaStore.shared.active
        let coreAI = assistant.activeExecutionLocation != .externalCloud && assistant.activeModel.runtime == .coreAI
        let budget = assistant.currentInputBudget
        let offersTools = activeModelToolsEnabled && !AssistantActivity.userDeclinedToolThisTurn(source)
        let tools: CodingAssistantService.PromptContext.Tools = offersTools
            ? (coreAI || budget <= 2_048 ? .compact : .full)
            : (AppSettings.shared.toolsEnabled && coreAI ? .unavailable : .none)
        var prompt = CodingAssistantService.composeSystemPrompt(.init(
            persona: persona.systemPrompt,
            memory: MemoryStore.shared.contextBlock(forPersonaID: persona.id),
            tools: tools,
            messages: dialog,
            inputBudget: budget
        ))
        if offersTools {
            if usesLFM3NativeTools {
                prompt = prompt.replacingOccurrences(of: ToolRunner.systemPromptAddendum, with: "")
                    .replacingOccurrences(of: ToolRunner.coreAISystemPromptAddendum, with: "")
            }
            var repositoryTools = gitHub.promptAddendum(compact: coreAI || budget <= 2_048)
            if usesLFM3NativeTools {
                repositoryTools = repositoryTools.replacingOccurrences(
                    of: "You may use the existing JSON tool format: {\"name\":\"read_file\",\"args\":{\"path\":\"README.md\"}}.",
                    with: "Call the repository tools listed here in the native format: <tool_call>\n<function=read_file>\n<parameter=path>\nREADME.md\n</parameter>\n</function>\n</tool_call>")
            }
            if !repositoryTools.isEmpty { prompt += "\n\n" + repositoryTools }
            let mcpTools = mcp.promptAddendum(compact: coreAI || budget <= 2_048, usesLFM3Format: usesLFM3NativeTools)
            if !mcpTools.isEmpty { prompt += "\n\n" + mcpTools }
            let uploads = availableGitHubImageAttachments.map(\.name) + gitHubUploadFiles.map(\.displayName)
            if gitHub.isAvailable, !uploads.isEmpty {
                prompt += "\nUser attachments available for upload_attachment: " + uploads.joined(separator: ", ")
            }
            // Liquid's template ends the system turn with the tool definitions.
            if usesLFM3NativeTools {
                prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + LFM3ToolProtocol.systemPrompt
            }
        }
        return [ChatMessage(role: .system, content: prompt)] + dialog
    }

    @MainActor
    private func stopAfterCompleteToolCallIfNeeded(messageID: UUID) {
        guard activeModelToolsEnabled,
              detectedStreamingToolCalls[messageID] == nil,
              let raw = messages.first(where: { $0.id == messageID })?.content,
              // While the prompt-opened reasoning is still running, it is not an answer.
              let call = ToolRunner.extractCall(
                from: assistant.replyStartsInsideThinking && !raw.contains("<think>") ? "<think>" + raw : raw,
                extraToolNames: mcp.activeToolNames
              ) else { return }
        detectedStreamingToolCalls[messageID] = call
        assistant.stopGeneration()
    }

    /// Core AI must honor its curated dialect capability. MLX/GGUF retain the
    /// tolerant text-tool path that existed before Core AI was added.
    private var activeModelToolsEnabled: Bool {
        if assistant.activeExecutionLocation == .externalCloud { return AppSettings.shared.toolsEnabled }
        return ToolRunner.toolsEnabled(
            settingEnabled: AppSettings.shared.toolsEnabled,
            runtime: assistant.activeModel.runtime,
            modelSupportsTools: assistant.activeModel.supportsTools
        )
    }

    private var usesLFM3NativeTools: Bool {
        assistant.activeExecutionLocation != .externalCloud
            && assistant.activeModel.runtime == .llamaCpp
            && LFM3Catalog.isEnabled && LFM3Catalog.isFamily(assistant.activeModel.repoID)
    }

    /// Common streaming path that drops fake citations after the model finishes.
    private func streamAssistantReply(messages llmMessages: [ChatMessage],
                                       msgID: UUID,
                                       validCitations: Set<Int>,
                                       samplerConfig: SamplerConfig? = nil,
                                       jsonMode: Bool = false,
                                       collectLogprobs: Bool = false) {
        // Snapshot the per-send sampler overrides BEFORE we dispatch the
        // generation. We immediately clear the @State so the next message
        // starts from defaults; the snapshot is what gets used by this
        // specific call. If we kept reading from @State inside the
        // closure, a fast double-send could leak the override into the
        // wrong reply.
        let tempOverride = nextSendTemperature
        let topPOverride = nextSendTopP
        let sc = samplerConfig
        let jm = jsonMode
        let cl = collectLogprobs
        nextSendTemperature = nil
        nextSendTopP = nil
        nextSendTopK = nil
        nextSendRepetitionPenalty = nil
        nextSendSeed = nil
        nextSendJSONMode = false
        nextSendCollectLogprobs = false
        let preparedMessages = preparedRuntimeContext(llmMessages)
        let runtimeMessages = assistant.isVisionChatCapable
            ? preparedMessages
            : preparedMessages.map { $0.withoutImagePayloads() }
        let responseScope = captureRequest()
        submissionPreparing = false
        generateChatReply(
            messages: runtimeMessages,
            temperatureOverride: tempOverride,
            topPOverride: topPOverride,
            samplerConfig: sc,
            jsonMode: jm,
            collectLogprobs: cl,
            onToken: { token in
                Task { @MainActor in
                    guard self.accepts(responseScope) else { return }
                    if let idx = self.messages.firstIndex(where: { $0.id == msgID }) {
                        self.appendAssistantToken(token, at: idx)
                    }
                }
            },
            onComplete: { rate in
                Task { @MainActor in
                    guard self.accepts(responseScope) else { return }
                    if let idx = self.messages.firstIndex(where: { $0.id == msgID }) {
                        // Store one reasoning dialect so titles, history and
                        // rendering agree whatever family produced it.
                        var raw = AssistantOutputSanitizer.normalizeReasoningMarkup(self.messages[idx].content)
                        // A prompt-opened block that never closed (token
                        // limit) keeps its opener so reasoning recovery sees it.
                        if self.assistant.replyStartsInsideThinking, !raw.contains("<think>") {
                            raw = "<think>" + raw
                        }
                        self.messages[idx].content = raw
                        self.messages[idx].isStreaming = false
                        self.recordGenerationMetrics(
                            messageID: msgID,
                            tokensPerSecond: rate
                        )
                        if self.recoverUnfinishedReasoningIfNeeded(
                            messageID: msgID,
                            contextMessages: runtimeMessages,
                            validCitations: validCitations
                        ) {
                            return
                        }
                        if self.assistant.lastGenerationHitTokenLimit {
                            // The model exhausted its reply budget mid-answer
                            // (no EOS). Say so — a silently truncated bubble
                            // reads as a complete answer otherwise.
                            ToastCenter.shared.info(
                                "Reply reached the token limit",
                                detail: "The answer may be incomplete — send \"continue\" or raise Response length in assistant settings."
                            )
                        }
                        if !validCitations.isEmpty {
                            let cited = WebToolPromptBuilder.citedIndices(in: raw)
                            self.lastUsedCitedIndices = cited.intersection(validCitations)
                            let cleaned = WebToolPromptBuilder.filterFakeCitations(
                                answer: raw, validIndices: validCitations
                            )
                            self.messages[idx].content = cleaned
                        }
                    }
                    self.persistCurrentConversation()
                    HapticManager.analysisComplete()
                }
            }
        )
    }

    /// Thinking models sometimes exhaust their output budget before they
    /// close `<think>` and start the final answer. Close the block for
    /// rendering, then run one short no-thinking continuation that appends
    /// only the final answer to the same bubble.
    @MainActor
    private func recoverUnfinishedReasoningIfNeeded(
        messageID: UUID,
        contextMessages: [ChatMessage],
        validCitations: Set<Int> = []
    ) -> Bool {
        guard !reasoningRecoveryMessageIDs.contains(messageID),
              let idx = messages.firstIndex(where: { $0.id == messageID }) else {
            return false
        }
        let raw = messages[idx].content
        guard ReasoningCompletionGuard.needsFinalAnswerRecovery(raw) else {
            return false
        }

        reasoningRecoveryMessageIDs.insert(messageID)
        messages[idx].content = ReasoningCompletionGuard.closeForDisplay(raw) + "\n\n"
        messages[idx].isStreaming = true
        ToastCenter.shared.info(
            "Finishing answer",
            detail: "The model used its reply budget while reasoning."
        )

        var recoveryContext = contextMessages
        recoveryContext.append(ChatMessage(role: .assistant, content: raw))
        recoveryContext.append(ChatMessage(role: .user, content: ReasoningCompletionGuard.recoveryPrompt))

        let responseScope = captureRequest()
        submissionPreparing = false
        generateChatReply(
            messages: recoveryContext,
            maxTokensOverride: 768,
            temperatureOverride: 0.2,
            topPOverride: 0.9,
            forceNoThinking: true,
            onToken: { token in
                Task { @MainActor in
                    guard self.accepts(responseScope) else { return }
                    if let idx = self.messages.firstIndex(where: { $0.id == messageID }) {
                        self.appendAssistantToken(token, at: idx)
                    }
                }
            },
            onComplete: { rate in
                Task { @MainActor in
                    guard self.accepts(responseScope) else { return }
                    if let idx = self.messages.firstIndex(where: { $0.id == messageID }) {
                        let raw = self.messages[idx].content
                        if !validCitations.isEmpty {
                            let cited = WebToolPromptBuilder.citedIndices(in: raw)
                            self.lastUsedCitedIndices = cited.intersection(validCitations)
                            self.messages[idx].content = WebToolPromptBuilder.filterFakeCitations(
                                answer: raw,
                                validIndices: validCitations
                            )
                        }
                        self.messages[idx].isStreaming = false
                        self.recordGenerationMetrics(
                            messageID: messageID,
                            tokensPerSecond: rate
                        )
                        if self.assistant.lastGenerationHitTokenLimit {
                            ToastCenter.shared.info(
                                "Reply reached the token limit",
                                detail: "The answer may be incomplete — send \"continue\" or raise Response length in assistant settings."
                            )
                        }
                    }
                    self.persistCurrentConversation()
                    HapticManager.analysisComplete()
                }
            }
        )
        return true
    }

    // MARK: - Send

    private func retryFailedResponse() {
        guard !isGenerating else { return }
        let scope = captureRequest()
        Task { @MainActor in
            await ensureModelReady()
            guard accepts(scope), !isGenerating, assistant.canGenerateSelectedTarget else { return }
            regenerateLastResponse()
        }
    }

    /// Deliver failure separately from answer text. The runtime has already
    /// drained before onComplete; keep all existing successful completion and
    /// tool/reasoning behavior, but never run it for a failed generation.
    private func generateChatReply(
        messages runtimeMessages: [ChatMessage],
        maxTokensOverride: Int? = nil,
        temperatureOverride: Double? = nil,
        topPOverride: Double? = nil,
        samplerConfig: SamplerConfig? = nil,
        jsonMode: Bool = false,
        collectLogprobs: Bool = false,
        forceNoThinking: Bool = false,
        resumeTruncatedReply: Bool = false,
        onToken: @escaping @Sendable (String) -> Void,
        onLogprobToken: (@Sendable (TokenLogprob) -> Void)? = nil,
        onComplete: @escaping @Sendable (Double) -> Void
    ) {
        let scope = captureRequest()
        let replyID = messages.last(where: \.isStreaming)?.id
        assistant.apiConversationID = scope.conversationID
        let failure = ChatGenerationFailure()
        generationFailure = nil
        Diagnostics.shared.breadcrumb("chat request started · request=\(scope.id)", category: "chat-presentation")
        assistant.generate(
            messages: runtimeMessages,
            maxTokensOverride: maxTokensOverride,
            temperatureOverride: temperatureOverride,
            topPOverride: topPOverride,
            samplerConfig: samplerConfig,
            jsonMode: jsonMode,
            collectLogprobs: collectLogprobs,
            forceNoThinking: forceNoThinking,
            resumeTruncatedReply: resumeTruncatedReply,
            onToken: onToken,
            onLogprobToken: onLogprobToken,
            onComplete: { rate in
                let detail = failure.detail
                Task { @MainActor in
                    guard self.accepts(scope) else {
                        Diagnostics.shared.breadcrumb("stale chat completion ignored · request=\(scope.id)", category: "chat-presentation")
                        return
                    }
                    guard let detail else {
                        Diagnostics.shared.breadcrumb("chat request completed · request=\(scope.id)", category: "chat-presentation")
                        onComplete(rate)
                        return
                    }
                    Diagnostics.shared.breadcrumb("chat request failed · request=\(scope.id)", category: "chat-presentation")
                    self.submissionPreparing = false
                    self.generationFailure = detail
                    if let index = self.messages.firstIndex(where: { $0.id == replyID }) {
                        AssistantActivity.finishReasoningTiming(&self.messages[index])
                        self.messages[index].isStreaming = false
                    }
                    self.persistCurrentConversation()
                }
            },
            onError: { failure.record($0) }
        )
    }

    /// Wires up the result of PhotoPickerView: stash a thumbnail for the
    /// next user message (so the bubble shows the actual photo). When the
    /// loaded assistant runtime is vision-capable it receives pixels directly.
    /// Text-only assistants use the selected visual model as a sequential
    /// on-device bridge when Send is tapped, so image-only turns work without
    /// exposing a noisy OCR dump in the composer.
    private func handlePickedPhoto(_ picked: PickedPhoto) {
        DispatchQueue.main.async {
            ToolBridge.shared.lastImage = picked.image
            let jpeg = picked.attachmentData
            // The first image also populates the legacy single-image field.
            if self.pendingImageThumbnail == nil {
                self.pendingImageThumbnail = jpeg
            }
            self.pendingImageThumbnails.append(
                ChatMessage.ImageAttachment(
                    data: jpeg,
                    caption: picked.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            )
            self.inputFocused = true
            HapticManager.impact(.light)
        }
    }

    /// Card slash commands: `/diagram /flowchart /mindmap /graph /chart
    /// /table /timeline /checklist /compare /steps` force a card reply for
    /// the request that follows. A deterministic trigger beats keyword-level
    /// instruction gating for small on-device models that still waver.
    /// Deliberately excludes every other slash command (`/mac` …).
    static func cardSlashCommand(in text: String) -> (command: String, kind: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let token = trimmed.dropFirst().prefix(while: { !$0.isWhitespace && $0 != "/" }).lowercased()
        let kind: String
        switch token {
        case "diagram", "flowchart", "mindmap": kind = "diagram"
        case "graph", "chart", "bar", "line":   kind = "chart"
        case "table":      kind = "table"
        case "timeline":   kind = "timeline"
        case "checklist":  kind = "checklist"
        case "compare":    kind = "compare"
        case "steps":      kind = "steps"
        default: return nil
        }
        return (String(token), kind)
    }

    private func sendMessage() {
        if ODBridge.shared.store.voiceSessionActive {
            ODBridge.shared.store.requestExclusiveOperation("Sending a chat message") { sendMessage() }
            return
        }
        guard canSendMessage else { return }
        operationID = UUID()
        let submission = captureRequest()
        acceptedSubmission = submission
        gitHubUploadFiles = submission.draft.files
        submissionPreparing = true
        userAbortedToolTurn = false
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Image-only sends work for both native multimodal models and text
        // models bridged through the selected on-device visual model.
        let imageOnlySend = trimmed.isEmpty
            && (!pendingImageThumbnails.isEmpty || pendingImageThumbnail != nil)
        let fileOnlySend = trimmed.isEmpty && !pendingAttachments.isEmpty
        guard !trimmed.isEmpty || imageOnlySend || fileOnlySend else { return }
        let text: String
        if imageOnlySend {
            text = "What's in this image? Describe it in detail."
        } else if fileOnlySend {
            text = "Review the attached file."
        } else {
            text = inputText
        }
        if assistant.activeExecutionLocation == .localCoreAI,
           submission.draft.files.reduce(0, { $0 + $1.byteSize })
                > FileAttachmentService.promptByteBudget(forInputTokens: assistant.currentInputBudget) {
            ToastCenter.shared.info(
                "Using a short file excerpt",
                detail: "Core AI has a compact context window. Choose a larger-context model for the full document."
            )
        }
        dictationResetID = UUID()
        if submission.matchesDraft(currentDraft, revision: draftRevision) { inputText = "" }
        inputFocused = false
        KeyboardDismiss.now()
        HapticManager.messageSent()

        let hasPendingImage = !pendingImageThumbnails.isEmpty || pendingImageThumbnail != nil
        if hasPendingImage, !assistant.prepareVisionChatForImageSend() {
            isPreparingImageContext = true
            let willPromote = assistant.canAttemptSharedVisionPromotion
            ToastCenter.shared.info(
                willPromote ? "Preparing vision runtime" : "Analyzing image on device",
                detail: willPromote
                    ? "Enabling direct image understanding on \(assistant.activeDisplayName)."
                    : "Preparing visual understanding for \(assistant.activeDisplayName)."
            )
            imageGroundingPrompt = text
            imageGroundingTask = Task { await sendWithVisualGrounding(displayText: text) }
            return
        }

        // Web Tool decision happens BEFORE we start generation. If the user's
        // settings (off / askEveryTime / alwaysAllow) route to web sources,
        // we either prompt for permission or kick off the fetch immediately.
        let decision = WebToolService.shared.decide(for: text)
        switch decision {
        case .requiresPermission(let reason, let payload):
            pendingWebPermission = .init(reason: reason, payload: payload,
                                          originalText: text)
            return   // user will hit a button in WebPermissionSheet
        case .webRecommended(_, let query):
            beginWebPreparation(payload: .query(query), originalText: text)
            return
        case .directURL(let url):
            beginWebPreparation(payload: .url(url), originalText: text)
            return
        case .noWebNeeded, .blocked:
            break   // fall through to offline path
        }

        sendOffline(text: text, cardCommand: Self.cardSlashCommand(in: text))
    }

    private func cancelDocumentSearch() {
        if documentSearchID != nil { preserveUnsentSubmission() }
        if documentSearchID != nil { submissionPreparing = false }
        documentSearchTask?.cancel()
        documentSearchTask = nil
        documentSearchID = nil
        if let prompt = documentSearchPrompt, inputText.isEmpty { inputText = prompt }
        documentSearchPrompt = nil
    }

    /// Resolve local document context without blocking typing or scrolling.
    /// `cardCommand` is set when the user invoked a card slash command — it
    /// rides as a hard directive on the model-visible turn while the displayed
    /// text stays untouched.
    private func sendOffline(
        text: String,
        visualContext: String? = nil,
        cardCommand: (command: String, kind: String)? = nil
    ) {
        guard let submission = acceptedSubmission, accepts(submission) else { return }
        guard documentSearchID == nil else { return }
        let resolvedCardCommand = cardCommand ?? Self.cardSlashCommand(in: text)
        if visualContext == nil,
           resolvedCardCommand == nil,
           submission.draft.files.isEmpty,
           submission.draft.images.isEmpty,
           submission.draft.legacyImage == nil,
           LocalDateAnswer.isDateOnlyQuestion(text) {
            sendOfflinePrepared(text: text, visualContext: nil, kb: nil, cardCommand: nil)
            return
        }
        let kb = KnowledgeBaseService.shared
        guard kb.isEnabled, kb.totalChunks > 0 else {
            sendOfflinePrepared(text: text, visualContext: visualContext, kb: nil, cardCommand: resolvedCardCommand)
            return
        }
        let requestID = UUID()
        let conversationID = currentConversationID
        let lastMessageID = messages.last?.id
        let selectionID = assistant.activeSelectionID
        documentSearchID = requestID
        documentSearchPrompt = text
        documentSearchTask = Task { @MainActor in
            let context = await kb.contextBlock(for: text)
            guard !Task.isCancelled, documentSearchID == requestID, accepts(submission) else { return }
            guard currentConversationID == conversationID, messages.last?.id == lastMessageID,
                  assistant.activeSelectionID == selectionID, assistant.canGenerateSelectedTarget else {
                cancelDocumentSearch()
                return
            }
            documentSearchID = nil
            documentSearchPrompt = nil
            documentSearchTask = nil
            sendOfflinePrepared(text: text, visualContext: visualContext, kb: context, cardCommand: resolvedCardCommand)
        }
    }

    /// Pure offline send (no web context).
    private func sendOfflinePrepared(
        text: String,
        visualContext: String?,
        kb: (block: String, sources: [ChatMessage.DocumentSource])?,
        cardCommand: (command: String, kind: String)? = nil
    ) {
        guard let submission = acceptedSubmission, accepts(submission) else { return }
        userAbortedToolTurn = false
        let attachments = submission.draft.files
        let attachmentBlock = FileAttachmentService.renderForPrompt(
            attachments,
            byteBudget: FileAttachmentService.promptByteBudget(
                forInputTokens: assistant.currentInputBudget
            ),
            relevanceQuery: text
        )
        // On-device RAG: pull the most relevant excerpts from the Knowledge
        // Base for THIS query (cosine over locally-embedded chunks, nothing
        // leaves the device). nil when the KB is disabled/empty or nothing is
        // relevant — in which case behaviour is unchanged.

        if messages.isEmpty {
            // System prompt = persona + memory facts (scoped to persona) + tool instructions
            let persona = PersonaStore.shared.active
            var prompt = persona.systemPrompt
            prompt += "\n\n" + CodingAssistantService.groundingPrompt
            prompt += "\n\n" + CodingAssistantService.responseFormattingPrompt
            let memory = MemoryStore.shared.contextBlock(forPersonaID: persona.id)
            if !memory.isEmpty { prompt += "\n\n" + memory }
            if activeModelToolsEnabled {
                prompt += ToolRunner.systemPromptAddendum
            } else if AppSettings.shared.toolsEnabled,
                      assistant.activeModel.runtime == .coreAI {
                prompt += ToolRunner.unavailablePromptAddendum
            }
            if !attachments.isEmpty {
                prompt += FileAttachmentService.systemPromptAddendum
            }
            if kb != nil {
                prompt += "\n\nYou have a Knowledge Base of the user's own files. When excerpts are provided in a turn, ground your answer in them and cite the [source]."
            }
            messages.append(ChatMessage(role: .system, content: prompt))
        } else if !attachments.isEmpty {
            // Append a system note before the user turn so the model picks
            // up on the attachment convention even mid-conversation.
            messages.append(ChatMessage(
                role: .system,
                content: FileAttachmentService.systemPromptAddendum
            ))
        }
        if attachments.isEmpty, visualContext == nil, kb == nil,
           submission.draft.images.isEmpty,
           submission.draft.legacyImage == nil,
           let answer = LocalDateAnswer.answer(for: text) {
            messages.append(ChatMessage(role: .user, content: text))
            messages.append(ChatMessage(role: .assistant, content: answer))
            submissionPreparing = false
            persistCurrentConversation()
            HapticManager.analysisComplete()
            return
        }
        // Display message: bare user text. The LLM sees the same chat history
        // but with the attachment block prepended to JUST the latest turn —
        // we build that snapshot below and pass it through `streamAssistantReply`.
        let pendingImage = submission.draft.legacyImage
        let pendingImages = submission.draft.images
        let imageAttachments: [ChatMessage.ImageAttachment] = {
            var imgs = pendingImages
            if imgs.isEmpty, let pi = pendingImage {
                imgs.insert(ChatMessage.ImageAttachment(data: pi, caption: nil), at: 0)
            }
            return imgs
        }()
        messages.append(ChatMessage(
            role: .user,
            content: text,
            imageThumbnailData: pendingImage,
            imageThumbnails: imageAttachments
        ))

        var assistantMsg = assistantStreamingMessage()
        assistantMsg.documentSources = kb?.sources
        messages.append(assistantMsg)
        let msgID = assistantMsg.id

        // Keep grounding on the user turn itself. `content` remains the small
        // bubble text while `modelContent` survives follow-ups and persistence.
        if let lastUserIdx = messages.lastIndex(where: { $0.role == .user }) {
            var prefix = ""
            if let cardCommand {
                // A worked example rides ON the turn: small models copy a
                // pattern placed next to their generation point far more
                // reliably than they follow rules summarized in the system
                // prompt.
                let example: String
                switch cardCommand.kind {
                case "diagram":
                    example = "{\"type\":\"diagram\",\"kind\":\"flow\",\"title\":\"…\",\"nodes\":[{\"id\":\"a\",\"label\":\"First step\"},{\"id\":\"b\",\"label\":\"Second step\"},{\"id\":\"c\",\"label\":\"Decision\",\"shape\":\"decision\"},{\"id\":\"d\",\"label\":\"Done\",\"shape\":\"terminal\"}],\"edges\":[[\"a\",\"b\"],[\"b\",\"c\"],[\"c\",\"d\",\"yes\"]]}"
                case "chart":
                    example = "{\"type\":\"chart\",\"kind\":\"bar\",\"title\":\"…\",\"unit\":\"units\",\"points\":[[\"Step 1\",4],[\"Step 2\",7],[\"Step 3\",5],[\"Step 4\",9]]}"
                case "table":
                    example = "{\"type\":\"table\",\"title\":\"…\",\"columns\":[\"Name\",\"Detail\"],\"rows\":[[\"First\",\"…\"],[\"Second\",\"…\"],[\"Third\",\"…\"]]}"
                case "checklist":
                    example = "{\"type\":\"checklist\",\"title\":\"…\",\"items\":[\"First\",\"Second\",\"Third\"]}"
                case "compare":
                    example = "{\"type\":\"compare\",\"title\":\"…\",\"left\":{\"label\":\"Option A\",\"points\":[\"…\",\"…\"]},\"right\":{\"label\":\"Option B\",\"points\":[\"…\",\"…\"]}}"
                case "timeline":
                    example = "{\"type\":\"timeline\",\"title\":\"…\",\"items\":[[\"When\",\"What\"],[\"When\",\"What\"]]}"
                case "steps":
                    example = "{\"type\":\"steps\",\"title\":\"…\",\"items\":[\"First\",\"Second\",\"Third\"]}"
                default:
                    example = ""
                }
                let exampleLine = example.isEmpty
                    ? ""
                    : " Fill it in for this exact request, with 4-5 items (a diagram: 4-5 nodes connected by edges). The shape, to copy:\n\n```cards\n\(example)\n```\n\n"
                prefix += """
                [CARDS DIRECTIVE] /\(cardCommand.command): the user explicitly requested a \(cardCommand.kind) card. Answer ONLY with a fenced code block tagged cards containing that component's JSON.\(exampleLine)At most one short sentence before the block. Never say you cannot draw and never describe the structure in words instead of writing the block.

                """
            }
            if let kb { prefix += kb.block + "\n\n" }
            if !attachmentBlock.isEmpty { prefix += attachmentBlock + "\n" }
            if let visualContext, !visualContext.isEmpty {
                prefix += """
                [ON-DEVICE IMAGE ANALYSIS]
                \(ImageGroundingSanitizer.answerGuidance)
                \(visualContext)
                [END IMAGE ANALYSIS]

                """
            }
            if !prefix.isEmpty {
                messages[lastUserIdx].modelContent = "\(prefix)\(text)"
            }
        }
        let llmMessages = messages.filter { $0.id != msgID }
        // Files are one-shot — clear after handing them to the model.
        consumeSubmittedAttachments()

        // Coalesce token mutations onto the main actor explicitly. Using
        // Task { @MainActor } (not DispatchQueue.main.async) lets the runtime
        // batch updates with the SwiftUI render loop — fewer redraws, less
        // chance of mutating a stale view struct.
        let tempOverride = nextSendTemperature
        let topPOverride = nextSendTopP
        let samplerCfg = buildSamplerConfig()
        let useJSON = nextSendJSONMode
        let useLogprobs = nextSendCollectLogprobs
        nextSendTemperature = nil
        nextSendTopP = nil
        nextSendTopK = nil
        nextSendRepetitionPenalty = nil
        nextSendSeed = nil
        nextSendJSONMode = false
        nextSendCollectLogprobs = false
        let runtimeMessages = preparedRuntimeContext(llmMessages)

        // Wrap the generate kickoff in a small inline helper so the
        // `/mac` async-augment path can call it with a rewritten
        // message list without duplicating the closure bodies.
        let responseScope = captureRequest()
        let startGenerate: @MainActor ([ChatMessage]) -> Void = { finalMessages in
            guard self.accepts(responseScope) else { return }
            self.submissionPreparing = false
            // Bind the optional logprob hook to a typed local first — a
            // `closure : nil` ternary can't be type-inferred inline inside a
            // multi-closure call. Logprobs aren't available from this MLX
            // build, so the handler is a no-op kept for a future backend.
            let logprobHandler: (@Sendable (TokenLogprob) -> Void)?
            if useLogprobs {
                logprobHandler = { _ in }
            } else {
                logprobHandler = nil
            }
            self.generateChatReply(
                messages: finalMessages,
                temperatureOverride: tempOverride,
                topPOverride: topPOverride,
                samplerConfig: samplerCfg,
                jsonMode: useJSON,
                collectLogprobs: useLogprobs,
                onToken: { token in
                    Task { @MainActor in
                        guard self.accepts(responseScope) else { return }
                        if let idx = self.messages.firstIndex(where: { $0.id == msgID }) {
                            self.appendAssistantToken(token, at: idx)
                            self.stopAfterCompleteToolCallIfNeeded(messageID: msgID)
                        }
                    }
                },
                onLogprobToken: logprobHandler,
                onComplete: { rate in
                    Task { @MainActor in
                        guard self.accepts(responseScope) else { return }
                        if let idx = self.messages.firstIndex(where: { $0.id == msgID }) {
                            if visualContext != nil,
                               self.messages[idx].content
                                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               self.recoverEmptyVisualReplyIfNeeded(
                                messageID: msgID,
                                contextMessages: finalMessages
                               ) {
                                return
                            }
                            self.messages[idx].isStreaming = false
                            self.messages[idx].isJSONMode = useJSON
                            self.recordGenerationMetrics(
                                messageID: msgID,
                                tokensPerSecond: rate
                            )
                        }
                        let streamedCall = self.detectedStreamingToolCalls.removeValue(
                            forKey: msgID
                        )
                        let toolCall = self.activeModelToolsEnabled
                            ? streamedCall ?? self.messages
                                .first(where: { $0.id == msgID })
                                .flatMap({ ToolRunner.extractCall(from: $0.content, extraToolNames: self.mcp.activeToolNames) })
                            : nil
                        if let call = toolCall {
                            // Tool protocol JSON is transport, not an answer.
                            // Remove it from the visible transcript and replace
                            // it with the eventual natural-language synthesis.
                            self.retainReasoningBeforeTool(messageID: msgID)
                            self.persistCurrentConversation()
                            await self.executeToolCallAndFollowUp(call)
                            return
                        }
                        if self.recoverUnfinishedReasoningIfNeeded(
                            messageID: msgID,
                            contextMessages: finalMessages
                        ) {
                            return
                        }
                        self.persistCurrentConversation()
                        HapticManager.analysisComplete()
                    }
                }
            )
        }

        // `/mac` prefix → fetch Mac desktop context async, prepend
        // to the LLM-bound user turn, then generate. The non-`/mac`
        // path stays bit-for-bit identical to before — no async hop,
        // no extra latency. Mac context fetch failure quietly falls
        // through to the un-augmented prompt (just with the `/mac`
        // token stripped) so chat keeps working when the Mac is off.
        if BridgeAgentMode.shared.isMacCommand(text) {
            Task { @MainActor in
                let augmented = await BridgeAgentMode.shared.augmented(
                    messages: runtimeMessages,
                    userText: text
                )
                guard self.accepts(responseScope), !Task.isCancelled else { return }
                startGenerate(augmented)
            }
        } else {
            startGenerate(runtimeMessages)
        }
    }

    private var availableGitHubImageAttachments: [GitHubUserAttachment] {
        guard let message = messages.last(where: { $0.role == .user && AssistantActivity.parseToolResult($0.content) == nil }) else { return [] }
        let images = message.imageThumbnails.isEmpty
            ? message.imageThumbnailData.map { [ChatMessage.ImageAttachment(data: $0)] } ?? []
            : message.imageThumbnails
        return images.enumerated().map { GitHubUserAttachment(name: "image-\($0.offset + 1).jpg", data: $0.element.data) }
    }

    private func runGitHubTool(_ call: ToolCall, depth: Int) async {
        let scope = captureRequest()
        runningToolName = call.name
        var attachments = availableGitHubImageAttachments
        // Read only a file the user attached to this send. Never use a model-supplied
        // URL or a shortened prompt excerpt as an upload's original bytes.
        if call.name == "upload_attachment", let name = call.args["attachment_name"] as? String,
           !attachments.contains(where: { $0.name == name }),
           let file = gitHubUploadFiles.first(where: { $0.displayName == name }) {
            do {
                let data = try await Task.detached(priority: .utility) {
                    let acquired = file.url.startAccessingSecurityScopedResource()
                    defer { if acquired { file.url.stopAccessingSecurityScopedResource() } }
                    let handle = try FileHandle(forReadingFrom: file.url)
                    defer { try? handle.close() }
                    let data = try handle.read(upToCount: GitHubClient.maximumAttachmentBytes + 1) ?? Data()
                    guard data.count <= GitHubClient.maximumAttachmentBytes else { throw GitHubError.tooLarge }
                    return data
                }.value
                attachments.append(GitHubUserAttachment(name: name, data: data))
            } catch {
                guard accepts(scope), !userAbortedToolTurn else { return }
                runningToolName = nil
                feedToolResultAndFollowUp(name: call.name,
                    result: "Error: could not read the selected attachment. Attach it again or use a file under 1 MB.", depth: depth)
                return
            }
        }
        guard accepts(scope), !userAbortedToolTurn, activeModelToolsEnabled else { return }
        let outcome = await gitHub.run(name: call.name, args: call.args, attachments: attachments)
        guard accepts(scope), !Task.isCancelled, !userAbortedToolTurn else { return }
        runningToolName = nil
        switch outcome {
        case .result(let result): feedToolResultAndFollowUp(name: call.name, result: result, depth: depth)
        case .review(let plan):
            pendingToolGitHub = ToolGitHubApproval(planID: plan.id, name: call.name, depth: depth, scope: scope)
            inputFocused = false
            gitHubReview = plan
        }
    }

    private func openGitHubReview() {
        if isGenerating { stopGeneration() }
        inputFocused = false
        let scope = captureRequest()
        Task {
            do {
                let plan = try await gitHub.review()
                guard accepts(scope) else { return }
                gitHubManualReviewScope = scope
                gitHubReview = plan
            }
            catch { ToastCenter.shared.error("Could not open review", detail: GitHubError.safeMessage(error)) }
        }
    }

    private func finishGitHubReview(plan: GitHubReviewPlan, result: String, approved: Bool) {
        if let request = pendingToolGitHub, request.planID == plan.id {
            pendingToolGitHub = nil
            guard accepts(request.scope), !userAbortedToolTurn else { return }
            feedToolResultAndFollowUp(name: request.name, result: result, depth: request.depth)
        } else if approved, let scope = gitHubManualReviewScope, accepts(scope) {
            messages.append(ChatMessage(role: .user, content: ToolRunner.resultBlock(name: "request_user_approval", result: result)))
            persistCurrentConversation()
        }
        gitHubManualReviewScope = nil
    }

    private func runMCPTool(_ call: ToolCall, depth: Int) async {
        let scope = captureRequest()
        guard accepts(scope), !userAbortedToolTurn, activeModelToolsEnabled else { return }
        switch mcp.evaluateToolCall(alias: call.name, args: call.args) {
        case .notMCP:
            feedToolResultAndFollowUp(name: call.name, result: "Error: MCP tool '\(call.name)' is not active.", depth: depth)
        case .invalidArguments(let detail):
            feedToolResultAndFollowUp(name: call.name, result: "Error: invalid tool arguments (\(detail)).", depth: depth)
        case .needsApproval(let request):
            inputFocused = false
            pendingToolMCP = ToolMCPApproval(request: request, depth: depth, scope: scope)
        case .ready(let binding, let args):
            runningToolName = binding.alias
            let result = await mcp.executeTool(binding, arguments: args)
            guard accepts(scope), !Task.isCancelled, !userAbortedToolTurn else { return }
            runningToolName = nil
            feedToolResultAndFollowUp(name: binding.alias, result: result, depth: depth)
        }
    }

    private func finishMCPApproval(_ approval: ToolMCPApproval, allow: Bool, alwaysAllow: Bool) {
        pendingToolMCP = nil
        guard accepts(approval.scope), !userAbortedToolTurn else { return }
        guard allow else {
            feedToolResultAndFollowUp(
                name: approval.request.binding.alias,
                result: "The user declined this MCP tool call. Answer without calling it.",
                depth: approval.depth
            )
            return
        }
        if alwaysAllow {
            mcpStore.setToolAutoApproved(approval.request.binding.tool.name, approved: true, for: approval.request.binding.serverID)
        }
        Task { @MainActor in
            runningToolName = approval.request.binding.alias
            let result = await mcp.executeTool(approval.request.binding, arguments: approval.request.arguments)
            guard accepts(approval.scope), !Task.isCancelled, !userAbortedToolTurn else { return }
            runningToolName = nil
            feedToolResultAndFollowUp(name: approval.request.binding.alias, result: result, depth: approval.depth)
        }
    }

    private func openActiveLinuxVMStage() {
        guard let vmBinding = mcp.activeToolBindings.first(where: {
            MCPCapabilityPack.pack(forToolName: $0.tool.name) == .linuxVM
        }) else { return }
        mcp.openLinuxVMStage(serverID: vmBinding.serverID)
    }

    private func retryApprovedMCPTicket(_ retry: MCPApprovalRetryContext) {
        let scope = captureRequest()
        guard accepts(scope) else { return }
        Task { @MainActor in
            runningToolName = retry.binding.alias
            let result = await mcp.retryToolWithApproval(
                retry.binding,
                arguments: retry.arguments,
                ticketID: retry.ticket.ticketID
            )
            guard accepts(scope), !Task.isCancelled else { return }
            runningToolName = nil
            feedToolResultAndFollowUp(name: retry.binding.alias, result: result, depth: 0)
        }
    }

    private func attachMCPResource(title: String, content: String) {
        let safeTitle = title.isEmpty ? "MCP Resource" : title
        let url = URL(string: "mcp-resource://attached/\(UUID().uuidString)") ?? URL(fileURLWithPath: "/dev/null")
        let attachment = FileAttachmentService.Attachment(
            id: UUID(),
            url: url,
            displayName: safeTitle,
            byteSize: content.utf8.count,
            extractedText: content,
            kind: .text,
            warning: "Untrusted external MCP resource"
        )
        pendingAttachments.append(attachment)
    }

    private final class MCPSamplingAccumulator: @unchecked Sendable {
        private let lock = NSLock()
        private var text = ""
        private var resumed = false
        func append(_ chunk: String) { lock.withLock { text += chunk } }
        func takeTextOnce() -> String? {
            lock.withLock {
                guard !resumed else { return nil }
                resumed = true
                return text
            }
        }
    }

    @MainActor
    private static func runMCPSampling(_ request: MCPSamplingRequest,
                                       assistant: CodingAssistantService) async throws -> MCPSamplingResult {
        guard !assistant.isGeneratingSelectedTarget, assistant.canGenerateSelectedTarget else {
            throw MCPError.capabilityUnavailable("model is busy or unavailable")
        }
        var messages: [ChatMessage] = []
        if let system = request.systemPrompt, !system.isEmpty {
            messages.append(ChatMessage(role: .system, content: system))
        }
        if let tools = request.tools, !tools.isEmpty {
            let names = tools.map(\.name).joined(separator: ", ")
            messages.append(ChatMessage(role: .system, content: "Optional sampling tools: \(names). Output JSON {\"name\":\"tool\",\"args\":{}} to request one."))
        }
        for msg in request.messages {
            let role: ChatMessage.Role = msg.role == "assistant" ? .assistant : .user
            messages.append(ChatMessage(role: role, content: msg.textSummary))
        }
        let modelName = assistant.activeDisplayName
        let accumulator = MCPSamplingAccumulator()
        let allowedTools = Set((request.tools ?? []).map(\.name))
        let replyText: String = try await withCheckedThrowingContinuation { continuation in
            assistant.generate(
                messages: messages,
                maxTokensOverride: max(1, min(2_048, request.maxTokens)),
                temperatureOverride: request.temperature,
                onToken: { token in accumulator.append(token) },
                onComplete: { _ in
                    guard let text = accumulator.takeTextOnce() else { return }
                    continuation.resume(returning: text)
                }
            )
        }
        if !allowedTools.isEmpty,
           let call = AssistantToolCallParser.extractCall(from: replyText, extraToolNames: allowedTools),
           allowedTools.contains(call.name) {
            return MCPSamplingResult(
                role: "assistant",
                contentBlocks: [.toolUse(id: UUID().uuidString, name: call.name, input: MCPJSONValue.object(from: call.args))],
                model: modelName,
                stopReason: "toolUse"
            )
        }
        return MCPSamplingResult(
            role: "assistant",
            contentBlocks: [.text(replyText)],
            model: modelName,
            stopReason: "endTurn"
        )
    }

    /// Runs a tool call, appends the result as a user message, and asks
    /// the assistant for a follow-up synthesis. Keeps the loop bounded to
    /// one tool call per send to avoid runaway chains.
    /// Hard cap on chained tool calls within one user turn — stops a model
    /// that loops on tools from running forever.
    private var maxToolDepth: Int { gitHub.isAvailable || mcp.hasActiveTools ? 25 : 5 }

    private func executeToolCallAndFollowUp(_ call: ToolCall, depth: Int = 0) async {
        guard AssistantActivity.shouldFollowUpAfterTool(aborted: userAbortedToolTurn) else { return }
        if call.name.hasPrefix("mcp_") {
            await runMCPTool(call, depth: depth)
            return
        }
        if GitHubWorkspaceService.toolNames.contains(call.name) {
            await runGitHubTool(call, depth: depth)
            return
        }
        // Web access is consent-gated. When the model asks to search and the
        // user's mode is "ask every time", ToolRunner.runWebSearch would just
        // hard-fail (it can't pop UI from inside the runner). Intercept here
        // and route through the same permission sheet the pre-send path uses,
        // so the model CAN use the web — with the user's explicit OK. Always-
        // allow runs through the same web service here so citations are kept;
        // off returns a clear error without touching the network.
        if call.name == "web_search",
           let q = (call.args["query"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
           !q.isEmpty {
            let payload = webPayload(from: q)
            switch WebToolService.shared.settings.mode {
            case .askEveryTime:
                pendingToolWeb = ToolWebApproval(query: q, payload: payload, depth: depth)
                return   // resumed by the sheet's buttons
            case .alwaysAllow:
                await runToolWebAndFollowUp(query: q, payload: payload, depth: depth)
                return
            case .off:
                lastWebCitations = []
                feedToolResultAndFollowUp(
                    name: "web_search",
                    result: "Error: Web access is turned off in Settings -> Models & AI.",
                    depth: depth
                )
                return
            }
        }
        if call.name == "file_read" {
            let prompt = ((call.args["prompt"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines))
            pendingToolFile = ToolFileRequest(
                prompt: (prompt?.isEmpty == false) ? prompt! : "Pick a file to share with the assistant.",
                depth: depth, scope: captureRequest()
            )
            return
        }
        // Declined, so the rest of the turn answers without tools.
        if call.name == "generate_image",
           let request = messages.last(where: { $0.role == .user && AssistantActivity.parseToolResult($0.content) == nil }),
           !AssistantActivity.asksForImage(request.content) {
            feedToolResultAndFollowUp(
                name: call.name,
                result: "The user declined this generate_image request: they did not ask for an image. Answer their message in text.",
                depth: depth
            )
            return
        }
        if call.name == "index_document" || call.name == "generate_image" {
            pendingToolConfirm = ToolConfirmRequest(call: call, depth: depth)
            return
        }

        await runConfirmedTool(call, depth: depth)
    }

    private func toolConfirmDetail(_ call: ToolCall) -> String {
        switch call.name {
        case "generate_image":
            return (call.args["prompt"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                ?? "Generate an image"
        case "index_document":
            let name = (call.args["name"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let text = (call.args["text"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let preview = text.count > 240 ? String(text.prefix(240)) + "…" : text
            if let name, !name.isEmpty {
                return "\(name)\n\n\(preview)"
            }
            return preview
        default:
            return call.name
        }
    }

    private func runConfirmedTool(_ call: ToolCall, depth: Int) async {
        let scope = captureRequest()
        runningToolName = call.name
        ToastCenter.shared.info("Running tool: \(call.name)")
        let result = await ToolRunner.run(call)
        guard accepts(scope), !Task.isCancelled else { return }
        runningToolName = nil
        if call.name == "web_search" {
            lastWebCitations = []
        }
        // generate_image is fire-and-forget — the diffusion result lands on
        // ImageGenerationService asynchronously. Start a bounded waiter that
        // drops the finished image into the chat inline and stands in for the
        // follow-up reply, which feedToolResultAndFollowUp skips here.
        if call.name == "generate_image", result.hasPrefix("Started generating") {
            appendGeneratedImageWhenReady(prompt: (call.args["prompt"] as? String) ?? "")
        }
        feedToolResultAndFollowUp(name: call.name, result: result, depth: depth)
    }

    /// Polls `ImageGenerationService` (bounded) for the image produced by a
    /// `generate_image` tool call and appends it to the conversation as an
    /// assistant image message, so the result is visible inline rather than
    /// only in the Image tab. The image lands in the conversation that asked for it, however long the
    /// image model takes to load. A 3-minute cap and the reply's request scope
    /// used to drop it: SDXL Turbo can take longer, and a new message or chat
    /// changes the scope.
    /// The captioned message closes the tool turn: with an empty one the model
    /// read the `generate_image` call as unanswered and repeated it on the next
    /// request. The diffusion run evicted the chat model, so it is reloaded.
    private func appendGeneratedImageWhenReady(prompt: String) {
        let service = ImageGenerationService.shared
        guard let conversationID = currentConversationID else { return }
        let baseline = service.resultURL
        Task { @MainActor in
            // Generation ends in a result, a failure or a cancellation.
            while service.isWorking {
                try? await Task.sleep(nanoseconds: 400_000_000)   // 0.4s
            }
            var data: Data?
            if service.resultURL != baseline, let image = service.image {
                data = AssistantImageEncoder.jpeg(image)
            }
            let closing: String
            if data != nil {
                closing = "Here's the image of \"\(prompt)\"."
            } else if case .failed(let reason) = service.state {
                closing = "Image generation failed: \(reason)"
            } else {
                closing = "Image generation didn't finish."
            }
            let message = ChatMessage(role: .assistant, content: closing, imageThumbnailData: data)
            if conversationID == self.currentConversationID {
                self.messages.append(message)
                self.persistCurrentConversation()
            } else {
                self.store.update(id: conversationID, messages: self.store.messages(for: conversationID) + [message])
            }
            if self.canLoadSelectedModel { await self.assistant.load() }
        }
    }

    /// Runs a consented web_search (bypassing the runner's mode gate, since
    /// the user just approved it in the sheet) and continues the follow-up.
    private func runToolWebAndFollowUp(query: String, payload: QueryOrURL, depth: Int) async {
        let scope = captureRequest()
        guard AssistantActivity.shouldFollowUpAfterTool(aborted: userAbortedToolTurn) else {
            runningToolName = nil
            return
        }
        runningToolName = "web_search"
        ToastCenter.shared.info("Running tool: web_search")
        let result = await WebToolService.shared.runWebTool(
            for: payload, originalMessage: query
        )
        guard accepts(scope), !Task.isCancelled else { return }
        runningToolName = nil
        let block: String
        switch result {
        case .success(let pkg):
            lastWebCitations = pkg.citations
            block = pkg.renderedBlock.isEmpty
                ? "Web search returned no usable content."
                : pkg.renderedBlock
        case .failure(let err):
            lastWebCitations = []
            block = "Web search failed: \(err.localizedDescription)"
        }
        // Carry the captured depth so a model looping via the consent path
        // still hits the maxToolDepth cap instead of restarting the counter.
        feedToolResultAndFollowUp(name: "web_search", result: block, depth: depth)
    }

    /// User declined the web_search consent — feed an offline-only result so
    /// the model still produces an answer instead of stalling on the tool block.
    private func declineToolWebAndFollowUp(depth: Int) {
        lastWebCitations = []
        feedToolResultAndFollowUp(
            name: "web_search",
            result: "The user declined web access for this request. Answer using your existing knowledge and note any uncertainty.",
            depth: depth
        )
    }

    /// A cross-model image handoff gets one bounded retry when the text model
    /// immediately emits EOS. This is intentionally limited to visually
    /// grounded turns and to one retry per message so a broken model can never
    /// enter a generation loop or leave a permanent empty bubble.
    @MainActor
    private func recoverEmptyVisualReplyIfNeeded(
        messageID: UUID,
        contextMessages: [ChatMessage]
    ) -> Bool {
        guard !emptyVisualRecoveryMessageIDs.contains(messageID),
              let idx = messages.firstIndex(where: { $0.id == messageID })
        else { return false }

        emptyVisualRecoveryMessageIDs.insert(messageID)
        messages[idx].isStreaming = true
        Diagnostics.shared.notice(
            "empty visual handoff response · retrying without thinking",
            category: "assistant"
        )

        var recoveryContext = contextMessages
        recoveryContext.append(ChatMessage(
            role: .user,
            content: """
            Answer the latest image question now using the on-device image analysis already provided. Give a direct, useful answer. Do not return an empty response.
            """
        ))

        let responseScope = captureRequest()
        submissionPreparing = false
        generateChatReply(
            messages: recoveryContext,
            maxTokensOverride: 768,
            temperatureOverride: 0.2,
            topPOverride: 0.9,
            forceNoThinking: true,
            onToken: { token in
                Task { @MainActor in
                    guard self.accepts(responseScope) else { return }
                    if let idx = self.messages.firstIndex(where: { $0.id == messageID }) {
                        self.appendAssistantToken(token, at: idx)
                    }
                }
            },
            onComplete: { rate in
                Task { @MainActor in
                    guard self.accepts(responseScope) else { return }
                    if let idx = self.messages.firstIndex(where: { $0.id == messageID }) {
                        if self.messages[idx].content
                            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            self.messages[idx].content = """
                            I analyzed the image, but this text model did not produce an answer. Please tap Regenerate or try a different assistant model.
                            """
                        }
                        self.messages[idx].isStreaming = false
                        self.recordGenerationMetrics(
                            messageID: messageID,
                            tokensPerSecond: rate
                        )
                    }
                    self.persistCurrentConversation()
                    HapticManager.analysisComplete()
                }
            }
        )
        return true
    }

    /// Appends a `tool_result` block as a user turn and asks the model for the
    /// natural-language follow-up. Shared by every tool path.
    private func feedToolResultAndFollowUp(name: String, result: String, depth: Int = 0) {
        runningToolName = nil
        let resultBlock = ToolRunner.resultBlock(name: name, result: result)
        let resultMessage = ChatMessage(role: .user, content: resultBlock)
        messages.append(resultMessage)
        guard AssistantActivity.shouldFollowUpAfterTool(
            aborted: userAbortedToolTurn, name: name, result: result
        ) else {
            submissionPreparing = false
            persistCurrentConversation()
            return
        }

        let followUpMsg = assistantStreamingMessage()
        messages.append(followUpMsg)
        let followID = followUpMsg.id
        let validCitations: Set<Int> = name == "web_search"
            ? Set(lastWebCitations.map(\.index))
            : []
        let followUpContext = preparedRuntimeContext(toolFollowUpContext(
            name: name,
            result: result,
            resultMessageID: resultMessage.id,
            followID: followID
        ))

        let responseScope = captureRequest()
        submissionPreparing = false
        generateChatReply(
            messages: followUpContext,
            onToken: { token in
                Task { @MainActor in
                    guard self.accepts(responseScope) else { return }
                    if let idx = self.messages.firstIndex(where: { $0.id == followID }) {
                        self.appendAssistantToken(token, at: idx)
                        self.stopAfterCompleteToolCallIfNeeded(messageID: followID)
                    }
                }
            },
            onComplete: { rate in
                Task { @MainActor in
                    guard self.accepts(responseScope) else { return }
                    if let idx = self.messages.firstIndex(where: { $0.id == followID }) {
                        self.messages[idx].isStreaming = false
                        self.recordGenerationMetrics(
                            messageID: followID,
                            tokensPerSecond: rate
                        )
                    }
                    let streamedCall = self.detectedStreamingToolCalls.removeValue(
                        forKey: followID
                    )
                    let nextCall = self.activeModelToolsEnabled && depth + 1 < self.maxToolDepth
                        && !AssistantActivity.userDeclinedToolThisTurn(self.messages)
                        ? streamedCall ?? self.messages
                            .first(where: { $0.id == followID })
                            .flatMap({ ToolRunner.extractCall(from: $0.content, extraToolNames: self.mcp.activeToolNames) })
                        : nil
                    if let next = nextCall {
                        self.retainReasoningBeforeTool(messageID: followID)
                        self.persistCurrentConversation()
                        await self.executeToolCallAndFollowUp(next, depth: depth + 1)
                        return
                    }
                    if self.recoverUnfinishedReasoningIfNeeded(
                        messageID: followID,
                        contextMessages: followUpContext,
                        validCitations: validCitations
                    ) {
                        return
                    }
                    if let idx = self.messages.firstIndex(where: { $0.id == followID }),
                       !validCitations.isEmpty {
                        let raw = self.messages[idx].content
                        let cited = WebToolPromptBuilder.citedIndices(in: raw)
                        self.lastUsedCitedIndices = cited.intersection(validCitations)
                        self.messages[idx].content = WebToolPromptBuilder.filterFakeCitations(
                            answer: raw,
                            validIndices: validCitations
                        )
                    }
                    // Multi-step agent loop: if the model asked for ANOTHER
                    // tool in its follow-up, run it too — up to maxToolDepth —
                    // so it can chain (e.g. knowledge_base → web_search →
                    // answer) instead of being limited to a single tool call.
                    self.persistCurrentConversation()
                }
            }
        )
    }

    /// Keep the same persisted row when a reply becomes a tool call. Protocol
    /// JSON remains model context; the user's disclosure retains the thoughts.
    private func retainReasoningBeforeTool(messageID: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        // LFM3 may answer before its call; that text stays visible.
        let preamble = usesLFM3NativeTools ? LFM3ToolProtocol.preamble(of: messages[index].content) : ""
        if !AssistantActivity.retainReasoningForTool(&messages[index]) {
            if usesLFM3NativeTools {
                messages[index].modelContent = messages[index].content
                messages[index].content = ""
                messages[index].isStreaming = false
            } else {
                messages.remove(at: index)
            }
        }
        if !preamble.isEmpty { messages[index].content += preamble }
    }

    /// Keeps the persisted/UI message compact while giving the model the tool
    /// result in a form it can actually read. This matters most for web_search:
    /// JSON is the right storage format, but escaped newlines make fetched page
    /// text much harder for small local models to use.
    private func toolFollowUpContext(
        name: String,
        result: String,
        resultMessageID: UUID,
        followID: UUID
    ) -> [ChatMessage] {
        var context = messages.filter { $0.id != followID }
        if !usesLFM3NativeTools, let idx = context.firstIndex(where: { $0.id == resultMessageID }) {
            context[idx].content = ToolRunner.resultForModelContext(name: name, result: result)
        }
        guard name == "web_search" else { return context }

        let hasWebNotice = context.contains { msg in
            msg.role == .system
                && msg.content.contains("WEB TOOL")
                && msg.content.contains("WEB CONTEXT")
        }
        if !hasWebNotice {
            context.append(ChatMessage(role: .system,
                                       content: WebToolPromptBuilder.systemAddition()))
        }
        return context
    }

    /// Treat a bare http(s) URL as a direct fetch; otherwise a search query.
    private func webPayload(from q: String) -> QueryOrURL {
        if let url = URL(string: q),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https",
           url.host != nil {
            return .url(url)
        }
        return .query(q)
    }

    // MARK: - Sampler override status (computed for the toggle pill)

    /// True when either the temperature or top-p override is set. Used
    /// to color the disclosure pill (accent vs muted) so the user can
    /// tell at a glance that the next send will deviate from defaults.
    private var samplerOverrideActive: Bool {
        nextSendTemperature != nil || nextSendTopP != nil
    }

    /// Short label inside the disclosure pill. Either "sampling" (no
    /// override) or "T 0.42 · P 0.85" so the active override values are
    /// visible without expanding the row.
    private var samplerStatusLabel: String {
        guard samplerOverrideActive else { return "sampling" }
        var parts: [String] = []
        if let t = nextSendTemperature {
            parts.append(String(format: "T %.2f", t))
        }
        if let p = nextSendTopP {
            parts.append(String(format: "P %.2f", p))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Quick actions

    /// Inject a follow-up prompt that reframes the previous reply. The
    /// chip taps land here; we map the case to a concrete prompt and
    /// dispatch through the existing offline path so all the regular
    /// state machinery (streaming message append, web tool decision,
    /// stop-button toolbar, etc.) keeps working unchanged.
    private func sendQuickAction(_ kind: QuickActionKind) {
        if ODBridge.shared.store.voiceSessionActive {
            ODBridge.shared.store.requestExclusiveOperation("Sending a chat message") { sendQuickAction(kind) }
            return
        }
        guard !isGenerating, assistant.canGenerateSelectedTarget else { return }
        if kind == .continueReply,
           AssistantActivity.continuationMessageIndex(in: messages) != nil {
            continueTruncatedReply()
            return
        }
        let prompt: String = {
            switch kind {
            case .continueReply:
                return "Please continue from where you left off."
            case .shorter:
                return "Rewrite that more concisely. Keep the key points but cut anything redundant."
            case .moreFormal:
                return "Rewrite that in a more formal, professional tone."
            case .explain:
                return "Explain that in simpler terms, as if I were unfamiliar with the topic."
            }
        }()
        HapticManager.impact(.light)
        operationID = UUID()
        let scope = captureRequest()
        acceptedSubmission = ChatPresentationRequest(id: scope.id, conversationID: scope.conversationID,
            draftRevision: scope.draftRevision, modelID: scope.modelID,
            draft: ConversationPresentation(text: prompt), attachmentIDs: [])
        submissionPreparing = true
        sendOffline(text: prompt)
    }

    /// Sends a user-chosen reply from an interactive answer card (choices,
    /// option button, or submitted form) through the same request-scoping
    /// contract as quick actions.
    private func sendCardResponse(_ text: String) {
        if ODBridge.shared.store.voiceSessionActive {
            ODBridge.shared.store.requestExclusiveOperation("Sending a chat message") { sendCardResponse(text) }
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isGenerating, assistant.canGenerateSelectedTarget else { return }
        operationID = UUID()
        let scope = captureRequest()
        acceptedSubmission = ChatPresentationRequest(
            id: scope.id,
            conversationID: scope.conversationID,
            draftRevision: scope.draftRevision,
            modelID: scope.modelID,
            draft: ConversationPresentation(text: trimmed),
            attachmentIDs: []
        )
        submissionPreparing = true
        sendOffline(text: trimmed)
    }

    /// Resume the last truncated assistant turn in the same bubble.
    /// Standard GGUFs keep the native KV when possible; otherwise this
    /// re-prefills an open assistant turn (still no fake "continue" user message).
    private func continueTruncatedReply() {
        if ODBridge.shared.store.voiceSessionActive {
            ODBridge.shared.store.requestExclusiveOperation("Continuing this reply") { continueTruncatedReply() }
            return
        }
        guard assistant.canGenerateSelectedTarget,
              let idx = AssistantActivity.continuationMessageIndex(in: messages)
        else { return }
        operationID = UUID()
        userAbortedToolTurn = false
        pendingToolWeb = nil
        pendingToolFile = nil
        pendingToolConfirm = nil
        showToolFilePicker = false
        runningToolName = nil
        messages[idx].isStreaming = true
        messages[idx].hitTokenLimit = false
        messages[idx].wasInterrupted = false
        let msgID = messages[idx].id
        let context = preparedRuntimeContext(messages)
        HapticManager.impact(.light)
        let responseScope = captureRequest()
        submissionPreparing = false
        generateChatReply(
            messages: context,
            resumeTruncatedReply: true,
            onToken: { token in
                Task { @MainActor in
                    guard self.accepts(responseScope) else { return }
                    if let i = self.messages.firstIndex(where: { $0.id == msgID }) {
                        self.appendAssistantToken(token, at: i)
                        self.stopAfterCompleteToolCallIfNeeded(messageID: msgID)
                    }
                }
            },
            onComplete: { rate in
                Task { @MainActor in
                    guard self.accepts(responseScope) else { return }
                    if let i = self.messages.firstIndex(where: { $0.id == msgID }) {
                        self.messages[i].isStreaming = false
                        self.recordGenerationMetrics(
                            messageID: msgID,
                            tokensPerSecond: rate
                        )
                    }
                    let streamedCall = self.detectedStreamingToolCalls.removeValue(forKey: msgID)
                    let toolCall = self.activeModelToolsEnabled
                        ? streamedCall ?? self.messages
                            .first(where: { $0.id == msgID })
                            .flatMap({ ToolRunner.extractCall(from: $0.content, extraToolNames: self.mcp.activeToolNames) })
                        : nil
                    if let call = toolCall {
                        self.retainReasoningBeforeTool(messageID: msgID)
                        self.persistCurrentConversation()
                        await self.executeToolCallAndFollowUp(call)
                        return
                    }
                    if self.recoverUnfinishedReasoningIfNeeded(
                        messageID: msgID,
                        contextMessages: context
                    ) {
                        return
                    }
                    self.persistCurrentConversation()
                    HapticManager.analysisComplete()
                }
            }
        )
    }

    // MARK: - Regenerate

    private func regenerateLastResponse() {
        if ODBridge.shared.store.voiceSessionActive {
            ODBridge.shared.store.requestExclusiveOperation("Regenerating this reply") { regenerateLastResponse() }
            return
        }
        stopGeneration()
        userAbortedToolTurn = false
        pendingToolWeb = nil
        pendingToolFile = nil
        pendingToolConfirm = nil
        showToolFilePicker = false
        runningToolName = nil
        assistant.stopGeneration()
        // Remove all trailing assistant messages to replay from the last user turn.
        while let last = messages.last, last.role == .assistant {
            messages.removeLast()
        }
        guard messages.last?.role == .user else { return }

        let assistantMsg = assistantStreamingMessage()
        messages.append(assistantMsg)
        let msgID = assistantMsg.id
        let regenerateContext = preparedRuntimeContext(
            messages.filter { $0.id != msgID }
        )

        let responseScope = captureRequest()
        submissionPreparing = false
        generateChatReply(
            messages: regenerateContext,
            onToken: { token in
                Task { @MainActor in
                    guard self.accepts(responseScope) else { return }
                    if let idx = self.messages.firstIndex(where: { $0.id == msgID }) {
                        self.appendAssistantToken(token, at: idx)
                    }
                }
            },
            onComplete: { rate in
                Task { @MainActor in
                    guard self.accepts(responseScope) else { return }
                    if let idx = self.messages.firstIndex(where: { $0.id == msgID }) {
                        self.messages[idx].isStreaming = false
                        self.recordGenerationMetrics(
                            messageID: msgID,
                            tokensPerSecond: rate
                        )
                    }
                    if self.recoverUnfinishedReasoningIfNeeded(
                        messageID: msgID,
                        contextMessages: regenerateContext
                    ) {
                        return
                    }
                    self.persistCurrentConversation()
                    HapticManager.analysisComplete()
                }
            }
        )
    }

    // MARK: - Chat image grounding

    /// Gives text-only assistant models (and vision-capable models loaded in
    /// bounded text mode) on-device image understanding without keeping two
    /// large runtimes resident at once.
    ///
    /// Priority:
    /// 1. If the active model is a dual-role MLX model whose vision envelope
    ///    fits this device, promote directly to its shared vision runtime so it
    ///    sees pixels natively with zero caption bottleneck.
    /// 2. Otherwise walk `AssistantVisionPolicy.groundingPlan` (active model's
    ///    own vision runtime first → explicit Lens selection → strongest
    ///    installed fitting vision model → SmolVLM2 safety-net fallback →
    ///    FastVLM).
    @MainActor
    private func sendWithVisualGrounding(displayText: String) async {
        guard let request = acceptedSubmission, accepts(request) else { return }

        if assistant.canAttemptSharedVisionPromotion {
            let promoted = await assistant.promoteToSharedVisionIfPossible()
            guard !Task.isCancelled, accepts(request) else { return }
            if promoted {
                isPreparingImageContext = false
                imageGroundingPrompt = nil
                imageGroundingTask = nil
                sendOffline(text: displayText)
                return
            }
        }

        var attachments = request.draft.images
        if attachments.isEmpty, let data = request.draft.legacyImage {
            attachments = [ChatMessage.ImageAttachment(data: data, caption: nil)]
        }

        let plan = buildChatVisionPlan()

        let visualPrompt = """
        Describe the visible objects and scene relevant to this question: "\(displayText)". \
        Be concise and factual. Do not guess unreadable text, numbers, or details.
        """
        var grounded: [String] = []
        let imageContextBudget = max(1_200, min(8_000, assistant.currentInputBudget * 2))
        let perImageBudget = max(400, imageContextBudget / max(1, attachments.count))

        for (index, attachment) in attachments.enumerated() {
            guard !Task.isCancelled, accepts(request) else { return }
            guard let image = UIImage(data: attachment.data) else { continue }
            let rawDescription = await describeForChatGrounding(
                image: image,
                prompt: visualPrompt,
                plan: plan
            )
            guard !Task.isCancelled, accepts(request) else { return }
            if let observation = ImageGroundingSanitizer.observation(
                index: index, description: rawDescription, recognizedText: attachment.caption,
                maximumCharacters: perImageBudget
            ) {
                grounded.append(observation)
            }
        }

        guard !Task.isCancelled, accepts(request) else { return }
        // A local assistant load drains whichever visual backend was selected.
        // PCC has no resident weights, so it only refreshes availability.
        // Reload the request's own model: switching to the saved default
        // failed `accepts` below and left the composer preparing forever.
        await assistant.load(reselectFromSettings: false)
        guard !Task.isCancelled, accepts(request) else { return }
        guard assistant.canGenerateSelectedTarget else {
            preserveUnsentSubmission()
            submissionPreparing = false
            isPreparingImageContext = false
            if inputText.isEmpty { inputText = displayText }
            ToastCenter.shared.error(
                "Couldn't resume the selected assistant",
                detail: "The image remains attached. Check model availability and try again."
            )
            return
        }

        guard !grounded.isEmpty else {
            preserveUnsentSubmission()
            submissionPreparing = false
            isPreparingImageContext = false
            if inputText.isEmpty { inputText = displayText }
            if let missing = missingVisualModel(for: plan) {
                visualModelOffer = missing
            } else {
                let activeHasVision = AssistantVisionPolicy.activeAssistantVisionCandidate(for: assistant) != nil
                ToastCenter.shared.error(
                    "Image analysis unavailable",
                    detail: activeHasVision
                        ? "\(assistant.activeDisplayName) couldn't run image analysis right now. Free memory or let the device cool, then try again. The image remains attached."
                        : "Download or select a visual model in Models, then try again. The image remains attached."
                )
            }
            return
        }

        isPreparingImageContext = false
        imageGroundingPrompt = nil
        imageGroundingTask = nil
        sendOffline(text: displayText, visualContext: grounded.joined(separator: "\n\n"))
    }

    @MainActor
    private func buildChatVisionPlan() -> [AssistantVisionPolicy.PlannedCandidate] {
        let activeCandidate = AssistantVisionPolicy.activeAssistantVisionCandidate(for: assistant)
        let installed = AssistantVisionPolicy.installedVisionCandidates()
        let ceiling = UInt64(max(0, MemoryAdvisor.processMemoryCeiling))
        let allowFastVLM = !AppStoreModelPolicy.isPublicDistribution && AppSettings.shared.fastVLMEnabled
        let selectionID = LocalModelRegistry.storedVisionSelectionID(AppSettings.shared.cameraVisualModelID)
        return AssistantVisionPolicy.groundingPlan(
            activeModel: activeCandidate,
            configuredLensSelectionID: selectionID,
            hasExplicitLensSelection: AppSettings.shared.hasPickedCameraVisualModel,
            installedVisionModels: installed,
            deviceVisionCeilingBytes: ceiling,
            allowFastVLMFallback: allowFastVLM
        )
    }

    /// Offers a downloadable visual model only when no installed fitting vision
    /// model (including the active model itself) can handle images here.
    @MainActor
    private func missingVisualModel(
        for plan: [AssistantVisionPolicy.PlannedCandidate]
    ) -> DownloadableModel? {
        let activeCandidate = AssistantVisionPolicy.activeAssistantVisionCandidate(for: assistant)
        let ceiling = UInt64(max(0, MemoryAdvisor.processMemoryCeiling))
        let activeFits = activeCandidate?.fits(budgetBytes: ceiling) ?? false
        guard AssistantVisionPolicy.shouldOfferVisualModelDownload(
            activeModelSupportsVision: activeCandidate != nil,
            activeModelVisionFitsDevice: activeFits,
            hasAnyInstalledFittingVisionModel: !plan.isEmpty
        ) else {
            return nil
        }

        let models = ModelDownloadCenter.shared.models
        let selectedID = LocalModelRegistry.visualDescriptor(
            forStoredSelectionID: AppSettings.shared.cameraVisualModelID, catalog: models
        ).repoID
        let selected = models.first {
            !selectedID.isEmpty && ($0.id == selectedID || $0.sourceRepoID == selectedID)
        }
        if let selected, !selected.isReady, selected.supportsCategory(.vlm) { return selected }

        // Offer a fitting, downloadable visual model rather than an oversized
        // one or a dead-end error.
        let uninstalled = models.filter {
            $0.supportsCategory(.vlm)
                && !$0.isReady
                && ($0.platformCompatibility?.supportsCurrentPlatform ?? true)
                && AppStoreModelPolicy.restriction(for: $0.sourceRepoID) == nil
        }
        return uninstalled
            .sorted { ($0.approxRAMBytes ?? .max) < ($1.approxRAMBytes ?? .max) }
            .first
    }

    @MainActor
    private func describeForChatGrounding(
        image: UIImage,
        prompt: String,
        plan: [AssistantVisionPolicy.PlannedCandidate]
    ) async -> String {
        for planned in plan {
            guard !Task.isCancelled else { return "" }
            let output = await describeWithVisionCandidate(
                planned.candidate,
                image: image,
                prompt: prompt
            )
            guard !Task.isCancelled else { return "" }
            if !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Diagnostics.shared.breadcrumb(
                    "chat image grounded with \(planned.candidate.repoID) · reason=\(planned.reason.rawValue)",
                    category: "assistant"
                )
                return output
            }
        }
        return ""
    }

    /// Runs a single planned vision candidate sequentially (draining any
    /// competing runtime first; Chat reloads its assistant afterward).
    @MainActor
    private func describeWithVisionCandidate(
        _ candidate: AssistantVisionPolicy.VisionCandidate,
        image: UIImage,
        prompt: String
    ) async -> String {
        if candidate.isDefaultFastVLM {
            guard AppSettings.shared.fastVLMEnabled,
                  let pixelBuffer = image.toCVPixelBuffer()
            else { return "" }

            let fastVLM = FastVLMService.shared
            if !fastVLM.componentStatus.canGenerate {
                await fastVLM.load()
            }
            guard !Task.isCancelled, fastVLM.componentStatus.canGenerate else { return "" }

            let settings = FastVLMGenerationSettings(
                maxTokens: 320,
                temperature: 0.1,
                topP: 0.9,
                repetitionPenalty: 1.0,
                stopOnEOS: true
            )
            var output = ""
            do {
                for try await chunk in fastVLM.analyze(
                    pixelBuffer: pixelBuffer,
                    task: .answerQuestion(prompt),
                    settings: settings
                ) {
                    output += chunk
                    if output.count >= 1_800 { break }
                }
            } catch {
                Diagnostics.shared.error(
                    "Chat image grounding failed: \(error.localizedDescription)",
                    category: "assistant"
                )
            }
            return output
        }

        let repoID = candidate.repoID
        let accumulator = OSAllocatedUnfairLock(initialState: "")

        if candidate.runtime == .llamaCpp {
            let service = LlamaCppVLMService.shared
            if service.activeRepoID != repoID || service.state != .ready {
                await service.switchTo(repoID: repoID)
            }
            guard !Task.isCancelled else { return "" }
            guard case .ready = service.state else { return "" }
            return await withCheckedContinuation { continuation in
                service.describe(
                    image: image,
                    prompt: prompt,
                    maxTokens: 320,
                    onToken: { token in
                        accumulator.withLock { text in
                            if text.count < 1_800 { text += token }
                        }
                    },
                    onComplete: { _ in
                        continuation.resume(returning: accumulator.withLock { $0 })
                    }
                )
            }
        }

        let service = LensInferenceLoop.shared
        if service.activeRepoID != repoID || service.state != .ready {
            await service.switchTo(
                repoID: repoID,
                preserveMatchingAssistant: false,
                persistSelection: false,
                allowFallbackChain: false
            )
        }
        guard !Task.isCancelled else { return "" }
        guard case .ready = service.state, service.activeRepoID == repoID else { return "" }
        return await withCheckedContinuation { continuation in
            service.describe(
                image: image,
                prompt: prompt,
                maxTokens: 320,
                onToken: { token in
                    accumulator.withLock { text in
                        if text.count < 1_800 { text += token }
                    }
                },
                onComplete: { _ in
                    continuation.resume(returning: accumulator.withLock { $0 })
                }
            )
        }
    }

    // MARK: - Local VLM description

    /// Pickers offer videos only in builds with LFM3-Omni and its runtime.
    private var omniVideoPick: ((URL) -> Void)? {
        LFM3Catalog.isEnabled && LFM3Catalog.omniRuntimeAvailable ? { analyzeVideoWithOmni($0) } : nil
    }

    /// LFM3-Omni watches a picked clip, frames and sound, and answers the
    /// question typed in the composer (or describes the clip). The answer
    /// stays in the chat as context for follow-up questions.
    private func analyzeVideoWithOmni(_ url: URL) {
        #if LFM3_OMNI
        guard !isGenerating else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        operationID = UUID()
        let scope = captureRequest()
        let typed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let question = typed.isEmpty ? "Describe what happens in this video, including what you can hear." : typed
        if !typed.isEmpty { inputText = "" }
        messages.append(ChatMessage(role: .user, content: "🎬 \(url.lastPathComponent)\n\(question)"))
        let assistantMsg = ChatMessage(role: .assistant, content: "", isStreaming: true)
        messages.append(assistantMsg)
        let assistantMsgID = assistantMsg.id

        isPreparingImageContext = true
        imageGroundingTask = Task {
            let llama = LlamaCppVLMService.shared
            if llama.activeRepoID != LFM3Catalog.omni.repoID {
                ToastCenter.shared.info("Loading LFM3 Omni…", detail: "Videos are answered on this device.")
                await llama.switchTo(repoID: LFM3Catalog.omni.repoID)
            }
            guard accepts(scope), !Task.isCancelled else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            guard case .ready = llama.state else {
                try? FileManager.default.removeItem(at: url)
                isPreparingImageContext = false
                imageGroundingTask = nil
                if let idx = messages.firstIndex(where: { $0.id == assistantMsgID }) {
                    messages[idx].content = "Download LFM3 Omni 2B under Models to ask about videos."
                    messages[idx].isStreaming = false
                }
                return
            }
            llama.describeVideo(
                source: .file(url),
                prompt: question,
                onPrepared: { seconds, frames, heard in
                    Task { @MainActor in
                        ToastCenter.shared.info("Watching \(frames) frames of \(Int(seconds.rounded())) s",
                                                detail: heard ? "With the soundtrack" : "No soundtrack")
                    }
                },
                onToken: { token in
                    Task { @MainActor in
                        guard self.accepts(scope) else { return }
                        if let idx = self.messages.firstIndex(where: { $0.id == assistantMsgID }) {
                            self.appendAssistantToken(token, at: idx, allowsThinking: false)
                        }
                    }
                },
                onComplete: { rate in
                    Task { @MainActor in
                        try? FileManager.default.removeItem(at: url)
                        guard self.accepts(scope) else { return }
                        self.isPreparingImageContext = false
                        self.imageGroundingTask = nil
                        if let idx = self.messages.firstIndex(where: { $0.id == assistantMsgID }) {
                            if self.messages[idx].content.isEmpty {
                                self.messages[idx].content = "LFM3 Omni could not answer about this video."
                            }
                            self.messages[idx].isStreaming = false
                            self.recordGenerationMetrics(messageID: assistantMsgID, tokensPerSecond: rate)
                            self.persistCurrentConversation()
                        }
                    }
                }
            )
        }
        #else
        try? FileManager.default.removeItem(at: url)
        #endif
    }

    private func analyzeImageWithVLM(imageData: Data) {
        guard !isGenerating, let uiImage = UIImage(data: imageData) else { return }
        operationID = UUID()
        let scope = captureRequest()

        // When the resident assistant can already read images natively (shared
        // MLX vision container, GGUF with on-demand mmproj, or vision-capable
        // cloud target), answer in place without unloading or switching models.
        if assistant.canGenerateSelectedTarget && assistant.prepareVisionChatForImageSend() {
            let userMsg = ChatMessage(
                role: .user,
                content: "Please describe the attached image.",
                imageThumbnailData: imageData,
                imageThumbnails: [ChatMessage.ImageAttachment(data: imageData, caption: nil)]
            )
            messages.append(userMsg)
            let assistantMsg = assistantStreamingMessage()
            messages.append(assistantMsg)
            let assistantMsgID = assistantMsg.id
            let runtimeMessages = preparedRuntimeContext([userMsg])
            generateChatReply(
                messages: runtimeMessages,
                onToken: { token in
                    Task { @MainActor in
                        guard self.accepts(scope) else { return }
                        if let idx = self.messages.firstIndex(where: { $0.id == assistantMsgID }) {
                            self.appendAssistantToken(token, at: idx)
                        }
                    }
                },
                onComplete: { rate in
                    Task { @MainActor in
                        guard self.accepts(scope) else { return }
                        if let idx = self.messages.firstIndex(where: { $0.id == assistantMsgID }) {
                            self.messages[idx].isStreaming = false
                            self.recordGenerationMetrics(
                                messageID: assistantMsgID,
                                tokensPerSecond: rate
                            )
                            self.persistCurrentConversation()
                            HapticManager.analysisComplete()
                        }
                    }
                }
            )
            return
        }

        let plan = buildChatVisionPlan()
        let chosen = plan.first(where: { !$0.candidate.isDefaultFastVLM })?.candidate
        let desiredRepoID: String
        let runtime: ModelRuntime
        if let chosen {
            desiredRepoID = chosen.repoID
            runtime = chosen.runtime
        } else {
            let visionDescriptor = LocalModelRegistry.visualDescriptor(
                forStoredSelectionID: AppSettings.shared.cameraVisualModelID,
                catalog: ModelDownloadCenter.shared.models
            )
            desiredRepoID = visionDescriptor.repoID
            runtime = LocalModelRegistry.visionRuntime(
                forStoredSelectionID: AppSettings.shared.cameraVisualModelID,
                catalog: ModelDownloadCenter.shared.models
            )
        }

        guard !desiredRepoID.isEmpty else {
            ToastCenter.shared.error("No VLM model selected", detail: "Please select a visual model first.")
            return
        }

        // Add user turn
        let userMsg = ChatMessage(
            role: .user,
            content: "Please describe the attached image.",
            imageThumbnailData: imageData,
            imageThumbnails: [ChatMessage.ImageAttachment(data: imageData, caption: nil)]
        )
        messages.append(userMsg)

        let assistantMsg = ChatMessage(role: .assistant, content: "", isStreaming: true)
        messages.append(assistantMsg)
        let assistantMsgID = assistantMsg.id

        isPreparingImageContext = true
        imageGroundingTask = Task {
            if runtime == .llamaCpp {
                let llama = LlamaCppVLMService.shared
                if llama.activeRepoID != desiredRepoID || llama.state != .ready {
                    ToastCenter.shared.info("Loading VLM...", detail: "Preparing \(desiredRepoID.components(separatedBy: "/").last ?? desiredRepoID)")
                    await llama.switchTo(repoID: desiredRepoID)
                }
                guard accepts(scope), !Task.isCancelled else { return }
                guard case .ready = llama.state, llama.activeRepoID == desiredRepoID else {
                    await MainActor.run {
                        guard self.accepts(scope) else { return }
                        self.isPreparingImageContext = false
                        if let idx = self.messages.firstIndex(where: { $0.id == assistantMsgID }) {
                            self.messages[idx].content = "Failed to load VLM model \(desiredRepoID)."
                            self.messages[idx].isStreaming = false
                        }
                    }
                    return
                }

                llama.describe(
                    image: uiImage,
                    prompt: "Describe what's in this image. Be concise.",
                    maxTokens: 256,
                    onToken: { token in
                        Task { @MainActor in
                            guard self.accepts(scope) else { return }
                            if let idx = self.messages.firstIndex(where: { $0.id == assistantMsgID }) {
                                self.appendAssistantToken(token, at: idx, allowsThinking: false)
                            }
                        }
                    },
                    onComplete: { _ in
                        Task { @MainActor in
                            guard self.accepts(scope) else { return }
                            self.isPreparingImageContext = false
                            self.imageGroundingTask = nil
                            if let idx = self.messages.firstIndex(where: { $0.id == assistantMsgID }) {
                                self.messages[idx].isStreaming = false
                                self.recordGenerationMetrics(
                                    messageID: assistantMsgID,
                                    tokensPerSecond: 0
                                )
                                self.persistCurrentConversation()
                                HapticManager.analysisComplete()
                            }
                        }
                    }
                )
            } else {
                let vision = LensInferenceLoop.shared
                if vision.activeRepoID != desiredRepoID || vision.state != .ready {
                    ToastCenter.shared.info("Loading VLM...", detail: "Preparing \(desiredRepoID.components(separatedBy: "/").last ?? desiredRepoID)")
                    await vision.switchTo(
                        repoID: desiredRepoID,
                        preserveMatchingAssistant: false,
                        persistSelection: false,
                        allowFallbackChain: false
                    )
                }
                guard accepts(scope), !Task.isCancelled else { return }
                guard case .ready = vision.state, vision.activeRepoID == desiredRepoID else {
                    await MainActor.run {
                        guard self.accepts(scope) else { return }
                        self.isPreparingImageContext = false
                        if let idx = self.messages.firstIndex(where: { $0.id == assistantMsgID }) {
                            self.messages[idx].content = "Failed to load VLM model \(desiredRepoID)."
                            self.messages[idx].isStreaming = false
                        }
                    }
                    return
                }

                vision.describe(
                    image: uiImage,
                    prompt: "Describe what's in this image. Be concise.",
                    maxTokens: 256,
                    onToken: { token in
                        Task { @MainActor in
                            guard self.accepts(scope) else { return }
                            if let idx = self.messages.firstIndex(where: { $0.id == assistantMsgID }) {
                                self.appendAssistantToken(token, at: idx, allowsThinking: false)
                            }
                        }
                    },
                    onComplete: { _ in
                        Task { @MainActor in
                            guard self.accepts(scope) else { return }
                            self.isPreparingImageContext = false
                            self.imageGroundingTask = nil
                            if let idx = self.messages.firstIndex(where: { $0.id == assistantMsgID }) {
                                self.messages[idx].isStreaming = false
                                self.recordGenerationMetrics(
                                    messageID: assistantMsgID,
                                    tokensPerSecond: 0
                                )
                                self.persistCurrentConversation()
                                HapticManager.analysisComplete()
                            }
                        }
                    }
                )
            }
        }
    }

    // MARK: - Context window bar

    @ViewBuilder
    private var contextWindowBar: some View {
        if assistant.estimatedInputTokens > 0 {
            let used = Double(assistant.estimatedInputTokens)
            let total = Double(max(1, assistant.selectedContextWindowTokens))
            let fraction = min(used / total, 1.0)
            GeometryReader { geo in
                Rectangle()
                    .fill(fraction > 0.85 ? T.warn : T.accent.opacity(0.55))
                    .frame(width: geo.size.width * fraction, height: 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .animation(.easeInOut(duration: 0.3), value: fraction)
            }
            .frame(height: 2)
        }
    }

    // MARK: - Loading-banner helpers

    /// Parses a 0–1 progress fraction out of a CodingAssistantService
    /// status message like "Downloading 47%" or "Preparing 8%". Returns
    /// nil when there's no percentage in the string (the opening
    /// "Preparing X…" tick), so the banner can show an indeterminate bar
    /// rather than a misleading 0%.
    private static func percentage(in message: String) -> Double? {
        guard let percentIdx = message.firstIndex(of: "%") else { return nil }
        let prefix = message[..<percentIdx]
        // Walk backward collecting digits.
        var digits = ""
        for ch in prefix.reversed() {
            if ch.isWholeNumber { digits.append(ch) } else if !digits.isEmpty { break }
        }
        digits = String(digits.reversed())
        guard let n = Int(digits), (0...100).contains(n) else { return nil }
        return Double(n) / 100.0
    }

    // MARK: - Model loading

    private func ensureModelReady() async {
        // Don't load the model until the user has accepted the legal terms.
        // Loading a 2+ GB model before the gate is cleared causes an OOM kill
        // from iOS Jetsam while the legal acceptance screen is still visible.
        guard isActive, !legal.needsAcceptance else { return }
        if assistant.activeExecutionLocation == .externalCloud { return }
        if assistant.activeExecutionLocation == .applePrivateCloud {
            await assistant.refreshApplePrivateCloudStatus()
            return
        }
        switch assistant.state {
        case .unloaded, .failed: await assistant.load()
        default: break
        }
    }
}

// MARK: - ConversationPickerView

private struct UnsafeModelLoadConfirmationSheet: View {
    let modelName: String
    let onConfirm: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.koduTheme) private var T
    @State private var hasAcknowledgedRisk = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: StudioSpacing.xxl) {
                    Label("Experimental load", systemImage: "exclamationmark.triangle.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(T.bad)

                    Text("\(modelName) is estimated to exceed this device's app memory limit. This one-time attempt bypasses the memory preflight checks.")
                        .font(.body)
                        .foregroundStyle(T.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: StudioSpacing.m) {
                        riskRow(
                            symbol: "xmark.app.fill",
                            text: "iOS may terminate Token AI while the model loads or generates."
                        )
                        riskRow(
                            symbol: "doc.badge.clock",
                            text: "Unsaved or in-progress work may be lost."
                        )
                        riskRow(
                            symbol: "thermometer.high",
                            text: "The device may become hot and battery use may increase."
                        )
                    }

                    Toggle(isOn: $hasAcknowledgedRisk) {
                        Text("I understand these risks and want to try this model once.")
                            .font(.body.weight(.medium))
                            .foregroundStyle(T.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .tint(T.bad)

                    Button {
                        onConfirm()
                        dismiss()
                    } label: {
                        Label("I understand — try once", systemImage: "flask.fill")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, StudioSpacing.m)
                            .background(
                                RoundedRectangle(cornerRadius: StudioRadius.tile, style: .continuous)
                                    .fill(hasAcknowledgedRisk ? T.bad : T.ink3)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasAcknowledgedRisk)
                }
                .padding(StudioSpacing.xxl)
            }
            .background(T.bg)
            .navigationTitle("Use at your own risk")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func riskRow(symbol: String, text: String) -> some View {
        Label {
            Text(text)
                .font(.callout)
                .foregroundStyle(T.ink2)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(T.bad)
                .frame(width: 24)
        }
    }
}


struct ConversationPickerView: View {
    @ObservedObject var store: ConversationStore
    let onSelect: (StoredConversation) -> Void
    /// When set, an export is handed to the presenter instead of this view
    /// stacking a share sheet inside itself. A sheet presented from inside a
    /// presented sheet is two modal layers over one screen — and the crash
    /// class this app has already been bitten by.
    var onShareFile: ((URL) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.koduTheme) private var T

    @State private var searchText: String = ""
    @State private var shareItems: [Any] = []
    @State private var showShare = false

    private var filtered: [StoredConversation] {
        store.conversations.filter { $0.matches(searchText) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.conversations.isEmpty {
                    emptyState
                } else if filtered.isEmpty {
                    VStack(spacing: StudioSpacing.s) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(.title))
                            .foregroundColor(T.ink3)
                        KMono(text: "no matches", size: 12, color: T.ink2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(filtered) { conv in
                            row(for: conv)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        if let idx = store.conversations.firstIndex(where: { $0.id == conv.id }) {
                                            store.deleteConversations(at: IndexSet(integer: idx))
                                        }
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                                .swipeActions(edge: .leading) {
                                    Button {
                                        exportMarkdown(conv)
                                    } label: {
                                        Label("Export", systemImage: "square.and.arrow.up")
                                    }
                                    .tint(T.accent)
                                }
                                .contextMenu {
                                    Button {
                                        exportMarkdown(conv)
                                    } label: {
                                        Label("Export as Markdown", systemImage: "doc.text")
                                    }
                                    Button {
                                        exportJSON(conv)
                                    } label: {
                                        Label("Export as JSON", systemImage: "curlybraces")
                                    }
                                    Button {
                                        UIPasteboard.general.string = conv.markdownExport
                                        ToastCenter.shared.info("Copied as Markdown")
                                    } label: {
                                        Label("Copy text", systemImage: "doc.on.doc")
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        if let idx = store.conversations.firstIndex(where: { $0.id == conv.id }) {
                                            store.deleteConversations(at: IndexSet(integer: idx))
                                        }
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .searchable(text: $searchText,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search conversations")
            .background(StudioPageBackground())
            .navigationTitle("Conversations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundColor(T.ink)
                }
            }
            .scrollContentBackground(.hidden)
            .sheet(isPresented: $showShare) {
                ShareSheet(items: shareItems)
            }
        }
    }

    // MARK: - Row

    @ViewBuilder
    private func row(for conv: StoredConversation) -> some View {
        Button {
            onSelect(conv)
        } label: {
            VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                Text(conv.title)
                    .font(.body)
                    .foregroundColor(T.ink)
                HStack(spacing: StudioSpacing.s) {
                    KMono(text: conv.updatedAt.relativeShort, size: 10, color: T.ink3)
                    KMono(text: "·", size: 10, color: T.ink4)
                    KMono(text: "\(conv.messages.filter { $0.role != "system" }.count) msgs",
                           size: 10, color: T.ink3)
                }
            }
            .padding(.vertical, StudioSpacing.xs)
        }
        .listRowBackground(T.surface)
    }

    private var emptyState: some View {
        ContentUnavailableView("No saved conversations", systemImage: "bubble.left.and.bubble.right",
                               description: Text("Your conversations and drafts will appear here."))
    }

    // MARK: - Export

    private func exportMarkdown(_ conv: StoredConversation) {
        let md = conv.markdownExport
        let safeTitle = conv.title.replacingOccurrences(
            of: "/", with: "-").prefix(80)
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safeTitle).md")
        try? md.write(to: tmpURL, atomically: true, encoding: .utf8)
        guard let onShareFile else {
            shareItems = [tmpURL]
            showShare = true
            return
        }
        onShareFile(tmpURL)
    }

    private func exportJSON(_ conv: StoredConversation) {
        guard let data = conv.jsonExport else { return }
        let safeTitle = conv.title.replacingOccurrences(
            of: "/", with: "-").prefix(80)
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safeTitle).json")
        try? data.write(to: tmpURL)
        guard let onShareFile else {
            shareItems = [tmpURL]
            showShare = true
            return
        }
        onShareFile(tmpURL)
    }
}

// MARK: - MessageBubble

struct MessageBubble: View, Equatable {
    let message: ChatMessage
    @State private var toolExpanded = false
    var onAnalyzeImage: ((Data) -> Void)? = nil
    /// Set when this reply stopped at its token budget and can be resumed.
    var onContinue: (() -> Void)? = nil
    /// A tapped card choice / option action / sent form arrives as the
    /// user's next message — this is the send channel from interactive cards.
    var onSendFromUser: ((String) -> Void)? = nil
    @Environment(\.displayScale) private var displayScale
    @Environment(\.koduTheme) private var T

    /// Skip re-render unless content, role, or streaming state changed.
    /// Stops every bubble in the LazyVStack from redrawing when an unrelated
    /// bubble's content updates.
    static func == (lhs: MessageBubble, rhs: MessageBubble) -> Bool {
        lhs.message.id == rhs.message.id &&
        lhs.message.content == rhs.message.content &&
        lhs.message.isStreaming == rhs.message.isStreaming &&
        lhs.message.wasInterrupted == rhs.message.wasInterrupted &&
        lhs.message.isJSONMode == rhs.message.isJSONMode &&
        lhs.message.imageThumbnailData == rhs.message.imageThumbnailData &&
        lhs.message.imageThumbnails == rhs.message.imageThumbnails &&
        lhs.message.generationTokensPerSecond == rhs.message.generationTokensPerSecond &&
        lhs.message.generationDuration == rhs.message.generationDuration &&
        lhs.message.reasoningStartedAt == rhs.message.reasoningStartedAt &&
        lhs.message.reasoningDuration == rhs.message.reasoningDuration &&
        lhs.message.documentSources == rhs.message.documentSources &&
        lhs.message.role == rhs.message.role &&
        lhs.message.generationModelID == rhs.message.generationModelID &&
        lhs.message.generationExecutionLocation == rhs.message.generationExecutionLocation &&
        lhs.message.hitTokenLimit == rhs.message.hitTokenLimit &&
        (lhs.onContinue == nil) == (rhs.onContinue == nil) &&
        (lhs.onSendFromUser == nil) == (rhs.onSendFromUser == nil)
    }

    var body: some View {
        if message.role == .system {
            EmptyView()
        } else if message.role == .user {
            if let tr = toolResultPayload {
                toolResultChip(tr)
            } else {
                userBubble
            }
        } else {
            assistantBubble
        }
    }

    /// A tool result is injected as a `user` turn whose body is a
    /// ```` ```tool_result … ```` ```` block — parse it so we can render a
    /// compact chip instead of a raw JSON pink bubble.
    private var toolResultPayload: (name: String, result: String)? {
        guard let parsed = AssistantActivity.parseToolResult(message.content) else { return nil }
        return (parsed.name, parsed.result)
    }

    private func toolResultChip(_ tr: (name: String, result: String)) -> some View {
        AssistantToolResultStrip(messages: [message], isExpanded: $toolExpanded)
    }

    // User content follows the current neutral, naturally sized bubble.
    private var userBubble: some View {
        ODUserBubbleLayout(displayScale: displayScale) {
            VStack(alignment: .leading, spacing: ODLayout.elementGap) {
                if !message.imageThumbnails.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: ODLayout.elementGap) {
                            ForEach(Array(message.imageThumbnails.enumerated()), id: \.offset) { index, attachment in
                                AssistantAttachedImage(data: attachment.data,
                                    identifier: "\(message.id)-\(index)") {
                                    HapticManager.impact(.medium)
                                    onAnalyzeImage?(attachment.data)
                                }
                            }
                        }
                    }
                    .frame(height: AssistantAttachedImage.side)
                } else if let data = message.imageThumbnailData {
                    AssistantAttachedImage(data: data, identifier: "\(message.id)-0") {
                        HapticManager.impact(.medium)
                        onAnalyzeImage?(data)
                    }
                }
                if !message.content.isEmpty {
                    Text(message.content)
                        .font(.body)
                        .foregroundStyle(ODPalette.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, ODLayout.bubbleInsetH)
            .padding(.vertical, ODLayout.bubbleInsetV)
            .background(ODPalette.input, in: RoundedRectangle(cornerRadius: ODLayout.bubbleCorner))

        }
        .padding(.horizontal, ODLayout.pageInset)
        .accessibilityLabel("You: \(message.content)")
    }

    // Assistant turns keep their full-measure prose and streaming caret. A compact
    // agent identity sits above the answer; exceptional state keeps its meta line.
    private var assistantBubble: some View {
        let S = T.studio
        return VStack(alignment: .leading, spacing: StudioSpacing.s) {
            ODAgentLabel()
            // The answering side gets the same speaker rule as the asking
            // side, named for whatever actually produced the text. Symmetry is
            // the point: in a transcript neither party is the guest.

            // An image from a generate_image call.
            if let data = message.imageThumbnailData {
                AssistantAttachedImage(data: data, identifier: "\(message.id)-0", side: 240) {
                    HapticManager.impact(.medium)
                    onAnalyzeImage?(data)
                }
            }

            VStack(alignment: .leading, spacing: StudioSpacing.s) {
                // .equatable() wires AssistantMarkdownView's `==` into
                // SwiftUI diffing so parseBlocks only re-runs when this
                // bubble's own content / streaming state changes.
                AssistantMarkdownView(
                    content: message.content,
                    isStreaming: message.isStreaming,
                    reasoningStartedAt: message.reasoningStartedAt,
                    reasoningDuration: message.reasoningDuration,
                    waitingStartedAt: message.timestamp,
                    onSendFromUser: onSendFromUser,
                    messageID: message.id.uuidString,
                    isJSONMode: message.isJSONMode
                )
                    .equatable()
            }
            // Stream updates and completion never animate transcript layout.

            if let sources = message.documentSources, !sources.isEmpty {
                DocumentSourcesButton(sources: sources)
            }

            if !message.isStreaming, let rate = message.generationTokensPerSecond {
                StudioGenerationRate(tokensPerSecond: rate)
            }

            // Quiet mono line only when the state is not obvious from the
            // prose or the action row's footnote.
            if assistantStateFootnote != nil {
                HStack(spacing: StudioSpacing.xs) {
                    Image(systemName: assistantMetaIcon)
                        .font(.system(.caption2, weight: .semibold))
                    Text(assistantStateFootnote!)
                        .font(S.mono(11))
                        .tracking(0.4)
                }
                .foregroundColor(S.ink3)
                .accessibilityElement(children: .combine)
            }

            if let onContinue {
                ChatReplyContinueButton(action: onContinue)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, StudioSpacing.l)
        .padding(.vertical, StudioSpacing.xs)
    }

    /// Mono state line shown under prose only when it carries information
    /// the answer itself does not: Apple Private Cloud execution, a stopped
    /// turn, or a token-limit cut-off.
    private var assistantStateFootnote: String? {
        if message.generationExecutionLocation == .applePrivateCloud && !message.isStreaming {
            return message.wasInterrupted
                ? "apple private cloud · stopped"
                : "apple private cloud"
        }
        if message.wasInterrupted { return "stopped" }
        if message.hitTokenLimit == true { return "cut off at token limit" }
        return nil
    }

    private var assistantMetaIcon: String {
        message.generationExecutionLocation == .applePrivateCloud
            ? "icloud.fill"
            : "lock.fill"
    }

    private func formattedDuration(_ duration: TimeInterval) -> String {
        if duration < 10 {
            return String(format: "%.1fs", duration)
        }
        if duration < 60 {
            return "\(Int(duration.rounded()))s"
        }
        let totalSeconds = Int(duration.rounded())
        return "\(totalSeconds / 60)m \(totalSeconds % 60)s"
    }

    @ViewBuilder
    private func imageCard(data: Data, isCarousel: Bool) -> some View {
        if let ui = UIImage(data: data) {
            ZStack(alignment: .bottomTrailing) {
                if isCarousel {
                    Image(uiImage: ui)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 140, height: 140)
                        .clipShape(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous)
                                .stroke(T.glassBorder, lineWidth: 0.5)
                        )
                } else {
                    Image(uiImage: ui)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 240, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous)
                                .stroke(T.glassBorder, lineWidth: 0.5)
                        )
                }

                // "Analyze with VLM" button overlay
                Button {
                    onAnalyzeImage?(data)
                    HapticManager.impact(.medium)
                } label: {
                    HStack(spacing: StudioSpacing.xs) {
                        Image(systemName: "eye.fill")
                            .font(.system(.caption2, weight: .bold))
                        Text("Analyze")
                            .font(T.mono(9, .bold))
                    }
                    .foregroundColor(T.ink)
                    .padding(.horizontal, StudioSpacing.s)
                    .padding(.vertical, StudioSpacing.xs)
                    .background(
                        RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous)
                            .fill(T.surface2.opacity(0.9))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous)
                            .stroke(T.glassBorder, lineWidth: 0.5)
                    )
                }
                .buttonStyle(StudioPressStyle())
                .padding(StudioSpacing.s)
            }
        }
    }
}

// MARK: - AssistantMarkdownView

struct AssistantMarkdownView: View, Equatable {
    let content: String
    let isStreaming: Bool
    var reasoningStartedAt: Date? = nil
    var reasoningDuration: TimeInterval? = nil
    var waitingStartedAt: Date? = nil
    /// Delivers a tapped choice, an option's action, or a sent form as the
    /// user's next message, word for word. nil in surfaces without a send
    /// channel — interactive cards then render read-only.
    var onSendFromUser: ((String) -> Void)? = nil
    /// Backing message id, for checklist tick persistence (nil = ephemeral).
    var messageID: String? = nil
    /// True when the reply was produced in JSON Mode — its ```json block is
    /// the payload, not a card. Card-tagged fences render either way; a
    /// ```json fence renders as a card only when this is false, because
    /// small models habitually tag card JSON as json even outside JSON Mode.
    var isJSONMode: Bool = false
    @Environment(\.koduTheme) private var T

    static func == (lhs: AssistantMarkdownView, rhs: AssistantMarkdownView) -> Bool {
        lhs.content == rhs.content && lhs.isStreaming == rhs.isStreaming
            && lhs.reasoningStartedAt == rhs.reasoningStartedAt
            && lhs.reasoningDuration == rhs.reasoningDuration
            && lhs.waitingStartedAt == rhs.waitingStartedAt
            && lhs.messageID == rhs.messageID
            && lhs.isJSONMode == rhs.isJSONMode
            && (lhs.onSendFromUser == nil) == (rhs.onSendFromUser == nil)
    }

    var body: some View {
        let presentation = AssistantReplyPresentation(content: content, isStreaming: isStreaming,
            expectsImplicitThinking: isStreaming && CodingAssistantService.shared.replyStartsInsideThinking)
        ODAssistantReplyLayout(
            reasoning: presentation.isReasoningOpen ? presentation.liveReasoningTail : presentation.reasoning,
            showsReasoning: presentation.hasReasoning || reasoningStartedAt != nil || presentation.isWaiting,
            isReasoningOpen: presentation.isReasoningOpen || presentation.isWaiting,
            seconds: reasoningDuration.map { max(0, Int($0.rounded())) },
            startedAt: reasoningStartedAt ?? waitingStartedAt
        ) {
            AssistantStructuredAnswer(
                content: presentation.answer,
                allowsHTMLPreview: !isStreaming,
                isStreaming: isStreaming,
                onSendFromUser: onSendFromUser,
                messageID: messageID,
                isJSONMode: isJSONMode
            )
            if isStreaming && (!presentation.answer.isEmpty || (!presentation.isReasoningOpen && !presentation.isWaiting)) {
                StreamingCaret()
                    .accessibilityLabel("Generating response")
                    .accessibilityIdentifier("chat.reply.streaming")
            }
        }
    }
}

// MARK: - ThinkingBlock
// Collapsible reasoning section for Qwen3 <think>…</think> output.
// isOpen = true  → model is still reasoning (animated indicator, no expand/collapse)
// isOpen = false → reasoning complete (collapsed by default, tap to expand)

typealias ThinkingBlock = ODReasoningBlock

// MARK: - Bucketed throttle helper

func formattedDuration(_ duration: TimeInterval) -> String {
    if duration < 10 {
        return String(format: "%.1fs", duration)
    }
    if duration < 60 {
        return "\(Int(duration.rounded()))s"
    }
    let totalSeconds = Int(duration.rounded())
    return "\(totalSeconds / 60)m \(totalSeconds % 60)s"
}

extension Int {
    /// Returns the integer rounded down to the nearest multiple of `step`.
    /// Used to throttle SwiftUI redraws on rapidly-changing values like the
    /// streaming chat token count — only buckets-of-24 changes fire `onChange`.
    func bucketed(by step: Int) -> Int { (self / step) * step }
}


/// A snapshot of context supplied to a reply, independent of future index edits.
private struct DocumentSourcesButton: View {
    let sources: [ChatMessage.DocumentSource]
    @State private var isPresented = false
    @Environment(\.koduTheme) private var theme

    var body: some View {
        Button { isPresented = true } label: {
            Label("Sources used · \(sources.count)", systemImage: "doc.text.magnifyingglass")
                .font(theme.sans(12, .medium))
                .frame(minHeight: 44)
        }
        .tint(theme.ink2)
        .accessibilityIdentifier("chat.documentSources")
        .sheet(isPresented: $isPresented) {
            NavigationStack {
                List {
                    Section {
                        Text("These excerpts were supplied to the model for this reply. They are saved snapshots; review them to check the answer.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(sources) { source in
                        Section(source.name) {
                            Text(source.excerpt)
                                .font(.body)
                                .textSelection(.enabled)
                        }
                    }
                }
                .navigationTitle("Sources used")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { isPresented = false }
                    }
                }
            }
        }
    }
}
