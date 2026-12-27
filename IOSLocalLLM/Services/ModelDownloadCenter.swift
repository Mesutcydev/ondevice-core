import Foundation
import Combine

// MARK: - DownloadableModel
// Metadata + download manager for a single model package.

@MainActor
final class DownloadableModel: ObservableObject, Identifiable {

    let id: String
    /// Canonical Hugging Face repository. `id` may be an app preset slug
    /// (for example `bonsai-27b-1bit`), which is not loadable by HubApi.
    let sourceRepoID: String
    let displayName: String
    let subtitle: String
    let sizeLabel: String
    let category: Category
    let isRequired: Bool
    let docURL: String?

    // ── Catalog presentation metadata ───────────────────────────────
    //
    // All inferred when not provided so legacy call sites stay
    // compatible. The Catalog UI consumes these to draw vendor
    // thumbnails, capability pills, family grouping, gated lock
    // icons. None of these affect the download itself.

    /// Capabilities to show as pills on the row (vision / thinking /
    /// best / recommended / newRelease / gated).
    let capabilities: Set<ModelCapability>

    /// Publisher — inferred from the repo id (`google/`, `Qwen/`,
    /// `mlx-community/`, …) when not provided. Drives the thumbnail.
    let vendor: ModelVendor

    /// Group key for catalog rows. Multiple entries with the same
    /// familyID collapse into one summary row ("Qwen 3 VL · 2 models").
    let familyID: String

    /// Long description shown when the row is expanded / on the
    /// family detail sheet. Falls back to `subtitle` when nil.
    let longDescription: String?

    /// Explicit runtime hint when the catalog knows which backend
    /// executes this model. Lets pickers and registries avoid repo-name
    /// guessing for curated entries.
    let runtime: ModelRuntime?

    /// Best-effort working-set estimate and context length when known.
    /// Curated assistant rows populate these from AssistantModelCatalog;
    /// imported/custom models can fall back to heuristics.
    let approxRAMBytes: Int64?
    let contextWindowTokens: Int?
    let platformCompatibility: ModelPlatformCompatibility?

    /// In-app voice engine implemented for this repo, if any. Nil means
    /// "stored locally only" — the app recognizes the files but has no
    /// selectable runtime for them yet.
    let supportedVoiceEngine: VoiceEngineKind?

    enum Category: Hashable { case assistant, vlm, voice, imageGen, utility }

    /// One download can advertise several roles while retaining a single
    /// primary category for catalog grouping and storage accounting.
    nonisolated var declaredCategories: Set<Category> {
        var roles: Set<Category> = [category]
        guard category == .assistant || category == .vlm else { return roles }
        if MiniCPMV47Catalog.downloadableModels.contains(where: { $0.repoID == sourceRepoID })
            || sourceRepoID.caseInsensitiveCompare(LFM3Catalog.vision.repoID) == .orderedSame
            || sourceRepoID.caseInsensitiveCompare(LFM3Catalog.omni.repoID) == .orderedSame {
            roles.formUnion([.assistant, .vlm])
        }
        if capabilities.contains(.vision)
            || downloader.map({ LocalModelRegistry.hasDeclaredVisionComponent(in: $0.destination) }) == true {
            roles.insert(.vlm)
        }
        if AssistantModelCatalog.presets.contains(where: {
            $0.repoID.caseInsensitiveCompare(sourceRepoID) == .orderedSame
        }) || downloader.map({ LocalModelRegistry.hasDeclaredTextComponent(in: $0.destination) }) == true {
            roles.insert(.assistant)
        }
        if runtime != .edge0MLX,
           downloader.map({ LocalModelRegistry.isUnifiedTextVisionPack(in: $0.destination) }) == true {
            roles.formUnion([.assistant, .vlm])
        }
        return roles
    }

    /// Executable roles are checked independently. A pack can remain visible
    /// under both roles even if this build lacks one or both loaders.
    nonisolated var supportedCategories: Set<Category> {
        var roles = declaredCategories
        if LFM3Catalog.unavailableReason(for: sourceRepoID) != nil
            || Qwen4Catalog.unavailableReason(for: sourceRepoID) != nil
            || MiniCPM5Catalog.unavailableReason(for: sourceRepoID) != nil {
            roles.subtract([.assistant, .vlm, .utility])
        }
        if let destination = downloader?.destination {
            if (!LFM3Catalog.isEnabled || !Qwen4Catalog.isEnabled || !MiniCPM5Catalog.isEnabled), runtime == .llamaCpp,
               let model = LocalModelFileValidator.ggufLLM(in: destination),
               LFM3Catalog.unavailableReason(for: model.lastPathComponent) != nil
                || Qwen4Catalog.unavailableReason(for: model.lastPathComponent) != nil
                || MiniCPM5Catalog.unavailableReason(for: model.lastPathComponent) != nil {
                roles.subtract([.assistant, .vlm])
            }
            if LocalModelRegistry.unsupportedTextRuntimeReason(in: destination) != nil {
                roles.remove(.assistant)
            }
            if LocalModelRegistry.unsupportedVisionRuntimeReason(in: destination) != nil {
                roles.remove(.vlm)
            }
        }
        return roles
    }

    /// Reads only immutable identity and on-disk metadata, so catalog
    /// descriptors can ask outside the main actor.
    nonisolated func supportsCategory(_ requested: Category) -> Bool {
        supportedCategories.contains(requested)
    }

    // The underlying downloader. Nil for entries that aren't downloaded
    // through this catalog (none in current usage — every catalog entry
    // sets this).
    let downloader: HFModelDownloadManager?

    init(
        id: String,
        displayName: String,
        subtitle: String,
        sizeLabel: String,
        category: Category,
        isRequired: Bool = false,
        docURL: String? = nil,
        downloader: HFModelDownloadManager? = nil,
        // ── Catalog metadata (all optional) ─────────────────────────
        // `repoID` is the source of truth for vendor + family + gated
        // inference. Passed explicitly because `id` may be a slug
        // (`qwen3-4b`) rather than a full repo path.
        repoID: String? = nil,
        capabilities: Set<ModelCapability> = [],
        vendor: ModelVendor? = nil,
        familyID: String? = nil,
        longDescription: String? = nil,
        runtime: ModelRuntime? = nil,
        approxRAMBytes: Int64? = nil,
        contextWindowTokens: Int? = nil,
        platformCompatibility: ModelPlatformCompatibility? = nil,
        supportedVoiceEngine: VoiceEngineKind? = nil
    ) {
        self.id               = id
        self.displayName      = displayName
        self.subtitle         = subtitle
        self.sizeLabel        = sizeLabel
        self.category         = category
        self.isRequired       = isRequired
        self.docURL           = docURL
        self.downloader       = downloader

        // Source for inference. Prefer the explicit repoID arg, then
        // the downloader's repoID, then the subtitle (which IS the
        // repoID for most catalog entries today). subtitle is
        // non-optional so the chain bottoms out there — no need for
        // a further `?? id` fallback.
        let inferenceSource: String = repoID
            ?? downloader?.repoID
            ?? subtitle
        self.sourceRepoID = inferenceSource
        self.vendor   = vendor   ?? ModelVendor.infer(from: inferenceSource)
        self.familyID = familyID ?? ModelFamily.inferID(from: inferenceSource)

        // Merge explicit capabilities with auto-detected gated flag —
        // this way curated entries don't have to remember to add .gated
        // by hand for `meta-llama/...` repos.
        let assistantPreset = AssistantModelCatalog.preset(id: id, repoID: inferenceSource)
        var caps = capabilities
        caps.formUnion(assistantPreset?.capabilities ?? [])
        if KnownGatedRepos.isGated(repoID: inferenceSource) {
            caps.insert(.gated)
        }
        self.capabilities = caps

        self.longDescription = longDescription
        self.runtime = runtime ?? assistantPreset?.runtime
        self.approxRAMBytes = approxRAMBytes ?? assistantPreset?.approxRAMBytes
        self.contextWindowTokens = contextWindowTokens ?? assistantPreset?.contextWindowTokens
        self.platformCompatibility = platformCompatibility ?? assistantPreset?.platformCompatibility
        self.supportedVoiceEngine = supportedVoiceEngine
    }

    // MARK: - State pass-through

    var state: HFModelDownloadManager.DownloadState { downloader?.state ?? .idle }
    var progress: Double { downloader?.progress ?? 0 }
    var downloadedBytes: Int64 { downloader?.downloadedBytes ?? 0 }
    var totalBytes: Int64 { downloader?.totalBytes ?? 0 }
    var currentFile: String { downloader?.currentFile ?? "" }
    var isReady: Bool { state == .ready }
    var lastFailureKind: HFModelDownloadManager.FailureKind {
        downloader?.lastFailureKind ?? .none
    }

    func start() {
        if MiniCPMV47Catalog.is35B(sourceRepoID),
           MemoryAdvisor.deviceTotalRAM < MiniCPMV47Catalog.minimum35BPhysicalMemory {
            ToastCenter.shared.error("Model needs more memory", detail: "MiniCPM 35B requires a device with at least 12 GB RAM. Choose the 1B model on this device.")
            return
        }
        if Bonsai25Catalog.isPTQ1(sourceRepoID),
           MemoryAdvisor.deviceTotalRAM < Bonsai25Catalog.ptq1MinimumPhysicalMemory {
            ToastCenter.shared.error("Model needs more memory", detail: Bonsai25Catalog.ptq1MemoryRequirement)
            return
        }
        // The 12 GB gate covers high-memory Qwen4 / Pack of Pups preset rows
        // and bare custom downloads of those repos. The UD-Q4_K_XL preset is a
        // `.macOnly` sibling — the platformCompatibility gate below is its
        // refusal path, and MemoryAdvisor.fit judges Mac admission.
        if Qwen4Catalog.requiresHighMemoryDownload(id: id, repoID: sourceRepoID),
           MemoryAdvisor.deviceTotalRAM < Qwen4Catalog.minimumPhysicalMemory {
            ToastCenter.shared.error("Model needs more memory", detail: Qwen4Catalog.memoryRequirement)
            return
        }
        if MiniCPM5Catalog.isCuratedQ4KM(sourceRepoID),
           MemoryAdvisor.deviceTotalRAM < MiniCPM5Catalog.minimumPhysicalMemory {
            ToastCenter.shared.error("Model needs more memory", detail: MiniCPM5Catalog.memoryRequirement)
            return
        }
        if let compatibility = platformCompatibility,
           !compatibility.supportsCurrentPlatform {
            ToastCenter.shared.error(
                "Model not supported on this device",
                detail: compatibility.detail
            )
            return
        }

        let footprint = approxRAMBytes ?? MemoryAdvisor.estimatedFootprint(for: id)
        if footprint > 0, case .over = MemoryAdvisor.fit(forFootprint: footprint) {
            ToastCenter.shared.error(
                "Model won't run safely on this device",
                detail: "This model needs more working memory than iOS can reliably provide. Choose a smaller model."
            )
            return
        }
        downloader?.start()
    }
    func pause() { downloader?.pause() }
    func cancel() { downloader?.cancel() }
    func delete() throws { try downloader?.delete() }
    func redownload() { downloader?.redownload() }
    func checkIfReady() { downloader?.checkIfReady() }
}

// MARK: - ModelDownloadCenter

@MainActor
final class ModelDownloadCenter: ObservableObject {

    static let shared = ModelDownloadCenter()

    // ── Gemma 4 12B staging gate ──────────────────────────────────────────
    // The Swift runtime was migrated to mlx-swift-lm 3.x specifically to get
    // the `gemma4` VLM loader (text+vision; audio not yet supported upstream).
    // That bump changes the inference runtime for EVERY model, so Gemma 4 is
    // kept off the visible catalog until the bump is verified on-device via
    // TestFlight. Flip this to `true` once a real device confirms the 12B
    // loads + generates and existing models (Qwen3-VL, Gemma 3) still work.
    // See the curated-VLM list in `buildCatalog()` for the gated entry.
    static let gemma4CatalogEnabled = false

