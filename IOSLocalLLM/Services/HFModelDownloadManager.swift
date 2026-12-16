import Foundation
import Combine
import CryptoKit
import UIKit

extension Notification.Name {
    static let hfModelDownloadCompleted = Notification.Name("hfModelDownloadCompleted")
    static let hfModelDownloadStarted = Notification.Name("hfModelDownloadStarted")
}

// MARK: - HFModelDownloadManager
// Generic resumable downloader for any Hugging Face repository.
//
// Usage:
//   let mgr = HFModelDownloadManager(
//       repoID:      "mlx-community/llava-fastvithd_0.5b_stage3_llm.fp16",
//       destination: URL(fileURLWithPath: "…/FastVLMModels/llava-fastvithd_0.5b_stage3_llm.fp16")
//   )
//   await mgr.start()
//
// File enumeration:
//   1. Uses the HF file-tree API to list every blob in the repo.
//   2. Skips files that are already fully present at the destination.
//   3. Interrupted transfers resume via URLSession resume data that
//      BackgroundDownloadCoordinator persists per source URL (no HTTP
//      Range handling of our own — the background session owns it).
//
// Thread safety: all @Published mutations happen on MainActor.

@MainActor
final class HFModelDownloadManager: ObservableObject, Identifiable {

    // MARK: - Identity / config

    let id: String              // unique key, typically the repoID
    let repoID: String
    let branch: String
    let destination: URL
    /// If non-nil, only download files whose **path** matches the allowlist.
    /// Each entry is matched as a prefix (e.g. `"kitten_tts_nano.mlpackage/"`)
    /// OR exact equality (e.g. `"voices.npz"`).
    var fileAllowlist: [String]?
    /// Enabled only by the curated, pinned 35B catalog entry.
    var automaticallyRepackEdge035B = false

    var backgroundDownloadID: String {
        BackgroundDownloadJob.identifier(root: destination, ownerID: id, fileAllowlist: fileAllowlist)
    }

    func restoreBackgroundDownload(_ job: BackgroundDownloadJob) {
        guard !state.isActive, !isCancellingDownload,
              job.id == backgroundDownloadID, job.owner.revision == branch else { return }
        switch job.state {
        case .transferring, .verifying: start()
        case .paused: state = .paused
        case .failed: state = .failed("Download interrupted. Resume or cancel in Downloads.")
        }
    }

    // MARK: - Published state

    @Published private(set) var state: DownloadState = .idle
    @Published private(set) var progress: Double = 0           // 0–1
    @Published private(set) var downloadedBytes: Int64 = 0
    @Published private(set) var totalBytes: Int64 = 0
    @Published private(set) var currentFile: String = ""
    @Published private(set) var filesDone: Int = 0
    @Published private(set) var filesTotal: Int = 0
    @Published private(set) var isPreparingModel = false
    @Published private(set) var isCancellingDownload = false

    /// Structured category for the most-recent failure. Cleared when
    /// a new run starts. Catalog UI branches on this to decide whether
    /// to show a generic Retry button or the auth-specific "Set Token"
    /// CTA. .none means either no failure or a non-categorized one.
    @Published private(set) var lastFailureKind: FailureKind = .none

    enum FailureKind: Equatable {
        case none
        case generic
        case tokenRequired    // 401/403 with no token sent
        case tokenRejected    // 401/403 with a token sent (invalid / no access)
    }

    enum DownloadState: Equatable {
        case idle
        case paused                // user paused; keep completed files and resume data
        case enumerating            // fetching file list from HF API
        case downloading
        case ready                  // all files present
        case failed(String)

        var isActive: Bool {
            self == .enumerating || self == .downloading
        }

        static func == (lhs: DownloadState, rhs: DownloadState) -> Bool {
            switch (lhs, rhs) {
            case (.idle, .idle), (.paused, .paused), (.enumerating, .enumerating),
                 (.downloading, .downloading), (.ready, .ready): return true
            case (.failed(let a), .failed(let b)): return a == b
            default: return false
            }
        }
    }

    // MARK: - Private

    private var downloadTask: Task<Void, Never>?
    private var pendingInterruption: Task<Void, Never>?
    private var preparationObservers = Set<AnyCancellable>()
    private var preparationRetry: Task<Void, Never>?
    private var preparationWorker: Task<Void, Error>?
    private var preparationPreferenceKey: String { pausePreferenceKey + "-preparation" }
    private var preparationAutoResumeKey: String { pausePreferenceKey + "-preparation-auto-resume" }
    private var preparesEdge035B: Bool {
        automaticallyRepackEdge035B && repoID == Edge0ModelFamily.qwen35MoERepoID
            && Edge0ModelFamily.qwen35MoERepackRevisions.contains(branch)
    }
    private var preparesMiniCPM35B: Bool {
        repoID == MiniCPMV47Catalog.thirtyFiveBRepoID && branch == MiniCPMV47Catalog.thirtyFiveBRevision
    }
    private var preparesStreamingModel: Bool { preparesEdge035B || preparesMiniCPM35B }
    private struct PreparationPaused: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    private var pausePreferenceKey: String {
        "hf-download-paused-\(SHA256.hash(data: Data(destination.path.utf8)).map { String(format: "%02x", $0) }.joined())"
    }

    // MARK: - Init

    init(
        repoID: String,
        destination: URL,
        branch: String = "main",
        fileAllowlist: [String]? = nil
    ) {
        self.id          = repoID
        self.repoID      = repoID
        self.branch      = AppStoreModelPolicy.downloadRevision(for: repoID, fallback: branch) ?? branch
        self.destination = destination
        self.fileAllowlist = fileAllowlist
        self.state = UserDefaults.standard.bool(forKey: pausePreferenceKey) ? .paused : .idle
    }

    // MARK: - Public API

    func start() {
        if let restriction = AppStoreModelPolicy.restriction(for: repoID) {
            state = .failed(restriction)
            return
        }
        guard AppStoreModelPolicy.downloadRevision(for: repoID, fallback: branch) != nil else {
            state = .failed(AppStoreModelPolicy.missingRevisionMessage)
            return
        }
        guard !state.isActive else { return }
        UserDefaults.standard.removeObject(forKey: pausePreferenceKey)
        state = .enumerating
        _ = DownloadLiveActivityManager.shared.start(repoID: backgroundDownloadID,
            displayName: ModelDownloadCenter.shared.models.first(where: { $0.downloader === self })?.displayName ?? repoID)
        let priorInterruption = pendingInterruption
        pendingInterruption = nil
        downloadTask = Task {
            await priorInterruption?.value
            guard !Task.isCancelled else { return }
            await run()
        }
        NotificationCenter.default.post(
            name: .hfModelDownloadStarted,
            object: self,
            userInfo: ["repoID": repoID]
        )
    }

    func pause() {
        guard state.isActive else { return }
        BackgroundDownloadCoordinator.shared.markPaused(matching: destination.path, fileAllowlist: fileAllowlist)
        let running = downloadTask
        running?.cancel()
        downloadTask = nil
        state = .paused
        UserDefaults.standard.set(true, forKey: pausePreferenceKey)
        UserDefaults.standard.removeObject(forKey: preparationAutoResumeKey)
        let priorInterruption = pendingInterruption
        pendingInterruption = Task {
            await priorInterruption?.value
            await BackgroundDownloadCoordinator.shared.pauseTasks(matching: destination.path, fileAllowlist: fileAllowlist)
            await running?.value
        }
        DownloadLiveActivityManager.shared.pause(repoID: backgroundDownloadID)
    }

    /// Cancels the in-flight download task(s) WITHOUT touching files on disk.
    /// Used by delete()/redownload(), which do their own file handling.
    private func cancelDownloadTasks() {
        BackgroundDownloadCoordinator.shared.abandon(matching: destination.path, fileAllowlist: fileAllowlist)
        downloadTask?.cancel()
        downloadTask = nil
        // Also cancel any in-flight URLSession download tasks
        Task { @MainActor in
            await BackgroundDownloadCoordinator.shared.cancelTasks(matching: destination.path, fileAllowlist: fileAllowlist)
        }
        if state.isActive { state = .idle }
    }

