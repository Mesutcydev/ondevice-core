import Combine
import Foundation
import SwiftUI
import OnDeviceUI

// MARK: - ODBridge
//
// The single adapter between the OnDeviceUI presentation layer and this app's
// real services. One `ODStore` lives here, on the main actor, and every
// `ODAction` is dispatched into an existing service or route.
//
// Rules this file exists to enforce:
//
//   • The runtime is the source of truth. Snapshots are published FROM
//     services; the UI never assumes an action succeeded. `loadModel` starts
//     a load, it does not set `.ready`.
//   • Selection and residency are distinct. `selectedModelID` is what the
//     user picked; `loadedModelID` is what is actually in memory. They differ
//     while preparing, and the Models screen reads both.
//   • Capabilities reflect real availability, so a control is enabled only
//     when the operation behind it can actually run.
//   • Nothing starts because a view was constructed. Camera, audio and
//     inference lifecycles stay owned by the host exactly as before.
//
// Navigation is injected as `routes` by ContentView, which still owns the
// sheets and covers. The bridge does not present anything itself.

@MainActor
final class ODBridge: ObservableObject {
    static let shared = ODBridge()

    let store = ODStore(appearanceDefaults: nil)
    var chatAction: ((ODAction) -> Void)?
    var routesInstalled = false
    private var previewVoiceID: String?
    private var startingVoice = false
    private var voiceStartTask: Task<Void, Never>?

    /// Host-owned navigation. ContentView fills these in; the bridge only
    /// calls them. Keeping presentation out of here means the adapter never
    /// competes with the app's existing sheet/cover state.
    struct Routes {
        var openSettings: () -> Void = {}
        var openUserGuide: (String?) -> Void = { _ in }
        var openModelPicker: () -> Void = {}
        var openDiscovery: () -> Void = {}
        var importModel: () -> Void = {}
        var scanLocalModels: () -> Void = {}
        var showModelDownloads: () -> Void = {}
        var openCoreAIPacks: () -> Void = {}
        var manageStorage: () -> Void = {}
        var openImageGeneration: () -> Void = {}
        var openHistory: () -> Void = {}
        var openMacBridge: () -> Void = {}
        var openConversation: (UUID) -> Void = { _ in }
        var startNewChat: () -> Void = {}
        var quickStart: (ODQuickAction) -> Void = { _ in }
        var selectEngine: () -> Void = {}
        var cancelLensAnalysis: () -> Void = {}
        var selectAudioRoute: () -> Void = {}
        var endVoiceSession: () -> Void = {}
        var analyzeLens: () -> Void = {}
        var retakeLens: () -> Void = {}
        var capture: (ODLensMode, String) -> Void = { _, _ in }
        var openPhotoLibrary: () -> Void = {}
        var switchCamera: () -> Void = {}
        var openCameraSettings: () -> Void = {}
        var showLensOptions: () -> Void = {}
        var showLensHistory: () -> Void = {}
        var selectLensModel: () -> Void = {}
        var modelCommand: (String, ODModelCommand) -> Void = { _, _ in }
    }

    var routes = Routes()

    private var bag = Set<AnyCancellable>()
    private var refreshScheduled = false

    // Change signatures. `refresh()` runs on every service notification — and
    // during a generation `CodingAssistantService` notifies per token — so the
    // expensive collections are only rebuilt when their source actually
    // changed. Without this, a streaming reply rebuilt 35 models, 54 voices and
    // scanned every stored conversation on every runloop turn.
    private var modelsSignature = ""
    private var voicesSignature = ""
    private var conversationsSignature = ""

    // Free space needs a filesystem stat. Re-running it per token is wasteful
    // and the number cannot meaningfully change that fast.
    private var diskFreeCache: Int64?
    private var lensInstallSignature = ""
    private var diskFreeStamp: Date = .distantPast
    private static let diskFreeInterval: TimeInterval = 5

    // Resume receipts and image installs are read from disk. Checking them for
    // every catalog entry on each streamed token put dozens of file reads on
    // the main thread per refresh. They are re-read when a download service
    // reports a change or the host asks for a refresh, with a short interval
    // as the backstop for a change nothing announced.
    private var diskFlagsDirty = true
    private var diskFlagsStamp: Date = .distantPast
    private var resumableReceiptIDs = Set<String>()
    private var installedImageIDs = Set<String>()
    private static let diskFlagsInterval: TimeInterval = 30
    private var metricsStamp: Date = .distantPast
    private static let metricsInterval: TimeInterval = 5
    /// Where each Hub download stood when this session first saw it running.
    private var transferStarts: [String: (bytes: Int64, date: Date)] = [:]