    // All registered downloadable models in display order.
    @Published private(set) var models: [DownloadableModel] = [] {
        didSet { rebindDownloaders(); receiptChanges.send() }
    }

    /// Fires when a download's state or file changes, which is when its resume
    /// receipt on disk can change. Unlike `objectWillChange` it stays quiet for
    /// the throttled progress ticks, so a listener can re-read receipts without
    /// doing so several times a second during a transfer.
    let receiptChanges = PassthroughSubject<Void, Never>()

    private var cancellables: Set<AnyCancellable> = []

    // Forwarding subscriptions from each downloader's @Published `state` to
    // this center's objectWillChange. DownloadableModel and
    // HFModelDownloadManager are nested ObservableObjects whose changes do NOT
    // propagate to a view observing the center — so without this, tapping
    // "Download" flipped the downloader to .enumerating but the catalog list
    // never re-rendered to move the row into the in-flight section ("Download
    // does nothing"). State drives the section a model lives in. The legacy
    // InstallingRow observes progress directly, but OnDeviceUI receives
    // snapshots through ODBridge and needs throttled progress forwarding.
    private var downloaderBindings: Set<AnyCancellable> = []

    private func rebindDownloaders() {
        downloaderBindings.removeAll(keepingCapacity: true)
        for m in models {
            m.downloader?.$state
                .removeDuplicates()
                .sink { [weak self] _ in
                    self?.objectWillChange.send()
                    self?.receiptChanges.send()
                }
                .store(in: &downloaderBindings)
            m.downloader?.$progress
                .dropFirst()
                .removeDuplicates()
                .throttle(for: .milliseconds(400), scheduler: RunLoop.main, latest: true)
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &downloaderBindings)
            m.downloader?.$currentFile.removeDuplicates()
                .sink { [weak self] _ in
                    self?.objectWillChange.send()
                    self?.receiptChanges.send()
                }
                .store(in: &downloaderBindings)
        }
    }

    private init() {
        migrateBackupExclusion()
        migrateStaleSettings()
        buildCatalog()
        // Defer the custom-download scan (+ role repair + state refresh) off
        // the synchronous launch path: its per-folder allocatedSizeOfDirectory
        // deep-walk blocked the first frame for users with many/large
        // downloaded repos. The curated catalog (buildCatalog) is already
        // populated for immediate display; custom repos appear a beat later,
        // and ContentView.onAppear also kicks a refreshAllStates().
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.rescanLocalStorage()
        }
        // Keep the cached storage stats fresh when any download completes.
        // Also reconcile the installed-model registry so freshly-downloaded
        // models appear in pickers immediately — no relaunch needed.
        NotificationCenter.default.publisher(for: .hfModelDownloadCompleted)
            .sink { [weak self] note in
                Task { @MainActor in
                    self?.refreshStorageStats()
                    // Reconcile the registry with disk — newly downloaded
                    // models get discovered and published to pickers.
                    InstalledModelRegistry.shared.reconcileWithDisk()
                    self?.reconcileInstalledRegistry()
                    MemoryAdvisor.invalidateFootprintCache()
                }
            }
            .store(in: &cancellables)
        // Best-effort FastVLM mirror discovery is user-initiated (Models
        // hub / Repair). A launch probe was a silent huggingface.co round
        // trip before the user asked for a download.
        // But when the user DOES ask and the repo rejects the download
        // (401/403 — the mirror died or was gated), recovery is automatic:
        // discovery runs once per dead repo, the entry is swapped to the
        // live mirror and the download restarts.
        observeFastVLMFailures()
        // Keep the catalog entry's downloader in sync with the stored repo
        // ID — Auto-find, Settings edits and the dead-repo migration all
        // write AppSettings.fastVLMRepoID, and before this observer the
        // entry kept downloading from the OLD repo (rebuildFastVLMEntry
        // was never called).
        AppSettings.shared.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in self?.syncFastVLMEntryWithSettings() }
            }
            .store(in: &cancellables)
    }

    // MARK: - FastVLM mirror recovery

    private var fastVLMFailureCancellable: AnyCancellable?
    /// Dead repos already probed this session — each one gets exactly one
    /// automatic discovery pass so a fully-offline day can't loop.
    private var fastVLMRecoveryAttempts: Set<String> = []

    /// Watches the FastVLM downloader for auth failures (401/403) and kicks
    /// mirror recovery. Re-armed after every entry rebuild, since a rebuild
    /// swaps in a new downloader instance.
    private func observeFastVLMFailures() {
        fastVLMFailureCancellable = fastvlmModel?.downloader?.$state
            .removeDuplicates()
            .sink { [weak self] state in
                guard let self, case .failed = state else { return }
                Task { @MainActor in self.recoverFastVLMAfterAuthFailure() }
            }
    }

    private func syncFastVLMEntryWithSettings() {
        guard !AppStoreModelPolicy.isPublicDistribution else { return }
        let stored = AppSettings.shared.fastVLMRepoID
        guard !stored.isEmpty,
              fastvlmModel?.downloader?.repoID != stored else { return }
        rebuildFastVLMEntry(with: stored)
        observeFastVLMFailures()
    }

    private func recoverFastVLMAfterAuthFailure() {
        guard !AppStoreModelPolicy.isPublicDistribution else { return }
        guard let downloader = fastvlmModel?.downloader,
              case .failed = downloader.state,
              downloader.lastFailureKind == .tokenRequired
                || downloader.lastFailureKind == .tokenRejected else { return }
        let deadRepo = downloader.repoID
        guard !fastVLMRecoveryAttempts.contains(deadRepo) else { return }
        fastVLMRecoveryAttempts.insert(deadRepo)
        Diagnostics.shared.warning(
            "FastVLM repo \(deadRepo) rejected the download — probing mirrors",
            category: "modeldownloadcenter"
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let live = await FastVLMRepoAutoDiscovery.shared.discover(),
                  live != deadRepo else { return }
            self.rebuildFastVLMEntry(with: live)
            self.observeFastVLMFailures()
            self.refreshAllStates()
            ToastCenter.shared.info("FastVLM mirror switched", detail: live)
            self.fastvlmModel?.start()
        }
    }

    /// Replaces the existing FastVLM catalog entry when auto-discovery finds
    /// a different working repo.
    private func rebuildFastVLMEntry(with repoID: String) {
        guard let idx = models.firstIndex(where: { $0.id == FastVLMService.modelID }) else { return }
        // Don't yank a download out from under the user. If the current FastVLM
        // entry is mid-download, replacing it with a new downloader would orphan
        // the in-flight task (its bytes still land in the same FastVLMModels dir
        // but nothing tracks them). Skip the swap while active — discovery
        // re-runs on the next launch when it's idle.
        if models[idx].downloader?.state.isActive == true { return }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dest = docs
            .appendingPathComponent("FastVLMModels")
            .appendingPathComponent(FastVLMConfig.mlxModelDirectory)
        let new = DownloadableModel(
            id: FastVLMService.modelID,
            displayName: "FastVLM MLX Weights",
            subtitle: "On-device vision encoder · required for Lens",
            sizeLabel: "~1.8 GB",
            category: .vlm,
            isRequired: true,
            docURL: "https://huggingface.co/\(repoID)",
            downloader: HFModelDownloadManager(repoID: repoID, destination: dest),
            approxRAMBytes: MemoryAdvisor.estimatedFootprint(for: FastVLMService.modelID)
        )
        new.checkIfReady()
        models[idx] = new
        ToastCenter.shared.info("FastVLM repo updated", detail: repoID)
    }

    /// One-time migration: mark every model-storage root as excluded from
    /// iCloud/iTunes backup. Weights are re-downloadable and were silently
    /// inflating user backups. Directory-level exclusion covers children,
    /// so flagging the roots is enough for everything already on disk; new
    /// downloads/imports set the flag on their own destination.
    private func migrateBackupExclusion() {
        let key = "didExcludeModelStorageFromBackup"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let roots = ["HFModels", "LLMModels", "FastVLMModels", "GGUFModels",
                     "VoiceModels", "Drafters", "huggingface"]
            .map { docs.appendingPathComponent($0, isDirectory: true) }
        for root in roots where fm.fileExists(atPath: root.path) {
            FileManager.excludeFromBackup(root)
        }
        UserDefaults.standard.set(true, forKey: key)
    }

    /// One-shot migration that clears settings carrying values from older
    /// builds where the default repo ID was broken (private/gated).
    private func migrateStaleSettings() {
        let s = AppSettings.shared
        // Mirrors that 401/404 anonymously (see FastVLMConfig.deadRepoIDs,
        // verified 2026-09-20): the stored ID can never download, so reset
        // it to the live default instead of leaving the user on a dead repo.
        if FastVLMConfig.deadRepoIDs.contains(s.fastVLMRepoID) {
            Diagnostics.shared.warning(
                "Migrated dead FastVLM repo ID \(s.fastVLMRepoID) → \(FastVLMConfig.defaultRepoID)",
                category: "modeldownloadcenter"
            )
            s.fastVLMRepoID = FastVLMConfig.defaultRepoID
        }
        // Clear a stale Edge0 import from Lens before the deferred disk scan
        // starts. The native runtime only accepts the curated preset ID, and
        // a 35B text checkpoint must never enter the camera load path.
        let visualID = LocalModelRegistry.storedVisionSelectionID(s.cameraVisualModelID)
        if visualID.hasPrefix("local/local_") {
            let directory = ModelStoragePaths.documents
                .appendingPathComponent("HFModels", isDirectory: true)
                .appendingPathComponent(String(visualID.dropFirst("local/".count)), isDirectory: true)
            if LocalModelImportService.isEdge0ImportCandidate(in: directory) {
                s.cameraVisualModelID = ""
                s.hasPickedCameraVisualModel = false
            }
        }
        // REMOVED: a previous version of this code reset
        // assistantModelID from "qwen3-4b" to "qwen2.5-coder-1.5b" on
        // every singleton init, because of a key-layout mismatch
        // between Qwen3 weights and the old mlx-swift-examples Qwen3
        // model class. mlx-swift-examples now ships Qwen3.swift and
        // Qwen3MoE.swift with the correct layout — the migration is
        // stale and was actively reverting users' explicit picks of
        // Qwen3-4B, including reverting them back to Qwen2.5-Coder-1.5B
        // on every cold launch. If a future model-id ever needs a
        // similar migration, gate it on `hasPickedAssistantModel ==
        // false` so explicit user choices aren't clobbered.
    }

    /// Older builds could let a voice repo masquerade as the active camera
    /// model (or other cross-role combinations) after a bad category guess.
    /// Repair those persisted ids against the category map we just rebuilt
    /// from disk so the wrong model stops poisoning the picker state.
    private func repairInvalidRoleAssignments() {
        let settings = AppSettings.shared

        func matchingModel(_ storedID: String) -> DownloadableModel? {
            models.first { $0.id == storedID || $0.sourceRepoID == storedID }
        }

        let assistantStored = LocalModelRegistry.unwrapAssistantSelectionID(settings.assistantModelID)
        if let assistantModel = matchingModel(assistantStored),
           !assistantModel.supportsCategory(.assistant) {
            settings.assistantModelID = AssistantModelCatalog.presets.first?.id ?? ""
            settings.hasPickedAssistantModel = false
        }

        let voiceConversationStored = LocalModelRegistry.unwrapAssistantSelectionID(settings.voiceConversationModelID)
        if let voiceConversationModel = matchingModel(voiceConversationStored),
           !voiceConversationModel.supportsCategory(.assistant) {
            settings.voiceConversationModelID = ""
        }

        let visualStored = LocalModelRegistry.storedVisionSelectionID(settings.cameraVisualModelID)
        if let visualModel = matchingModel(visualStored),
           (!visualModel.supportsCategory(.vlm)
               || visualModel.downloader.flatMap({
                   LocalModelRegistry.unsupportedVisionRuntimeReason(in: $0.destination)
               }) != nil) {
            settings.cameraVisualModelID = ""
            settings.hasPickedCameraVisualModel = false
        }
    }

    // MARK: - Custom (HF-searched) downloads

    /// Registers a model downloaded ad-hoc via HF Search, so it shows up in
    /// the catalog and can be re-opened / deleted later.
    func registerCustom(
        repoID: String,
        displayName: String,
        subtitle: String,
        category: DownloadableModel.Category,
        sizeLabel: String,
        docURL: String? = nil,
        downloader: HFModelDownloadManager,
        runtime: ModelRuntime? = nil
    ) {
        guard AppStoreModelPolicy.restriction(for: repoID) == nil else { return }
        // Avoid duplicates — by repoID AND by on-disk destination. Two ids can
        // point at the same directory (e.g. a curated catalog VLM whose slash
        // form and a custom scan's underscore form both resolve to the same
        // HFModels/<repo> folder); deduping on the standardized path collapses
        // them to one row instead of showing the model twice.
        let destPath = downloader.destination.standardizedFileURL.path
        guard !models.contains(where: {
            $0.sourceRepoID.caseInsensitiveCompare(repoID) == .orderedSame
                || $0.downloader?.destination.standardizedFileURL.path == destPath
        }) else { return }
        let model = DownloadableModel(
            id: repoID,
            displayName: displayName,
            subtitle: subtitle,
            sizeLabel: sizeLabel,
            category: category,
            isRequired: false,
            docURL: docURL,
            downloader: downloader,
            runtime: runtime
        )
        models.append(model)
        model.checkIfReady()
    }

    /// Destination used when reconciling a registry record: the record's own
    /// path only when it is inside the current sandbox, otherwise the
    /// canonical `Documents/LLMModels/<dir>` location (preserving isolated
    /// `storageDirectoryName` folders for shared-repo presets across iOS
    /// container moves).
    nonisolated static func reconciledDestination(for record: InstalledModelRecord) -> URL {
        if ModelStoragePaths.isInsideSandbox(record.localURL) {
            return record.localURL
        }
        let dirName = AssistantModelCatalog.preset(repoID: record.repoID, directory: record.localURL)?
            .storageDirectoryName
            ?? ModelStoragePaths.directoryName(forRepoID: record.repoID)
        return ModelStoragePaths.llmModelDirectory(named: dirName)
    }

    /// Drops a custom model from the catalog (called after delete).
    func unregisterCustom(repoID: String) {
        models.removeAll { $0.id == repoID && !$0.isRequired && $0.id.contains("/") }
    }

    /// Returns the existing downloader for `repoID` if registered, or nil.
    /// HFSearchRow uses this so the search row shares progress state with the
    /// catalog instead of spawning a parallel downloader.
    func existingDownloader(forRepoID repoID: String) -> HFModelDownloadManager? {
        models.first {
            $0.id.caseInsensitiveCompare(repoID) == .orderedSame
                || $0.sourceRepoID.caseInsensitiveCompare(repoID) == .orderedSame
        }?.downloader
    }

    /// Makes the model center reflect every valid record in the authoritative
    /// installed registry. The conversation picker already consumes that
    /// registry directly; without this merge, a valid community model could
    /// appear in chat while remaining absent from the Models tab.
    func reconcileInstalledRegistry() {
        reconcileInstalledRegistry(records: InstalledModelRegistry.shared.records)
    }

    /// Injectable variant used by regression tests. A registry-backed entry
    /// replaces a matching non-ready catalog entry so the actual on-disk
    /// location wins over a stale downloader destination.
    func reconcileInstalledRegistry(records: [InstalledModelRecord]) {
        var updated = models
        var changed = false

        for record in records where record.validationState.isActivatable {
            guard AppStoreModelPolicy.restriction(for: record.repoID) == nil else { continue }
            if MiniCPMV47Catalog.is35B(record.repoID), !MiniCPMV47Artifacts.isPrepared(in: record.localURL) { continue }
            let sameRepo: (DownloadableModel) -> Bool = {
                $0.sourceRepoID.caseInsensitiveCompare(record.repoID) == .orderedSame
                    || $0.id.caseInsensitiveCompare(record.repoID) == .orderedSame
            }
            // Presets sharing one repo (Qwen4 UD-IQ1_S / UD-Q4_K_XL): the row
            // that already owns this folder wins over the first repo match,
            // or one quant's record would take over the sibling's row.
            // The folder name survives a container move; the full path does not.
            let recordPath = ModelStoragePaths.normalizedComparisonPath(record.localURL.path)
            let recordFolder = record.localURL.lastPathComponent
            let existingIndex = updated.firstIndex {
                sameRepo($0) && $0.downloader.map {
                    ModelStoragePaths.normalizedComparisonPath($0.destination.path) == recordPath
                } == true
            } ?? updated.firstIndex {
                sameRepo($0) && $0.downloader?.destination.lastPathComponent == recordFolder
            } ?? updated.firstIndex(where: sameRepo)
            if let existingIndex, updated[existingIndex].isReady {
                continue
            }

            let existing = existingIndex.map { updated[$0] }

            // A stale record (from a previous data container) must never be
            // used as a download destination. Fall back to the canonical
            // sandbox location for the repo.
            let destination = Self.reconciledDestination(for: record)
            let downloader = HFModelDownloadManager(
                repoID: record.repoID,
                destination: destination,
                branch: existing?.downloader?.branch
                    ?? Edge0ModelFamily.resolve(repoID: record.repoID)?
                        .pinnedRevision ?? "main"
            )
            // Registry-backed entries would otherwise lose the curated
            // allowlist (and start fetching every repo artifact).
            if let curatedAllowlist = existing?.downloader?.fileAllowlist {
                downloader.fileAllowlist = curatedAllowlist
            }
            downloader.checkIfReady()

            let category = LocalModelRegistry.category(in: record.localURL)
            var capabilities = record.capabilities
            capabilities.formUnion(existing?.capabilities ?? [])
            if category == .vlm { capabilities.insert(.vision) }

            let installed = DownloadableModel(
                id: existing?.id ?? record.repoID,
                displayName: existing?.displayName ?? record.displayName,
                subtitle: existing?.subtitle
                    ?? "\(record.engine) · \(record.quantization ?? "unknown")",
                sizeLabel: record.downloadBytes > 0
                    ? record.downloadBytes.formattedBytes
                    : existing?.sizeLabel ?? "—",
                category: existing?.category ?? category,
                isRequired: existing?.isRequired ?? false,
                docURL: existing?.docURL
                    ?? (record.repoID.hasPrefix("local/") ? nil : "https://huggingface.co/\(record.repoID)"),
                downloader: downloader,
                repoID: record.repoID,
                capabilities: capabilities,
                vendor: existing?.vendor,
                familyID: existing?.familyID,
                longDescription: existing?.longDescription,
                runtime: record.engine,
                approxRAMBytes: existing?.approxRAMBytes,
                contextWindowTokens: existing?.contextWindowTokens,
                platformCompatibility: existing?.platformCompatibility,
                supportedVoiceEngine: existing?.supportedVoiceEngine
            )

            if let existingIndex {
                updated[existingIndex] = installed
            } else {
                updated.append(installed)
            }
            changed = true
        }

        if changed {
            models = updated.filter { AppStoreModelPolicy.restriction(for: $0.sourceRepoID) == nil }
        }
    }

    /// Re-scans local model storage roots (`HFModels/` and non-preset
    /// `LLMModels/`), reconciles the installed registry, repairs invalid role
    /// assignments, and refreshes all model states.
    func rescanLocalStorage() async {
        await scanCustomDownloads()
        InstalledModelRegistry.shared.reconcileWithDisk()
        reconcileInstalledRegistry()
        repairInvalidRoleAssignments()
        refreshAllStates()
    }

    /// Scans `Documents/HFModels/` and non-preset folders in
    /// `Documents/LLMModels/` for downloaded or manually copied models and
    /// registers them so they survive app restarts and appear immediately.
    private func scanCustomDownloads() async {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let presetPaths = Set(models.compactMap { model in
            model.downloader.map { ModelStoragePaths.normalizedComparisonPath($0.destination.path) }
        })
        let roots: [(url: URL, isHFModels: Bool)] = [
            (docs.appendingPathComponent("HFModels", isDirectory: true), true),
            (ModelStoragePaths.llmModels, false),
        ]

        for (root, isHFModels) in roots {
            guard let entries = try? fm.contentsOfDirectory(atPath: root.path) else { continue }

            for entry in entries {
                let dest = root.appendingPathComponent(entry)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: dest.path, isDirectory: &isDir), isDir.boolValue else { continue }

                // Leave curated preset directories to `refreshAllStates()`.
                if !isHFModels,
                   presetPaths.contains(ModelStoragePaths.normalizedComparisonPath(dest.path)) {
                    continue
                }

                if (try? CoreAIModelStore.resolvePackRoot(from: dest)) != nil {
                    if (try? CoreAIModelStore.shared.importModel(from: dest)) != nil {
                        try? fm.removeItem(at: dest)
                    }
                    continue
                }

                if LocalModelImportService.isEdge0ImportCandidate(in: dest) {
                    let oldRepoID = recoverRepoID(from: entry, in: dest, rootIsManagedHF: isHFModels)
                    if let family = LocalModelImportService.validatedEdge0Family(in: dest) {
                        do {
                            _ = try await LocalModelImportService.shared.adoptValidatedEdge0(
                                at: dest, family: family, previousRepoID: oldRepoID
                            )
                        } catch {
                            Diagnostics.shared.warning(
                                "Could not adopt existing Edge0 import: \(error.localizedDescription)",
                                category: "localimport"
                            )
                        }
                    } else {
                        Diagnostics.shared.warning(
                            "Incomplete Edge0 import needs re-importing",
                            category: "localimport"
                        )
                    }
                    if entry.hasPrefix("local_") {
                        // Local Edge0 IDs cannot run and must never reappear in Lens
                        // or Assistant, even if the curated preset is already ready.
                        InstalledModelRegistry.shared.remove(repoID: oldRepoID)
                        let settings = AppSettings.shared
                        if LocalModelRegistry.storedVisionSelectionID(settings.cameraVisualModelID) == oldRepoID {
                            settings.cameraVisualModelID = ""
                            settings.hasPickedCameraVisualModel = false
                        }
                        if LocalModelRegistry.unwrapAssistantSelectionID(settings.assistantModelID) == oldRepoID {
                            settings.assistantModelID = AssistantModelCatalog.presets.first?.id ?? ""
                            settings.hasPickedAssistantModel = false
                        }
                        if LocalModelRegistry.unwrapAssistantSelectionID(settings.voiceConversationModelID) == oldRepoID {
                            settings.voiceConversationModelID = ""
                        }
                    }
                    continue
                }

                // Try the folder itself first.
                if registerIfPresent(folderName: entry, directory: dest, rootIsManagedHF: isHFModels) { continue }

                // Recursive fallback: a model can sit one level down (e.g. a Files
                // import that wrapped the real model folder, or a repo stored as
                // <author>/<name>). Scan immediate subdirectories so those aren't
                // silently invisible.
                guard let subs = try? fm.contentsOfDirectory(atPath: dest.path) else { continue }
                for sub in subs {
                    let subDir = dest.appendingPathComponent(sub)
                    var subIsDir: ObjCBool = false
                    guard fm.fileExists(atPath: subDir.path, isDirectory: &subIsDir), subIsDir.boolValue else { continue }
                    _ = registerIfPresent(folderName: sub, directory: subDir, rootIsManagedHF: isHFModels)
                }
            }
        }
    }

    /// Restores complete models and interrupted Hugging Face downloads. The
    /// latter need their own row so Resume remains available after a relaunch.
    @discardableResult
    private func registerIfPresent(folderName: String, directory: URL, rootIsManagedHF: Bool = true) -> Bool {
        // Prefer the lossless sidecar written at download time. Folder name
        // encoding is `author/name → author_name`, which is lossy whenever
        // either side already contains an underscore.
        let repoID = recoverRepoID(from: folderName, in: directory, rootIsManagedHF: rootIsManagedHF)
        guard AppStoreModelPolicy.restriction(for: repoID) == nil else { return false }

        let downloader = HFModelDownloadManager(repoID: repoID, destination: directory,
            branch: repoID == MiniCPMV47Catalog.thirtyFiveBRepoID ? MiniCPMV47Catalog.thirtyFiveBRevision : "main")
        downloader.checkIfReady()
        let isReady = downloader.state == .ready
        guard isReady || downloader.hasResumableDownloadReceipt else { return false }

        let normalizedDest = ModelStoragePaths.normalizedComparisonPath(directory.path)
        if models.contains(where: {
            $0.sourceRepoID.caseInsensitiveCompare(repoID) == .orderedSame
                || $0.downloader.map { ModelStoragePaths.normalizedComparisonPath($0.destination.path) == normalizedDest } == true
        }) {
            // Keep one catalog identity for the repo. The installed registry
            // will point that entry at this ready directory during reconcile.
            if isReady {
                let sidecar = directory.appendingPathComponent(".repoID")
                if !FileManager.default.fileExists(atPath: sidecar.path) {
                    try? repoID.data(using: .utf8)?.write(to: sidecar, options: [.atomic])
                    FileManager.excludeFromBackup(directory)
                }
                if let record = InstalledModelRegistry.validateDirectory(directory, repoID: repoID) {
                    InstalledModelRegistry.shared.register(record)
                }
            }
            return true
        }

        if isReady {
            let sidecar = directory.appendingPathComponent(".repoID")
            if !FileManager.default.fileExists(atPath: sidecar.path) {
                try? repoID.data(using: .utf8)?.write(to: sidecar, options: [.atomic])
                FileManager.excludeFromBackup(directory)
            }
        }

        let dirSize = isReady
            ? ((try? FileManager.default.allocatedSizeOfDirectory(at: directory)) ?? 0)
            : downloader.totalBytes
        let runtime: ModelRuntime? = LocalModelFileValidator.hasValidGGUFTextModel(in: directory)
            ? .llamaCpp
            : nil
        // Files imports (`local/...`) must come back looking as they
        // did at import time, without a Hugging Face link that can't exist.
        let isImported = repoID.hasPrefix("local/")
        let importedName: String = {
            if repoID.hasPrefix("local/local_") {
                return String(repoID.dropFirst("local/local_".count))
            }
            if repoID.hasPrefix("local/") {
                return String(repoID.dropFirst("local/".count))
            }
            return repoID
        }()
        let model = DownloadableModel(
            id: repoID,
            // Earlier multi-file imports were all called "Model-files"; name
            // those from the model's own metadata instead.
            displayName: isImported
                ? (importedName.hasPrefix("Model-files")
                    ? LocalModelImportService.metadataName(forFiles: (try? FileManager.default
                        .contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
                        ?? importedName
                    : importedName)
                : repoID.split(separator: "/").last.map(String.init) ?? repoID,
            subtitle: isImported ? "local · imported from Files" : repoID,
            sizeLabel: dirSize > 0 ? (isReady ? "" : "~") + dirSize.formattedBytes : "—",
            // Inspect config.json so a model downloaded via HFSearch keeps its
            // real category across restarts — otherwise every restored entry
            // came back as .assistant, and VLMs vanished from the vision
            // picker even though the files were on disk.
            category: LocalModelRegistry.category(in: directory),
            isRequired: false,
            docURL: isImported ? nil : "https://huggingface.co/\(repoID)",
            downloader: downloader,
            runtime: runtime
        )
        models.append(model)
        // Also register in the installed-model registry so community/
        // custom downloads appear in pickers immediately without a relaunch.
        if isReady,
           let record = InstalledModelRegistry.validateDirectory(directory, repoID: repoID) {
            InstalledModelRegistry.shared.register(record)
        }
        return true
    }

    /// Recovers the original `author/name` repo id from a download folder.
    /// New downloads drop a `.repoID` sidecar inside the folder; for legacy
    /// folders (created before the sidecar existed) we fall back to splitting
    /// on the FIRST underscore only — that's correct as long as the author
    /// part has no underscores, which is the common case on HuggingFace. The
    /// previous global `_` → `/` substitution corrupted any repo with
    /// underscores in either component.
    private func recoverRepoID(from folderName: String, in directory: URL, rootIsManagedHF: Bool = true) -> String {
        let sidecar = directory.appendingPathComponent(".repoID")
        if let data = try? Data(contentsOf: sidecar),
           let id = String(data: data, encoding: .utf8)?
                       .trimmingCharacters(in: .whitespacesAndNewlines),
           !id.isEmpty {
            return id
        }
        if !rootIsManagedHF || folderName.hasPrefix("local_") {
            return "local/\(folderName)"
        }
        if let firstUnderscore = folderName.firstIndex(of: "_") {
            let author = folderName[..<firstUnderscore]
            let name = folderName[folderName.index(after: firstUnderscore)...]
            return "\(author)/\(name)"
        }
        return "local/\(folderName)"
    }

    // MARK: - Catalog

    private func buildCatalog() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

        // ── 1. Assistant LLMs ─────────────────────────────────────────────────
        // One Download Center entry per AssistantModelCatalog preset. Each
        // writes to Documents/LLMModels/<dirName>/ where <dirName> is the
        // repoID's last path component — that's the directory
        // CodingAssistantService.preStagedDirectory() looks for, so a
        // pre-staged download is picked up directly without a second
        // round-trip through HubApi.
        //
        // Hardcoding a single Qwen3-4B entry (the previous shape) meant
        // users on any other preset (Qwen3-1.7B, Qwen3-8B, Llama 3.2,
        // Qwen2.5-Coder, etc.) had no way to pre-stage their model —
        // every cold launch re-downloaded silently via HubApi.
        for preset in AssistantModelCatalog.presets {
            // Presets that share one HF repo with a sibling quantization
            // (Qwen4 UD-IQ1_S vs UD-Q4_K_XL) declare an isolated directory so
            // their shard sets never mix and ggufLLM(in:) picks the right one.
            let dirName = preset.storageDirectoryName
                ?? preset.repoID.split(separator: "/").last.map(String.init)
                ?? preset.repoID
            let dest = ModelStoragePaths.llmModelDirectory(named: dirName)
            // Prefer a preset's published package size. Conventional 4-bit
            // models can still use the historical RAM × 0.6 estimate, but
            // Bonsai's 1/2-bit packages are far smaller and need an explicit
            // value for an honest download label and disk preflight.
            let downloadBytes = preset.downloadSizeBytes
                ?? Int64(Double(preset.approxRAMBytes) * 0.6)
            let sizeLabel = "~\(downloadBytes.formattedBytes)"

            models.append(DownloadableModel(
                id: preset.id,
                // The section/selector already says "Coding Assistant"; the old
                // per-row suffix was pure noise and clipped the long Qwen ids.
                displayName: preset.displayName,
                // Human one-liner ("4-bit · 2.3 GB · refreshed flagship"); the
                // raw repo id is demoted to the card's muted meta line.
                subtitle: preset.subtitle,
                sizeLabel: sizeLabel,
                category: .assistant,
                isRequired: false,
                docURL: "https://huggingface.co/\(preset.repoID)",
                downloader: {
                    let downloader = HFModelDownloadManager(
                        repoID: preset.repoID,
                        destination: dest,
                        branch: preset.repoID == LFM3Catalog.text.repoID
                            ? LFM3Catalog.text.revision
                            : (preset.repoID == Bonsai25Catalog.ptq1RepoID
                                ? Bonsai25Catalog.ptq1Revision
                                : (preset.id == Qwen4Catalog.udQ4KXLPresetID
                                    // The 4-bit shards only exist from the
                                    // MTP-update commit onward; the shared
                                    // repo's UD-IQ1_S pin predates them.
                                    ? Qwen4Catalog.udQ4KXLRevision
                                    : (preset.id == Qwen4Catalog.nvfp4Q8TPresetID
                                        // The Q8_0-trunk export is its own
                                        // published revision of the Hugme06
                                        // repo (coordinated with the sibling
                                        // app's catalog pin).
                                        ? Qwen4Catalog.nvfp4Q8TRevision
                                        : (preset.id == Qwen4Catalog.nvfp4Q8TLESPresetID
                                            ? Qwen4Catalog.nvfp4Q8TLESRevision
                                            : (preset.id == Qwen4Catalog.nvfp4FastPresetID
                                                ? Qwen4Catalog.nvfp4FastRevision
                                                : (preset.id == Qwen4Catalog.packOfPupsPresetID
                                                    ? Qwen4Catalog.packOfPupsRevision
                                                    : (preset.id == Qwen4Catalog.udIQ1SPresetID
                                                    ? Qwen4Catalog.udIQ1SRevision
                                                    : (preset.repoID == MiniCPM5Catalog.repoID
                                                        ? MiniCPM5Catalog.revision
                                                        : (Edge0ModelFamily.resolve(repoID: preset.repoID)?.pinnedRevision ?? "main")))))))))
                    )
                    if preset.repoID == LFM3Catalog.text.repoID {
                        downloader.fileAllowlist = LFM3Catalog.text.fileAllowlist
                    }
                    // The GGUF repository also carries PQ2_0, Q2_0 and an mmproj
                    // projector (21 GB together). Only the PTQ1_0 text file is a
                    // validated, iPhone-sized download.
                    if preset.repoID == Bonsai25Catalog.ptq1RepoID {
                        downloader.fileAllowlist = Bonsai25Catalog.ptq1FileAllowlist
                    }
                    // Fetch only the two UD-IQ1_S shards (9.75 GB decoder +
                    // 11.52 GB SSD-lazy PLE) instead of the entire GGUF repo.
                    // Keyed on the preset id: the UD-Q4_K_XL sibling shares
                    // this repoID but must fetch its own shard directory.
                    if preset.id == Qwen4Catalog.udIQ1SPresetID {
                        downloader.fileAllowlist = Qwen4Catalog.udIQ1SFileAllowlist
                    }
                    if preset.id == Qwen4Catalog.udQ4KXLPresetID {
                        downloader.fileAllowlist = Qwen4Catalog.udQ4KXLFileAllowlist
                    }
                    // The published NVFP4 Q8-trunk revision carries only the
                    // six coordinated shards; skip license/README noise.
                    if preset.id == Qwen4Catalog.nvfp4Q8TPresetID {
                        downloader.fileAllowlist = Qwen4Catalog.nvfp4Q8TFileAllowlist
                    }
                    if preset.id == Qwen4Catalog.nvfp4Q8TLESPresetID {
                        downloader.fileAllowlist = Qwen4Catalog.nvfp4Q8TLESFileAllowlist
                    }
                    if preset.id == Qwen4Catalog.nvfp4FastPresetID {
                        downloader.fileAllowlist = Qwen4Catalog.nvfp4FastFileAllowlist
                    }
                    if preset.id == Qwen4Catalog.packOfPupsPresetID {
                        downloader.fileAllowlist = Qwen4Catalog.packOfPupsFileAllowlist
                    }
                    // Fetch only the official Q4_K_M quant (9.12 GB) instead of
                    // the 30 GB BF16 and 16 GB Q8_0 files in the same repo.
                    if preset.repoID == MiniCPM5Catalog.repoID {
                        downloader.fileAllowlist = MiniCPM5Catalog.q4KMFileAllowlist
                    }
                    // One packed checkpoint + tokenizer/config. The repo may
                    // carry extra artifacts; a complete runnable model is
                    // exactly this set, verified by Edge0ModelArtifacts.
                    if preset.runtime == .edge0MLX {
                        switch Edge0ModelFamily.resolve(repoID: preset.repoID) {
                        case .qwen35MoE:
                            downloader.automaticallyRepackEdge035B = true
                            // Exact base + Recover-LoRA inventory. The
                            // prerouter artifact is optional and unused in
                            // this release, so it is not downloaded.
                            downloader.fileAllowlist =
                                Edge0_35BModelArtifacts.downloadAllowlist
                        default:
                            downloader.fileAllowlist = [
                                "config.json",
                                "generation_config.json",
                                "chat_template.jinja",
                                "model.safetensors",
                                "lora_edge0_8b.safetensors",
                                // Advisory prerouter head (Phase 4B-3).
                                // Optional optimization artifact: the base
                                // model stays valid without it; staged
                                // remains the fallback.
                                "prerouter_edge0_8b.safetensors",
                                "special_tokens_map.json",
                                "tokenizer.json",
                                "tokenizer_config.json",
                            ]
                        }
                    }
                    return downloader
                }(),
                repoID: preset.repoID,
                capabilities: preset.capabilities,
                longDescription: preset.repoID == LFM3Catalog.text.repoID
                    ? "Liquid AI's compact local text model. LFM Open License v1.0 applies, including a commercial revenue threshold."
                    : (preset.repoID == Bonsai25Catalog.ptq1RepoID
                        ? "PrismML's ternary 27B at 1.75 bits per weight, text only. Runs through the app's patched llama.cpp runtime with a 4K window; the 6 GB file fits the Metal budget on 12 GB phones. Apache-2.0, based on Qwen3.8-27B."
                        : (preset.id == Qwen4Catalog.udQ4KXLPresetID
                            ? "Alibaba's Qwen4-35B-A3B hybrid MoE (3.8B active) in Unsloth's Dynamic UD-Q4_K_XL GGUF — 4-bit experts, the same quality tier as the NVFP4 W4A4 + FP8 checkpoint recipes, with the 11.5 GB per-layer n-gram table streamed lazily from SSD. Resident budget (~10.5 GB) exceeds every iPhone per-app memory limit, so it runs on Apple silicon Macs; routed experts fall back to CPU streaming when the decoder exceeds the Metal working set. Apache-2.0."
                            : (preset.id == Qwen4Catalog.nvfp4Q8TPresetID
                                ? "Alibaba's Qwen4-35B-A3B hybrid MoE (3.8B active) exported from RadixArk's NVFP4 W4A4 checkpoint with a Q8_0 non-expert trunk (~3.7 GB on Metal) and SSD-streamed FP8 per-layer embeddings. Runs on 12 GB+ iPhones and Apple silicon Macs with a bounded Metal LRU expert cache. Apache-2.0."
                                : (preset.id == Qwen4Catalog.nvfp4Q8TLESPresetID
                                    ? "Alibaba's Qwen4-35B-A3B NVFP4 Q8_0-trunk weights repacked into the LES expert-major layout. Routed experts page in directly from storage on demand with the Metal expert cache disabled; built for 12 GB+ iPhones and Apple silicon Macs. Apache-2.0."
                                    : (preset.id == Qwen4Catalog.nvfp4FastPresetID
                                        ? "Alibaba's Qwen4-35B-A3B hybrid MoE (3.8B active) with Q2_K routed experts, the Q8_0 non-expert trunk (~3.7 GB on Metal), and SSD-streamed per-layer embeddings. Smaller expert shards improve streaming speed and Metal cache coverage on 12 GB+ iPhones and Apple silicon Macs. Apache-2.0."
                                        : (preset.id == Qwen4Catalog.packOfPupsPresetID
                                            ? "LoyalAI's Pack of Pups ternary fine-tune of Qwen4-35B-A3B: un-rotated Q2_K routed experts with the original Q8_0 non-expert trunk (~3.7 GB on Metal) and 4.5 GB ternary (PTQ1_0) lazy per-layer n-gram table. Runs on 12 GB+ iPhones and Apple silicon Macs via SSD-streamed MoE. Apache-2.0."
                                            : (preset.id == Qwen4Catalog.udIQ1SPresetID
                                                ? "Alibaba's Qwen4-35B-A3B hybrid MoE (3.8B active) in Unsloth's Dynamic UD-IQ1_S GGUF. Streams the 11.5 GB per-layer n-gram table lazily from SSD and offloads routed experts on 12 GB iPhones while keeping attention and shared experts on Metal; runs full Metal on high-memory Macs. Apache-2.0."
                                                : (preset.repoID == MiniCPM5Catalog.repoID
                                                    ? "OpenBMB's MiniCPM5-15B-A2.5B sparse MoE (2.5B active) in official Q4_K_M GGUF. Runs hybrid Metal + CPU MoE on 8 GB+ and 12 GB+ iPhones with ~1.2 GB Metal residency and full Metal on 16 GB+ Apple Silicon Macs, with native reasoning and tool-use support. Apache-2.0."
                                                    : nil)))))))),
                runtime: preset.runtime,
                approxRAMBytes: preset.approxRAMBytes,
                contextWindowTokens: preset.contextWindowTokens,
                platformCompatibility: preset.platformCompatibility
            ))
        }

        // ── 2. FastVLM MLX weights (Qwen2-0.5B + projector) ──────────────────
        // Apple's official public FastVLM weights on HuggingFace.
        // The repo ID is read from AppSettings so users can swap to a
        // different mirror (apple/*, mlx-community/*, or their own) if the
        // default ever changes.
        let fastVLMRepo = AppSettings.shared.fastVLMRepoID
        let fastVLMDest = docs
            .appendingPathComponent("FastVLMModels")
            .appendingPathComponent(FastVLMConfig.mlxModelDirectory)

        models.append(DownloadableModel(
            id: FastVLMService.modelID,
            displayName: "FastVLM MLX Weights",
            subtitle: "On-device vision encoder · required for Lens",
            sizeLabel: "~1.8 GB",
            category: .vlm,
            isRequired: true,
            docURL: "https://huggingface.co/\(fastVLMRepo)",
            downloader: HFModelDownloadManager(
                repoID: fastVLMRepo,
                destination: fastVLMDest
            ),
            approxRAMBytes: MemoryAdvisor.estimatedFootprint(for: FastVLMService.modelID)
        ))

        // ── 2b. Curated VLM catalog ──────────────────────────────────────────
        // These appear in the Models tab → Catalog section so users can
        // download them with one tap, bypassing HF Search. HF Search
        // tends to surface Google's gated `google/gemma-3-*` repos first
        // (401 without an HF login), and our preferred mlx-community
        // quantized mirrors don't always rank high enough to find
        // without the exact repo path.
        //
        // Every entry here lands in `Documents/HFModels/<flattened>/`
        // (matches the path checked by `LensInferenceLoop.stagedDirectory`
        // and `CodingAssistantService.preStagedDirectory`).
        struct CuratedVLM {
            let repoID: String
            let displayName: String
            let sizeLabel: String
            let approxRAMBytes: Int64
            /// Capability pills shown on the row. .vision is implicit
            /// for every VLM and added below — list only the extras
            /// (.thinking, .best, .recommended, .newRelease).
            let capabilities: Set<ModelCapability>
            /// Optional one-paragraph description for the detail sheet.
            let longDescription: String?
            /// Repositories such as GGUF collections contain several complete
            /// quantizations. Download only the validated model/projector pair
            /// instead of every variant in the repository.
            var fileAllowlist: [String]? = nil
            /// Execution backend is part of the curated compatibility contract;
            /// do not infer it from a repository naming convention.
            var runtime: ModelRuntime = .mlx
            var revision: String = "main"
            var platformCompatibility: ModelPlatformCompatibility? = nil
        }
        var curatedVLMs: [CuratedVLM] = [
            // Qwen3-VL family — Qwen3VL.swift in mlx-swift-examples.
            // Compatible (no upstream bug). Sizes picked to fit the
            // per-process memory cap on each device class.
            CuratedVLM(
                repoID: "mlx-community/Qwen3-VL-2B-Instruct-4bit",
                displayName: "Qwen 3 VL 2B Instruct (4-bit)",
                sizeLabel: "~1.7 GB",
                approxRAMBytes: 2_700_000_000,
                capabilities: [.thinking],
                longDescription: "Compact multimodal model from the Qwen team. Strong at general scene description and document understanding; ideal for mid-tier devices."
            ),
            CuratedVLM(
                repoID: "mlx-community/Qwen3-VL-4B-Instruct-4bit",
                displayName: "Qwen 3 VL 4B Instruct (4-bit)",
                sizeLabel: "~2.9 GB",
                approxRAMBytes: 4_600_000_000,
                capabilities: [.thinking, .best],
                longDescription: "Larger Qwen 3 VL variant with sharper visual reasoning. Recommended for Pro / Max devices with ≥6 GB process memory."
            ),
            // Gemma 3 4B IT multimodal. Route this family through the
            // vendored llama.cpp + mtmd backend rather than MLX. Gemma's MLX
            // processor forces a 896² SigLIP pass and previously crossed the
            // iOS process ceiling during vision prefill. The same app already
            // vendors mtmd's Gemma 3 implementation; its bounded context and
            // mmap-backed Q4 weights make the model practical on Max devices.
            // The allowlist is essential: this repo contains Q4, Q8 and f16
            // variants (15+ GB total), but one text model + mmproj is a complete
            // runnable VLM pair.
            CuratedVLM(
                repoID: "ggml-org/gemma-3-4b-it-GGUF",
                displayName: "Gemma 3 4B IT (Q4_K_M GGUF)",
                sizeLabel: "~3.4 GB",
                // 2.49 GB Q4 text weights + 851 MB f16 vision projector.
                // Runtime estimate includes the bounded 1K context, mtmd
                // vision graph and transient load/warmup buffers.
                approxRAMBytes: 5_350_000_000,
                capabilities: [],
                longDescription: "Google's multimodal Gemma 3 with its 896² SigLIP encoder, running through llama.cpp + mtmd with a memory-bounded Lens profile.",
                fileAllowlist: [
                    "gemma-3-4b-it-Q4_K_M.gguf",
                    "mmproj-model-f16.gguf",
                ],
                runtime: .llamaCpp
            ),
            // SmolVLM2-500M-Video-Instruct GGUF — runs through
            // llama.cpp + mtmd (LlamaCppVLMService), NOT MLX. The
            // MLX integration of this model family is broken
            // upstream (see LENS_PIPELINE.md); the GGUF + llama.cpp
            // path doesn't share that bug. ~520 MB total (LLM Q8_0
            // + mmproj Q8_0). Fast, well-tested OCR / screen-reading.
            CuratedVLM(
                repoID: "ggml-org/SmolVLM2-500M-Video-Instruct-GGUF",
                displayName: "SmolVLM 2 500M (Q8 GGUF)",
                sizeLabel: "~520 MB",
                approxRAMBytes: 850_000_000,
                capabilities: [.recommended],
                longDescription: "Tiny but capable VLM by Hugging Face, running through llama.cpp + mtmd. Fast on every device tier — great default for screen reading and OCR.",
                runtime: .llamaCpp
            ),
        ]
        if LFM3Catalog.isEnabled {
            curatedVLMs.append(CuratedVLM(
                repoID: LFM3Catalog.vision.repoID,
                displayName: "LFM3 VL 2B (QAD 4-bit)",
                sizeLabel: "~1.25 GB",
                approxRAMBytes: 2_500_000_000,
                capabilities: [.newRelease, .thinking],
                longDescription: "DFlash2 ready (pair with LFM3 VL 2B · DFlash2 Drafter). Liquid AI's image and text model. Downloads the 4-bit model and its matching vision projector. LFM Open License v1.0 applies, including a commercial revenue threshold.",
                fileAllowlist: LFM3Catalog.vision.fileAllowlist,
                runtime: .llamaCpp,
                revision: LFM3Catalog.vision.revision
            ))
            if LFM3Catalog.omniRuntimeAvailable {
                // No .thinking: Omni's template defaults thinking off and the
                // model card does not support enabling it.
                curatedVLMs.append(CuratedVLM(
                    repoID: LFM3Catalog.omni.repoID,
                    displayName: "LFM3 Omni 2B (4-bit)",
                    sizeLabel: "~1.56 GB",
                    approxRAMBytes: 3_000_000_000,
                    capabilities: [.newRelease],
                    longDescription: "Liquid AI's model for text, images, audio and video. Ask about photos, videos with their sound and Lens clips, or pick it for voice. Downloads the 4-bit model and its matching projector. LFM Open License v1.0 applies, including a commercial revenue threshold.",
                    fileAllowlist: LFM3Catalog.omni.fileAllowlist,
                    runtime: .llamaCpp,
                    revision: LFM3Catalog.omni.revision
                ))
            }
        }
        // Gemma 4 12B (4-bit) — Google's unified encoder-free multimodal
        // model. Loads via the `gemma4` type registered in mlx-swift-lm 3.x
        // (text+vision; audio parsed but not yet processed). ~7 GB on disk,
        // ~16 GB real footprint → .max-tier only. STAGED: appended only when
        // `gemma4CatalogEnabled` is flipped after on-device verification of
        // the runtime bump (see the flag near the top of this file).
        if Self.gemma4CatalogEnabled {
            curatedVLMs.append(
                CuratedVLM(
                    repoID: "mlx-community/gemma-4-12B-it-4bit",
                    displayName: "Gemma 4 12B IT (4-bit)",
                    sizeLabel: "~7 GB",
                    approxRAMBytes: 16_000_000_000,
                    capabilities: [.best, .newRelease],
                    longDescription: "Google's unified, encoder-free multimodal Gemma 4. Vision + text in a single backbone; strong document and scene understanding. Large — best on Max-tier devices with ≥16 GB unified memory."
                )
            )
        }
        curatedVLMs += MiniCPMV47Catalog.downloadableModels.map { model in
            CuratedVLM(
                repoID: model.repoID,
                displayName: model.displayName,
                sizeLabel: "~\(model.downloadBytes.formattedBytes)",
                approxRAMBytes: model.approxRAMBytes,
                capabilities: [.newRelease],
                longDescription: model.description,
                fileAllowlist: model.fileAllowlist,
                runtime: .llamaCpp,
                revision: model.revision,
                platformCompatibility: MiniCPMV47Catalog.is35B(model.repoID) ? .highMemoryMobileAndMac : nil
            )
        }
        for vlm in curatedVLMs {
            let flattened = vlm.repoID.replacingOccurrences(of: "/", with: "_")
            let dest = docs.appendingPathComponent("HFModels")
                .appendingPathComponent(flattened)
            // Every entry in this list is a VLM, so .vision is implicit.
            var caps = vlm.capabilities
            caps.insert(.vision)
            models.append(DownloadableModel(
                id: vlm.repoID,
                displayName: vlm.displayName,
                // Human description first; repo id is demoted to the meta line.
                subtitle: vlm.longDescription ?? vlm.repoID,
                sizeLabel: vlm.sizeLabel,
                category: .vlm,
                isRequired: false,
                docURL: "https://huggingface.co/\(vlm.repoID)",
                downloader: HFModelDownloadManager(
                    repoID: vlm.repoID,
                    destination: dest,
                    branch: vlm.revision,
                    fileAllowlist: vlm.fileAllowlist
                ),
                repoID: vlm.repoID,
                capabilities: caps,
                longDescription: vlm.longDescription,
                runtime: vlm.runtime,
                approxRAMBytes: vlm.approxRAMBytes,
                platformCompatibility: vlm.platformCompatibility
            ))
        }

        // ── 2b. Optional DFlash2 speculative drafters (LFM3 & Qwen4) ─────────
        if LFM3Catalog.isEnabled {
            for drafter in LFM3Catalog.drafters {
                let isVisionDrafter = drafter.targetRepoID == LFM3Catalog.vision.repoID
                let title = isVisionDrafter ? "LFM3 VL 2B · DFlash2 Drafter" : "LFM3 1.7B · DFlash2 Drafter"
                let targetName = isVisionDrafter ? "LFM3 VL 2B" : "LFM3 1.7B"
                let caps: Set<ModelCapability> = isVisionDrafter ? [.newRelease, .fast, .vision] : [.newRelease, .fast]
                let dest = ModelStoragePaths.drafterDirectory(named: drafter.storageDirectoryName)
                models.append(DownloadableModel(
                    id: drafter.repoID,
                    displayName: title,
                    subtitle: "Speed add-on for \(targetName) · Q4_0 · ~232 MB",
                    sizeLabel: "~\(drafter.bytes.formattedBytes)",
                    category: .utility,
                    isRequired: false,
                    docURL: "https://huggingface.co/\(drafter.repoID)",
                    downloader: HFModelDownloadManager(
                        repoID: drafter.repoID,
                        destination: dest,
                        branch: drafter.revision,
                        fileAllowlist: drafter.fileAllowlist
                    ),
                    repoID: drafter.repoID,
                    capabilities: caps,
                    longDescription: "Optional companion DFlash2 speculative-decoding drafter for \(targetName) (Q4_0 weights with Q8_0 selector tables). Not a standalone model; activates automatically on Metal when installed alongside \(targetName). LFM Open License v1.0 applies, including a commercial revenue threshold.",
                    runtime: .llamaCpp,
                    approxRAMBytes: 420_000_000
                ))
            }
        }
        if Qwen4Catalog.isEnabled {
            for drafter in Qwen4Catalog.drafters {
                let dest = ModelStoragePaths.drafterDirectory(named: drafter.storageDirectoryName)
                models.append(DownloadableModel(
                    id: drafter.repoID,
                    displayName: "Qwen4 35B · DFlash2 Drafter",
                    subtitle: "Speed add-on for Qwen4 35B & Pack of Pups · Q4_K_M · ~240 MB",
                    sizeLabel: "~\(drafter.bytes.formattedBytes)",
                    category: .utility,
                    isRequired: false,
                    docURL: "https://huggingface.co/\(drafter.repoID)",
                    downloader: HFModelDownloadManager(
                        repoID: drafter.repoID,
                        destination: dest,
                        branch: drafter.revision,
                        fileAllowlist: drafter.fileAllowlist
                    ),
                    repoID: drafter.repoID,
                    capabilities: [.newRelease, .fast],
                    longDescription: "Optional companion DFlash2 block-diffusion speculative-decoding drafter for Qwen4-35B-A3B and Pack of Pups (Q4_K_M, ~240 MB, Apache-2.0). Not a standalone model; activates automatically on Metal when installed alongside a Qwen4 35B target.",
                    runtime: .llamaCpp,
                    approxRAMBytes: 420_000_000
                ))
            }
        }

        // ── 3. Official KittenTTS 0.8 ONNX variants ───────────────────────────
        // The repo's real layout (probed via HF tree API):
        //   nano/kittentts_10s.mlmodelc/...     ← pre-compiled CoreML
        //   nano/voices.npz                      ← voice embeddings
        //   mini/kittentts_mini_10s.mlmodelc/...
        //   mini/voices.npz
        // Previous allowlist asked for `kitten_tts_nano.mlpackage/` which
        // doesn't exist in this repo — so the download fetched nothing into
        // the expected location and the validator reported "not found" on
        // every cold launch (the user-reported "re-download every time"
        // bug). Allowlist now matches real paths exactly.
        for configuration in KittenManifest.configurations {
            let title: String
            let memory: Int64
            switch configuration.id {
            case .micro08:
                title = "KittenTTS Micro 0.8"
                memory = 300_000_000
            case .nano08Int8:
                title = "KittenTTS Nano 0.8 INT8"
                memory = 220_000_000
            case .mini08:
                title = "KittenTTS Mini 0.8"
                memory = 550_000_000
            }
            let bytes = configuration.artifacts.reduce(Int64(0)) { $0 + $1.expectedBytes }
            models.append(DownloadableModel(
                id: configuration.id.rawValue,
                displayName: title,
                subtitle: "Official KittenML ONNX · 8 English voices · 24 kHz",
                sizeLabel: "~\(bytes.formattedBytes)",
                category: .voice,
                docURL: "https://huggingface.co/\(configuration.repositoryID)",
                downloader: HFModelDownloadManager(
                    repoID: configuration.repositoryID,
                    destination: configuration.installedDirectory,
                    branch: configuration.revision,
                    fileAllowlist: configuration.artifacts.map(\.relativePath)
                ),
                approxRAMBytes: memory,
                supportedVoiceEngine: .kittenTTS
            ))
        }

        // ── 5. Kokoro-82M CoreML ─────────────────────────────────────────────
        // Uses aufklarer/Kokoro-82M-CoreML — the cleanest public CoreML
        // export of Kokoro-82M today. Layout (probed via HF tree API):
        //
        //   kokoro_5s.mlmodelc/   ← main acoustic model, pre-compiled
        //   G2PEncoder.mlmodelc/  ← grapheme-to-phoneme encoder
        //   G2PDecoder.mlmodelc/  ← grapheme-to-phoneme decoder
        //   voices/<voice>.json   ← per-voice style vectors (57 voices)
        //   config.json, pipeline_config.json, g2p_vocab.json,
        //   vocab_index.json
        //
        // Allowlist matches these exact paths so the downloader produces
        // a usable directory that VoiceModelBundleValidator.kokoroModelURL
        // and KokoroTTSService.load can find offline. Earlier the catalog
        // had no Kokoro entry at all — users could pick the engine but
        // never download it through the app.
        let kokoroDest = docs.appendingPathComponent("VoiceModels/Kokoro")
        models.append(DownloadableModel(
            id: "kokoro-82m",
            displayName: "Kokoro-82M",
            subtitle: "aufklarer/Kokoro-82M-CoreML · 57 voices, 9 languages",
            sizeLabel: "~330 MB",
            category: .voice,
            docURL: "https://huggingface.co/aufklarer/Kokoro-82M-CoreML",
            downloader: HFModelDownloadManager(
                repoID: "aufklarer/Kokoro-82M-CoreML",
                destination: kokoroDest,
                // Same revision AuditedModelRevisions.json pins for App Store
                // builds. Upstream re-exported kokoro_5s on 2026-10-23; research
                // builds stay on the export KokoroTTSService was tested with.
                branch: "f8ff771e4cab0bb3368e8af3a090a7e847485401",
                fileAllowlist: [
                    "kokoro_5s.mlmodelc/",
                    "G2PEncoder.mlmodelc/",
                    "G2PDecoder.mlmodelc/",
                    "voices/",
                    "config.json",
                    "pipeline_config.json",
                    "g2p_vocab.json",
                    "vocab_index.json",
                ]
            ),
            approxRAMBytes: 400_000_000,
            supportedVoiceEngine: .kokoro
        ))

        // ── 5b. Supertonic 3 — multilingual neural TTS on ONNX Runtime ───────
        // Supertone/supertonic-3 (OpenRAIL-M weights): four ONNX models plus
        // ten preset voice styles; 31 languages, 44.1 kHz.
        models.append(DownloadableModel(
            id: "supertonic-3",
            displayName: "Supertonic 3",
            subtitle: "Supertone/supertonic-3 · 10 voices, 31 languages",
            sizeLabel: "~400 MB",
            category: .voice,
            docURL: "https://huggingface.co/Supertone/supertonic-3",
            downloader: HFModelDownloadManager(
                repoID: "Supertone/supertonic-3",
                destination: docs.appendingPathComponent("VoiceModels/Supertonic"),
                branch: "3cadd1ee6394adea1bd021217a0e650ede09a323",
                fileAllowlist: ["onnx/", "voice_styles/", "LICENSE"]
            ),
            approxRAMBytes: 700_000_000,
            supportedVoiceEngine: .supertonic
        ))

        // ── 5c. Paradee-8M — tiny English neural TTS on ONNX Runtime ─────────
        // sahilmahendrakar/Paradee-8M-v1.2 (Apache-2.0): Kokoro distilled
        // into one 8.5 MB int8 graph; uses the app's own phonemizer.
        models.append(DownloadableModel(
            id: "paradee-8m",
            displayName: "Paradee-8M",
            subtitle: "sahilmahendrakar/Paradee-8M-v1.2 · 2 English voices",
            sizeLabel: "~9 MB",
            category: .voice,
            docURL: "https://huggingface.co/sahilmahendrakar/Paradee-8M-v1.2",
            downloader: HFModelDownloadManager(
                repoID: "sahilmahendrakar/Paradee-8M-v1.2",
                destination: docs.appendingPathComponent("VoiceModels/Paradee"),
                branch: "ed2934d4df8a4fd891e29584c5e1104649409765",
                fileAllowlist: ["onnx/paradee_int8.onnx", "config.json", "LICENSE"]
            ),
            approxRAMBytes: 60_000_000,
            supportedVoiceEngine: .paradee
        ))

        // ── 6. Whisper.cpp base.en — on-device English STT ────────────────────
        // Replaces SFSpeechRecognizer's network-dependent path for users who
        // download this model. ~142 MB, ~3× realtime on A17 Pro. Lives in
        // HFModels/ggerganov_whisper.cpp/ so WhisperModelCatalog.installedModelPath
        // can resolve it via the standard staged-directory probe.
        let whisperDest = docs
            .appendingPathComponent("HFModels")
            .appendingPathComponent("ggerganov_whisper.cpp")
        models.append(DownloadableModel(
            id: "whisper-base-en",
            displayName: "Whisper base.en",
            subtitle: "ggerganov/whisper.cpp · English STT, on-device",
            sizeLabel: "~142 MB",
            category: .voice,
            docURL: "https://huggingface.co/ggerganov/whisper.cpp",
            downloader: HFModelDownloadManager(
                repoID: "ggerganov/whisper.cpp",
                destination: whisperDest,
                fileAllowlist: ["ggml-base.en.bin"]
            )
        ))

        // ── 6. Whisper.cpp base (multilingual) — 99-language STT ──────────────
        // Slightly larger (~142 MB same as english-only base), but covers 99
        // languages so users who dictate in non-English can pick this instead.
        // Lives in the same staged dir; WhisperModelCatalog falls back to
        // whichever .bin it finds first.
        models.append(DownloadableModel(
            id: "whisper-base-multi",
            displayName: "Whisper base (multilingual)",
            subtitle: "ggerganov/whisper.cpp · 99 languages, on-device",
            sizeLabel: "~142 MB",
            category: .voice,
            docURL: "https://huggingface.co/ggerganov/whisper.cpp",
            downloader: HFModelDownloadManager(
                repoID: "ggerganov/whisper.cpp",
                destination: whisperDest,
                fileAllowlist: ["ggml-base.bin"]
            )
        ))

        // ── 6a. Parakeet TDT 0.6B v3 — 25-language STT on ONNX Runtime ──────
        // istupakov/parakeet-tdt-0.6b-v3-onnx (NVIDIA weights, CC-BY-4.0):
        // only the int8 files ParakeetTranscriber loads.
        models.append(DownloadableModel(
            id: "parakeet-tdt-v3",
            displayName: "Parakeet TDT 0.6B v3",
            subtitle: "nvidia/parakeet-tdt-0.6b-v3 · 25 European languages, on-device",
            sizeLabel: "~670 MB",
            category: .voice,
            docURL: "https://huggingface.co/istupakov/parakeet-tdt-0.6b-v3-onnx",
            downloader: HFModelDownloadManager(
                repoID: "istupakov/parakeet-tdt-0.6b-v3-onnx",
                destination: docs.appendingPathComponent("VoiceModels/Parakeet"),
                branch: "8f23f0c03c8761650bdb5b40aaf3e40d2c15f1ce",
                fileAllowlist: VoiceModelBundleValidator.parakeetFiles
            ),
            approxRAMBytes: 900_000_000
        ))

        // ── 6a'. Nemotron 3.5 ASR — every interface language, ONNX Runtime ──
        // soniqo/Nemotron-3.5-ASR-Streaming-Multilingual-0.6B-ONNX-INT8 (NVIDIA Open Model License):
        // the int8 encoder, decoder and joint plus the vocab and language prompts.
        models.append(DownloadableModel(
            id: "nemotron-3.5-asr",
            displayName: "Nemotron 3.5 ASR",
            subtitle: "nvidia/nemotron-3.5-asr-streaming-0.6b · 40+ languages, on-device",
            sizeLabel: "~755 MB",
            category: .voice,
            docURL: "https://huggingface.co/soniqo/Nemotron-3.5-ASR-Streaming-Multilingual-0.6B-ONNX-INT8",
            downloader: HFModelDownloadManager(
                repoID: "soniqo/Nemotron-3.5-ASR-Streaming-Multilingual-0.6B-ONNX-INT8",
                destination: docs.appendingPathComponent("VoiceModels/Nemotron"),
                branch: "1ce4daedd303e01d4e603634a72c28562f1a6855",
                fileAllowlist: VoiceModelBundleValidator.nemotronFiles
            ),
            approxRAMBytes: 1_300_000_000
        ))

        // ── 6b. More whisper.cpp sizes — same runtime, same staged dir ───────
        // WhisperModelCatalog.preferredFilenames picks the best one on disk.
        for extra in Self.whisperExtras {
            models.append(DownloadableModel(
                id: extra.id,
                displayName: extra.name,
                subtitle: "ggerganov/whisper.cpp · \(extra.detail)",
                sizeLabel: extra.size,
                category: .voice,
                docURL: "https://huggingface.co/ggerganov/whisper.cpp",
                downloader: HFModelDownloadManager(
                    repoID: "ggerganov/whisper.cpp",
                    destination: whisperDest,
                    fileAllowlist: [extra.file]
                )
            ))
        }
        models.removeAll { AppStoreModelPolicy.restriction(for: $0.sourceRepoID) != nil
            || AppStoreModelPolicy.restriction(for: $0.id) != nil
            || (AppStoreModelPolicy.isPublicDistribution && $0.downloader != nil
                && AppStoreModelPolicy.downloadRevision(for: $0.sourceRepoID) == nil) }
    }

    // MARK: - Deletion

    /// Single funnel for deleting a model from the UI. Owning services are
    /// unloaded before the files go, so deleted weights aren't left mapped;
    /// selections are reset only once the delete succeeded, so a failed
    /// delete keeps the user's pick. Failures surface as a toast instead of
    /// being swallowed by `try?`.
    func handleDeletion(of model: DownloadableModel) {
        unloadOwners(of: model)
        do {
            try model.delete()
        } catch {
            ToastCenter.shared.error("Couldn't delete \(model.displayName)",
                                      detail: error.localizedDescription)
            return
        }
        resetActiveSelections(for: model)
        InstalledModelRegistry.shared.remove(repoID: model.sourceRepoID, directory: model.downloader?.destination)
        LocalModelRegistry.invalidateMemoryMetadataCache()
        // Custom (HF-searched / imported) models also leave the catalog —
        // built-in entries stay so the user can re-download.
        if !model.isRequired {
            unregisterCustom(repoID: model.id)
        }
        HapticManager.impact(.medium)
        ToastCenter.shared.info("Deleted \(model.displayName)")
        refreshStorageStats()
    }

    /// Unloads every service holding `model`. A conversation can run a model
    /// other than the saved default, so the assistant's live selection is
    /// checked as well as the setting.
    private func unloadOwners(of model: DownloadableModel) {
        let settings = AppSettings.shared
        let assistant = CodingAssistantService.shared
        if Self.selects(model, assistantID: settings.assistantModelID)
            || Self.selects(model, assistantID: assistant.activeSelectionID) {
            assistant.unload()
        }
        if Self.selects(model, visualID: settings.cameraVisualModelID) {
            if model.id == FastVLMService.modelID {
                FastVLMService.shared.unload()
            } else {
                MLXVisionService.shared.unload()
                // A GGUF Lens model runs in llama.cpp, not MLX. Left loaded, its
                // unlinked weights keep their memory and disk space.
                LlamaCppVLMService.shared.unload()
            }
        }
        if let variant = KittenVariant(rawValue: model.id),
           VoiceSettingsStore.shared.selectedKittenVariant == variant {
            VoiceService.shared.kittenEngine.unload()
        }
        if LFM3Catalog.isDrafter(model.sourceRepoID) {
            if LFM3Catalog.isFamily(assistant.activeModel.repoID) {
                assistant.unload()
            }
            if let activeVLM = LlamaCppVLMService.shared.activeRepoID,
               !LFM3Catalog.isOmni(activeVLM), LFM3Catalog.isVision(activeVLM) {
                LlamaCppVLMService.shared.unload()
            }
        }
        if Qwen4Catalog.isDrafter(model.sourceRepoID), Qwen4Catalog.isFamily(assistant.activeModel.repoID) {
            assistant.unload()
        }
    }

    /// Points every selection of the deleted `model` back at its default.
    private func resetActiveSelections(for model: DownloadableModel) {
        let settings = AppSettings.shared
        let assistant = CodingAssistantService.shared

        if Self.selects(model, assistantID: settings.assistantModelID) {
            settings.assistantModelID = AssistantModelCatalog.presets.first?.id ?? ""
            settings.hasPickedAssistantModel = false
        }
        // The live model may be a conversation's pick rather than the
        // default. Repoint it at the default without loading, so the next
        // send doesn't try to load deleted weights.
        if Self.selects(model, assistantID: assistant.activeSelectionID) {
            Task { await assistant.adoptSelectionWithoutLoading(AssistantModelCatalog.currentSelection()) }
        }
        if Self.selects(model, assistantID: settings.voiceConversationModelID) {
            settings.voiceConversationModelID = ""
        }
        if Self.selects(model, visualID: settings.cameraVisualModelID) {
            settings.cameraVisualModelID = ""        // default = FastVLM
            settings.hasPickedCameraVisualModel = false
        }

        if let engine = model.supportedVoiceEngine,
           settings.voiceEngine == engine.rawValue {
            settings.voiceEngine = VoiceEngineKind.appleSystem.rawValue
        }

        if let variant = KittenVariant(rawValue: model.id),
           VoiceSettingsStore.shared.selectedKittenVariant == variant {
            VoiceSettingsStore.shared.selectEngine(.appleSystem)
        }
    }

    private static func selects(_ model: DownloadableModel, assistantID stored: String) -> Bool {
        let id = LocalModelRegistry.unwrapAssistantSelectionID(stored)
        return id == model.id || id == model.sourceRepoID
    }

    /// Camera / visual persists the canonical source repo, which can differ
    /// from the catalog preset id for one-package, dual-role models.
    private static func selects(_ model: DownloadableModel, visualID stored: String) -> Bool {
        let id = LocalModelRegistry.storedVisionSelectionID(stored)
        return id == model.id || id == model.sourceRepoID || id == model.subtitle
    }

    // MARK: - Refresh

    func refreshAllStates() {
        reconcileInstalledRegistry()
        for model in models { model.checkIfReady() }
        // A download may have completed or a model been removed; drop the
        // cached on-disk sizes so the Models-tab fit badges re-measure.
        MemoryAdvisor.invalidateFootprintCache()
        refreshStorageStats()
    }

    // MARK: - Convenience

    var fastvlmModel: DownloadableModel? { models.first { $0.id == FastVLMService.modelID } }
    var qwen3Model:   DownloadableModel? { models.first { $0.id == "qwen3-4b" } }

    // MARK: - Storage stats (cached, computed off-main)
    //
    // The directory walks behind these cover multi-GB trees; computing them
    // synchronously on MainActor froze the UI. The UI reads these cached
    // values; `refreshStorageStats()` recomputes them in the background on
    // the existing triggers (init / refreshAllStates / delete / cleanup /
    // download completion).

    @Published private(set) var totalStorageUsed: Int64 = 0
    @Published private(set) var orphanedDownloadBytes: Int64 = 0

    /// Models living in the HubApi cache — assistant lazy-downloads and
    /// image-gen repos — that no Download Center entry accounts for.
    ///
    /// `totalStorageUsed` has included the hub cache since it was the only way
    /// to stop the number reading "0 MB" while gigabytes sat on disk. But the
    /// *counts* next to it still came from `models.filter(\.isReady)`, which
    /// never sees a hub-cache model. That produced the reverse contradiction:
    /// "878.5 mb · 0 installed" on a device with a resident assistant. Counted
    /// in the same directory walk that produces the bytes, so the two figures
    /// can never disagree again.
    @Published private(set) var hubCacheModelCount: Int = 0

    /// Recomputes `totalStorageUsed` and `orphanedDownloadBytes` off the
    /// main actor and publishes the results.
    func refreshStorageStats() {
        // Snapshot inputs on MainActor. Shared destinations (KittenTTS
        // Nano/Mini, the two Whisper variants) are deduped via the Set so
        // each unique directory is summed exactly once.
        var readyDirs = Set<String>()
        for m in models {
            guard let d = m.downloader, d.state == .ready else { continue }
            readyDirs.insert(d.destination.standardizedFileURL.path)
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        // The HubApi cache (assistant lazy-downloads + image-gen models)
        // is real model storage too — it was invisible to this number.
        // It's disjoint from the Download Center roots, so no dedupe needed.
        let hubCache = docs.appendingPathComponent("huggingface", isDirectory: true)
        let orphans = orphanedDownloadDirectories()
        // Enumerated on the main actor alongside the other inputs, then
        // counted off it — same snapshot the byte total is computed from.
        let hubRepos = hubCacheRepoDirectories()

        Task.detached(priority: .utility) { [readyDirs, orphans, hubRepos] in
            let fm = FileManager.default
            var total: Int64 = 0
            for path in readyDirs {
                total += (try? fm.allocatedSizeOfDirectory(
                    at: URL(fileURLWithPath: path, isDirectory: true))) ?? 0
            }
            total += (try? fm.allocatedSizeOfDirectory(at: hubCache)) ?? 0
            // Only repos that actually hold bytes count as installed — an
            // empty directory left behind by a cancelled fetch is not a model.
            let hubCount = hubRepos.reduce(0) { count, url in
                let size = (try? fm.allocatedSizeOfDirectory(at: url)) ?? 0
                return size > 0 ? count + 1 : count
            }
            let orphanBytes = orphans.reduce(Int64(0)) { sum, url in
                sum + ((try? fm.allocatedSizeOfDirectory(at: url)) ?? 0)
            } + BackgroundDownloadCoordinator.staleResumeDataBytes()
            await MainActor.run { [total, orphanBytes, hubCount] in
                self.totalStorageUsed = total
                self.orphanedDownloadBytes = orphanBytes
                self.hubCacheModelCount = hubCount
            }
        }
    }

    // MARK: - Orphaned / partial download cleanup
    //
    // A cancelled download can leave files on disk. Resumable Hugging Face
    // downloads with a receipt now return to the catalog on launch; older
    // orphan folders without one still need storage-cleanup access.

    /// Roots that hold one-repo-per-subdirectory model downloads. Voice models
    /// Incremental, single-file download of the OPTIONAL advisory prerouter
    /// into the already-installed 35B directory. Never touches the base
    /// checkpoint or LoRA, and never runs during generation.
    func make35BPrerouterDownloader() -> HFModelDownloadManager? {
        guard let preset = AssistantModelCatalog.presets.first(where: {
            $0.runtime == .edge0MLX
                && Edge0ModelFamily.resolve(repoID: $0.repoID) == .qwen35MoE
        }) else {
            return nil
        }
        let dirName = preset.repoID.split(separator: "/").last
            .map(String.init) ?? preset.repoID
        let destination = ModelStoragePaths.llmModelDirectory(named: dirName)
        let downloader = HFModelDownloadManager(
            repoID: preset.repoID,
            destination: destination,
            branch: Edge0ModelFamily.qwen35MoEPinnedRevision
        )
        downloader.fileAllowlist = Edge0_35BModelArtifacts.optionalPrerouterAllowlist
        return downloader
    }

    /// live under shared, allowlisted folders (KittenTTS/Kokoro variants share
    /// a directory) so they're deliberately excluded — partial cleanup there
    /// would risk deleting a sibling variant's files.
    private var modelStorageRoots: [URL] {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return ["HFModels", "LLMModels", "GGUFModels", "FastVLMModels"]
            .map { docs.appendingPathComponent($0, isDirectory: true) }
    }

    /// Destination paths cleanup must never touch: any model that's ready,
    /// actively downloading/enumerating, or required (e.g. FastVLM).
    private func protectedDestinationPaths() -> Set<String> {
        var protected = Set<String>()
        for m in models {
            guard let d = m.downloader else { continue }
            let keep = m.isReady || d.state.isActive || m.isRequired
            if keep {
                protected.insert(d.destination.standardizedFileURL.path)
            }
        }
        // HubApi-cache directories holding a usable model are not orphans:
        //   • any assistant preset (plus the current selection, which can be
        //     a non-preset downloaded/custom id) whose weights resolve via
        //     preStagedDirectory — the exact directory MLX loads from;
        //   • image-generation repos ImageGenerationService reports installed.
        for preset in AssistantModelCatalog.presets {
            if let staged = CodingAssistantService.preStagedDirectory(for: preset) {
                protected.insert(staged.standardizedFileURL.path)
            }
        }
        // Non-preset current selection (downloaded:/imported:/custom: ids).
        // Resolved against our own `models` rather than via
        // AssistantModelCatalog.currentSelection() — that helper reaches
        // back into ModelDownloadCenter.shared, which would re-enter the
        // singleton while init is still running.
        let storedAssistant = AppSettings.shared.assistantModelID
        if !AssistantModelCatalog.presets.contains(where: { $0.id == storedAssistant }),
           let descriptor = LocalModelRegistry.descriptor(
               forStoredAssistantID: storedAssistant, catalog: models),
           let assistantModel = descriptor.assistantModel,
           let staged = CodingAssistantService.preStagedDirectory(
               for: assistantModel) {
            protected.insert(staged.standardizedFileURL.path)
        }
        // Belt-and-suspenders: ALWAYS protect the active assistant's hub-cache
        // directories derived straight from its repoID — even when the
        // descriptor above fails to resolve (it can miss for downloaded:/custom:
        // ids while the scan is still running). Otherwise the orphan sweep
        // ("Clean up partial downloads") deletes the loaded model's weights.
        var bareRepo = storedAssistant
        for prefix in ["downloaded:", "imported:", "custom:"] where bareRepo.hasPrefix(prefix) {
            bareRepo = String(bareRepo.dropFirst(prefix.count))
        }
        let parts = bareRepo.split(separator: "/")
        if parts.count == 2 {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let hf = docs.appendingPathComponent("huggingface", isDirectory: true)
            protected.insert(hf.appendingPathComponent("models/\(bareRepo)").standardizedFileURL.path)
            protected.insert(hf.appendingPathComponent("hub/models--\(parts[0])--\(parts[1])").standardizedFileURL.path)
        }

        // An image model that is still downloading is in flight, not an orphan:
        // from the Models card, or as the first step of a generation.
        let imageGen = ImageGenerationService.shared
        for m in ImageGenerationService.catalog
        where imageGen.isInstalled(m) || imageGen.isDownloading(m)
            || (imageGen.isWorking && m.id == imageGen.selectedModelID) {
            protected.insert(imageGen.repoDirectory(m.id).standardizedFileURL.path)
        }
        return protected
    }

    /// Per-repo directories inside the HubApi cache (Documents/huggingface).
    /// Two layouts exist there:
    ///   • models/<author>/<name>        — HubApi downloadBase default
    ///   • hub/models--<author>--<name>  — HF Hub canonical cache
    private func hubCacheRepoDirectories() -> [URL] {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let hfRoot = docs.appendingPathComponent("huggingface", isDirectory: true)

        func subdirectories(of url: URL) -> [URL] {
            guard let entries = try? fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: .skipsHiddenFiles
            ) else { return [] }
            return entries.filter { entry in
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: entry.path, isDirectory: &isDir)
                    && isDir.boolValue
            }
        }

        var repos: [URL] = []
        // models/<author>/<name> — repos sit one level below the author dir.
        for author in subdirectories(of: hfRoot.appendingPathComponent("models", isDirectory: true)) {
            repos.append(contentsOf: subdirectories(of: author))
        }
        repos.append(contentsOf: subdirectories(of: hfRoot.appendingPathComponent("hub", isDirectory: true)))
        return repos
    }

    /// Directories under the model storage roots that don't correspond to a
    /// ready / in-flight / required model — leftovers from a download that was
    /// cancelled or failed partway.
    func orphanedDownloadDirectories() -> [URL] {
        let fm = FileManager.default
        let protected = protectedDestinationPaths()
        var candidates: [URL] = []
        for root in modelStorageRoots {
            guard let entries = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: .skipsHiddenFiles
            ) else { continue }
            for entry in entries {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: entry.path, isDirectory: &isDir),
                      isDir.boolValue else { continue }
                candidates.append(entry)
            }
        }
        // HubApi cache repos (Documents/huggingface) used to be invisible
        // here, so partial lazy-downloads piled up with no way to clean
        // them. Usable assistant caches and installed image-gen repos are
        // protected above.
        candidates.append(contentsOf: hubCacheRepoDirectories())

        var orphans: [URL] = []
        for entry in candidates {
            let p = entry.standardizedFileURL.path
            // Skip anything that IS a protected destination, or an
            // ancestor/descendant of one (shared-root layouts).
            let collides = protected.contains { prot in
                prot == p || prot.hasPrefix(p + "/") || p.hasPrefix(prot + "/")
            }
            if collides { continue }
            orphans.append(entry)
        }
        return orphans
    }

    /// Deletes orphaned/partial download leftovers. Returns the number of bytes
    /// freed. Safe to call anytime — in-flight and ready models are protected.
    @discardableResult
    func cleanupOrphanedDownloads() -> Int64 {
        let fm = FileManager.default
        var freed = BackgroundDownloadCoordinator.clearAllResumeData()
        for url in orphanedDownloadDirectories() {
            let size = (try? fm.allocatedSizeOfDirectory(at: url)) ?? 0
            do {
                try fm.removeItem(at: url)
                freed += size
            } catch {
                Diagnostics.shared.error("Failed to remove orphan \(url.lastPathComponent): \(error)", category: "modeldownloadcenter")
            }
        }
        refreshStorageStats()
        return freed
    }
}