    func cancel() {
        guard state != .ready, !isCancellingDownload else { return }
        isCancellingDownload = true
        BackgroundDownloadCoordinator.shared.abandon(matching: destination.path, fileAllowlist: fileAllowlist)
        let running = downloadTask
        running?.cancel()
        downloadTask = nil
        UserDefaults.standard.removeObject(forKey: pausePreferenceKey)
        UserDefaults.standard.removeObject(forKey: preparationPreferenceKey)
        UserDefaults.standard.removeObject(forKey: preparationAutoResumeKey)
        // Cancelling is a user-initiated ABANDON (the UI cancel buttons call
        // this). A multi-file fetch leaves its already-completed files in
        // `destination`; left behind, they sit forever as an .idle,
        // never-ready model whose bytes the orphan sweep won't reclaim
        // (required models are protected). Reclaim them once the tasks are
        // truly cancelled — AFTER the await so we don't race a final move,
        // and only this variant's tracked files (allowlist-safe), never a
        // shared sibling's. Not followed by start(), so no redownload race.
        let priorInterruption = pendingInterruption
        pendingInterruption = Task { @MainActor in
            defer { self.isCancellingDownload = false }
            await priorInterruption?.value
            await BackgroundDownloadCoordinator.shared.cancelTasks(matching: destination.path, fileAllowlist: fileAllowlist)
            await running?.value
            let scope = HFDownloadScope(destination: destination, fileAllowlist: fileAllowlist)
            let paths = scope.trackedPaths
            do {
                try self.removeTrackedFiles()
                try scope.discardReceipt(repoID: repoID)
                for path in paths {
                    let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
                    var revisions = Set([branch, "main"])
                    if repoID == Edge0ModelFamily.qwen35MoERepoID {
                        revisions.formUnion(Edge0ModelFamily.qwen35MoERepackRevisions)
                    }
                    for revision in revisions {
                        BackgroundDownloadCoordinator.clearResumeData(for: URL(string: "https://huggingface.co/\(repoID)/resolve/\(revision)/\(encoded)"))
                    }
                }
                self.clearPreparationPreferences()
                UserDefaults.standard.removeObject(forKey: pausePreferenceKey)
                self.reset()
                DownloadLiveActivityManager.shared.cancel(repoID: backgroundDownloadID)
            } catch {
                self.lastFailureKind = .generic
                self.state = .failed(String(localized: "Couldn’t remove this download’s partial files. Try canceling again."))
            }
        }
        state = .idle
    }

    func delete() throws {
        guard !isPreparingModel || (!state.isActive && preparationWorker == nil) else {
            throw PreparationPaused(message: "Pause model preparation before deleting it.")
        }
        UserDefaults.standard.removeObject(forKey: pausePreferenceKey)
        cancelDownloadTasks()
        // Allowlisted downloads share their destination root with sibling
        // variants (KittenTTS Nano/Mini share VoiceModels/KittenTTS; the two
        // Whisper models share HFModels/ggerganov_whisper.cpp). Removing the
        // whole directory wiped the sibling too — only remove tracked paths,
        // mirroring redownload().
        if preparesMiniCPM35B {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            let pending = MiniCPMV47Artifacts.pendingDirectory(for: destination)
            if FileManager.default.fileExists(atPath: pending.path) { try FileManager.default.removeItem(at: pending) }
        } else if fileAllowlist != nil {
            try removeTrackedFiles()
            try? HFDownloadScope(destination: destination, fileAllowlist: fileAllowlist).discardReceipt(repoID: repoID)
            let hasOtherVariant = ModelDownloadCenter.shared.models.compactMap(\.downloader).contains {
                $0 !== self && $0.destination.standardizedFileURL == destination.standardizedFileURL
            }
            if !hasOtherVariant, FileManager.default.fileExists(atPath: destination.path) {
                try? FileManager.default.removeItem(at: destination)
            }
        } else if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        reset()
        clearPreparationPreferences()
    }

    /// Make the curated destination safe for a validated local import. Wait
    /// for background transfers and the download loop to stop before removing
    /// partial files; otherwise a late URLSession callback can overwrite the
    /// imported checkpoint after its directory has moved into place.
    func prepareForLocalImport() async throws {
        BackgroundDownloadCoordinator.shared.abandon(matching: destination.path, fileAllowlist: fileAllowlist)
        let running = downloadTask
        running?.cancel()
        downloadTask = nil
        let interruption = pendingInterruption
        pendingInterruption = nil
        await interruption?.value
        await BackgroundDownloadCoordinator.shared.cancelTasks(matching: destination.path, fileAllowlist: fileAllowlist)
        await running?.value
        if repoID == Edge0ModelFamily.qwen35MoERepoID {
            if FileManager.default.fileExists(atPath: destination.appendingPathComponent(Edge0_35BRepackedExperts.manifestName).path) {
                _ = try Edge0_35BModelArtifacts.validateInstall(directory: destination)
                try Edge0_35BRepacker.cleanCommittedOriginal(in: destination)
            } else {
                try Edge0_35BRepacker.discardStaging(in: destination)
            }
        }
        clearPreparationPreferences()
        UserDefaults.standard.removeObject(forKey: pausePreferenceKey)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        reset()
        lastFailureKind = .none
        DownloadLiveActivityManager.shared.cancel(repoID: backgroundDownloadID)
    }

    /// Clears the files this downloader owns and starts a fresh fetch.
    /// Used when the bytes on disk exist but failed a higher-level
    /// validation step (for example a voice bundle whose files are present
    /// but cannot be parsed). For allowlisted downloads we only remove the
    /// tracked paths so sibling variants sharing the same destination root
    /// survive.
    func redownload() {
        if isPreparingModel {
            // Drain the writer before deleting or restarting. A queued start()
            // waits for pendingInterruption, just as transfer resume does.
            cancel()
            start()
            return
        }
        UserDefaults.standard.removeObject(forKey: pausePreferenceKey)
        cancelDownloadTasks()
        do { try removeTrackedFiles() }
        catch {
            lastFailureKind = .generic
            state = .failed(String(localized: "Couldn’t remove this download’s partial files. Try canceling again."))
            return
        }
        reset()
        start()
    }