    private init() {
        // Start Lens in the mode of the saved prompt preset, so a finer preset
        // (e.g. Review code) isn't replaced by its mode's default on capture.
        let savedLens = LensMode.from(preset: LensPromptPreset.from(rawValue: AppSettings.shared.lensPromptPresetID))
        if let mode = ODLensMode(rawValue: savedLens.rawValue) { store.cameraMode = mode }
        // The store holds the closure; the closure must not hold the store's
        // owner strongly or the pair never deallocates.
        store.onAction = { [weak self] action in
            self?.handle(action)
        }
        store.endVoiceBeforeOperation = { [weak self] operation in
            guard let self else { return }
            self.voiceStartTask?.cancel()
            self.voiceStartTask = nil
            self.startingVoice = false
            self.store.voiceSessionPresented = false
            Task { @MainActor [weak self] in
                await VoiceConversationService.shared.stopAndRestoreSelection()
                guard let self else { return }
                self.refresh()
                self.store.requestExclusiveOperation(self.store.interruptionReason, perform: operation)
            }
        }
        // Searching chats reads every visible turn, not just the preview.
        store.transcriptMatches = { query in
            Set(ConversationStore.shared.conversations.lazy.filter { conversation in
                conversation.messages.contains {
                    ($0.role == "user" || $0.role == "assistant") && $0.content.localizedCaseInsensitiveContains(query)
                }
            }.map(\.id.uuidString))
        }
        store.transcriptMatchesAsync = { query in
            let snapshot: [(id: String, contents: [String])] = ConversationStore.shared.conversations.map { conversation in
                (
                    id: conversation.id.uuidString,
                    contents: conversation.messages.compactMap {
                        ($0.role == "user" || $0.role == "assistant") ? $0.content : nil
                    }
                )
            }
            return await Task.detached(priority: .userInitiated) {
                var matches = Set<String>()
                for item in snapshot {
                    if Task.isCancelled { return [] }
                    if item.contents.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
                        matches.insert(item.id)
                    }
                }
                return matches
            }.value
        }
        observeServices()
        refresh()
    }

    // MARK: - Observation

    /// Mirror the services the six screens read. Each `objectWillChange` is
    /// coalesced into one refresh per runloop turn so a streaming generation
    /// does not republish the whole snapshot per token.
    private func observeServices() {
        let publishers: [ObservableObjectPublisher] = [
            CodingAssistantService.shared.objectWillChange,
            APIProviderStore.shared.objectWillChange,
            ModelDownloadCenter.shared.objectWillChange,
            CoreAIModelStore.shared.objectWillChange,
            ClassifierModelStore.shared.objectWillChange,
            CoreAIInferenceService.shared.objectWillChange,
            CoreAIDownloadCenter.shared.objectWillChange,
            ConversationStore.shared.objectWillChange,
            VoiceService.shared.objectWillChange,
            VoiceService.shared.systemEngine.objectWillChange,
            VoiceSettingsStore.shared.objectWillChange,
            VoiceConversationService.shared.objectWillChange,
            VoiceAudioSessionManager.shared.objectWillChange,
            AppSettings.shared.objectWillChange,
            AssistantModelSettingsStore.shared.objectWillChange,
            ImageGenerationService.shared.objectWillChange,
            ParentalControlManager.shared.objectWillChange,
            PersonaStore.shared.objectWillChange,
        ]
        for publisher in publishers {
            publisher
                .sink { [weak self] _ in self?.scheduleRefresh() }
                .store(in: &bag)
        }
        // Only these change what the disk checks would find. Progress ticks do
        // not: a download's receipt changes when its state or file changes, and
        // an image model is installed or removed at the edges of a download.
        let images = ImageGenerationService.shared
        let diskChanges: [AnyPublisher<Void, Never>] = [
            ModelDownloadCenter.shared.receiptChanges.eraseToAnyPublisher(),
            images.installChanges.eraseToAnyPublisher(),
            images.$directDownloadProgress.map { Set($0.keys) }.removeDuplicates()
                .map { _ in () }.eraseToAnyPublisher(),
            images.$state.map { state -> Bool in
                if case .downloading = state { return true }
                return false
            }.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
        ]
        for publisher in diskChanges {
            publisher
                .sink { [weak self] in self?.diskFlagsDirty = true }
                .store(in: &bag)
        }
    }

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        Task { @MainActor [weak self] in
            self?.refreshScheduled = false
            self?.publishSnapshot()
        }
    }

    // MARK: - Snapshot

    /// Publish the app's real state onto the presentation store. A direct call
    /// may follow a change no service announced, so it re-reads the disk.
    func refresh() {
        diskFlagsDirty = true
        publishSnapshot()
    }

    private func assignIfChanged<Value: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<ODStore, Value>,
        _ value: Value
    ) {
        if store[keyPath: keyPath] != value {
            store[keyPath: keyPath] = value
        }
    }

    private func publishSnapshot() {
        let assistant = CodingAssistantService.shared
        let center = ModelDownloadCenter.shared
        let coreAIInstallations = CoreAIModelStore.shared.installations
        let coreAIDownloads = CoreAIDownloadCenter.shared.downloads
        let imageService = ImageGenerationService.shared
        let loc = LocalizationService.shared
        let isGenerating = assistant.state == .generating

        assignIfChanged(\.appearance, ODAppearancePreference(rawValue: AppSettings.shared.appearance) ?? .system)
        assignIfChanged(\.appSubtitle, loc.t("Your private AI workspace"))
        assignIfChanged(\.editionLabel, "MAX")
        assignIfChanged(
            \.executionLabel,
            assistant.activeExecutionLocation == .applePrivateCloud
                ? loc.t("Private Cloud")
                : assistant.activeExecutionLocation == .externalCloud ? loc.t("API provider") : loc.t("On-device")
        )

        // ── Models ───────────────────────────────────────────────────────
        if diskFlagsDirty || (!isGenerating && Date().timeIntervalSince(diskFlagsStamp) >= Self.diskFlagsInterval) {
            diskFlagsDirty = false
            diskFlagsStamp = Date()
            resumableReceiptIDs = Set(center.models.lazy
                .filter { $0.downloader?.hasResumableDownloadReceipt == true }.map(\.id))
            installedImageIDs = Set(ImageGenerationService.catalog.lazy
                .filter { imageService.isInstalled($0) }.map(\.id))
        }
        let modelsSig = center.models
            .map { "\($0.id):\($0.state):\($0.progress):\($0.currentFile):\($0.downloader?.isPreparingModel ?? false):\($0.totalBytes):\($0.declaredCategories.contains(.assistant)):\($0.declaredCategories.contains(.vlm)):\($0.supportsCategory(.assistant)):\($0.supportsCategory(.vlm)):\(resumableReceiptIDs.contains($0.id)):\($0.downloader?.isCancellingDownload ?? false)" }
            .joined(separator: "|") + "#" + coreAIInstallations
            .map { "\($0.assistantSelectionID):\($0.manifest.version):\($0.manifest.totalDownloadBytes)" }
            .joined(separator: "|") + "#" + coreAIDownloads
            .map { "\($0.id):\($0.state):\($0.progress)" }.joined(separator: "|")
            + "#" + ClassifierModelStore.shared.installedIDs.sorted().joined(separator: "|")
            + "#\(assistant.activeSelectionID)#\(assistant.activeModelName)#\(assistant.activeExecutionLocation)#\(assistant.selectedAPITarget?.provider.endpointHost ?? "")#\(AppSettings.shared.assistantModelID)#\(assistant.canGenerateSelectedTarget)"
            + "#" + ImageGenerationService.catalog
            .map { "\($0.id):\(installedImageIDs.contains($0.id)):\(imageService.directDownloadProgress[$0.id] ?? -1):\(imageService.directDownloadErrors[$0.id] ?? "")" }
            .joined(separator: "|")
            + "#" + InstalledModelRegistry.shared.records
            .map { "\($0.repoID):\($0.validationState.isActivatable):\($0.displayName)" }
            .joined(separator: "|")
        if modelsSig != modelsSignature {
            modelsSignature = modelsSig
            store.models = center.models.map { model in
                let interrupted = model.state == .idle && resumableReceiptIDs.contains(model.id)
                let failed: Bool = { if case .failed = model.state { return true }; return false }()
                let supportedKinds = Self.supportedKinds(for: model)
                let unsupported = model.isReady && supportedKinds.isEmpty
                    ? model.downloader.flatMap {
                        LocalModelRegistry.unsupportedTextRuntimeReason(in: $0.destination)
                            ?? LocalModelRegistry.unsupportedVisionRuntimeReason(in: $0.destination)
                    } : nil
                let unavailable = unsupported
                    ?? (model.platformCompatibility?.supportsCurrentPlatform == false
                        ? model.platformCompatibility?.detail : nil)
                return ODModel(
                    id: model.id,
                    name: model.displayName,
                    metadata: model.subtitle,
                    byteCount: model.totalBytes > 0 ? model.totalBytes : nil,
                    kind: Self.kind(for: model),
                    supportedKinds: supportedKinds,
                    declaredKinds: Self.declaredKinds(for: model),
                    isInstalled: model.isReady,
                    isDefault: model.supportsCategory(.assistant)
                        && LocalModelRegistry.assistantSelectionID(for: model) == AppSettings.shared.assistantModelID,
                    isSelectable: unavailable == nil && !supportedKinds.isEmpty,
                    unavailableReason: unavailable,
                    availableCommands: model.downloader?.isCancellingDownload == true ? [.details] : [.details, .configure] + (model.isReady ? [.delete] : [])
                        + (model.isReady && model.downloader?.destination != nil ? [.export] : [])
                        + (model.state.isActive ? [.pauseDownload, .cancelDownload] : [])
                        + (model.state == .paused ? [.download, .cancelDownload] : [])
                        + (interrupted || failed ? [.cancelDownload] : [])
                        + (!model.isReady && !model.state.isActive && model.state != .paused && model.downloader != nil ? [.download] : []),
                    downloadStatus: {
                        if model.downloader?.isCancellingDownload == true { return String(localized: "Canceling download") }
                        if model.downloader?.isPreparingModel == true {
                            return model.state.isActive ? "Preparing model" : "Preparation paused"
                        }
                        switch model.state {
                        case .paused: return "Paused"
                        case .enumerating: return "Preparing download"
                        case .downloading: return "Downloading"
                        case .failed: return "Download failed"
                        case .idle:
                            return interrupted ? "Interrupted" : nil
                        case .ready: return nil
                        }
                    }(),
                    downloadDetail: {
                        if case .failed(let message) = model.state { return message }
                        return model.downloader?.isPreparingModel == true ? model.currentFile : nil
                    }(),
                    downloadProgress: model.state == .downloading || model.state == .paused
                        || interrupted
                        ? (model.progress.isFinite ? min(1, max(0, model.progress)) : nil)
                        : nil,
                    estimatedMemoryBytes: model.approxRAMBytes.flatMap { $0 > 0 ? $0 : nil },
                    isDownloadPaused: model.state == .paused || interrupted
                        || (model.downloader?.isPreparingModel == true && !model.state.isActive),
                    isDownloadFailed: failed,
                    summary: model.longDescription ?? Self.modelSummary(for: model),
                    vendor: model.vendor.rawValue,
                    badges: Self.modelBadges(for: model),
                    downloadSizeLabel: model.sizeLabel,
                    downloadTransferLabel: transferLabel(for: model)
                )
            }
            store.models += CoreAIModelLibrary.catalog.map { pack in
                let download = coreAIDownloads.first { $0.id == pack.id }
                var entry = CoreAIModelLibrary.entry(
                    for: pack,
                    isInstalled: coreAIInstallations.contains { $0.id == pack.id },
                    isDefault: pack.assistantSelectionID == AppSettings.shared.assistantModelID,
                    transfer: download.flatMap(Self.coreAITransfer)
                )
                if let download, case .failed(let message) = download.state { entry.downloadDetail = message }
                return entry
            }
            store.models += ClassifierCatalog.models.map { pack in
                let download = coreAIDownloads.first { $0.id == pack.selectionID }
                var entry = ClassifierModelLibrary.entry(for: pack,
                    installed: ClassifierModelStore.shared.installedIDs.contains(pack.selectionID),
                    transfer: download.flatMap(Self.coreAITransfer))
                if let download, case .failed(let message) = download.state { entry.downloadDetail = message }
                return entry
            }
            // Imported packs have no curated catalog identity. Keep them visible
            // and preserve the classification flag recorded by validation.
            store.models += coreAIInstallations.filter {
                CoreAIZooCatalog.model(forSelectionID: $0.assistantSelectionID) == nil
            }.map { installed in
                let isChat = installed.assistantModel != nil
                let kind: ODModelKind = installed.manifest.capabilities.classification == true
                    ? .classifier : (isChat ? .language : (installed.manifest.capabilities.imageInput ? .vision : .utility))
                return ODModel(
                    id: installed.assistantSelectionID, name: installed.manifest.displayName,
                    metadata: "Core AI · imported on this device", byteCount: installed.manifest.totalDownloadBytes,
                    kind: kind, supportedKinds: isChat ? [.language] : (kind == .classifier ? [.classifier] : []), declaredKinds: [kind],
                    isDefault: isChat && installed.assistantSelectionID == AppSettings.shared.assistantModelID,
                    isSelectable: isChat || kind == .classifier, availableCommands: [.details, .delete],
                    estimatedMemoryBytes: installed.assistantModel?.approxRAMBytes,
                    summary: kind == .classifier ? "Typed decisions · imported encoder" : "On-device Core AI pack",
                    vendor: installed.manifest.modelFamily, badges: ["Core AI", kind.title]
                )
            }
            // Image models download through ImageGenerationService, but they
            // belong on the same Models page as every other model.
            store.models += ImageGenerationService.catalog.map { model in
                ODImageModelLibrary.entry(
                    id: model.id, name: model.displayName, subtitle: model.subtitle, sizeLabel: model.sizeLabel,
                    estimatedMemoryBytes: model.approxRAMBytes, isInstalled: installedImageIDs.contains(model.id),
                    downloadProgress: imageService.directDownloadProgress[model.id],
                    downloadError: imageService.directDownloadErrors[model.id]
                )
            }
            // Installed-registry overlay. The chat and per-model pickers read
            // `InstalledModelRegistry` directly, so every valid on-disk record
            // must also reach this library — otherwise a model selectable in
            // Chat stayed invisible under Models → On device. This covers
            // folders copied through Files, records adopted by
            // `reconcileWithDisk`, and entries whose catalog row never left
            // `.idle` (e.g. a preset folder whose downloader allowlist does
            // not match the files on disk).
            store.models += InstalledModelRegistry.shared.records.compactMap { record -> ODModel? in
                guard record.validationState.isActivatable else { return nil }
                guard record.engine == .mlx || record.engine == .llamaCpp
                    || (record.engine == .edge0MLX
                        && Edge0ModelFamily.resolve(repoID: record.repoID) != nil)
                else { return nil }
                if let preset = AssistantModelCatalog.preset(repoID: record.repoID, directory: record.localURL),
                   store.models.contains(where: { $0.id == preset.id && $0.isInstalled }) {
                    return nil
                }
                let recordPath = ModelStoragePaths.normalizedComparisonPath(record.localURL.path)
                let covered = center.models.contains { model in
                    model.isReady && (model.sourceRepoID.caseInsensitiveCompare(record.repoID) == .orderedSame
                        || model.id.caseInsensitiveCompare(record.repoID) == .orderedSame
                        || model.downloader.map { ModelStoragePaths.normalizedComparisonPath($0.destination.path) == recordPath } == true)
                }
                if covered { return nil }
                let supportsChat = LocalModelRegistry.supportsAssistant(in: record.localURL)
                let category = LocalModelRegistry.category(in: record.localURL)
                let kind: ODModelKind = supportsChat ? .language
                    : (category == .vlm ? .vision : Self.kind(for: category))
                let unsupported = supportsChat
                    ? LocalModelRegistry.unsupportedTextRuntimeReason(in: record.localURL)
                    : nil
                let selectionIDs: Set<String> = [
                    LocalModelRegistry.assistantSelectionID(for: record.repoID, origin: .imported),
                    LocalModelRegistry.assistantSelectionID(for: record.repoID, origin: .downloaded),
                    LocalModelRegistry.assistantSelectionID(for: record.repoID, origin: .custom),
                ]
                let isDefault = supportsChat && (assistant.activeModel.repoID.caseInsensitiveCompare(record.repoID) == .orderedSame
                    || selectionIDs.contains(assistant.activeSelectionID))
                return ODModel(
                    id: record.repoID,
                    name: record.displayName,
                    metadata: "\(record.engine.label) · \(record.quantization ?? "unknown") · on disk",
                    byteCount: record.downloadBytes > 0 ? record.downloadBytes : nil,
                    kind: kind,
                    supportedKinds: [kind],
                    declaredKinds: [kind],
                    isInstalled: true,
                    isDefault: isDefault,
                    isSelectable: unsupported == nil && kind != .classifier,
                    unavailableReason: unsupported,
                    availableCommands: [.details, .configure, .delete, .export],
                    summary: "On-device model found in storage",
                    vendor: ModelVendor.infer(from: record.repoID).rawValue,
                    badges: [record.engine.label],
                    downloadSizeLabel: record.downloadBytes > 0 ? record.downloadBytes.formattedBytes : "—"
                )
            }
        }

        // Selection is the user's pick; residency is what the runtime holds.
        // They are deliberately different values and the Models screen shows
        // both, so neither may be derived from the other.
        let activePresentationID = center.models.first {
            $0.supportsCategory(.assistant) && LocalModelRegistry.assistantSelectionID(for: $0) == assistant.activeSelectionID
        }?.id ?? assistant.activeSelectionID
        if !store.models.contains(where: { $0.id == activePresentationID }) {
            let activeVendor: String? = switch assistant.activeExecutionLocation {
            case .applePrivateCloud, .localSystem:
                "apple"
            case .externalCloud:
                assistant.selectedAPITarget?.provider.kind.rawValue
            case .localDownloaded, .localCoreAI:
                ModelVendor.infer(from: assistant.activeModel.repoID).rawValue
            }
            store.models.append(ODModel(id: activePresentationID, name: assistant.activeModelName,
                metadata: assistant.activeExecutionLocation == .applePrivateCloud ? "Apple Private Cloud"
                    : assistant.activeExecutionLocation == .externalCloud ? "API · \(assistant.selectedAPITarget?.provider.endpointHost ?? "Unavailable")" : "Selected assistant",
                kind: .language, isInstalled: assistant.canGenerateSelectedTarget,
                isDefault: assistant.activeSelectionID == AppSettings.shared.assistantModelID,
                availableCommands: [.configure], isLibraryEntry: false,
                vendor: activeVendor))
        }
        assignIfChanged(\.selectedModelID, activePresentationID)
        // The composer's reasoning switch exists only when the local model's
        // own template reads it; the value is the per-model/app preference.
        assignIfChanged(
            \.thinkingEnabled,
            assistant.activeExecutionLocation != .applePrivateCloud
                && assistant.activeThinkingSwitch
                ? assistant.effectiveGenerationSettings.thinkingEnabled : nil
        )
        // Refresh runs per token while streaming; publish only real changes.
        let personaStore = PersonaStore.shared
        let personas = personaStore.personas.map {
            ODPersona(id: $0.id, name: $0.name, subtitle: $0.subtitle, symbol: $0.icon)
        }
        assignIfChanged(\.personas, personas)
        assignIfChanged(\.selectedPersonaID, personaStore.active.id)
        assignIfChanged(\.loadedModelID, !assistant.activeExecutionLocation.isCloud && Self.isResident(assistant.state) ? activePresentationID : nil)
        assignIfChanged(\.modelPhase, Self.phase(for: assistant))

        // ── Metrics — measured, never invented ───────────────────────────
        let modelStorageBytes = center.totalStorageUsed + coreAIInstallations.reduce(0) { $0 + max(0, $1.manifest.totalDownloadBytes) }
            + ClassifierModelStore.shared.storageBytes
        let shouldRefreshMetrics = store.selectedTab == .device
            || store.metrics.memoryLabel == nil
            || (!isGenerating && Date().timeIntervalSince(metricsStamp) >= Self.metricsInterval)
        if shouldRefreshMetrics {
            metricsStamp = Date()
            assignIfChanged(\.metrics, ODDeviceMetrics(
                memoryLabel: Self.memoryLabel(),
                thermalLabel: Self.thermalLabel(loc),
                modelStorageBytes: modelStorageBytes,
                diskFreeBytes: cachedDiskFree(),
                diskTotalBytes: Self.totalDiskBytes
            ))
        } else {
            assignIfChanged(\.metrics, ODDeviceMetrics(
                memoryLabel: store.metrics.memoryLabel,
                thermalLabel: store.metrics.thermalLabel,
                modelStorageBytes: modelStorageBytes,
                diskFreeBytes: store.metrics.diskFreeBytes,
                diskTotalBytes: Self.totalDiskBytes
            ))
        }

        // ── Conversations ────────────────────────────────────────────────
        let allConversations = ConversationStore.shared.conversations
        let convSig = "\(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)#\(allConversations.count)#"
            + allConversations.map { "\($0.id.uuidString):\($0.updatedAt.timeIntervalSince1970):\($0.isPinned == true):\($0.title)" }.joined(separator: "|")
        if convSig != conversationsSignature {
            conversationsSignature = convSig
            store.recentConversations = allConversations
                .sorted { $0.updatedAt > $1.updatedAt }
                .map { convo in
                    ODRecentConversation(
                        id: convo.id.uuidString,
                        title: convo.title.isEmpty ? loc.t("Untitled") : convo.title,
                        subtitle: Self.lastLine(convo) ?? "",
                        dateLabel: ODPresentation.conversationDate(convo.updatedAt),
                        isPinned: convo.isPinned ?? false,
                        updatedAt: convo.updatedAt
                    )
                }
        }

        // ── Voice ────────────────────────────────────────────────────────
        let voice = VoiceService.shared
        let voiceSettings = VoiceSettingsStore.shared
        // Rebuilt only when what `availableVoicesForCurrentEngine` returns can
        // change: the selected engine, whether it is loaded (until it is, the
        // Apple voices stand in), and Apple's voice snapshot, which arrives
        // after launch. Keying on the running engine alone kept the empty
        // pre-snapshot list forever.
        let voicesKey = "\(voiceSettings.selectedEngine.rawValue)|\(voice.isPreferredEngineReady)|\(voice.systemEngine.voicesVersion)"
        if voicesKey != voicesSignature {
            voicesSignature = voicesKey
            store.voices = voice.availableVoicesForCurrentEngine.map { option in
                ODVoice(
                    id: option.id,
                    name: option.name,
                    locale: Self.regionLabel(option.locale),
                    language: Self.languageLabel(option.locale)
                )
            }
        }
        assignIfChanged(\.selectedVoiceID, voiceSettings.selectedVoiceID)
        assignIfChanged(\.voiceEngineName, voice.currentEngineKind.displayName)
        assignIfChanged(\.voicePreviewID, voice.isPlaying ? previewVoiceID : nil)
        if !voice.isPlaying { previewVoiceID = nil }

        let conversation = VoiceConversationService.shared
        assignIfChanged(\.voicePhase, (startingVoice || conversation.isStarting) ? .preparing : conversation.isInterrupted ? .interrupted : Self.voicePhase(conversation.phase))
        // Existence, not presentation. Minimising must not end the session and
        // returning must not start a second one, so `voiceSessionPresented` is
        // owned by the UI and only cleared when the runtime really ends.
        let sessionRunning = conversation.hasSession
        assignIfChanged(\.voiceSessionActive, sessionRunning)
        if !sessionRunning && conversation.phase == .idle && !startingVoice {
            assignIfChanged(\.voiceSessionPresented, false)
        }

        // A cold multi-GB model can take a while before the first reply; say
        // so instead of a bare "Thinking".
        if sessionRunning, case .loading(let message) = assistant.state {
            assignIfChanged(\.voiceSessionNotice, message)
        } else {
            assignIfChanged(\.voiceSessionNotice, nil)
        }
        assignIfChanged(\.speakerEnabled, AppSettings.shared.voiceAnswerEnabled)
        assignIfChanged(\.microphoneEnabled, sessionRunning && !conversation.microphoneMuted)
        assignIfChanged(\.microphoneCapturing, conversation.isCapturingInput)
        assignIfChanged(\.voiceTranscript, conversation.presentationMessages.map {
            ODMessage(id: $0.id, role: $0.role == .user ? .user : .assistant, text: $0.content)
        })
        // Not resident does not mean not installed. Start performs the existing
        // engine load and permission preflight; do not mislabel a cold engine.
        let preferredVoiceState: VoiceModelState = switch voiceSettings.selectedEngine {
        case .appleSystem: .ready
        case .kittenTTS: voice.kittenState
        case .kokoro: voice.kokoroState
        case .lfm3Omni: voice.omniState
        case .supertonic: voice.supertonicState
        case .paradee: voice.paradeeState
        }
        switch preferredVoiceState {
        case .ready: assignIfChanged(\.voiceAvailabilityMessage, nil)
        case .unloaded:
            assignIfChanged(\.voiceAvailabilityMessage, "Start to prepare your voice engine. Manage its download in Voice setup.")
        case .loading:
            assignIfChanged(\.voiceAvailabilityMessage, "Preparing your selected voice engine.")
        case .failed:
            assignIfChanged(\.voiceAvailabilityMessage, "The voice engine couldn’t load. Start to retry, or check Voice setup.")
        }
        assignIfChanged(\.audioRouteName, VoiceAudioSessionManager.shared.route.displayName)

        // ── Lens ─────────────────────────────────────────────────────────
        assignIfChanged(\.lensModelName, Self.lensModelName(loc))
        let visionID = AppSettings.shared.cameraVisualModelID
        let selectedVision = center.models.first { $0.id == visionID || $0.sourceRepoID == visionID }
        let lensSignature = "\(visionID)#\(modelsSig)"
        if lensSignature != lensInstallSignature {
            lensInstallSignature = lensSignature
            // FastVLM requires both decoder weights and its separate Core ML encoder.
            // Installation is independent from whether the runtime has been loaded.
            if LocalModelRegistry.isDefaultVisionSelection(visionID) {
                let installation = FastVLMService.installStatus()
                assignIfChanged(\.lensModelInstalled, installation.isFullyInstalled)
                assignIfChanged(\.lensModelStatus, installation.isFullyInstalled
                    ? "Installed vision model" : "FastVLM · \(installation.shortLabel)")
            } else {
                // Use the same strict per-backend runnability check the
                // vision picker uses. `DownloadableModel.isReady` only
                // reflects the HF downloader's own file heuristic, so a
                // staged GGUF pair (or any layout the downloader reads
                // differently) showed "active" in the picker while Lens
                // still claimed no model was installed.
                let runStatus = selectedVision.map { VisualModelInstallStatus.runStatus(for: $0) }
                let installed = runStatus?.isReady == true
                assignIfChanged(\.lensModelInstalled, installed)
                if installed {
                    assignIfChanged(\.lensModelStatus, "Installed vision model")
                } else if case .partial(let why) = runStatus {
                    assignIfChanged(\.lensModelStatus, why)
                } else {
                    assignIfChanged(\.lensModelStatus, "Vision model required · Choose a model")
                }
            }
        }

        assignIfChanged(\.imageResultURL, imageService.resultURL)
        assignIfChanged(\.imageResultPrompt, imageService.resultPrompt)
        assignIfChanged(\.selectedImageModelID, imageService.selectedModelID)
        if imageService.isWorking {
            assignIfChanged(\.imagePhase, .generating(step: imageService.statusMessage))
        } else if case .failed(let message) = imageService.state {
            assignIfChanged(\.imagePhase, .failed(message: message))
        } else {
            assignIfChanged(\.imagePhase, .idle)
        }

        // ── Capabilities — real availability only ────────────────────────
        var caps = ODCapabilities()
        assignIfChanged(\.imageGenerationRestriction, ParentalControlManager.shared.imageGenerationRestriction)
        caps.canGenerateImages = routesInstalled && !imageService.isWorking
            && !ParentalControlManager.shared.blocksImageGeneration
        caps.canCancelImageGeneration = imageService.isWorking && !imageService.isCancelling
        caps.canManageStorage = routesInstalled
        caps.canConfigureApp = routesInstalled
        caps.canSelectLensModel = routesInstalled
        caps.canRecordLensClips = routesInstalled && LFM3Catalog.isEnabled && LFM3Catalog.omniRuntimeAvailable
        caps.canMinimizeVoiceSession = true
        caps.canControlMicrophone = true
        caps.canControlSpeaker = true
        caps.canStopGeneration = chatAction != nil
        caps.canRemoveAttachments = chatAction != nil
        caps.canSendAttachments = chatAction != nil && assistant.canGenerateSelectedTarget
        caps.canLoadModels = routesInstalled && !center.models.isEmpty
        caps.canSendMessages = chatAction != nil && assistant.canGenerateSelectedTarget
        caps.canAddAttachments = chatAction != nil
        caps.canStartVoice = routesInstalled && !store.voices.isEmpty && !startingVoice
        caps.canPreviewVoices = !store.voices.isEmpty && !sessionRunning
        caps.canSelectEngine = routesInstalled
        // AVRoutePickerView can only be presented by its own tap; there is no
        // programmatic entry. The route is shown as state, not offered as a
        // control that would do nothing.
        caps.canSelectAudioRoute = false
        // A still can be reviewed before choosing/installing its analysis model.
        caps.canCapture = routesInstalled && !store.cameraNeedsSettings && !store.lensIsAnalyzing
        caps.canCancelLensAnalysis = routesInstalled && store.lensIsAnalyzing
        caps.canChoosePhoto = routesInstalled && !store.lensIsAnalyzing
        // No front/back flip exists in CameraService; the affordance stays
        // disabled rather than appearing and doing nothing.
        caps.canSwitchCamera = false
        caps.canConfigureLens = routesInstalled
        caps.canViewLensHistory = routesInstalled
        caps.canShowHistory = routesInstalled && !ConversationStore.shared.conversations.isEmpty
        caps.canOpenUserGuide = routesInstalled
        caps.canPinConversations = routesInstalled
        caps.canOpenMacBridge = false
        caps.canOpenAPIServer = routesInstalled
        caps.canOpenCodeWorkspace = routesInstalled
        caps.modelCommands = [.details, .configure, .export, .delete]
        assignIfChanged(\.capabilities, caps)
    }

    /// Closing a session while permission or engine preparation is pending
    /// must not leave a later task free to open the microphone.
    func cancelPendingVoiceStart() {
        guard startingVoice else { return }
        voiceStartTask?.cancel()
        voiceStartTask = nil
        startingVoice = false
        VoiceConversationService.shared.stop()
        store.voiceSessionPresented = false
        refresh()
    }

    /// "1.2 GB / 4.7 GB · ~4 min" for a Hub download in flight. Formatted by
    /// the system, so it needs no translation.
    private func transferLabel(for model: DownloadableModel) -> String? {
        let done = model.downloadedBytes, total = model.totalBytes
        guard model.state == .downloading, model.downloader?.isPreparingModel != true, total > 0 else {
            transferStarts[model.id] = nil
            return nil
        }
        let start = transferStarts[model.id] ?? (done, Date())
        transferStarts[model.id] = start
        var label = "\(done.formattedBytes) / \(total.formattedBytes)"
        let elapsed = Date().timeIntervalSince(start.date)
        // ponytail: average rate since this session first saw the download.
        // Use a moving average if the estimate turns out jumpy.
        if elapsed >= 5, done > start.bytes, total > done {
            let secondsLeft = Double(total - done) * elapsed / Double(done - start.bytes)
            if secondsLeft.isFinite {
                label += " · ~" + Duration.seconds(max(60, secondsLeft))
                    .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 2))
            }
        }
        return label
    }

    private func cachedDiskFree() -> Int64? {
        if let cached = diskFreeCache,
           Date().timeIntervalSince(diskFreeStamp) < Self.diskFreeInterval {
            return cached
        }
        let value = HFModelDownloadManager.freeDiskBytes()
        diskFreeCache = value
        diskFreeStamp = Date()
        return value
    }

    // MARK: - Intent

    /// The lens preview can fail in ways only the host can see: camera access
    /// denied, no capture device, or a session that refused to configure.
    /// `CameraService` is created by ContentView rather than being a singleton,
    /// so this adapter cannot pull the state — the host pushes it, and
    /// capabilities carry the result to the Lens.
    func noteCameraState(_ error: CameraError?) {
        let loc = LocalizationService.shared
        switch error {
        case .permissionDenied:
            store.lensStatusMessage = loc.t(
                "Camera access is off. Turn it on to use the Lens."
            )
            store.cameraNeedsSettings = true
        case .deviceUnavailable:
            store.lensStatusMessage = loc.t(
                "No camera is available on this device."
            )
            store.cameraNeedsSettings = false
        case .configurationFailed:
            store.lensStatusMessage = loc.t(
                "The camera could not start. Close other apps using it and try again."
            )
            store.cameraNeedsSettings = false
        case nil:
            store.lensStatusMessage = nil
            store.cameraNeedsSettings = false
        }
    }

    /// Shared thinking persistence used by both the chat composer and Settings.
    /// A saved per-model profile or publisher-default model stores an override;
    /// otherwise updates the app-wide preference.
    static func setThinkingEnabled(_ enabled: Bool) {
        let assistant = CodingAssistantService.shared
        let repoID = assistant.activeModel.repoID
        let supportsThinking = assistant.activeThinkingSwitch
        if var profile = AssistantModelSettingsStore.shared.settings(for: repoID) {
            profile.thinkingEnabled = enabled
            AssistantModelSettingsStore.shared.save(
                profile, for: repoID, supportsThinking: supportsThinking
            )
        } else if var publisher = AssistantModelGenerationSettings.publisherDefaults(
            for: repoID,
            from: AppSettings.shared,
            supportsThinking: supportsThinking
        ) {
            publisher.thinkingEnabled = enabled
            AssistantModelSettingsStore.shared.save(
                publisher, for: repoID, supportsThinking: supportsThinking
            )
        } else {
            AppSettings.shared.assistantThinking = enabled
        }
        assistant.refreshGGUFSystemPrewarmIfIdle()
    }

    private func handle(_ action: ODAction) {
        switch action {
        case .setConversationPinned(let id, let pinned):
            guard let uuid = UUID(uuidString: id) else { return }
            ConversationStore.shared.setPinned(pinned, for: uuid)
            refresh()
        case .renameConversation(let id, let title):
            guard let uuid = UUID(uuidString: id) else { return }
            ConversationStore.shared.setTitle(title, for: uuid)
            refresh()
        case .openMacBridge:
            routes.openMacBridge()
        case .openSettings:
            routes.openSettings()

        case .openUserGuide(let topic):
            routes.openUserGuide(topic)

        case .openModelPicker:
            routes.openModelPicker()

        case .openDiscovery:
            routes.openDiscovery()

        case .importModel:
            routes.importModel()

        case .scanLocalModels:
            routes.scanLocalModels()

        case .showModelDownloads:
            routes.showModelDownloads()

        case .openCoreAIPacks:
            routes.openCoreAIPacks()

        case .manageStorage:
            routes.manageStorage()

        case .loadModel(let id):
            loadModel(id, in: nil)

        case .selectPersona(let id):
            // Applies from the next reply: the system prompt is rebuilt per reply.
            PersonaStore.shared.setActive(id)
            refresh()

        case .setThinking(let enabled):
            Self.setThinkingEnabled(enabled)
            refresh()

        case .loadModelInWorkspace(let id, let kind):
            loadModel(id, in: kind)

        case .modelAction(let modelID, let command):
            routes.modelCommand(modelID, command)

        case .quickStart(let quick):
            if quick == .createImage {
                routes.openImageGeneration()
            } else {
                routes.quickStart(quick)
            }

        case .openConversation(let id):
            guard let uuid = UUID(uuidString: id) else { return }
            routes.openConversation(uuid)

        case .showHistory:
            routes.openHistory()

        case .newConversation:
            routes.startNewChat()

        case .sendMessage, .sendMessageWithAttachments, .removeAttachment, .stopGeneration, .addAttachment:
            chatAction?(action)

        case .openImageModelPicker:
            routes.openImageGeneration()
        case .generateImage(let prompt, let modelID):
            let service = ImageGenerationService.shared
            guard !service.isWorking else { return }
            service.select(modelID)
            service.generate(prompt: prompt)
        case .cancelImageGeneration:
            ImageGenerationService.shared.cancel()

        case .selectVoice(let id):
            VoiceSettingsStore.shared.selectVoice(id)

        case .previewVoice(let id):
            guard !store.voiceSessionActive else { return }
            previewVoiceID = id
            let name = store.voices.first { $0.id == id }?.name ?? ""
            VoiceService.shared.speak(
                String(format: LocalizationService.shared.t("Hi, I'm %@. This is how I sound."), name),
                previewVoiceID: id
            )

        case .stopVoicePreview:
            guard previewVoiceID != nil else { return }
            VoiceService.shared.stop()
            previewVoiceID = nil

        case .selectEngine:
            routes.selectEngine()

        case .beginVoiceSession:
            guard !startingVoice else { return }
            if store.voiceSessionActive { store.voiceSessionPresented = true; return }
            VoiceService.shared.stop()
            previewVoiceID = nil
            startingVoice = true
            store.voicePhase = .preparing
            store.voiceSessionPresented = true
            voiceStartTask = Task {
                _ = await VoiceConversationService.shared.start()
                guard !Task.isCancelled else { return }
                voiceStartTask = nil
                startingVoice = false
                refresh()
            }

        case .endVoiceSession:
            cancelPendingVoiceStart()
            routes.endVoiceSession()
            refresh()

        case .setSpeakerEnabled(let enabled):
            // Output and capture are independent: muting the speaker must not
            // stop the microphone.
            AppSettings.shared.voiceAnswerEnabled = enabled
            SpeechPlaybackCoordinator.shared.setMuted(!enabled)

        case .setMicrophoneEnabled(let enabled):
            VoiceConversationService.shared.setMicrophoneMuted(!enabled)

        case .selectAudioRoute:
            routes.selectAudioRoute()

        case .capture(let mode, let question):
            routes.capture(mode, question)

        case .analyzeLens: routes.analyzeLens()
        case .retakeLens: routes.retakeLens()
        case .cancelLensAnalysis:
            routes.cancelLensAnalysis()

        case .openCameraSettings:
            routes.openCameraSettings()

        case .openPhotoLibrary:
            routes.openPhotoLibrary()

        case .switchCamera:
            routes.switchCamera()

        case .showLensOptions:
            routes.showLensOptions()
        case .showLensHistory:
            routes.showLensHistory()

        case .selectLensModel:
            routes.selectLensModel()
        }
    }

    private func loadModel(_ id: String, in requestedKind: ODModelKind?) {
        if let classifier = ClassifierCatalog.model(id: id) {
            guard ClassifierModelStore.shared.installedIDs.contains(classifier.selectionID) else {
                CoreAIDownloadCenter.shared.start(classifier: classifier); return
            }
            let controller = CoreAIClassifierHost.workbench
            guard !controller.phase.busy else { return }
            controller.selectedModelID = classifier.selectionID
            store.secondaryRoute = nil; store.selectedTab = .classifiers
            controller.startActivation()
            return
        }
        if let image = ImageGenerationService.model(forID: id) {
            let service = ImageGenerationService.shared
            if !service.isInstalled(image) { service.startDownload(image) }
            service.select(id)
            store.secondaryRoute = .imageStudio
            return
        }
        if let installed = CoreAIModelStore.shared.installedModel(id: id) {
            if installed.manifest.capabilities.classification == true || CoreAIZooCatalog.model(forSelectionID: id)?.category == .classifier {
                let controller = CoreAIClassifierHost.workbench
                controller.selectedModelID = installed.assistantSelectionID
                store.secondaryRoute = nil
                store.selectedTab = .classifiers
                controller.startActivation()
                return
            }
            guard requestedKind == nil || requestedKind == .language,
                  let selection = installed.assistantModel else {
                routes.openCoreAIPacks()
                return
            }
            store.secondaryRoute = nil
            store.selectedTab = .chat
            Task { await CodingAssistantService.shared.switchTo(selection, persistAsDefault: true) }
            return
        }

        guard let model = ModelDownloadCenter.shared.models.first(where: { $0.id == id }) else {
            routes.openModelPicker()
            return
        }
        guard model.isReady else { model.start(); return }
        guard model.platformCompatibility?.supportsCurrentPlatform ?? true else {
            ToastCenter.shared.error("Model not supported on this device",
                                     detail: model.platformCompatibility?.detail ?? "")
            return
        }
        let kind = requestedKind ?? Self.kind(for: model)
        switch kind {
        case .language:
            guard model.supportsCategory(.assistant) else { routes.openModelPicker(); return }
            let presetID = AssistantModelCatalog.preset(id: model.id, repoID: model.sourceRepoID)?.id
            guard let selection = AssistantModelCatalog.selection(
                forStoredID: presetID ?? LocalModelRegistry.assistantSelectionID(for: model)
            ) else {
                routes.openModelPicker()
                return
            }
            store.secondaryRoute = nil
            store.selectedTab = .chat
            Task { await CodingAssistantService.shared.switchTo(selection, persistAsDefault: true) }
        case .vision:
            guard model.supportsCategory(.vlm) else { routes.selectLensModel(); return }
            if let reason = model.downloader.flatMap({
                LocalModelRegistry.unsupportedVisionRuntimeReason(in: $0.destination)
            }) {
                ToastCenter.shared.error("Model runtime unavailable", detail: reason)
                return
            }
            let repoID = model.sourceRepoID.isEmpty ? model.id : model.sourceRepoID
            Task { @MainActor in
                if await VisualModelPickerView.applySelection(repoID) {
                    store.secondaryRoute = nil
                    store.selectedTab = .lens
                }
            }
        case .voice:
            routes.selectEngine()
        case .image:
            ImageGenerationService.shared.select(
                model.sourceRepoID.isEmpty ? model.id : model.sourceRepoID
            )
            store.secondaryRoute = .imageStudio
        case .utility:
            if LFM3Catalog.isDrafter(model.sourceRepoID) {
                ToastCenter.shared.info("Companion drafter", detail: "Activates automatically when its matching LFM3 model runs on GPU.")
            } else if Qwen4Catalog.isDrafter(model.sourceRepoID) {
                ToastCenter.shared.info("Companion drafter", detail: "Activates automatically when a Qwen4 35B model runs on GPU.")
            } else {
                routes.openCoreAIPacks()
            }
        case .classifier:
            routes.openCoreAIPacks()
        }
    }

    private static func coreAITransfer(_ manager: CoreAIHFDownloadManager) -> CoreAIModelLibrary.Transfer? {
        switch manager.state {
        case .idle, .ready: return nil
        case .enumerating: return .preparing
        case .downloading: return .downloading(manager.progress)
        case .paused: return .paused(manager.progress)
        case .installing: return .installing
        case .failed: return .failed
        }
    }

    // MARK: - Derivations

    private static func isResident(_ state: CodingAssistantService.ServiceState) -> Bool {
        switch state {
        case .ready, .generating: return true
        default: return false
        }
    }

    private static func phase(for assistant: CodingAssistantService) -> ODModelPhase {
        if assistant.activeExecutionLocation == .externalCloud {
            if case .failed(let message) = assistant.apiProviderGenerationState { return .failed(message: message) }
            return assistant.canGenerateSelectedTarget || assistant.isGeneratingSelectedTarget ? .ready : .unloaded
        }
        switch assistant.state {
        case .ready, .generating:
            return .ready
        case .loading(let message):
            return .preparing(step: message.isEmpty
                              ? LocalizationService.shared.t("Staging model weights")
                              : message)
        case .failed(let message):
            // A cancelled load is not a fault; it reports as `.failed` but must
            // not be surfaced as one.
            return assistant.isFailed ? .failed(message: message) : .unloaded
        case .unloaded:
            return .unloaded
        }
    }

    private static func voicePhase(_ phase: VoiceConversationService.Phase) -> ODVoicePhase {
        switch phase {
        case .idle:                return .idle
        case .listening:           return .listening
        case .thinking:            return .thinking
        case .speaking:            return .speaking
        case .failed(let message): return .failed(message: message)
        }
    }

    private static func isListening(_ phase: VoiceConversationService.Phase) -> Bool {
        phase == .listening
    }

    /// Chat first. A unified text+vision pack is filed under `.vlm` whenever
    /// its config.json carries a vision tower, but a pack that can chat is an
    /// Assistant model that can also see: "Use", "Open Chat" and Chat's
    /// readiness all key off this kind. Lens stays reachable via
    /// `supportedKinds`. A pack declaring text it cannot run yet (Bonsai 2)
    /// still reads as an Assistant model, so it never lands in Lens.
    static func kind(for model: DownloadableModel) -> ODModelKind {
        if model.supportsCategory(.assistant) { return .language }
        if model.supportsCategory(.vlm) { return .vision }
        if model.declaredCategories.contains(.assistant) { return .language }
        return kind(for: model.category)
    }

    private static func kind(for category: DownloadableModel.Category) -> ODModelKind {
        switch category {
        case .assistant: return .language
        case .vlm:       return .vision
        case .voice:     return .voice
        case .imageGen:  return .image
        case .utility:   return .utility
        }
    }

    private static func declaredKinds(for model: DownloadableModel) -> Set<ODModelKind> {
        Set(model.declaredCategories.map(kind(for:)))
    }

    private static func supportedKinds(for model: DownloadableModel) -> Set<ODModelKind> {
        Set(model.supportedCategories.map(kind(for:)))
    }

    private static func modelSummary(for model: DownloadableModel) -> String {
        switch model.id {
        case "qwen2.5-coder-1.5b": return "Fast for chat and code. A reliable first model."
        case "qwen3-4b": return "Stronger reasoning for chat and code."
        case "llama-3.2-3b": return "A versatile, general-purpose chat model."
        default: return model.subtitle
        }
    }

    static func modelBadges(for model: DownloadableModel) -> [String] {
        if LFM3Catalog.isDrafter(model.sourceRepoID) || Qwen4Catalog.isDrafter(model.sourceRepoID) {
            return model.capabilities.contains(.vision) ? ["DFlash2 Drafter", "Vision"] : ["DFlash2 Drafter"]
        }
        let priority: [ModelCapability] = [.recommended, .best, .vision, .thinking, .fast, .coder, .multilingual, .newRelease]
        let prioritized = priority.filter { model.capabilities.contains($0) }.map(\.label)
        if LFM3Catalog.drafter(forTarget: model.sourceRepoID) != nil
            || Qwen4Catalog.drafter(forTarget: model.sourceRepoID) != nil {
            let dflashTargetPriority: [ModelCapability] = [.vision, .recommended, .best, .thinking, .fast, .coder, .multilingual, .newRelease]
            let targetPrioritized = dflashTargetPriority.filter { model.capabilities.contains($0) }.map(\.label)
            return ["DFlash2"] + Array(targetPrioritized.prefix(1))
        }
        return Array(prioritized.prefix(2))
    }

    private static func memoryLabel() -> String? {
        let used = MemoryAdvisor.physFootprint
        guard used > 0 else { return nil }
        return used.formattedBytes
    }

    private static func thermalLabel(_ loc: LocalizationService) -> String? {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:  return loc.t("Normal")
        case .fair:     return loc.t("Fair")
        case .serious:  return loc.t("Elevated")
        case .critical: return loc.t("Critical")
        @unknown default: return nil
        }
    }

    private static func lensModelName(_ loc: LocalizationService) -> String {
        let stored = AppSettings.shared.cameraVisualModelID
        guard !stored.isEmpty else { return loc.t("Choose vision model") }
        if let match = ModelDownloadCenter.shared.models.first(where: {
            $0.id == stored || $0.sourceRepoID == stored
        }) {
            return ODPresentation.modelName(match.displayName)
        }
        return ODPresentation.modelName(stored.split(separator: "/").last.map(String.init) ?? stored)
    }

    private static func lastLine(_ convo: StoredConversation) -> String? {
        guard let last = convo.messages.last(where: {
            ($0.role == "user" || $0.role == "assistant") && !$0.content.isEmpty
        }) else { return nil }
        let flat = ODPresentation.messagePreview(last.content)
        return flat.isEmpty ? nil : flat
    }

    private static func regionLabel(_ locale: String) -> String {
        let parts = locale.split(separator: "-")
        guard parts.count >= 2 else { return locale.uppercased() }
        return Locale.current.localizedString(forRegionCode: String(parts[1]))
            ?? String(parts[1]).uppercased()
    }

    private static func languageLabel(_ locale: String) -> String {
        let code = String(locale.prefix(2))
        return Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code.uppercased()
    }

    /// Volume capacity, read once — it cannot change while the app runs.
    /// `URLResourceValues.volumeTotalCapacity` returns nil from the sandbox
    /// container, so this uses the older API that reports it reliably.
    private static let totalDiskBytes: Int64? = {
        let attrs = try? FileManager.default
            .attributesOfFileSystem(forPath: NSHomeDirectory())
        return (attrs?[.systemSize] as? NSNumber)?.int64Value
    }()

}