// MARK: - FileManager+BackupExclusion

extension FileManager {
    /// Marks `url` as excluded from iCloud/iTunes backups. Model weights are
    /// large and re-downloadable; without this every downloaded model was
    /// silently shipped into the user's backup. Setting the flag on a
    /// directory covers everything beneath it.
    static func excludeFromBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}

// MARK: - FileManager+DirectorySize

extension FileManager {
    func allocatedSizeOfDirectory(at url: URL) throws -> Int64 {
        guard let enumerator = self.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: .skipsHiddenFiles
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }
}

extension ModelDownloadCenter {
    /// whisper.cpp files beyond base/base.en, all in the pinned
    /// ggerganov/whisper.cpp revision. Quantized small/turbo keep the
    /// download and Metal footprint phone-sized.
    static let whisperExtras: [(id: String, name: String, detail: String, file: String, size: String)] = [
        ("whisper-tiny-en", "Whisper tiny.en", "English STT, fastest", "ggml-tiny.en.bin", "~78 MB"),
        ("whisper-tiny-multi", "Whisper tiny (multilingual)", "99 languages, fastest", "ggml-tiny.bin", "~78 MB"),
        ("whisper-small-en", "Whisper small.en", "English STT, more accurate", "ggml-small.en-q5_1.bin", "~190 MB"),
        ("whisper-small-multi", "Whisper small (multilingual)", "99 languages, more accurate", "ggml-small-q5_1.bin", "~190 MB"),
        ("whisper-large-v3-turbo", "Whisper large-v3-turbo", "99 languages, most accurate", "ggml-large-v3-turbo-q5_0.bin", "~574 MB"),
    ]
}