    func checkIfReady() {
        // Critical: don't override state when a download is actively running.
        // refreshAllStates() fires on every foreground transition, and without
        // this guard a partially-completed download would flip to .ready as
        // soon as the user backgrounds and returns to the app.
        if isCancellingDownload || state.isActive || (isPreparingModel && preparationWorker != nil) { return }

        let fm = FileManager.default
        if preparesMiniCPM35B {
            if let receipt = try? MiniCPMV47Artifacts.validate(in: destination) {
                totalBytes = receipt.files.reduce(0) { $0 + Int64($1.bytes) }
                downloadedBytes = totalBytes; filesTotal = receipt.files.count; filesDone = filesTotal
                progress = 1; state = .ready
                clearPreparationPreferences()
                MiniCPMV47Artifacts.cleanCommittedSource(in: destination)
                return
            }
            if fm.fileExists(atPath: MiniCPMV47Artifacts.pendingDirectory(for: destination).path)
                || miniCPMSourcePresent() {
                isPreparingModel = true; state = .paused
                currentFile = "Resume to finish preparing this model."
                installPreparationObservers()
                return
            }
            // A raw or damaged pack must never fall through to the generic
            // GGUF-pair/allowlist readiness shortcut.
            progress = 0
            state = UserDefaults.standard.bool(forKey: pausePreferenceKey) ? .paused : .idle
            return
        }
        // Repacked imports replace the original four download shards. Their
        // readiness comes from the native release validator, not that allowlist.
        // Keep the download-active guard above: partial transfers never become ready.
        if repoID == Edge0ModelFamily.qwen35MoERepoID,
           fm.fileExists(atPath: destination.appendingPathComponent(Edge0_35BRepackedExperts.manifestName).path) {
            let valid = (try? Edge0_35BModelArtifacts.validateInstall(directory: destination)) != nil
            state = valid ? .ready
                : (UserDefaults.standard.bool(forKey: pausePreferenceKey) ? .paused : .idle)
            if valid {
                let names = Edge0_35BModelArtifacts.repackedRequiredFiles
                totalBytes = names.reduce(0) { total, name in
                    let size = try? fm.attributesOfItem(atPath: destination.appendingPathComponent(name).path)[.size] as? NSNumber
                    return total + (size?.int64Value ?? 0)
                }
                downloadedBytes = totalBytes
                filesTotal = names.count
                filesDone = names.count
                progress = 1
                UserDefaults.standard.removeObject(forKey: pausePreferenceKey)
                clearPreparationPreferences()
                // Atomic exchange may have completed just before termination.
                // Cleanup only the old directory identified by our commit receipt.
                if Edge0_35BRepacker.hasPendingPreparation(in: destination)
                    || fm.fileExists(atPath: destination.appendingPathComponent(Edge0_35BRepacker.receiptName).path) {
                    try? Edge0_35BRepacker.cleanCommittedOriginal(in: destination)
                }
            }
            return
        }
        if preparesEdge035B && (UserDefaults.standard.bool(forKey: preparationPreferenceKey)
            || Edge0_35BRepacker.hasPendingPreparation(in: destination)) {
            isPreparingModel = true
            state = .paused
            if currentFile.isEmpty { currentFile = "Resume to finish preparing this model." }
            installPreparationObservers()
            resumePreparationIfPossible()
            return
        }
        let expectedFiles = expectedSizesOnDisk()
        if fileAllowlist == nil && !expectedFiles.isEmpty {
            // A completed multi-file download records every known-size path
            // before the first transfer starts. Never let the legacy
            // config+weights shortcut call it ready while a tokenizer,
            // processor, or runtime file is still missing after a relaunch.
            var completeBytes: Int64 = 0
            var completeFiles = 0
            for (path, expectedSize) in expectedFiles {
                let file = destination.appendingPathComponent(path)
                guard fm.fileExists(atPath: file.path),
                      let attrs = try? fm.attributesOfItem(atPath: file.path),
                      let size = attrs[.size] as? NSNumber,
                      size.int64Value == expectedSize else { continue }
                completeBytes += expectedSize
                completeFiles += 1
            }
            let allPresent = completeFiles == expectedFiles.count
            totalBytes = expectedFiles.values.reduce(0, +)
            downloadedBytes = completeBytes
            filesTotal = expectedFiles.count
            filesDone = completeFiles
            progress = allPresent ? 1 : (totalBytes > 0
                ? min(0.99, Double(completeBytes) / Double(totalBytes)) : 0)
            state = allPresent ? .ready
                : (UserDefaults.standard.bool(forKey: pausePreferenceKey) ? .paused : .idle)
            if allPresent { UserDefaults.standard.removeObject(forKey: pausePreferenceKey) }
            return
        }
        if let allowlist = fileAllowlist {
            // Optional documentation/license entries (such as LICENSE or README.md)
            // are fetched when present in the repo, but must never demote a complete
            // model install back to `.idle` when a repository omits them.
            let requiredRules = allowlist.filter { !Self.isOptionalAllowlistMetadataRule($0) }
            let rulesToVerify = requiredRules.isEmpty ? allowlist : requiredRules
            let expected = expectedSizesOnDisk()
            var verifiedBytes: Int64 = 0
            var verifiedFiles = 0

            // For each required rule, ensure at least one matching file exists.
            // Directory rules (ending in '/') require the directory to be non-empty.
            let allPresent = rulesToVerify.allSatisfy { rule in
                let url = destination.appendingPathComponent(rule)
                if rule.hasSuffix("/") {
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: url.path, isDirectory: &isDir),
                          isDir.boolValue,
                          let contents = try? fm.contentsOfDirectory(atPath: url.path),
                          !contents.isEmpty else { return false }
                    // Compiled CoreML bundles always carry coremldata.bin at
                    // their root — a non-empty but partially-downloaded
                    // .mlmodelc must not count as ready.
                    if rule.hasSuffix(".mlmodelc/") {
                        return fm.fileExists(
                            atPath: url.appendingPathComponent("coremldata.bin").path)
                    }
                    verifiedFiles += 1
                    return true
                }
                guard fm.fileExists(atPath: url.path),
                      let attrs = try? fm.attributesOfItem(atPath: url.path),
                      let size = (attrs[.size] as? NSNumber)?.int64Value else { return false }
                if let expectedSize = expected[rule], expectedSize > 0 {
                    guard size == expectedSize else { return false }
                } else {
                    guard size > 0 else { return false }
                }
                verifiedBytes += size
                verifiedFiles += 1
                return true
            }
            if allPresent {
                // Include any optional docs that did land on disk so the
                // recorded total matches what the download progress showed.
                var optionalBytes: Int64 = 0
                var optionalFiles = 0
                for rule in allowlist where Self.isOptionalAllowlistMetadataRule(rule) {
                    let url = destination.appendingPathComponent(rule)
                    if let attrs = try? fm.attributesOfItem(atPath: url.path),
                       let size = (attrs[.size] as? NSNumber)?.int64Value, size > 0 {
                        optionalBytes += size
                        optionalFiles += 1
                    }
                }
                let combinedBytes = verifiedBytes + optionalBytes
                if combinedBytes > 0 {
                    totalBytes = combinedBytes
                    downloadedBytes = combinedBytes
                }
                filesTotal = max(filesTotal, verifiedFiles + optionalFiles)
                filesDone = filesTotal
                progress = 1
            }
            state = allPresent ? .ready : (UserDefaults.standard.bool(forKey: pausePreferenceKey) ? .paused : .idle)
        } else if fm.fileExists(atPath: destination.path) {
            // For repos without an allowlist we expect a marker file.
            //   • MLX layout has `config.json` at the root — primary signal.
            //   • GGUF VLM layout has no config.json; instead it ships a
            //     pair: `<model>.gguf` + `mmproj-<model>.gguf`. Without
            //     this branch the bundled SmolVLM2-500M GGUF (copied into
            //     HFModels/ on first launch by BundledVLMInstaller) was
            //     scanned but rejected as not-ready, hiding the
            //     pre-installed model from Models → Installed and pushing
            //     users to re-download it.
            //   • Bare partial downloads with just a stray .tmp still
            //     don't trigger a false ready.
            state = Self.looksReady(in: destination) ? .ready
                : (UserDefaults.standard.bool(forKey: pausePreferenceKey) ? .paused : .idle)
        }
        if state == .ready { UserDefaults.standard.removeObject(forKey: pausePreferenceKey) }
    }

    /// Documentation and license files may be listed in `fileAllowlist` so they are
    /// downloaded alongside weights when present, but their absence in a repository
    /// or migrated folder must never hide an otherwise complete model from the library.
    nonisolated static func isOptionalAllowlistMetadataRule(_ rule: String) -> Bool {
        guard !rule.hasSuffix("/") else { return false }
        let name = (rule as NSString).lastPathComponent.lowercased()
        return name.hasPrefix("license") || name.hasPrefix("readme")
    }

    /// Heuristic for "this directory holds a loadable model". Recognizes more
    /// valid shapes than a bare `config.json` check so legitimately-complete
    /// imports/downloads aren't rejected:
    ///   • `config.json`            — MLX / HF transformers layout
    ///   • `model_index.json`       — diffusers layout
    ///   • a complete GGUF pair     — llama.cpp VLM
    ///   • real weights + a tokenizer/processor companion — covers repos that
    ///     ship `tokenizer_config.json` but no top-level `config.json`
    /// Requiring an actual weights file present (not just JSON) keeps a
    /// partially-downloaded repo from flipping to a false "ready".
    static func looksReady(in dir: URL) -> Bool {
        let fm = FileManager.default
        // Check standalone GGUF readiness BEFORE `model.safetensors.index.json`
        // shard checks so hybrid repos that downloaded a standalone GGUF
        // (dropping unused safetensors weights) are recognized as ready.
        if hasGGUFPair(in: dir) || LocalModelFileValidator.hasValidGGUFTextModel(in: dir) {
            return true
        }
        // Sharded safetensors: when the index file is present, require EVERY
        // shard it references. config.json lands long before the multi-GB
        // shards finish, so the bare config.json check below marked partial
        // sharded downloads as installed.
        let indexURL = dir.appendingPathComponent("model.safetensors.index.json")
        if fm.fileExists(atPath: indexURL.path),
           let data = try? Data(contentsOf: indexURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let weightMap = json["weight_map"] as? [String: String] {
            let shards = Set(weightMap.values)
            return !shards.isEmpty && shards.allSatisfy { shard in
                isNonEmptyFile(dir.appendingPathComponent(shard))
            }
        }
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return false }
        let hasWeights = names.contains { name in
            guard !name.hasPrefix(".") else { return false }
            let lower = name.lowercased()
            // Standalone GGUFs were already checked above; do not accept
            // arbitrary companion/drafter/projector `.gguf` files as generic weights.
            guard lower.hasSuffix(".safetensors")
                    || lower.hasSuffix(".bin") || lower.hasSuffix(".npz")
            else { return false }
            return isNonEmptyFile(dir.appendingPathComponent(name))
        }
        let hasCompanion = names.contains { n in
            n == "config.json" || n == "model_index.json"
                || n == "tokenizer_config.json" || n == "tokenizer.json"
                || n == "preprocessor_config.json" || n == "generation_config.json"
        }
        return hasWeights && hasCompanion
    }

    private static func isNonEmptyFile(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return false }
        return size.int64Value > 0
    }

    /// True when `dir` contains a complete GGUF VLM pair: at least one
    /// `<model>.gguf` (LLM weights) AND at least one `mmproj-*.gguf`
    /// (vision projector). Mirrors LlamaCppVLMService.hasGGUFPair so
    /// the readiness check agrees with the load path.
    private static func hasGGUFPair(in dir: URL) -> Bool {
        LocalModelFileValidator.hasCompleteGGUFVLMPair(in: dir)
    }

    /// Creates `destination` and proves it is writable, repairing the
    /// on-disk states that produced Cocoa 513 ("You don't have permission
    /// to save the file … in the folder HFModels") on device:
    ///   1. A read-only folder left behind by an older install or a bundle
    ///      copy → re-chmod the whole chain to user-writable and retry.
    ///   2. A regular file sitting where the model folder should be →
    ///      moved aside, never deleted.
    ///   3. Anything still broken after that → the destination is renamed
    ///      aside (`*.repair-<ts>`) and recreated empty. A partially
    ///      downloaded model folder is re-downloadable, so sacrificing it
    ///      is safe; anything else is preserved by the rename.
    /// Only after all three does the user get the actionable -6 error.
    static func prepareWritableDestination(_ destination: URL, repoID: String) throws {
        let fm = FileManager.default

        func attempt() throws {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: destination.path, isDirectory: &isDir), !isDir.boolValue {
                let aside = destination.appendingPathExtension("stray-\(Int(Date().timeIntervalSince1970))")
                try fm.moveItem(at: destination, to: aside)
            }
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            let probe = destination.appendingPathComponent(".write-probe")
            try Data([0x6f, 0x6b]).write(to: probe, options: [.atomic])
            try? fm.removeItem(at: probe)
        }

        func chmodChain() {
            var cursor = destination
            for _ in 0..<3 {
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cursor.path)
                cursor = cursor.deletingLastPathComponent()
            }
        }

        do {
            try attempt()
        } catch {
            chmodChain()
            do {
                try attempt()
            } catch {
                if fm.fileExists(atPath: destination.path) {
                    let aside = destination.appendingPathExtension("repair-\(Int(Date().timeIntervalSince1970))")
                    try? fm.moveItem(at: destination, to: aside)
                }
                do {
                    try attempt()
                } catch {
                    throw NSError(domain: "HFDownload", code: -6, userInfo: [
                        NSLocalizedDescriptionKey:
                            "Model storage isn't writable (\(error.localizedDescription)). Restart the app and retry; if it persists, check free device storage."
                    ])
                }
            }
        }
    }

    // MARK: - Core download loop

    private func run() async {
        state = .enumerating
        reset(keepState: true)
        lastFailureKind = .none

        do {
            // A resumed local preparation never re-enumerates or downloads
            // the original shards (which disappear after a committed swap).
            if preparesMiniCPM35B, MiniCPMV47Artifacts.isPrepared(in: destination) || miniCPMSourcePresent() {
                try await finishDownloadedModel()
                return
            }
            if preparesEdge035B,
               (try? Edge0_35BModelArtifacts.validateInstall(directory: destination)) != nil {
                try await finishDownloadedModel()
                return
            }
            // 1. List files from HF API (retried — the tree endpoint is
            //    rate-limited and 429s/5xxs under load like the LFS hosts).
            let allFiles = try await withRetries { try await self.fetchFileList() }
            let files: [HFFileMeta]
            if let allowlist = fileAllowlist {
                files = allFiles.filter { Self.matchesAllowlist($0.path, rules: allowlist) }
            } else {
                files = Self.selectingOneGGUFVariant(from: allFiles)
                if Self.containsOnlyCompanionGGUFs(allFiles: allFiles, selectedFiles: files) {
                    let message = "Repo \(repoID) contains only companion GGUF files (drafter, projector, or adapter) and no standalone LLM."
                    lastFailureKind = .generic
                    state = .failed(message)
                    DownloadLiveActivityManager.shared.fail(repoID: backgroundDownloadID, reason: message)
                    return
                }
            }

            guard !files.isEmpty else {
                state = .failed("No matching files found in repo \(repoID). Check the repo path or allowlist.")
                return
            }
            persistExpectedSizes(files)

            guard !Task.isCancelled else { return }

            // 2. Filter out already-complete files
            let pending = files.filter { !isComplete($0) }

            if pending.isEmpty {
                filesDone = files.count
                filesTotal = files.count
                try await finishDownloadedModel()
                return
            }

            // 3. Compute total size. Files with unknown size (still 0 after
            //    HEAD) just don't contribute to the byte total — progress will
            //    still tick by file count.
            totalBytes  = files.map { max(0, $0.size) }.reduce(0, +)
            filesTotal  = files.count
            filesDone   = files.count - pending.count
            downloadedBytes = alreadyDownloadedBytes(files)

            // Disk space pre-check: refuse if not enough room. Headroom
            // scales with the download — max(200 MB, 5% of pending bytes) —
            // so a 40 GB fetch doesn't squeak by on a 200 MB margin.
            let pendingBytes = pending.map { max(0, $0.size) }.reduce(0, +)
            if pendingBytes >= 1_000_000_000 {
                ToastCenter.shared.info(
                    "Large model download",
                    detail: "About \(pendingBytes.formattedBytes) will be stored on this device. Use Models → Manage model storage anytime to keep only the models you need."
                )
            }
            if pendingBytes > 0, let free = Self.freeDiskBytes() {
                let headroom: Int64 = max(200_000_000, pendingBytes / 20)
                if free < pendingBytes {
                    // Hard-fail ONLY when the raw bytes can't possibly fit.
                    // freeDiskBytes() (VolumeAvailableCapacityForImportantUsage)
                    // is an optimistic figure, so a strict free < bytes+headroom
                    // gate could falsely block a download that would actually
                    // succeed. Below this floor it genuinely can't fit.
                    let need  = pendingBytes.formattedBytes
                    let avail = free.formattedBytes
                    state = .failed(
                        "Not enough disk space. Need ~\(need) free, only \(avail) available. " +
                        "Delete other models or apps and retry."
                    )
                    ToastCenter.shared.error("Download cancelled — disk full",
                                              detail: "need \(need), have \(avail)")
                    return
                } else if free < pendingBytes + headroom {
                    // Tight but plausible — warn and let the authoritative
                    // per-file write errors gate it, rather than refusing here.
                    ToastCenter.shared.info("Low disk space",
                                            detail: "This download may fail if space runs out.")
                }
            }

            state = .downloading

            // Start a Dynamic Island / Lock Screen Live Activity for this download
            _ = DownloadLiveActivityManager.shared.start(repoID: backgroundDownloadID,
                displayName: ModelDownloadCenter.shared.models.first(where: { $0.downloader === self })?.displayName ?? repoID)

            // 4. Create destination directory and prove it is writable
            // BEFORE pulling hundreds of MB. Observed on device: a failed
            // background-session move surfaced as Cocoa 513 ("You don't
            // have permission to save the file") only after the last byte
            // landed — fail fast here with an actionable message instead,
            // and repair the folder states that caused it (see helper).
            try Self.prepareWritableDestination(destination, repoID: repoID)
            // Model weights are large and re-downloadable — keep them out
            // of iCloud/iTunes backups. Directory-level exclusion covers
            // every file written beneath it.
            FileManager.excludeFromBackup(destination)

            // Drop a sidecar carrying the original repoID. The folder name is
            // a lossy `/` → `_` substitution and can't be reversed for repos
            // whose author or name contains an underscore (e.g.
            // `author/name_with_underscores`). ModelDownloadCenter reads this
            // file on cold start to recover the exact id.
            let sidecar = destination.appendingPathComponent(".repoID")
            try? repoID.data(using: .utf8)?
                .write(to: sidecar, options: [.atomic])

            let owner = BackgroundDownloadOwner(kind: .hub, id: id, repoID: repoID, revision: branch,
                displayName: ModelDownloadCenter.shared.models.first(where: { $0.downloader === self })?.displayName ?? repoID,
                fileAllowlist: fileAllowlist, repackEdge035B: automaticallyRepackEdge035B)
            let transferFiles = try files.map { meta -> BackgroundDownloadFile in
                let encoded = meta.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? meta.path
                guard let url = URL(string: "https://huggingface.co/\(repoID)/resolve/\(branch)/\(encoded)") else { throw URLError(.badURL) }
                return BackgroundDownloadFile(relativePath: meta.path, source: url, expectedBytes: meta.size)
            }
            let job = try BackgroundDownloadJob(owner: owner, root: destination, files: transferFiles)
            try await BackgroundDownloadCoordinator.shared.enqueue(job) { [weak self] update in
                guard let self, state == .downloading, !isPreparingModel, !isCancellingDownload else { return }
                progress = update.fraction; downloadedBytes = update.downloadedBytes; totalBytes = update.totalBytes
                filesDone = update.filesDone; filesTotal = update.filesTotal
                if !update.currentFile.isEmpty { currentFile = update.currentFile }
            }

            // 5. Download each pending file
            for meta in pending {
                guard !Task.isCancelled else { return }
                currentFile = meta.path     // show full path, not just filename
                let dest = destination.appendingPathComponent(meta.path)

                let parent = dest.deletingLastPathComponent()
                try FileManager.default.createDirectory(
                    at: parent, withIntermediateDirectories: true)

                // Snapshot the byte counter so the per-file progress callback
                // can update from a stable baseline.
                alreadyDownloadedBytesSnapshot = downloadedBytes

                _ = try await downloadFile(meta: meta, to: dest)

            }

            let incomplete = pending.filter { !isComplete($0) }
            guard incomplete.isEmpty else {
                let names = incomplete.prefix(3).map(\.name).joined(separator: ", ")
                await BackgroundDownloadCoordinator.shared.pauseTasks(matching: destination.path, fileAllowlist: fileAllowlist)
                BackgroundDownloadCoordinator.shared.fail(jobID: backgroundDownloadID)
                state = .failed("Download is incomplete (\(names)). Retry the download.")
                DownloadLiveActivityManager.shared.fail(
                    repoID: backgroundDownloadID,
                    reason: "Incomplete files"
                )
                return
            }

            try await finishDownloadedModel()

        } catch let pause as PreparationPaused {
            guard !Task.isCancelled else { return }
            state = .paused
            currentFile = pause.message
            UserDefaults.standard.set(true, forKey: pausePreferenceKey)
            UserDefaults.standard.set(true, forKey: preparationAutoResumeKey)
            DownloadLiveActivityManager.shared.pause(repoID: backgroundDownloadID)
            // Memory pressure has a time window rather than a "cleared"
            // notification. Retry once after that window; foreground and
            // thermal/runtime changes provide the other automatic resumes.
            preparationRetry?.cancel()
            preparationRetry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                self?.resumePreparationIfPossible()
            }
        } catch is CancellationError {
            // leave state as-is so resume is possible
        } catch let error where Self.isUserCancellation(error) {
            // URLSession cancellation is resumable too.
        } catch let authErr as HFAuthError {
            await BackgroundDownloadCoordinator.shared.pauseTasks(matching: destination.path, fileAllowlist: fileAllowlist)
            BackgroundDownloadCoordinator.shared.fail(jobID: backgroundDownloadID)
            switch authErr {
            case .tokenRequired: lastFailureKind = .tokenRequired
            case .tokenRejected: lastFailureKind = .tokenRejected
            }
            state = .failed(authErr.errorDescription ?? "Authentication required")
            DownloadLiveActivityManager.shared.fail(repoID: backgroundDownloadID, reason: authErr.errorDescription ?? "Authentication required")
        } catch {
            guard !Task.isCancelled else { return }
            await BackgroundDownloadCoordinator.shared.pauseTasks(matching: destination.path, fileAllowlist: fileAllowlist)
            BackgroundDownloadCoordinator.shared.fail(jobID: backgroundDownloadID)
            UserDefaults.standard.removeObject(forKey: preparationAutoResumeKey)
            lastFailureKind = .generic
            state = .failed(error.localizedDescription)
            currentFile = error.localizedDescription
            DownloadLiveActivityManager.shared.fail(repoID: backgroundDownloadID, reason: error.localizedDescription)
            ToastCenter.shared.error(isPreparingModel ? "Model preparation paused" : "Download failed: \(repoID)",
                                      detail: error.localizedDescription)
        }
    }

    private func finishDownloadedModel() async throws {
        if preparesMiniCPM35B, !MiniCPMV47Artifacts.isPrepared(in: destination) {
            UserDefaults.standard.set(true, forKey: preparationPreferenceKey)
            UserDefaults.standard.set(true, forKey: preparationAutoResumeKey)
            isPreparingModel = true; state = .downloading; progress = 0; currentFile = "Preparing model"
            installPreparationObservers()
            let destination = destination, revision = branch
            let worker = Task.detached(priority: .utility) {
                try await MiniCPMV47Artifacts.prepare(in: destination, sourceRevision: revision, checkpoint: {
                    try Task.checkCancellation()
                    try await self.checkPreparationPolicy()
                }, report: { update in
                    await MainActor.run {
                        guard !Task.isCancelled, self.state.isActive else { return }
                        self.progress = update.fraction; self.currentFile = update.step
                        DownloadLiveActivityManager.shared.update(repoID: self.backgroundDownloadID,
                            progress: update.fraction, downloadedBytes: self.downloadedBytes, totalBytes: self.totalBytes,
                            currentFile: update.step, filesDone: self.filesDone, filesTotal: self.filesTotal, phase: .preparing)
                    }
                })
            }
            preparationWorker = worker
            defer { preparationWorker = nil }
            try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        }
        if preparesEdge035B {
            if (try Edge0_35BRepackedExperts.openIfPresent(in: destination)) == nil {
                UserDefaults.standard.set(true, forKey: preparationPreferenceKey)
                UserDefaults.standard.set(true, forKey: preparationAutoResumeKey)
                isPreparingModel = true
                state = .downloading
                progress = 0
                currentFile = "Preparing model"
                installPreparationObservers()
            }
            let destination = destination
            let sourceRevision = branch
            let worker = Task.detached(priority: .utility) {
                try await Edge0_35BRepacker.prepare(in: destination, sourceRevision: sourceRevision, checkpoint: {
                    try Task.checkCancellation()
                    try await self.checkPreparationPolicy()
                }, report: { update in
                    await MainActor.run {
                        guard !Task.isCancelled, self.state.isActive else { return }
                        self.progress = update.fraction
                        self.currentFile = update.step
                        DownloadLiveActivityManager.shared.update(repoID: self.backgroundDownloadID,
                            progress: update.fraction, downloadedBytes: self.downloadedBytes, totalBytes: self.totalBytes,
                            currentFile: update.step, filesDone: self.filesDone, filesTotal: self.filesTotal, phase: .preparing)
                    }
                })
            }
            preparationWorker = worker
            defer { preparationWorker = nil }
            try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: { worker.cancel() }
        }
        try Task.checkCancellation()
        clearPreparationPreferences()
        state = .ready
        UserDefaults.standard.removeObject(forKey: pausePreferenceKey)
        progress = 1.0
        currentFile = ""
        Diagnostics.shared.breadcrumb("Model download ready · \(repoID)", category: "hf-download")
        BackgroundDownloadCoordinator.shared.finish(jobID: backgroundDownloadID)
        ToastCenter.shared.success("Downloaded \(repoID)")
        NotificationCenter.default.post(name: .hfModelDownloadCompleted, object: self, userInfo: ["repoID": repoID])
    }

    private func checkPreparationPolicy() throws {
        let assistant = CodingAssistantService.shared
        var modelIsInUse: Bool
        switch assistant.state {
        case .loading, .ready, .generating:
            modelIsInUse = assistant.activeModel.repoID == repoID
        case .unloaded, .failed:
            modelIsInUse = false
        }
        if preparesMiniCPM35B, LlamaCppVLMService.shared.activeRepoID == repoID { modelIsInUse = true }
        if let message = Edge0_35BRepacker.pauseMessage(
            isForeground: UIApplication.shared.applicationState == .active,
            thermal: DeviceSafetyMonitor.shared.effectiveThermalState,
            hasMemoryPressure: DeviceSafetyMonitor.shared.stopReason == .memoryPressure,
            modelIsLoaded: modelIsInUse) {
            throw PreparationPaused(message: message)
        }
    }

    private func installPreparationObservers() {
        guard preparationObservers.isEmpty else { return }
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.resumePreparationIfPossible() }
            .store(in: &preparationObservers)
        DeviceSafetyMonitor.shared.$effectiveThermalState.dropFirst()
            .sink { [weak self] _ in Task { @MainActor in self?.resumePreparationIfPossible() } }
            .store(in: &preparationObservers)
        CodingAssistantService.shared.$state.dropFirst()
            .sink { [weak self] _ in Task { @MainActor in self?.resumePreparationIfPossible() } }
            .store(in: &preparationObservers)
    }

    private func resumePreparationIfPossible() {
        guard preparesStreamingModel, !state.isActive,
              UserDefaults.standard.bool(forKey: preparationAutoResumeKey),
              (try? checkPreparationPolicy()) != nil else { return }
        start()
    }

    private func clearPreparationPreferences() {
        isPreparingModel = false
        preparationRetry?.cancel()
        preparationRetry = nil
        UserDefaults.standard.removeObject(forKey: preparationPreferenceKey)
        UserDefaults.standard.removeObject(forKey: preparationAutoResumeKey)
    }

    private func miniCPMSourcePresent() -> Bool {
        let fm = FileManager.default
        let source = destination.appendingPathComponent(MiniCPMV47Artifacts.modelName)
        let bytes = (try? fm.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.uint64Value
        return bytes == MiniCPMV47Artifacts.sourceBytes
            && fm.fileExists(atPath: destination.appendingPathComponent(MiniCPMV47Artifacts.projectorName).path)
            && fm.fileExists(atPath: destination.appendingPathComponent("README.md").path)
    }

    // MARK: - HF file-tree API

    struct HFFileMeta: Equatable, Sendable {
        let path: String    // e.g. "model.safetensors" or "subfolder/file.bin"
        let name: String    // last path component
        let size: Int64
        /// LFS sha256 from the tree API (`lfs.oid`), when the file is an
        /// LFS blob. Nil for plain git blobs and fallback enumerations —
        /// integrity verification is skipped in that case.
        let sha256: String?

        init(path: String, name: String, size: Int64, sha256: String? = nil) {
            self.path = path
            self.name = name
            self.size = size
            self.sha256 = sha256
        }
    }

    /// Matches a repo-relative `path` against `fileAllowlist` rules using the
    /// same contract as `HFDownloadScope.contains`: trailing `/` is a directory
    /// prefix; all other rules match exact repo-relative paths (never matching
    /// a same-named file inside a subdirectory such as `engram/README.md`).
    nonisolated static func matchesAllowlist(_ path: String, rules: [String]) -> Bool {
        rules.contains { rule in
            rule.hasSuffix("/") ? path.hasPrefix(rule) : path == rule
        }
    }

    /// Selects a single standalone LLM GGUF variant (plus at most one matching
    /// vision projector) from a Hugging Face file listing when no explicit
    /// allowlist was provided.
    ///
    /// - Excludes companion/auxiliary GGUFs (projectors, speculative drafters
    ///   such as DSpark/DFlash/EAGLE-3/LiliCorr, `imatrix.gguf`).
    /// - Soft-deprioritizes `draft`/`drafter`/`lora`/`adapter` names unless no
    ///   primary standalone GGUF exists.
    /// - Prefers mobile-friendly quantizations (`Q4_K_M` → `Q4_0` → … → `Q8_0`),
    ///   breaking ties by smallest byte total then path.
    /// - In hybrid repos that ship both PyTorch/safetensors weights and GGUFs,
    ///   drops duplicate non-GGUF weights once a standalone GGUF is selected.
    nonisolated static func selectingOneGGUFVariant(from files: [HFFileMeta]) -> [HFFileMeta] {
        let ggufFiles = files.filter { $0.name.lowercased().hasSuffix(".gguf") }
        guard !ggufFiles.isEmpty else { return files }

        let nonAuxiliary = ggufFiles.filter { !GGUFFileClassifier.isAuxiliaryName($0.name) }
        let primary = nonAuxiliary.filter { !GGUFFileClassifier.isDeprioritizedName($0.name) }
        let llmCandidates = primary.isEmpty ? nonAuxiliary : primary

        // Group split/sharded GGUFs (`*-00001-of-00002.gguf`) so all shards of
        // the chosen quantization are downloaded together and compared by total bytes.
        var grouped: [String: [HFFileMeta]] = [:]
        for file in llmCandidates {
            let key = ggufVariantKey(for: file.path)
            grouped[key, default: []].append(file)
        }

        let sortedVariants = grouped.values.map { group -> (files: [HFFileMeta], rank: Int, bytes: Int64, path: String) in
            let ordered = group.sorted { $0.path.lowercased() < $1.path.lowercased() }
            let rep = ordered[0]
            let totalBytes = ordered.reduce(Int64(0)) { $0 + max(0, $1.size) }
            return (
                files: ordered,
                rank: GGUFFileClassifier.quantRank(for: rep.name),
                bytes: totalBytes > 0 ? totalBytes : Int64.max,
                path: rep.path.lowercased()
            )
        }.sorted { lhs, rhs in
            (lhs.rank, lhs.bytes, lhs.path) < (rhs.rank, rhs.bytes, rhs.path)
        }

        let selectedLLM = sortedVariants.first?.files

        var keptPaths = Set<String>()
        if let selectedLLM {
            for file in selectedLLM {
                keptPaths.insert(file.path)
            }
            // Only pair a vision projector when a standalone LLM was selected.
            let projectors = ggufFiles
                .filter { GGUFFileClassifier.isProjectorName($0.name) }
                .sorted { lhs, rhs in
                    let lBytes = lhs.size > 0 ? lhs.size : Int64.max
                    let rBytes = rhs.size > 0 ? rhs.size : Int64.max
                    let lKey = (GGUFFileClassifier.projectorRank(for: lhs.name), lBytes, lhs.path.lowercased())
                    let rKey = (GGUFFileClassifier.projectorRank(for: rhs.name), rBytes, rhs.path.lowercased())
                    return lKey < rKey
                }
            if let projector = projectors.first {
                keptPaths.insert(projector.path)
            }
        }

        return files.filter { file in
            if file.name.lowercased().hasSuffix(".gguf") {
                return keptPaths.contains(file.path)
            }
            if selectedLLM != nil && GGUFFileClassifier.isNonGGUFWeightFile(file.name) {
                return false
            }
            return true
        }
    }

    /// True when the repo shipped `.gguf` files, yet variant selection found
    /// neither a standalone GGUF nor any non-GGUF model weights to download.
    nonisolated static func containsOnlyCompanionGGUFs(
        allFiles: [HFFileMeta],
        selectedFiles: [HFFileMeta]
    ) -> Bool {
        let hadGGUF = allFiles.contains { $0.name.lowercased().hasSuffix(".gguf") }
        guard hadGGUF else { return false }
        let keptGGUF = selectedFiles.contains { $0.name.lowercased().hasSuffix(".gguf") }
        let keptOtherWeights = selectedFiles.contains { GGUFFileClassifier.isNonGGUFWeightFile($0.name) }
        return !keptGGUF && !keptOtherWeights
    }

    private nonisolated static func ggufVariantKey(for path: String) -> String {
        let lower = path.lowercased()
        guard lower.hasSuffix(".gguf") else { return lower }
        let stem = String(lower.dropLast(5))
        if let range = stem.range(of: #"-\d{4,6}-of-\d{4,6}$"#, options: .regularExpression) {
            return String(stem[..<range.lowerBound])
        }
        return lower
    }

    private func fetchFileList() async throws -> [HFFileMeta] {
        var pages: [[String: Any]] = []
        var cursor: String?
        repeat {
            var urlString = "https://huggingface.co/api/models/\(repoID)/tree/\(branch)?recursive=true&expand=true"
            if let cursor, !cursor.isEmpty,
               let encoded = cursor.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                urlString += "&cursor=\(encoded)"
            }
            guard let url = URL(string: urlString) else { throw URLError(.badURL) }

            var request = URLRequest(url: url)
            request.setValue("ios-local-llm/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 30
            HFTokenStore.authorize(&request)

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw NSError(domain: "HFDownload", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "No HTTP response from huggingface.co"
                ])
            }

            if http.statusCode != 200 {
                Diagnostics.shared.warning(
                    "huggingface.co returned \(http.statusCode) for \(repoID) tree request",
                    category: "hf-download"
                )
            }

            guard http.statusCode == 200 else {
                if http.statusCode == 401 || http.statusCode == 403 {
                    let tokenPresent = HFTokenStore.authorizationHeaderValue() != nil
                    if tokenPresent {
                        throw HFAuthError.tokenRejected(repoID: repoID)
                    } else {
                        throw HFAuthError.tokenRequired(repoID: repoID)
                    }
                }
                let reason: String
                switch http.statusCode {
                case 404: reason = "Repo \(repoID) not found (404). Verify it exists at huggingface.co/\(repoID)"
                case 429: reason = "Rate limited by huggingface.co (429). Wait a minute and retry."
                case 500...599: reason = "huggingface.co server error (\(http.statusCode)). Retry shortly."
                default:  reason = "huggingface.co returned HTTP \(http.statusCode) for \(repoID)"
                }
                throw NSError(domain: "HFDownload", code: http.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: reason])
            }

            guard let raw = try? JSONSerialization.jsonObject(with: data) else {
                Diagnostics.shared.error(
                    "Could not parse Hugging Face tree JSON for \(repoID)",
                    category: "hf-download"
                )
                throw NSError(domain: "HFDownload", code: -2, userInfo: [
                    NSLocalizedDescriptionKey: "Could not parse file tree from huggingface.co"
                ])
            }

            let json: [[String: Any]]
            if let arr = raw as? [[String: Any]] {
                json = arr
            } else if let dict = raw as? [String: Any], let tree = dict["tree"] as? [[String: Any]] {
                json = tree
            } else if let dict = raw as? [String: Any], let siblings = dict["siblings"] as? [[String: Any]] {
                json = siblings
            } else {
                Diagnostics.shared.error(
                    "Unexpected Hugging Face tree JSON shape for \(repoID)",
                    category: "hf-download"
                )
                throw NSError(domain: "HFDownload", code: -3, userInfo: [
                    NSLocalizedDescriptionKey: "Unexpected response shape from huggingface.co"
                ])
            }
            pages.append(contentsOf: json)
            cursor = HFHubMetadata.nextCursor(fromLinkHeader: http.value(forHTTPHeaderField: "Link"))
        } while cursor != nil && !(cursor?.isEmpty ?? true)

        let json = pages

        var blobs = json.compactMap { item -> HFFileMeta? in
            // HF returns:
            //   tree API     → {path, type:"file"|"directory", size, lfs?}
            //   models API   → {rfilename, size?}
            let path = (item["path"] as? String) ?? (item["rfilename"] as? String)
            guard let path else { return nil }
            // Reject directories (type-based or trailing slash)
            if let type_ = item["type"] as? String, type_ == "directory" || type_ == "tree" {
                return nil
            }
            if path.hasSuffix("/") { return nil }

            let size: Int64 = {
                if let n = item["size"] as? NSNumber { return n.int64Value }
                if let n = item["size"] as? Int      { return Int64(n) }
                if let lfs = item["lfs"] as? [String: Any] {
                    if let n = lfs["size"] as? NSNumber { return n.int64Value }
                    if let n = lfs["size"] as? Int      { return Int64(n) }
                }
                return 0
            }()
            // LFS blobs carry their sha256 as `lfs.oid` — captured so the
            // download can be integrity-checked after it completes.
            let oid = (item["lfs"] as? [String: Any])?["oid"] as? String
            let name = URL(fileURLWithPath: path).lastPathComponent
            return HFFileMeta(
                path: path,
                name: name,
                size: size,
                sha256: oid.flatMap(HFHubMetadata.normalizedSHA256)
            )
        }

        // Diagnostic — log what we found
        Diagnostics.shared.breadcrumb(
            "\(repoID): tree returned \(json.count) entries, \(blobs.count) files",
            category: "hf-download"
        )

        // For any blob still reporting size 0, resolve real size via HEAD so
        // progress + isComplete checks work correctly. Probed concurrently
        // (mirrors probeStandardMLXFiles) — the previous sequential loop
        // serialized one round-trip per zero-size blob.
        let zeroSizeIndices = blobs.indices.filter { blobs[$0].size <= 0 }
        if !zeroSizeIndices.isEmpty {
            let resolved = await withTaskGroup(of: (Int, Int64?).self) { group in
                for i in zeroSizeIndices {
                    let path = blobs[i].path
                    group.addTask { [weak self] in
                        (i, await self?.headSize(for: path))
                    }
                }
                var sizes: [Int: Int64] = [:]
                for await (i, size) in group where (size ?? 0) > 0 {
                    sizes[i] = size
                }
                return sizes
            }
            for (i, real) in resolved {
                blobs[i] = HFFileMeta(path: blobs[i].path,
                                      name: blobs[i].name,
                                      size: real,
                                      sha256: blobs[i].sha256)
            }
        }

        // Fallback A: try /api/models/{repo} siblings endpoint
        if blobs.isEmpty {
            Diagnostics.shared.breadcrumb("Tree returned 0 files, trying siblings endpoint", category: "hf-download")
            if let sib = try? await fetchFileListViaSiblings(), !sib.isEmpty {
                return sib
            }
        }

        // Fallback B: probe a standard MLX-model file list via HEAD requests.
        // If the user is downloading e.g. `mlx-community/Qwen3-4B-Instruct-...`
        // we expect a known set of files. We HEAD each, keep the ones that
        // exist. This works even when both tree + siblings endpoints fail.
        if blobs.isEmpty {
            Diagnostics.shared.breadcrumb("Siblings empty, probing standard MLX file list", category: "hf-download")
            let probed = await probeStandardMLXFiles()
            if !probed.isEmpty { return probed }
        }

        return blobs
    }

    /// HEAD-probe a standard MLX/CoreML repo layout. Keeps every file that
    /// actually exists (200/206 response).
    private func probeStandardMLXFiles() async -> [HFFileMeta] {
        // Common files across MLX-quantised LLM repos + LLaVA-style VLM repos
        let candidates: [String] = [
            // Config / tokenizer
            "config.json",
            "tokenizer.json",
            "tokenizer_config.json",
            "special_tokens_map.json",
            "merges.txt",
            "vocab.json",
            "preprocessor_config.json",
            "generation_config.json",
            "chat_template.jinja",
            // Single safetensors
            "model.safetensors",
            // Sharded safetensors (probe up to 8 shards for big models)
            "model.safetensors.index.json",
            "model-00001-of-00002.safetensors",
            "model-00002-of-00002.safetensors",
            "model-00001-of-00003.safetensors",
            "model-00002-of-00003.safetensors",
            "model-00003-of-00003.safetensors",
            "model-00001-of-00004.safetensors",
            "model-00002-of-00004.safetensors",
            "model-00003-of-00004.safetensors",
            "model-00004-of-00004.safetensors",
            "model-00001-of-00005.safetensors",
            "model-00002-of-00005.safetensors",
            "model-00003-of-00005.safetensors",
            "model-00004-of-00005.safetensors",
            "model-00005-of-00005.safetensors",
        ]
        var results: [HFFileMeta] = []
        await withTaskGroup(of: HFFileMeta?.self) { group in
            for path in candidates {
                group.addTask { [weak self] in
                    guard let self else { return nil }
                    guard let size = await self.headSize(for: path), size > 0 else { return nil }
                    return HFFileMeta(
                        path: path,
                        name: URL(fileURLWithPath: path).lastPathComponent,
                        size: size
                    )
                }
            }
            for await result in group {
                if let r = result { results.append(r) }
            }
        }
        Diagnostics.shared.breadcrumb(
            "Standard-file probe found \(results.count) files in \(repoID)",
            category: "hf-download"
        )
        return results
    }

    /// Fallback file enumeration via the /api/models/{repo} endpoint.
    /// Returns less metadata (sizes via HEAD only) but works when tree fails.
    private func fetchFileListViaSiblings() async throws -> [HFFileMeta] {
        let urlString = "https://huggingface.co/api/models/\(repoID)"
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("ios-local-llm/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        HFTokenStore.authorize(&request)
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let siblings = dict["siblings"] as? [[String: Any]] else { return [] }
        var blobs: [HFFileMeta] = []
        for s in siblings {
            guard let fname = s["rfilename"] as? String else { continue }
            let size = await headSize(for: fname) ?? 0
            blobs.append(HFFileMeta(
                path: fname,
                name: URL(fileURLWithPath: fname).lastPathComponent,
                size: size
            ))
        }
        Diagnostics.shared.breadcrumb(
            "\(repoID): siblings returned \(blobs.count) files",
            category: "hf-download"
        )
        return blobs
    }

    /// HEAD request to resolve a single file's content length when the tree
    /// API omitted it (LFS-pointer files in some repos).
    private func headSize(for path: String) async -> Int64? {
        let encoded = path
            .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        let urlString = "https://huggingface.co/\(repoID)/resolve/\(branch)/\(encoded)"
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.setValue("ios-local-llm/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        HFTokenStore.authorize(&request)
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 200 else { return nil }
            if let len = http.value(forHTTPHeaderField: "Content-Length"),
               let bytes = Int64(len) { return bytes }
            if let lfsLen = http.value(forHTTPHeaderField: "X-Linked-Size"),
               let bytes = Int64(lfsLen) { return bytes }
            return nil
        } catch {
            return nil
        }
    }

    // MARK: - Single-file download
    //
    // Routes through BackgroundDownloadCoordinator so downloads keep running
    // when the user backgrounds the app. URLSession's background config does
    // not support partial-file Range resume directly, but it handles its own
    // resume data internally across app launches.

    private func downloadFile(meta: HFFileMeta, to destination: URL) async throws -> Int64 {
        // Percent-encode each path component so files with spaces, '+', etc work
        let encoded = meta.path
            .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? meta.path
        let hfURL = "https://huggingface.co/\(repoID)/resolve/\(branch)/\(encoded)"
        guard let url = URL(string: hfURL) else { throw URLError(.badURL) }

        // Skip if file is already fully present (requires real known size).
        if meta.size > 0,
           FileManager.default.fileExists(atPath: destination.path),
           let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path),
           let sz = attrs[.size] as? Int64, sz == meta.size {
            return sz
        }


        // Retry transient failures (dropped connection, timeout, 5xx, 429)
        // with exponential backoff + jitter (Retry-After honored when the
        // server sent one). A single flaky packet used to fail the entire
        // repo download; HuggingFace LFS endpoints in particular drop long
        // connections under load. Permanent errors (404 / 401 / 403) are not
        // retried — they won't fix themselves and the user needs to see them.
        let maxAttempts = 3
        var attempt = 0
        while true {
            do {
                _ = try await BackgroundDownloadCoordinator.shared.download(
                    from: url,
                    to: destination,
                    expectedSize: meta.size, jobID: backgroundDownloadID
                ) { _, _ in }
                // Hash small LFS assets immediately. Hashing a multi-GB
                // checkpoint a second time after URLSession finalized it
                // can keep iOS busy at 100%; the observed process exit came
                // immediately after an 8-GB file was finalized. Large
                // assets still need the exact file-size check below and the
                // final all-files manifest check before becoming ready.
                if let expected = meta.sha256, meta.size <= 512_000_000 {
                    Diagnostics.shared.breadcrumb("Download checksum begin", category: "hf-download")
                    let actual = try await Self.sha256Hex(of: destination)
                    if actual.caseInsensitiveCompare(expected) != .orderedSame {
                        try? FileManager.default.removeItem(at: destination)
                        throw NSError(domain: "HFDownload", code: Self.checksumMismatchCode,
                                      userInfo: [NSLocalizedDescriptionKey:
                                        "Checksum mismatch for \(meta.name) — file corrupted in transit."])
                    }
                    Diagnostics.shared.breadcrumb("Download checksum complete", category: "hf-download")
                } else if meta.sha256 != nil {
                    Diagnostics.shared.breadcrumb(
                        "Large download verified by exact size",
                        category: "hf-download"
                    )
                }
                guard isComplete(meta) else {
                    try? FileManager.default.removeItem(at: destination)
                    throw NSError(domain: "HFDownload", code: Self.checksumMismatchCode,
                                  userInfo: [NSLocalizedDescriptionKey:
                                    "Incomplete file \(meta.name) — retry the download."])
                }
                return meta.size
            } catch {
                attempt += 1
                if Task.isCancelled || Self.isUserCancellation(error) { throw CancellationError() }
                // Per-file 401/403 lose the structured auth classification
                // the tree fetch has — map them to HFAuthError here so
                // run()'s handler sets lastFailureKind to the auth kind and
                // the catalog shows the "Set Token" CTA instead of a
                // generic Retry.
                let ns = error as NSError
                if ns.domain == "HFDownload", ns.code == 401 || ns.code == 403 {
                    if HFTokenStore.authorizationHeaderValue() != nil {
                        throw HFAuthError.tokenRejected(repoID: repoID)
                    } else {
                        throw HFAuthError.tokenRequired(repoID: repoID)
                    }
                }
                guard attempt < maxAttempts, Self.isRetryable(error) else { throw error }
                if Self.requiresFreshRestart(error) {
                    BackgroundDownloadCoordinator.clearResumeData(for: url)
                }
                Diagnostics.shared.warning(
                    "\(meta.name): attempt \(attempt) failed (\(error.localizedDescription)) — retrying",
                    category: "hf-download"
                )
                // Reset the live byte counter to the pre-file baseline so the
                // retry's progress callbacks don't double-count the partial
                // bytes from the failed attempt.
                try? await Task.sleep(nanoseconds: Self.retryDelayNs(attempt: attempt, error: error))
            }
        }
    }

    /// Whether a download error is worth retrying. Network-layer hiccups,
    /// server-side throttling/5xx, and stale/corrupt URLSession resume/temp
    /// format errors (`NSCocoaErrorDomain` 259 / 3840) are retryable; client
    /// errors (404/401/403) are not.
    static func isRetryable(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorTimedOut,
                 NSURLErrorNetworkConnectionLost,
                 NSURLErrorNotConnectedToInternet,
                 NSURLErrorCannotConnectToHost,
                 NSURLErrorDNSLookupFailed,
                 NSURLErrorResourceUnavailable,
                 NSURLErrorCannotFindHost,
                 NSURLErrorCannotDecodeRawData,
                 NSURLErrorCannotDecodeContentData,
                 NSURLErrorDownloadDecodingFailedMidStream,
                 NSURLErrorDownloadDecodingFailedToComplete:
                return true
            default:
                return false
            }
        }
        if ns.domain == NSCocoaErrorDomain {
            return ns.code == NSFileReadCorruptFileError
                || ns.code == NSPropertyListReadCorruptError
        }
        // BackgroundDownloadCoordinator surfaces HTTP failures as
        // domain "HFDownload" with the status code as `code`. A checksum
        // mismatch is also retryable — re-fetching usually fixes it.
        if ns.domain == "HFDownload" {
            return ns.code == 429 || (500...599).contains(ns.code)
                || ns.code == checksumMismatchCode
        }
        return false
    }

    private static func requiresFreshRestart(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            return ns.code == NSFileReadCorruptFileError
                || ns.code == NSPropertyListReadCorruptError
        }
        if ns.domain == NSURLErrorDomain {
            return ns.code == NSURLErrorDownloadDecodingFailedMidStream
                || ns.code == NSURLErrorDownloadDecodingFailedToComplete
                || ns.code == NSURLErrorCannotDecodeRawData
                || ns.code == NSURLErrorCannotDecodeContentData
        }
        return ns.domain == "HFDownload" && ns.code == checksumMismatchCode
    }

    /// Synthetic "HFDownload"-domain code for a post-download sha256
    /// mismatch (real HTTP statuses are positive).
    private static let checksumMismatchCode = -4

    /// True when the error is URLSession's representation of a user cancel.
    /// URLSession cancels surface as NSURLErrorCancelled, not
    /// CancellationError — without this mapping a Cancel tap fell into the
    /// generic failure path and showed a "Download failed" toast.
    private static func isUserCancellation(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }

    /// Delay before retry number `attempt` (1-based). Honors a server
    /// `Retry-After` header when the failed response carried one (attached
    /// to the error's userInfo by BackgroundDownloadCoordinator); otherwise
    /// exponential backoff with ±25% jitter. Capped at 60 s either way.
    private static func retryDelayNs(attempt: Int, error: Error) -> UInt64 {
        let capSeconds: Double = 60
        if let retryAfter = (error as NSError).userInfo["Retry-After"] as? String,
           let seconds = Double(retryAfter), seconds > 0 {
            return UInt64(min(seconds, capSeconds) * 1_000_000_000)
        }
        let base = 1.5 * pow(2, Double(attempt - 1))      // 1.5s, 3s, 6s, …
        let jittered = base * Double.random(in: 0.75...1.25)
        return UInt64(min(jittered, capSeconds) * 1_000_000_000)
    }

    /// Runs `operation`, retrying transient failures (see `isRetryable`)
    /// with the same backoff policy as the per-file download loop.
    private func withRetries<T>(
        maxAttempts: Int = 3,
        _ operation: () async throws -> T
    ) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await operation()
            } catch {
                attempt += 1
                if Task.isCancelled || Self.isUserCancellation(error) { throw CancellationError() }
                guard attempt < maxAttempts, Self.isRetryable(error) else { throw error }
                Diagnostics.shared.warning(
                    "\(repoID): attempt \(attempt) failed (\(error.localizedDescription)) — retrying",
                    category: "hf-download"
                )
                try? await Task.sleep(nanoseconds: Self.retryDelayNs(attempt: attempt, error: error))
            }
        }
    }

    /// Streamed sha256 of a file, computed off the main actor so multi-GB
    /// weights don't stall the UI. Reads in 4 MB chunks via CryptoKit.
    private static nonisolated func sha256Hex(of url: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            // One autorelease pool per chunk: without it every chunk stayed
            // alive until the loop ended (2 GB hashed peaked at 2.2 GB), and
            // iOS killed the app right as a big download finished.
            while try autoreleasepool(invoking: { () throws -> Bool in
                try Task.checkCancellation()
                guard let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty else { return false }
                hasher.update(data: chunk)
                return true
            }) {}
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    // MARK: - Helpers

    private func persistExpectedSizes(_ files: [HFFileMeta]) {
        let map = Dictionary(uniqueKeysWithValues: files.compactMap { file -> (String, Int64)? in
            guard file.size > 0 else { return nil }
            return (file.path, file.size)
        })
        guard !map.isEmpty,
              let data = try? JSONEncoder().encode(map) else { return }
        try? FileManager.default.createDirectory(
            at: destination, withIntermediateDirectories: true)
        try? data.write(
            to: destination.appendingPathComponent(".hf-expected.json"),
            options: .atomic
        )
    }

    private func expectedSizesOnDisk() -> [String: Int64] {
        let url = destination.appendingPathComponent(".hf-expected.json")
        guard let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode([String: Int64].self, from: data) else {
            return [:]
        }
        return map
    }

    /// A receipt written by this download path lets the catalog
    /// restore interrupted custom downloads after a process exit. A random
    /// incomplete Files import must not be offered as a Hugging Face resume.
    var hasResumableDownloadReceipt: Bool {
        HFDownloadScope(destination: destination, fileAllowlist: fileAllowlist).hasResumableReceipt(repoID: repoID)
    }

    private var alreadyDownloadedBytesSnapshot: Int64 = 0

    /// Returns the device's free disk space in bytes, or nil on failure.
    nonisolated static func freeDiskBytes() -> Int64? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let values = try? docs.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let capacity = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return Int64(capacity)
    }

    private func isComplete(_ meta: HFFileMeta) -> Bool {
        // Treat unknown-size entries as never-complete so the download is
        // forced to run instead of silently skipping the file.
        guard meta.size > 0 else { return false }
        let path = destination.appendingPathComponent(meta.path).path
        guard FileManager.default.fileExists(atPath: path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? Int64 else { return false }
        // Exact match: an oversized file (error body appended, truncated
        // retry merge, …) is just as wrong as a short one.
        return size == meta.size
    }

    private func removeTrackedFiles() throws {
        let fm = FileManager.default
        if preparesMiniCPM35B {
            // This curated model owns its directory. Its prepared artifacts
            // replace the download allowlist and must be reclaimed together.
            let pending = MiniCPMV47Artifacts.pendingDirectory(for: destination)
            if fm.fileExists(atPath: pending.path) { try fm.removeItem(at: pending) }
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            return
        }
        if repoID == Edge0ModelFamily.qwen35MoERepoID {
            // The packed files replace the original allowlist, so delete the
            // dedicated curated model directory, including all forty blocks.
            if fm.fileExists(atPath: destination.appendingPathComponent(Edge0_35BRepackedExperts.manifestName).path) {
                try Edge0_35BRepacker.cleanCommittedOriginal(in: destination)
                try fm.removeItem(at: destination)
                return
            }
            try Edge0_35BRepacker.discardStaging(in: destination)
        }
        if let allowlist = fileAllowlist {
            let siblings = ModelDownloadCenter.shared.models.compactMap(\.downloader).filter {
                $0 !== self && $0.destination.standardizedFileURL == destination.standardizedFileURL
                    && ($0.state == .ready || $0.state.isActive || $0.state == .paused)
            }
            for rule in allowlist {
                let url = destination.appendingPathComponent(rule)
                // Shared projector/voice metadata still belongs to a ready or
                // resumable sibling. Its unique weights can be removed while
                // this common file remains available to the sibling runtime.
                if siblings.contains(where: { sibling in
                    guard let rules = sibling.fileAllowlist else { return true }
                    return rules.contains { other in
                        other == rule || (other.hasSuffix("/") && rule.hasPrefix(other))
                            || (rule.hasSuffix("/") && other.hasPrefix(rule))
                    }
                }) { continue }
                if fm.fileExists(atPath: url.path) {
                    try fm.removeItem(at: url)
                }
                // Prune now-empty intermediate dirs up from THIS file's parent
                // (e.g. `nano/foo.mlmodelc/` → `nano/`) — but never the shared
                // `destination` root, which a sibling variant still lives under.
                pruneEmptyParents(below: url.deletingLastPathComponent())
            }
            return
        }
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
    }

    /// Removes empty directories walking UP from `start`, stopping BEFORE the
    /// shared `destination` root. The root is NEVER deleted here: allowlisted
    /// variants (KittenTTS Nano/Mini, the two Whisper models) share one
    /// destination, and deleting it on one variant's removal would orphan the
    /// other. Previously this started AT `destination` and could remove it
    /// outright once empty.
    private func pruneEmptyParents(below start: URL) {
        let fm = FileManager.default
        let stopPath = destination.standardizedFileURL.path
        var current = start.standardizedFileURL
        while current.path != stopPath && current.path.hasPrefix(stopPath + "/") {
            guard let entries = try? fm.contentsOfDirectory(atPath: current.path),
                  entries.isEmpty else { break }
            try? fm.removeItem(at: current)
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { break }
            current = parent
        }
    }

    private func alreadyDownloadedBytes(_ files: [HFFileMeta]) -> Int64 {
        files.filter { isComplete($0) }.map { $0.size }.reduce(0, +)
    }

    private func reset(keepState: Bool = false) {
        if !keepState { state = .idle; isPreparingModel = false }
        progress = 0
        downloadedBytes = 0
        totalBytes = 0
        currentFile = ""
        filesDone = 0
        filesTotal = 0
        alreadyDownloadedBytesSnapshot = 0
    }
}
