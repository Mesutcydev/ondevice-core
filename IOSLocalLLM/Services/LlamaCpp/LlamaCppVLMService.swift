import Foundation
import UIKit
import Combine

// MARK: - Per-family execution policy

/// Lens requests are short, single-image turns. Large VLMs should not inherit
/// a desktop-chat context allocation just because llama.cpp defaults to one.
/// Keeping this policy explicit lets every catalog family select the smallest
/// safe context without special-casing the C++ bridge itself.
struct LlamaCppVLMExecutionProfile: Equatable, Sendable {
    let contextSize: UInt32
    let maxOutputTokens: Int
    let requiresSingleResidency: Bool

    static func resolve(repoID: String) -> Self {
        let id = repoID.lowercased()
        if LFM3Catalog.isOmni(repoID) {
            // Video frames plus their soundtrack need far more than one
            // image's tokens (Omni allows 32K). LFM3 is a hybrid with few
            // attention layers, so a 16K KV cache stays small.
            // ponytail: fixed 16K; size it from measured device headroom if
            // phones with less memory refuse to load.
            return .init(
                contextSize: 16_384,
                maxOutputTokens: 512,
                requiresSingleResidency: true
            )
        }
        if id == MiniCPMV47Catalog.oneB.repoID.lowercased() || MiniCPMV47Catalog.is35B(repoID)
            || LFM3Catalog.isVision(repoID) {
            // The 16x projector can expand a sliced image beyond 1K tokens.
            // Retain a bounded 4K context and exclusive Lens residency.
            return .init(
                contextSize: 4_096,
                maxOutputTokens: 256,
                requiresSingleResidency: true
            )
        }
        if id.contains("gemma-3") || id.contains("gemma3") {
            // Gemma 3 expands one image to 256 soft tokens. A 1K context still
            // leaves ample room for the Lens prompt + 192-token answer while
            // avoiding the multi-GB KV allocation a desktop-style 4K context
            // can create for a 4B model.
            return .init(
                contextSize: 1_024,
                maxOutputTokens: 192,
                requiresSingleResidency: true
            )
        }
        return .init(
            contextSize: 4_096,
            maxOutputTokens: 256,
            requiresSingleResidency: false
        )
    }
}

// MARK: - LlamaCppVLMService
//
// Parallel to LensInferenceLoop, but for GGUF-format VLMs running
// through llama.cpp + mtmd instead of MLX. The lens tab routes
// to this service when the active visual model is a GGUF file
// (detected by repoID containing "GGUF" or by the on-disk file
// extension); routes to LensInferenceLoop otherwise.
//
// State machine matches LensInferenceLoop's so the UI bindings
// in ContentView can switch backends without
// caring which one is active.
//
// Memory ownership: one native vision backend at a time. Switching to a
// different GGUF repo unloads the previous one before loading the
// new one. Tab and backend switches always drain the inactive runtime;
// static dual-residence estimates are not trusted for Metal handoffs.
//
// Threading: @MainActor for state + lifecycle. The actual llama.cpp
// inference runs on a Task.detached at .userInitiated priority,
// since llama.cpp blocks Metal command queues during decode and
// hopping back to MainActor mid-token would be wasteful.

@MainActor
final class LlamaCppVLMService: ObservableObject {

    static let shared = LlamaCppVLMService()

    // MARK: - State (parallel to LensInferenceLoop.State)

    enum State: Equatable {
        case unloaded
        case loading(String)       // progress message
        case ready
        case generating
        case failed(String)
    }

    @Published private(set) var state: State = .unloaded

    /// Repo ID currently loaded (e.g. "ggml-org/SmolVLM2-500M-Video-Instruct-GGUF").
    /// nil when no model is loaded.
    @Published private(set) var activeRepoID: String?

    /// Display name pulled from the repo ID's tail. Surface for the
    /// debug overlay and the active-model pill.
    @Published private(set) var modelDisplayName: String = ""

    /// Last-inference metrics for the debug overlay. Parallels the
    /// fields on LensInferenceLoop.
    @Published private(set) var lastInferenceMillis: Double = 0
    @Published private(set) var lastTokensPerSecond: Double = 0
    @Published private(set) var lastModelInput: UIImage?

    // MARK: - Internal state

    private var vlm: LlamaCppVisionBackend?
    private var inferenceTask: Task<Void, Never>?
    /// MiniCPM checks cancellation while loading; other native constructors
    /// can take longer to return. Retain the task so a backend handoff can
    /// drain construction before starting a different Metal runtime.
    private var loadingTask: Task<LlamaCppVisionBackend, Error>?
    private var loadingTaskID: UUID?
    private var loadingRepoID: String?
    private var loadingTransitionID: UUID?

    /// Observer for the memory-pressure cache-drop broadcast. Held for
    /// the singleton's (process-long) lifetime, never removed.
    private var dropCachesObserver: NSObjectProtocol?

    private init() {
        // Drop the debug-overlay thumbnail on memory pressure — it holds a
        // full-resolution UIImage of the last input, which is pure
        // discardable cache when MemoryPressureCoordinator posts
        // .iosLocalLLMDropDiscardableCaches.
        dropCachesObserver = NotificationCenter.default.addObserver(
            forName: .iosLocalLLMDropDiscardableCaches,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.lastModelInput = nil
            }
        }
    }

    // MARK: - File-layout convention
    //
    // GGUF VLMs ship as a PAIR of files in the same directory:
    //   <repo>/
    //     SmolVLM2-500M-Video-Instruct-Q8_0.gguf       (LLM)
    //     mmproj-SmolVLM2-500M-Video-Instruct-Q8_0.gguf (vision projector)
    //
    // ggml-org's convention is `mmproj-*` for the projector. We
    // resolve the pair via filename prefix.

    /// Returns the on-disk directory for `repoID` if both the LLM
    /// and mmproj files exist. nil if not staged yet.
    nonisolated static func stagedDirectory(for repoID: String) -> URL? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let flattened = repoID.replacingOccurrences(of: "/", with: "_")
        let dirName = repoID.split(separator: "/").last.map(String.init) ?? repoID
        let candidates: [(url: URL, requiresIdentityMatch: Bool)] = [
            (docs.appendingPathComponent("HFModels").appendingPathComponent(repoID), false),
            (docs.appendingPathComponent("HFModels").appendingPathComponent(flattened), false),
            (docs.appendingPathComponent("HFModels").appendingPathComponent(dirName), true),
            (docs.appendingPathComponent("LLMModels").appendingPathComponent(dirName), true),
            (docs.appendingPathComponent("GGUFModels").appendingPathComponent(flattened), false),
        ]
        for candidate in candidates {
            guard hasGGUFPair(in: candidate.url) else { continue }
            if candidate.requiresIdentityMatch,
               !InstalledModelRegistry.directoryBelongsToRepo(candidate.url, repoID: repoID) {
                continue
            }
            return candidate.url
        }
        return nil
    }

    /// True when `dir` contains at least one `*.gguf` (the LLM) AND
    /// at least one `mmproj-*.gguf` (the projector).
    private nonisolated static func hasGGUFPair(in dir: URL) -> Bool {
        if MiniCPMV47Catalog.is35B(dir.lastPathComponent)
            || FileManager.default.fileExists(atPath: dir.appendingPathComponent(MiniCPMV47Artifacts.receiptName).path) {
            return MiniCPMV47Artifacts.isPrepared(in: dir)
        }
        return LocalModelFileValidator.hasCompleteGGUFVLMPair(in: dir)
    }

    /// Resolve the LLM .gguf path inside `dir`. Delegates to the validator's
    /// recursive, case-insensitive finder so the loader agrees with the
    /// readiness probe (`hasCompleteGGUFVLMPair`) — see `ggufLLM`.
    nonisolated static func resolveLLMPath(in dir: URL) -> String? {
        LocalModelFileValidator.ggufLLM(in: dir)?.path
    }

    /// Resolve the mmproj .gguf path inside `dir`. Same recursive,
    /// case-insensitive source of truth as the probe — see `ggufProjector`.
    nonisolated static func resolveMmprojPath(in dir: URL) -> String? {
        LocalModelFileValidator.ggufProjector(in: dir)?.path
    }

    // MARK: - Memory estimate
    //
    // For the ModelResidency dual-residence math. Sums the LLM + mmproj
    // files that load when staged; falls back to a conservative 600 MB
    // estimate (covers SmolVLM2-500M-Q8 + mmproj-Q8 at ~520 MB, with
    // a bit of headroom).

    nonisolated static func estimatedWeightBytes(repoID: String) -> UInt64 {
        // Only the pair that loads: folders often hold several quants.
        if let dir = stagedDirectory(for: repoID) {
            let total = fileBytes(resolveLLMPath(in: dir)) + fileBytes(resolveMmprojPath(in: dir))
            if total > 0 { return total }
        }
        return UInt64(600 * 1024 * 1024)
    }

    /// Standalone Lens/grounding load requirement for a GGUF VLM pair. Mirrors
    /// the memory gate in `switchTo(repoID:)` so routing policies and runtime
    /// preflight use the exact same byte budget.
    nonisolated static func requiredVisionLoadBytes(repoID: String) -> UInt64 {
        let dir = stagedDirectory(for: repoID)
        let mmprojBytes = dir.map { fileBytes(resolveMmprojPath(in: $0)) } ?? 0
        let runtimeIdentity = MiniCPMV47Catalog.runtimeIdentity(
            repoID: repoID,
            modelPath: dir.flatMap(resolveLLMPath),
            hasStreamingReceipt: dir.map {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent(MiniCPMV47Artifacts.receiptName).path)
            } ?? false
        )
        let usesMiniCPM35B = MiniCPMV47Catalog.is35B(runtimeIdentity)
        let peak = Int64(Double(mmprojBytes) * MemoryAdvisor.loadSpikeMultiplier)
        let needed = usesMiniCPM35B
            ? max(peak + GGUFLoadPolicy.storageBackedHeadroom, MiniCPMV47Catalog.thirtyFiveB.approxRAMBytes)
            : peak + GGUFLoadPolicy.storageBackedHeadroom
        return UInt64(max(0, needed))
    }

    private nonisolated static func fileBytes(_ path: String?) -> UInt64 {
        guard let path,
              let size = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        else { return 0 }
        return UInt64(size)
    }

    // MARK: - Load / unload

    /// Switch to `repoID`. Idempotent — same-repo calls return
    /// immediately. Different-repo calls unload the current model
    /// first. Concurrent calls on the same repoID are guarded via
    /// `loadingRepoID` (same pattern as LensInferenceLoop.switchTo).
    func switchTo(repoID: String) async {
        guard !Task.isCancelled else { return }
        let candidateDirectory = Self.stagedDirectory(for: repoID)
        let runtimeIdentity = MiniCPMV47Catalog.runtimeIdentity(
            repoID: repoID,
            modelPath: candidateDirectory.flatMap(Self.resolveLLMPath),
            hasStreamingReceipt: candidateDirectory.map {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent(MiniCPMV47Artifacts.receiptName).path)
            } ?? false
        )
        if let reason = LFM3Catalog.unavailableReason(for: repoID)
            ?? candidateDirectory.flatMap(Self.resolveLLMPath).flatMap({ LFM3Catalog.unavailableReason(for: $0) })
            ?? Qwen4Catalog.unavailableReason(for: repoID)
            ?? candidateDirectory.flatMap(Self.resolveLLMPath).flatMap({ Qwen4Catalog.unavailableReason(for: $0) })
            ?? MiniCPM5Catalog.unavailableReason(for: repoID)
            ?? candidateDirectory.flatMap(Self.resolveLLMPath).flatMap({ MiniCPM5Catalog.unavailableReason(for: $0) }) {
            ToastCenter.shared.error("Vision model not supported yet", detail: reason)
            return
        }
        let usesMiniCPM35B = MiniCPMV47Catalog.is35B(runtimeIdentity)
        if let reason = MiniCPMV47Catalog.unavailableReason(for: runtimeIdentity) {
            ToastCenter.shared.error("Vision model not supported yet", detail: reason)
            state = .failed(reason)
            return
        }
        if usesMiniCPM35B, MemoryAdvisor.deviceTotalRAM < MiniCPMV47Catalog.minimum35BPhysicalMemory {
            let reason = "MiniCPM 35B requires a device with at least 12 GB of physical memory. Choose the 1B model on this device."
            ToastCenter.shared.error("Model needs more memory", detail: reason)
            state = .failed(reason)
            return
        }
        if let restriction = AppStoreModelPolicy.restriction(for: repoID) {
            state = .failed(restriction)
            return
        }
        // Claim the transition before the first await. A same- or different-
        // repo request arriving during native teardown/load must not enter a
        // second constructor and stack two GGUF models in memory.
        if let loadingRepoID {
            let loadingName = loadingRepoID.split(separator: "/").last.map(String.init)
                ?? loadingRepoID
            ToastCenter.shared.info("Model already loading",
                                     detail: "Please wait for \(loadingName) to finish.")
            return
        }
        let transitionID = UUID()
        loadingRepoID = repoID
        loadingTransitionID = transitionID
        defer {
            if loadingTransitionID == transitionID {
                loadingRepoID = nil
                loadingTransitionID = nil
            }
        }

        if activeRepoID == repoID, vlm != nil {
            // A resident Lens model still owns the device exclusively. Returning
            // to it from Assistant must drain the chat/MLX runtimes first.
            await CodingAssistantService.shared.unloadAndWaitForCleanup()
            MLXVisionService.shared.unload()
            FastVLMService.shared.unload()
            await MLXGenerationGate.shared.clearCacheWhenIdle()
            guard loadingTransitionID == transitionID,
                  !Task.isCancelled,
                  activeRepoID == repoID,
                  vlm != nil else { return }
            state = .ready
            return
        }

        // Drain this backend, then every competing backend, before native
        // model construction. llama.cpp/mtmd does not share MLXGenerationGate,
        // so merely cancelling an MLX task is not enough to prevent overlap.
        await unloadForModelSwitch()
        await CodingAssistantService.shared.unloadAndWaitForCleanup()
        MLXVisionService.shared.unload()
        FastVLMService.shared.unload()
        await MLXGenerationGate.shared.clearCacheWhenIdle()

        guard loadingTransitionID == transitionID else { return }
        guard !Task.isCancelled else { return }

        guard let dir = Self.stagedDirectory(for: repoID) else {
            state = .failed("GGUF files not found on disk for \(repoID). Download from the Catalog first.")
            return
        }
        guard let llmPath = Self.resolveLLMPath(in: dir),
              let mmprojPath = Self.resolveMmprojPath(in: dir) else {
            state = .failed("Couldn't find LLM and mmproj GGUF files in \(dir.path).")
            return
        }

        let shortName = repoID.split(separator: "/").last.map(String.init) ?? repoID
        if let reason = DeviceSafetyMonitor.shared.stopReason {
            state = .failed(reason.detail)
            return
        }
        if let remaining = MemoryAdvisor.pressureCooldownRemaining {
            let secs = max(1, Int(remaining.rounded(.up)))
            state = .failed("iOS just reported a memory-pressure spike. Wait ~\(secs)s for it to recover memory, then retry.")
            return
        }

        let profile = LlamaCppVLMExecutionProfile.resolve(repoID: runtimeIdentity)

        // Memory gate. Ordinary GGUFs materialize only the projector: the language
        // weights are mmap'd and not charged to the footprint (see
        // GGUFLoadPolicy), and the bridge falls back to CPU when Metal
        // cannot hold them. Recovery first: unload the chat LLM (the
        // cross-tab model) and re-measure before giving up. MiniCPM 35B also
        // reserves headroom for its bounded expert bank and streaming buffers.
        let peak = Int64(Double(Self.fileBytes(mmprojPath)) * MemoryAdvisor.loadSpikeMultiplier)
        let needed = usesMiniCPM35B
            ? max(peak + GGUFLoadPolicy.storageBackedHeadroom, MiniCPMV47Catalog.thirtyFiveB.approxRAMBytes)
            : peak + GGUFLoadPolicy.storageBackedHeadroom

        var available = MemoryAdvisor.availableMemoryForModel
        Diagnostics.shared.breadcrumb(
            "GGUF VLM preflight · \(repoID) · context=\(profile.contextSize) · peak=\(peak.formattedBytes) · required=\(needed.formattedBytes) · available=\(available.formattedBytes)",
            category: "lens"
        )
        if available < needed {
            await CodingAssistantService.shared.unloadAndWaitForCleanup()
            // The kernel's accounting can lag the teardown — poll briefly
            // instead of trusting one read.
            for _ in 0..<10 {
                if Task.isCancelled { break }
                available = MemoryAdvisor.availableMemoryForModel
                if available >= needed { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        guard loadingTransitionID == transitionID, !Task.isCancelled else { return }
        if available < needed {
            state = .failed(String(format:
                "Not enough memory to load this model. Need ~%.0f MB, have %.0f MB available. Close other apps and try again.",
                Double(needed) / 1_048_576, Double(available) / 1_048_576))
            return
        }

        let candidateDFlash2Path = usesMiniCPM35B ? nil : LlamaCppVLM.resolveDFlash2Drafter(for: llmPath)
        let dflash2Policy = GGUFPerformanceTuning.speculativeDFlash2(
            isLFM3Target: LFM3Catalog.isFamily(runtimeIdentity) && !LFM3Catalog.isOmni(runtimeIdentity),
            gpuLayers: 999,
            hasDrafter: candidateDFlash2Path != nil,
            availableMemory: available,
            thermalState: DeviceSafetyMonitor.shared.effectiveThermalState,
            lowPowerMode: DeviceSafetyMonitor.shared.lowPowerMode
        )
        let activeDFlash2Path = dflash2Policy.enabled ? candidateDFlash2Path : nil
        if candidateDFlash2Path != nil || LFM3Catalog.isVision(runtimeIdentity) {
            Diagnostics.shared.breadcrumb(
                "GGUF VLM dflash2 · \(dflash2Policy.enabled ? "on" : dflash2Policy.reason)",
                category: "lens"
            )
        }

        state = .loading("Preparing \(shortName)…")

        // Off the MainActor — model load is heavy I/O + Metal warmup.
        let loaded: LlamaCppVisionBackend
        let taskID = transitionID
        do {
            let task = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                let backend = try LlamaCppVisionBackend(
                    repoID: runtimeIdentity,
                    directory: dir,
                    llmPath: llmPath,
                    projectorPath: mmprojPath,
                    contextSize: profile.contextSize,
                    dflash2DrafterPath: activeDFlash2Path
                )
                try Task.checkCancellation()
                return backend
            }
            loadingTask = task
            loadingTaskID = taskID
            loaded = try await task.value
            if loadingTaskID == taskID {
                loadingTask = nil
                loadingTaskID = nil
            }
        } catch {
            let cancelled = Task.isCancelled || error is CancellationError
                || (loadingTaskID == taskID && loadingTask?.isCancelled == true)
            if loadingTaskID == taskID {
                loadingTask = nil
                loadingTaskID = nil
            }
            guard loadingTransitionID == transitionID else {
                return
            }
            if cancelled {
                state = .unloaded
                return
            }
            state = .failed(error.localizedDescription)
            ToastCenter.shared.error("Vision model failed to load",
                                      detail: error.localizedDescription)
            return
        }

        // Superseded mid-flight (a later switchTo or unload changed the
        // expected repo) — drop this load instead of clobbering the newer
        // one; `loaded`'s deinit frees the weights.
        guard loadingTransitionID == transitionID else { return }
        guard !Task.isCancelled else {
            state = .unloaded
            return
        }

        self.vlm = loaded
        self.activeRepoID = repoID
        self.modelDisplayName = shortName
        state = .ready
        Diagnostics.shared.notice(
            "GGUF VLM ready · \(shortName) · context=\(profile.contextSize) · footprint=\(MemoryAdvisor.physFootprint.formattedBytes)",
            category: "lens"
        )
        ToastCenter.shared.success("Vision model ready", detail: shortName)
    }

    /// Tear down the current VLM. Cancels any in-flight inference
    /// first so its closures aren't called after we've freed state.
    func unload() {
        loadingRepoID = nil
        loadingTransitionID = nil
        let load = loadingTask
        let inference = inferenceTask
        load?.cancel()
        inference?.cancel()
        #if LFM3_OMNI
        let omni = omniQueue
        let activeOmni = activeOmniWork
        omniQueue = nil
        activeOmniWork = nil
        omni?.cancel()
        activeOmni?.cancel()
        #endif
        vlm?.cancelCurrent()
        vlm = nil
        activeRepoID = nil
        modelDisplayName = ""
        state = .unloaded
    }

    /// Deterministic backend handoff. Native llama.cpp construction/decode may
    /// continue briefly after Swift cancellation, so wait for both tasks before
    /// another model runtime is allowed to allocate Metal resources.
    func unloadAndWaitForCleanup() async {
        loadingRepoID = nil
        loadingTransitionID = nil
        let load = loadingTask
        let inference = inferenceTask
        loadingTask = nil
        loadingTaskID = nil
        inferenceTask = nil
        load?.cancel()
        inference?.cancel()
        #if LFM3_OMNI
        let omni = omniQueue
        let activeOmni = activeOmniWork
        omniQueue = nil
        activeOmniWork = nil
        omni?.cancel()
        activeOmni?.cancel()
        #endif
        vlm?.cancelCurrent()
        vlm = nil
        activeRepoID = nil
        modelDisplayName = ""
        state = .unloaded
        if let load { _ = try? await load.value }
        _ = await inference?.value
        #if LFM3_OMNI
        await activeOmni?.value
        #endif
        autoreleasepool { }
    }

    /// Same-backend switch teardown that preserves the transition latch owned
    /// by `switchTo` while waiting for the old decode to release its captures.
    private func unloadForModelSwitch() async {
        let load = loadingTask
        let inference = inferenceTask
        loadingTask = nil
        loadingTaskID = nil
        inferenceTask = nil
        load?.cancel()
        inference?.cancel()
        #if LFM3_OMNI
        let activeOmni = activeOmniWork
        activeOmniWork = nil
        activeOmni?.cancel()
        #endif
        vlm?.cancelCurrent()
        vlm = nil
        activeRepoID = nil
        modelDisplayName = ""
        state = .unloaded
        if let load { _ = try? await load.value }
        _ = await inference?.value
        #if LFM3_OMNI
        await activeOmni?.value
        #endif
        autoreleasepool { }
    }

    /// Cancel the current load or inference, keeping an already resident model.
    func cancelCurrentInference() {
        loadingTask?.cancel()
        inferenceTask?.cancel()
        #if LFM3_OMNI
        omniQueue?.cancel()
        activeOmniWork?.cancel()
        #endif
        vlm?.cancelCurrent()
        // Keep state/task latched until native decode really exits. Marking
        // `.ready` here allowed a foreground retry to enter while the cancelled
        // llama.cpp Metal work was still unwinding.
    }

    // MARK: - Describe (one-shot inference)

    /// Stream a caption / answer for `image` and `prompt`. Mirrors
    /// LensInferenceLoop.describe's signature exactly so callers
    /// (AnalysisService.tryMLXVisionPath, etc.) can dispatch by
    /// backend without per-call shape differences.
    func describe(
        image: UIImage,
        prompt: String = "Describe what's in this image. Be concise.",
        maxTokens: Int = 256,
        onToken: @Sendable @escaping (String) -> Void,
        onComplete: @Sendable @escaping (Double) -> Void,
        onStage: @Sendable @escaping (VisionInferenceStage) -> Void = { _ in }
    ) {
        guard case .ready = state, let vlm = vlm else {
            onComplete(0)
            return
        }

        // Thermal/memory + background safety gates — same as the MLX path
        // (LensInferenceLoop.describe). Submitting llama.cpp Metal work while
        // backgrounding (the common scene-transition lens path) hits
        // kIOGPUCommandBufferCallbackErrorBackgroundExecutionNotPermitted,
        // which aborts the process. Reading applicationState is safe: this
        // type is @MainActor.
        if DeviceSafetyMonitor.shared.shouldStopHeavyWork
            || UIApplication.shared.applicationState != .active {
            onComplete(0)
            return
        }

        // Capture the image thumbnail for the debug overlay.
        self.lastModelInput = image

        let profile = LlamaCppVLMExecutionProfile.resolve(repoID: activeRepoID ?? "")
        let tokenCap = min(
            maxTokens,
            profile.maxOutputTokens,
            DeviceSafetyMonitor.shared.recommendedMaxTokens
        )

        state = .generating
        let startedAt = Date()
        let footprintBefore = MemoryAdvisor.physFootprint
        ModelResidency.shared.cancelPrefetch()

        inferenceTask?.cancel()
        // Fire-once wrapper around the caller's onComplete. The
        // bridge's documented contract is "either onComplete is
        // called OR an error is thrown, never both" — but if a
        // future change ever violates that, the wrapper keeps the
        // caller's continuation safe (AnalysisService.tryLlamaCppVisionPath
        // resumes a CheckedContinuation from here and would crash
        // on a double-fire).
        let completionGuard = CompletionGuard(onComplete)
        inferenceTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try vlm.describe(
                    image: image,
                    prompt: prompt,
                    maxTokens: tokenCap,
                    onToken: { token in
                        onToken(token)
                    },
                    onComplete: { rate in
                        Task { @MainActor in
                            self?.lastTokensPerSecond = rate
                            self?.lastInferenceMillis = Date().timeIntervalSince(startedAt) * 1000
                            self?.inferenceTask = nil
                            // Restore .ready only if still generating —
                            // unload() may have torn the model down
                            // mid-flight, and flipping back to .ready
                            // would show "ready" with nothing loaded.
                            if case .generating = self?.state { self?.state = .ready }
                            // Do not re-arm speculative disk I/O after every
                            // vision response; load-triggered prefetch is
                            // sufficient and avoids heating idle sessions.
                            // Persist per-model avg tok/s so the picker can
                            // surface a perf pill alongside the install /
                            // RAM badges. tokens=0 because mtmd doesn't
                            // report a per-run count here; avgTPS is the
                            // only field the picker reads.
                            if let id = self?.activeRepoID, rate > 0 {
                                ModelUsageTracker.shared.recordGeneration(
                                    modelID: id, tokens: 0, tokensPerSecond: rate
                                )
                            }
                            let footprintAfter = MemoryAdvisor.physFootprint
                            Diagnostics.shared.breadcrumb(
                                "GGUF VLM inference · context=\(profile.contextSize) · tokens≤\(tokenCap) · footprint \(footprintBefore.formattedBytes) → \(footprintAfter.formattedBytes)",
                                category: "lens"
                            )
                        }
                        completionGuard.fire(rate)
                    },
                    onStage: onStage
                )
            } catch is CancellationError {
                Task { @MainActor in
                    self?.inferenceTask = nil
                    if case .generating = self?.state { self?.state = .ready }
                }
                completionGuard.fire(0)
            } catch let llamaErr as LlamaCppError where llamaErr == LlamaCppError.cancelled {
                Task { @MainActor in
                    self?.inferenceTask = nil
                    if case .generating = self?.state { self?.state = .ready }
                }
                completionGuard.fire(0)
            } catch {
                Task { @MainActor in
                    self?.inferenceTask = nil
                    self?.state = .failed(error.localizedDescription)
                    ToastCenter.shared.error("Inference failed",
                                              detail: error.localizedDescription)
                }
                completionGuard.fire(0)
            }
        }
    }

    #if LFM3_OMNI
    /// Loads LFM3-Omni for speech when it is not the active visual model, then
    /// runs `work` on the bridge off the main actor. Speech shares the visual
    /// model slot, so the next Lens or video request reloads its own model.
    /// Requests share one llama context, so each waits for the one before it
    /// (a voice-chat reply finishes before its first sentence is spoken).
    private func withOmni<T: Sendable>(_ work: @escaping @Sendable (LlamaCppVLM) throws -> T) async throws -> T {
        let previous = omniQueue
        let run = Task { @MainActor in
            await previous?.value
            try Task.checkCancellation()
            return try await self.runOmni(work)
        }
        omniQueue = Task {
            await withTaskCancellationHandler {
                _ = try? await run.value
            } onCancel: {
                run.cancel()
            }
        }
        return try await withTaskCancellationHandler {
            try await run.value
        } onCancel: {
            run.cancel()
        }
    }

    private var omniQueue: Task<Void, Never>?
    private var activeOmniWork: Task<Void, Never>?

    private func runOmni<T: Sendable>(_ work: @escaping @Sendable (LlamaCppVLM) throws -> T) async throws -> T {
        // Same gates as describe(): Metal work while backgrounding aborts the
        // process, and thermal/memory refusals are product behaviour.
        guard !DeviceSafetyMonitor.shared.shouldStopHeavyWork,
              UIApplication.shared.applicationState == .active else {
            throw OmniSpeech.Failure.step("start: the device is too hot or the app is in the background")
        }
        if activeRepoID != LFM3Catalog.omni.repoID || vlm == nil {
            await switchTo(repoID: LFM3Catalog.omni.repoID)
        }
        try Task.checkCancellation()
        guard case .ready = state, let model = vlm?.standard, LFM3Catalog.isOmni(activeRepoID ?? "") else {
            throw OmniSpeech.Failure.step("loading LFM3 Omni 2B (download it under Models)")
        }
        state = .generating
        let detached = Task.detached(priority: .userInitiated) { try work(model) }
        let drainHandle = Task<Void, Never> {
            await withTaskCancellationHandler {
                _ = try? await detached.value
            } onCancel: {
                model.cancelCurrent()
                detached.cancel()
            }
        }
        activeOmniWork = drainHandle
        defer {
            if activeOmniWork == drainHandle { activeOmniWork = nil }
            if case .generating = state { state = .ready }
        }
        return try await withTaskCancellationHandler {
            try await detached.value
        } onCancel: {
            model.cancelCurrent()
            detached.cancel()
        }
    }

    /// Speech to text with LFM3-Omni; `samples` are mono at 16 kHz.
    func omniTranscribe(samples: [Float], language: String?) async throws -> String {
        try await withOmni { try $0.transcribe(samples: samples, language: language) }
    }

    /// A voice-chat reply from LFM3-Omni itself, in LFM3's chat format with
    /// thinking off. Drops the oldest turns while the history does not fit.
    func omniChat(
        _ messages: [ChatMessage], maxTokens: Int = 512,
        onToken: @escaping @Sendable (String) -> Void
    ) async throws {
        var history = messages
        if history.first?.role != .system {
            history.insert(ChatMessage(role: .system, content: "You are a helpful voice assistant. Answer in short, natural spoken sentences without Markdown."), at: 0)
        }
        while true {
            let prompt = ChatTemplate.lfm3.format(messages: history, enableThinking: false)
            do {
                try await withOmni { try $0.chat(prompt: prompt, maxTokens: maxTokens, onToken: onToken, onComplete: { _ in }) }
                return
            } catch LlamaCppError.promptTooLong where history.count > 2 {
                history.remove(at: 1)   // oldest turn after the system prompt
            }
        }
    }

    /// LFM3-Omni's own voice for `text`.
    func omniSpeak(_ text: String, language: String?, voice: String?) async throws -> OmniSpeech.Audio {
        try await withOmni { try $0.speak(text: text, language: language, voice: voice) }
    }

    /// LFM3-Omni video question: decode the clip, then answer from its frames
    /// and soundtrack. A clip that does not fit the context is retried with
    /// proportionally fewer frames, down to the model's minimum of 4.
    func describeVideo(
        source: OmniVideoSource,
        prompt: String,
        maxTokens: Int = 512,
        onPrepared: @Sendable @escaping (_ seconds: Double, _ frames: Int, _ heard: Bool) -> Void = { _, _, _ in },
        onToken: @Sendable @escaping (String) -> Void,
        onComplete: @Sendable @escaping (Double) -> Void
    ) {
        guard case .ready = state, let repoID = activeRepoID, LFM3Catalog.isOmni(repoID),
              let model = vlm?.standard else {
            onComplete(0)
            return
        }
        if DeviceSafetyMonitor.shared.shouldStopHeavyWork
            || UIApplication.shared.applicationState != .active {
            onComplete(0)
            return
        }
        let profile = LlamaCppVLMExecutionProfile.resolve(repoID: repoID)
        let tokenCap = min(maxTokens, profile.maxOutputTokens, DeviceSafetyMonitor.shared.recommendedMaxTokens)
        state = .generating
        let startedAt = Date()
        ModelResidency.shared.cancelPrefetch()
        inferenceTask?.cancel()
        let completionGuard = CompletionGuard(onComplete)
        inferenceTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let probe = try await source.probe()
                let notVideo = LlamaCppError.unsupportedModel("This model cannot take video.")
                guard let recommended = model.omniVideoConfig(width: probe.width, height: probe.height,
                                                              sourceFrames: probe.sourceFrames, fps: probe.fps)
                else { throw notVideo }
                // ponytail: start at 64 frames (32 s at 2 fps); raise once
                // device memory for longer clips has been measured.
                var frames = min(recommended.frames, 64)
                while true {
                    // The frame size depends on the count; ask for the size
                    // of a source that mtmd would sample to `frames`.
                    let sized = frames == recommended.frames ? recommended
                        : model.omniVideoConfig(width: probe.width, height: probe.height,
                                                sourceFrames: Int((Double(frames) / 2 * probe.fps).rounded(.up)),
                                                fps: probe.fps)
                    guard let sized else { throw notVideo }
                    // The soundtrack spans the whole clip (~12.5 tokens/s), so
                    // fewer frames cannot make a very long one fit: past 10
                    // minutes, watch without sound.
                    let clip = try await source.clip(probe: probe, frameCount: frames,
                                                     width: sized.width, height: sized.height,
                                                     sampleRate: probe.duration <= 600 ? model.audioSampleRate : 0)
                    do {
                        onPrepared(probe.duration, frames, clip.hasSoundtrack)
                        try model.describeVideo(clip: clip, prompt: prompt, maxTokens: tokenCap,
                                                onToken: onToken, onComplete: { rate in
                            Task { @MainActor in
                                self?.lastTokensPerSecond = rate
                                self?.lastInferenceMillis = Date().timeIntervalSince(startedAt) * 1000
                                self?.inferenceTask = nil
                                if case .generating = self?.state { self?.state = .ready }
                                Diagnostics.shared.breadcrumb(
                                    "Omni video · \(frames) frames · audio \(clip.hasSoundtrack) · \(Int(probe.duration)) s",
                                    category: "lens"
                                )
                            }
                            completionGuard.fire(rate)
                        })
                        return
                    } catch LlamaCppError.promptTooLong(let tokens) where frames > 4 {
                        let room = Int(profile.contextSize) - tokenCap - 1
                        frames = max(4, Int(Double(frames) * Double(room) / Double(tokens) * 0.9) / 2 * 2)
                    }
                }
            } catch is CancellationError {
                Task { @MainActor in
                    self?.inferenceTask = nil
                    if case .generating = self?.state { self?.state = .ready }
                }
                completionGuard.fire(0)
            } catch let llamaErr as LlamaCppError where llamaErr == LlamaCppError.cancelled {
                Task { @MainActor in
                    self?.inferenceTask = nil
                    if case .generating = self?.state { self?.state = .ready }
                }
                completionGuard.fire(0)
            } catch {
                Task { @MainActor in
                    self?.inferenceTask = nil
                    if case .generating = self?.state { self?.state = .ready }
                    ToastCenter.shared.error("Couldn't watch the video", detail: error.localizedDescription)
                }
                completionGuard.fire(0)
            }
        }
    }
    #endif
}

// MARK: - CompletionGuard
//
// Lock-protected single-shot wrapper. The caller's onComplete is
// guaranteed to fire exactly once regardless of which code path
// (bridge success, bridge cancel-throw, catch-all, etc.) tries
// to invoke it. Subsequent calls are silently dropped.
//
// Defensive layer for the AnalysisService continuation, which
// crashes hard on a second `cont.resume()`.

private final class CompletionGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private let body: @Sendable (Double) -> Void

    init(_ body: @escaping @Sendable (Double) -> Void) {
        self.body = body
    }

    func fire(_ rate: Double) {
        lock.lock()
        let alreadyFired = fired
        fired = true
        lock.unlock()
        guard !alreadyFired else { return }
        body(rate)
    }
}

// Equatable conformance for LlamaCppError lives in
// LlamaCppBridge.swift (it's declared alongside the error type
// itself there). Don't duplicate it here.
