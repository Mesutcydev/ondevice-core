import Foundation

/// Centralized routing and admission policy for on-device vision models across
/// Chat (Assistant) and Lens.
///
/// Goals:
/// - A vision-capable active model should use its own vision capability first
///   (natively in-place when memory permits, or through its own vision runtime
///   when it had to load text-only) instead of delegating to SmolVLM2.
/// - When a separate visual model is needed (text-only assistant or an
///   oversized multimodal model whose vision encoder exceeds the device limit),
///   prefer an explicit user pick or the strongest installed fitting vision
///   model rather than jumping straight to SmolVLM2.
/// - Keep SmolVLM2 strictly as a safety-net fallback (or when explicitly
///   chosen by the user).
enum AssistantVisionPolicy {

    /// Minimum context window required before running in-place GGUF multimodal
    /// chat (image embeddings alone typically consume 256–1024+ tokens).
    static let minimumMultimodalGGUFContextTokens: Int = 1_024

    // MARK: - In-place vision admission

    /// Assistant owns its input capabilities independently of the Lens
    /// selection. The shared owner still enforces one runtime and the full
    /// vision memory budget.
    static func shouldLoadSharedRuntime(
        isSupportedMultimodal: Bool,
        requiredVisionBytes: UInt64,
        availableBytes: UInt64
    ) -> Bool {
        isSupportedMultimodal && requiredVisionBytes > 0 && availableBytes >= requiredVisionBytes
    }

    /// Memory required to materialize an on-demand GGUF `mmproj` vision
    /// projector alongside an already-loaded GGUF text model.
    static func requiredGGUFProjectorBytes(projectorBytes: Int64) -> Int64 {
        guard projectorBytes > 0 else { return 0 }
        let spike = MemoryBytes.count(Double(projectorBytes) * MemoryAdvisor.loadSpikeMultiplier)
        return MemoryBytes.add(spike, MemoryAdvisor.loadHeadroomReserve)
    }

    /// True when an already-loaded GGUF assistant can safely load its companion
    /// `mmproj` projector on demand to answer image turns directly in chat.
    static func canLoadGGUFProjectorOnDemand(
        projectorBytes: Int64,
        availableBytes: Int64,
        contextSize: Int
    ) -> Bool {
        guard projectorBytes > 0,
              contextSize >= minimumMultimodalGGUFContextTokens else { return false }
        let required = requiredGGUFProjectorBytes(projectorBytes: projectorBytes)
        return required > 0 && availableBytes >= required
    }

    // MARK: - Capability ranking

    /// Orders candidates strongest-first: explicit capability tier, then the
    /// legacy byte-based capacity proxy, then a stable repo-ID tiebreak.
    static func strongestFirst(_ lhs: VisionCandidate, _ rhs: VisionCandidate) -> Bool {
        if lhs.capabilityTier != rhs.capabilityTier {
            return lhs.capabilityTier > rhs.capabilityTier
        }
        if lhs.capabilityRankBytes != rhs.capabilityRankBytes {
            return lhs.capabilityRankBytes > rhs.capabilityRankBytes
        }
        return lhs.repoID.localizedCaseInsensitiveCompare(rhs.repoID) == .orderedAscending
    }

    /// Parses a parameter count in billions from a model name or repo ID
    /// (`"Qwen3-VL-4B"` → 4, `"SmolVLM 2 500M"` → 0.5). Returns nil when no
    /// size marker is present.
    static func parameterBillions(displayName: String, repoID: String) -> Double? {
        let pattern = #"(\d+(?:\.\d+)?)\s*([BbMm])\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        for text in [displayName, repoID] {
            let ns = text as NSString
            let range = NSRange(location: 0, length: ns.length)
            guard let match = regex.firstMatch(in: text, range: range),
                  match.numberOfRanges == 3,
                  let value = Double(ns.substring(with: match.range(at: 1))),
                  value > 0 else { continue }
            let unit = ns.substring(with: match.range(at: 2)).uppercased()
            return unit == "M" ? value / 1000.0 : value
        }
        return nil
    }

    /// Small family preference added to the parameter-count tier so equal-size
    /// models order by known family strength. Larger parameter counts dominate
    /// on purpose; family only breaks near-ties.
    static func familyCapabilityBonus(displayName: String, repoID: String) -> Int {
        let raw = (displayName + " " + repoID).lowercased()
        let compact = raw
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: ".", with: "")
        if compact.contains("smolvlm") || compact.contains("fastvlm") { return 0 }
        if compact.contains("minicpmv") { return 35 }
        if compact.contains("qwen3vl") || compact.contains("qwen35")
            || compact.contains("qwen25vl") || compact.contains("qwen2vl") { return 30 }
        if compact.contains("gemma3") || compact.contains("gemma4") { return 25 }
        if compact.contains("lfm3") || compact.contains("lfm2") { return 20 }
        if compact.contains("bonsai") { return 20 }
        if compact.contains("internvl") || compact.contains("pixtral")
            || compact.contains("llava") || compact.contains("vision") { return 15 }
        return 10
    }

    /// Capability tier from recognizable family/size metadata. Without a
    /// parsed parameter count (for example an imported model with an opaque
    /// name) it degrades monotonically with the byte-based capacity proxy.
    static func inferredCapabilityTier(displayName: String, repoID: String, rankBytes: Int64) -> Int {
        let bonus = familyCapabilityBonus(displayName: displayName, repoID: repoID)
        if let params = parameterBillions(displayName: displayName, repoID: repoID) {
            let clamped = min(max(params, 0), 500)
            return Int((clamped * 100).rounded()) + bonus
        }
        let bytes = max(0, min(rankBytes, 500_000_000_000))
        return Int(bytes / 100_000_000) + max(0, bonus / 2)
    }

    // MARK: - Candidate modeling

    struct VisionCandidate: Equatable, Sendable {
        let id: String
        let repoID: String
        let displayName: String
        let runtime: ModelRuntime
        /// Total estimated bytes required to load and run this model's vision
        /// path (0 when unknown).
        let requiredVisionBytes: UInt64
        /// Quality / capacity proxy used to prefer stronger fitting vision
        /// models over tiny fallbacks when the user hasn't made an explicit
        /// Lens choice. Kept as a secondary tiebreaker behind `capabilityTier`.
        let capabilityRankBytes: Int64
        /// Explicit capability tier derived from the model family and parameter
        /// count when recognizable (falling back to a byte-derived tier), so
        /// quantization size alone cannot make a quantized large model outrank
        /// a smaller but stronger family/size.
        let capabilityTier: Int
        let isInstalled: Bool
        let isBundledSmolVLM: Bool
        let isDefaultFastVLM: Bool
        /// True when this candidate is runnable on the current platform/build
        /// (no unsupported architecture or policy restriction).
        let isRunnable: Bool

        init(
            id: String,
            repoID: String,
            displayName: String,
            runtime: ModelRuntime,
            requiredVisionBytes: UInt64,
            capabilityRankBytes: Int64,
            capabilityTier: Int? = nil,
            isInstalled: Bool = true,
            isBundledSmolVLM: Bool = false,
            isDefaultFastVLM: Bool = false,
            isRunnable: Bool = true
        ) {
            self.id = id
            self.repoID = repoID
            self.displayName = displayName
            self.runtime = runtime
            self.requiredVisionBytes = requiredVisionBytes
            self.capabilityRankBytes = capabilityRankBytes
            self.capabilityTier = capabilityTier ?? AssistantVisionPolicy.inferredCapabilityTier(
                displayName: displayName,
                repoID: repoID,
                rankBytes: capabilityRankBytes
            )
            self.isInstalled = isInstalled
            self.isBundledSmolVLM = isBundledSmolVLM
            self.isDefaultFastVLM = isDefaultFastVLM
            self.isRunnable = isRunnable
        }

        func matches(_ identifier: String) -> Bool {
            guard !identifier.isEmpty else { return false }
            return id.caseInsensitiveCompare(identifier) == .orderedSame
                || repoID.caseInsensitiveCompare(identifier) == .orderedSame
        }

        /// True when the candidate's vision envelope fits within `budgetBytes`.
        /// A zero `budgetBytes` (unavailable ceiling) is treated as unconstrained
        /// so runtime preflight remains authoritative.
        func fits(budgetBytes: UInt64) -> Bool {
            guard budgetBytes > 0, requiredVisionBytes > 0 else { return true }
            return requiredVisionBytes <= budgetBytes
        }
    }

    enum GroundingReason: String, Equatable, Sendable {
        case activeVisionModel = "active-vision-model"
        case explicitLensSelection = "explicit-lens-selection"
        case bestInstalledVision = "best-installed-vision"
        case smolVLMFallback = "smolvlm-fallback"
        case fastVLMFallback = "fastvlm-fallback"
    }

    struct PlannedCandidate: Equatable, Sendable {
        let candidate: VisionCandidate
        let reason: GroundingReason
    }

    // MARK: - Chat grounding candidate ordering

    /// Computes the ordered list of on-device vision models to try when Chat
    /// needs to analyze an image (either because the active model is text-only
    /// or because a vision-capable active model could not keep its vision
    /// encoder resident alongside the chat runtime).
    ///
    /// Priority:
    /// 1. The active chat model itself (when it has vision capability, is
    ///    installed/runnable, and fits the device's standalone vision ceiling).
    /// 2. The user's explicitly picked Lens model (when installed/runnable and
    ///    it fits). An auto-defaulted SmolVLM2 (`hasExplicitLensSelection == false`)
    ///    never jumps ahead of stronger installed vision models.
    /// 3. Other installed, runnable, non-SmolVLM/non-FastVLM vision models that
    ///    fit the device ceiling, ordered strongest/largest-fitting first.
    /// 4. SmolVLM2 as a compact safety-net fallback (when installed).
    /// 5. Built-in FastVLM as the final fallback (when enabled and installed).
    static func groundingPlan(
        activeModel: VisionCandidate?,
        configuredLensSelectionID: String,
        hasExplicitLensSelection: Bool,
        installedVisionModels: [VisionCandidate],
        deviceVisionCeilingBytes: UInt64,
        allowFastVLMFallback: Bool
    ) -> [PlannedCandidate] {
        var plan: [PlannedCandidate] = []
        var seenRepos = Set<String>()

        func appendIfNew(_ candidate: VisionCandidate, reason: GroundingReason) {
            let key = canonicalKey(for: candidate)
            guard !key.isEmpty, !seenRepos.contains(key) else { return }
            seenRepos.insert(key)
            plan.append(PlannedCandidate(candidate: candidate, reason: reason))
        }

        let runnableInstalled = installedVisionModels.filter { $0.isInstalled && $0.isRunnable }

        // 1. Active vision-capable chat model itself.
        if let active = activeModel,
           active.isInstalled,
           active.isRunnable,
           !active.isDefaultFastVLM,
           active.fits(budgetBytes: deviceVisionCeilingBytes) {
            appendIfNew(active, reason: .activeVisionModel)
        }

        // 2. User-selected Lens model.
        // Honor an explicit choice (including SmolVLM2 if the user deliberately
        // chose it in the Lens picker). When the user has NEVER picked a Lens
        // model, ignore an auto-defaulted SmolVLM2 or FastVLM here so stronger
        // downloaded vision models take priority and SmolVLM2 stays a fallback.
        if !configuredLensSelectionID.isEmpty,
           let selected = runnableInstalled.first(where: { $0.matches(configuredLensSelectionID) }),
           selected.fits(budgetBytes: deviceVisionCeilingBytes) {
            let isAutoDefault = !hasExplicitLensSelection
                && (selected.isBundledSmolVLM || selected.isDefaultFastVLM)
            if !isAutoDefault && (!selected.isDefaultFastVLM || allowFastVLMFallback) {
                appendIfNew(selected, reason: .explicitLensSelection)
            }
        }

        // 3. Strongest installed, fitting, non-SmolVLM / non-FastVLM vision models.
        let strongerFitting = runnableInstalled
            .filter {
                !$0.isBundledSmolVLM
                    && !$0.isDefaultFastVLM
                    && $0.fits(budgetBytes: deviceVisionCeilingBytes)
            }
            .sorted(by: AssistantVisionPolicy.strongestFirst)
        for model in strongerFitting {
            appendIfNew(model, reason: .bestInstalledVision)
        }

        // 4. SmolVLM2 safety-net fallback.
        for smol in runnableInstalled where smol.isBundledSmolVLM && smol.fits(budgetBytes: deviceVisionCeilingBytes) {
            appendIfNew(smol, reason: .smolVLMFallback)
        }

        // 5. Built-in FastVLM last resort (non-public builds when enabled).
        if allowFastVLMFallback {
            for fast in runnableInstalled where fast.isDefaultFastVLM {
                appendIfNew(fast, reason: .fastVLMFallback)
            }
        }

        return plan
    }

    // MARK: - Lens fallback & auto-default resolution

    /// Picks the strongest installed vision model that fits `availableBytes`
    /// when the requested Lens model cannot safely load in live memory.
    /// Avoids dropping directly to SmolVLM2 when a stronger fitting vision
    /// model (e.g. Qwen3-VL 2B/4B, Qwen3.5 4B, MiniCPM-V 4.7 1B, Gemma 3 4B)
    /// is already installed on disk.
    static func safeLensFallback(
        excludingRepoID: String,
        availableBytes: UInt64,
        installedVisionModels: [VisionCandidate],
        allowFastVLMFallback: Bool
    ) -> VisionCandidate? {
        let runnable = installedVisionModels.filter {
            $0.isInstalled && $0.isRunnable && !$0.matches(excludingRepoID)
        }

        // 1. Strongest non-SmolVLM / non-FastVLM model that fits live memory.
        let strongerFitting = runnable
            .filter {
                !$0.isBundledSmolVLM
                    && !$0.isDefaultFastVLM
                    && $0.fits(budgetBytes: availableBytes)
            }
            .sorted(by: AssistantVisionPolicy.strongestFirst)
        if let best = strongerFitting.first {
            return best
        }

        // 2. SmolVLM2 if installed and fitting.
        if let smol = runnable.first(where: { $0.isBundledSmolVLM && $0.fits(budgetBytes: availableBytes) }) {
            return smol
        }

        // 3. Built-in FastVLM last resort.
        if allowFastVLMFallback, let fast = runnable.first(where: { $0.isDefaultFastVLM }) {
            return fast
        }
        return nil
    }

    /// When the user has never explicitly chosen a Lens vision model and the
    /// auto-default selection (for example SmolVLM2, which is now downloaded
    /// on demand rather than bundled) is NOT installed on disk, resolve to the
    /// strongest installed fitting vision model so Lens works immediately with
    /// whatever vision-capable model the user already downloaded.
    static func resolvedLensSelection(
        storedSelectionID: String,
        hasExplicitSelection: Bool,
        installedVisionModels: [VisionCandidate],
        availableBytes: UInt64,
        allowFastVLMFallback: Bool
    ) -> VisionCandidate? {
        guard !hasExplicitSelection else { return nil }
        let storedIsInstalled = installedVisionModels.contains {
            $0.isInstalled && $0.isRunnable && $0.matches(storedSelectionID)
        }
        guard !storedIsInstalled else { return nil }
        return safeLensFallback(
            excludingRepoID: storedSelectionID,
            availableBytes: availableBytes,
            installedVisionModels: installedVisionModels,
            allowFastVLMFallback: allowFastVLMFallback
        )
    }

    /// True when offering a visual-model download alert is helpful (rather than
    /// misleadingly suggesting SmolVLM2 when the active chat model itself
    /// already has vision installed and simply failed transiently).
    static func shouldOfferVisualModelDownload(
        activeModelSupportsVision: Bool,
        activeModelVisionFitsDevice: Bool,
        hasAnyInstalledFittingVisionModel: Bool
    ) -> Bool {
        if hasAnyInstalledFittingVisionModel { return false }
        if activeModelSupportsVision && activeModelVisionFitsDevice { return false }
        return true
    }

    private static func canonicalKey(for candidate: VisionCandidate) -> String {
        let base = candidate.repoID.isEmpty ? candidate.id : candidate.repoID
        return base.lowercased()
    }
}

// MARK: - Live catalog & active-assistant candidate discovery

extension AssistantVisionPolicy {

    private struct CandidateCacheEntry {
        let signature: String
        let timestamp: TimeInterval
        let candidates: [VisionCandidate]
    }

    /// Short-lived candidate snapshot. Catalog install-state probes touch the
    /// filesystem per VLM; a brief cache keeps the image-send path off repeated
    /// directory walks while still picking up a finished download within
    /// seconds (the signature also invalidates immediately on install changes).
    @MainActor
    private static var installedCandidateCache: CandidateCacheEntry?

    /// Clears the short-lived candidate cache (called after install/removal or
    /// a settings change that can alter eligibility).
    @MainActor
    static func invalidateInstalledVisionCandidatesCache() {
        installedCandidateCache = nil
    }

    @MainActor
    private static func installedCandidateSignature(catalog: [DownloadableModel]) -> String {
        var parts: [String] = []
        parts.reserveCapacity(catalog.count + 4)
        for model in catalog where model.supportsCategory(.vlm) {
            parts.append("\(model.id)|\(model.sourceRepoID)|\(model.isReady ? 1 : 0)")
        }
        parts.append("fast=\(AppSettings.shared.fastVLMEnabled ? 1 : 0)")
        parts.append("smol=\(BundledVLMInstaller.isInstalled ? 1 : 0)")
        let records = InstalledModelRegistry.shared.records
        parts.append("registry=\(records.count)|\(records.map(\.repoID).joined(separator: ","))")
        return parts.joined(separator: ";")
    }

    /// Builds `VisionCandidate` snapshots from the live catalog and on-disk
    /// state so Chat grounding and Lens fallback share one authoritative view
    /// of installed, runnable vision models (including dual-role Assistant +
    /// Lens packages whose primary catalog category is `.assistant`, plus
    /// imported GGUF+mmproj / Hub-cached VLMs tracked by the installed registry).
    @MainActor
    static func installedVisionCandidates(
        catalog: [DownloadableModel]? = nil,
        forceRefresh: Bool = false
    ) -> [VisionCandidate] {
        let models = catalog ?? ModelDownloadCenter.shared.models
        let useCache = catalog == nil
        let now = Date().timeIntervalSinceReferenceDate
        let signature = useCache ? installedCandidateSignature(catalog: models) : ""
        if useCache, !forceRefresh, let cached = installedCandidateCache,
           cached.signature == signature, now - cached.timestamp < 2.0 {
            return cached.candidates
        }
        var candidates: [VisionCandidate] = []
        var seenRepos = Set<String>()

        for model in models where model.supportsCategory(.vlm) {
            let repoID = model.sourceRepoID.isEmpty ? model.id : model.sourceRepoID
            let isFastVLM = model.id == LocalModelRegistry.defaultVisionSelectionID
            let isSmolVLM = repoID.caseInsensitiveCompare(BundledVLMInstaller.bundledRepoID) == .orderedSame
            let backend = VisualModelInstallStatus.backend(for: model)
            let runtime: ModelRuntime = backend == .gguf ? .llamaCpp : .mlx
            let isInstalled = isFastVLM
                ? FastVLMService.installStatus().isFullyInstalled
                : (model.isReady && VisualModelInstallStatus.runStatus(for: model).isReady)
            guard isInstalled else { continue }

            let isRunnable = isCandidateRunnable(
                repoID: repoID,
                runtime: runtime,
                isFastVLM: isFastVLM,
                directory: model.downloader?.destination,
                platformCompatibility: model.platformCompatibility
            )
            let requiredBytes: UInt64
            let rankBytes: Int64
            if isFastVLM {
                let est = MemoryAdvisor.estimatedFootprint(for: FastVLMService.modelID)
                requiredBytes = UInt64(max(0, est))
                rankBytes = est
            } else if runtime == .llamaCpp {
                requiredBytes = LlamaCppVLMService.requiredVisionLoadBytes(repoID: repoID)
                rankBytes = max(
                    model.approxRAMBytes ?? 0,
                    Int64(clamping: LlamaCppVLMService.estimatedWeightBytes(repoID: repoID))
                )
            } else {
                requiredBytes = LensInferenceLoop.requiredVisionLoadBytes(repoID: repoID)
                rankBytes = max(
                    model.approxRAMBytes ?? 0,
                    Int64(clamping: LensInferenceLoop.estimatedWeightBytes(repoID: repoID))
                )
            }

            let candidate = VisionCandidate(
                id: model.id,
                repoID: repoID,
                displayName: model.displayName,
                runtime: runtime,
                requiredVisionBytes: requiredBytes,
                capabilityRankBytes: rankBytes,
                isInstalled: true,
                isBundledSmolVLM: isSmolVLM,
                isDefaultFastVLM: isFastVLM,
                isRunnable: isRunnable
            )
            let key = canonicalKey(for: candidate)
            if !seenRepos.contains(key) {
                seenRepos.insert(key)
                candidates.append(candidate)
            }
        }

        // Preserve bundled/on-disk SmolVLM2 even if catalog refresh hasn't run yet.
        let smolKey = BundledVLMInstaller.bundledRepoID.lowercased()
        if BundledVLMInstaller.isInstalled, !seenRepos.contains(smolKey) {
            seenRepos.insert(smolKey)
            candidates.append(VisionCandidate(
                id: BundledVLMInstaller.bundledRepoID,
                repoID: BundledVLMInstaller.bundledRepoID,
                displayName: "SmolVLM 2 500M (Q8 GGUF)",
                runtime: .llamaCpp,
                requiredVisionBytes: LlamaCppVLMService.requiredVisionLoadBytes(
                    repoID: BundledVLMInstaller.bundledRepoID
                ),
                capabilityRankBytes: 850_000_000,
                isInstalled: true,
                isBundledSmolVLM: true,
                isDefaultFastVLM: false,
                isRunnable: AppStoreModelPolicy.restriction(for: BundledVLMInstaller.bundledRepoID) == nil
            ))
        }

        // Imported GGUF+mmproj bundles and Hub-cached VLMs that the catalog
        // does not list are tracked by InstalledModelRegistry with a `.vision`
        // capability. Add them when the owning runtime service can resolve
        // their staged directory (grounding switches by repoID).
        for record in InstalledModelRegistry.shared.records {
            guard record.validationState.isActivatable,
                  record.capabilities.contains(.vision),
                  record.engine == .mlx || record.engine == .llamaCpp else { continue }
            let runtime: ModelRuntime = record.engine == .llamaCpp ? .llamaCpp : .mlx
            let repoID = record.repoID.isEmpty ? record.displayName : record.repoID
            let key = repoID.lowercased()
            guard !key.isEmpty, !seenRepos.contains(key) else { continue }
            let resolvedDirectory = runtime == .llamaCpp
                ? LlamaCppVLMService.stagedDirectory(for: repoID)
                : LensInferenceLoop.stagedDirectory(for: repoID)
            guard let directory = resolvedDirectory else { continue }
            let isRunnable = isCandidateRunnable(
                repoID: repoID,
                runtime: runtime,
                isFastVLM: false,
                directory: directory,
                platformCompatibility: nil
            )
            guard isRunnable else { continue }
            let requiredBytes: UInt64 = runtime == .llamaCpp
                ? LlamaCppVLMService.requiredVisionLoadBytes(repoID: repoID)
                : LensInferenceLoop.requiredVisionLoadBytes(repoID: repoID)
            let measuredBytes: Int64 = runtime == .llamaCpp
                ? Int64(clamping: LlamaCppVLMService.estimatedWeightBytes(repoID: repoID))
                : Int64(clamping: LensInferenceLoop.estimatedWeightBytes(repoID: repoID))
            let candidate = VisionCandidate(
                id: repoID,
                repoID: repoID,
                displayName: record.displayName,
                runtime: runtime,
                requiredVisionBytes: requiredBytes,
                capabilityRankBytes: max(record.downloadBytes, measuredBytes),
                isInstalled: true,
                isBundledSmolVLM: repoID.caseInsensitiveCompare(BundledVLMInstaller.bundledRepoID) == .orderedSame,
                isDefaultFastVLM: false,
                isRunnable: isRunnable
            )
            seenRepos.insert(key)
            candidates.append(candidate)
        }

        if useCache {
            installedCandidateCache = CandidateCacheEntry(
                signature: signature,
                timestamp: now,
                candidates: candidates
            )
        }
        return candidates
    }

    /// Resolves the active chat model into a `VisionCandidate` when it carries
    /// a locally runnable vision runtime (GGUF + mmproj pair or MLX vision
    /// pack), even if it loaded text-only or isn't registered in the catalog.
    @MainActor
    static func activeAssistantVisionCandidate(
        for assistant: CodingAssistantService
    ) -> VisionCandidate? {
        guard assistant.activeExecutionLocation == .localDownloaded else { return nil }
        let model = assistant.activeModel
        let repoID = model.repoID
        switch model.runtime {
        case .coreAI, .edge0MLX:
            return nil
        case .llamaCpp:
            guard let dir = LlamaCppVLMService.stagedDirectory(for: repoID) else { return nil }
            let isRunnable = isCandidateRunnable(
                repoID: repoID,
                runtime: .llamaCpp,
                isFastVLM: false,
                directory: dir,
                platformCompatibility: model.platformCompatibility
            )
            guard isRunnable else { return nil }
            return VisionCandidate(
                id: model.id,
                repoID: repoID,
                displayName: model.displayName,
                runtime: .llamaCpp,
                requiredVisionBytes: LlamaCppVLMService.requiredVisionLoadBytes(repoID: repoID),
                capabilityRankBytes: max(
                    model.approxRAMBytes,
                    Int64(clamping: LlamaCppVLMService.estimatedWeightBytes(repoID: repoID))
                ),
                isInstalled: true,
                isBundledSmolVLM: repoID.caseInsensitiveCompare(BundledVLMInstaller.bundledRepoID) == .orderedSame,
                isDefaultFastVLM: false,
                isRunnable: true
            )
        case .mlx:
            let dir = CodingAssistantService.preStagedDirectory(for: model)
                ?? LensInferenceLoop.stagedDirectory(for: repoID)
            guard let dir else { return nil }
            let hasVision = model.supportsVision
                || DualRoleModelPolicy.isTextAndVision(repoID: repoID, directory: dir)
                || LocalModelRegistry.category(in: dir) == .vlm
            guard hasVision else { return nil }
            let isRunnable = isCandidateRunnable(
                repoID: repoID,
                runtime: .mlx,
                isFastVLM: false,
                directory: dir,
                platformCompatibility: model.platformCompatibility
            )
            guard isRunnable else { return nil }
            return VisionCandidate(
                id: model.id,
                repoID: repoID,
                displayName: model.displayName,
                runtime: .mlx,
                requiredVisionBytes: LensInferenceLoop.requiredVisionLoadBytes(repoID: repoID),
                capabilityRankBytes: max(
                    model.approxRAMBytes,
                    Int64(clamping: LensInferenceLoop.estimatedWeightBytes(repoID: repoID))
                ),
                isInstalled: true,
                isBundledSmolVLM: false,
                isDefaultFastVLM: false,
                isRunnable: true
            )
        }
    }

    @MainActor
    private static func isCandidateRunnable(
        repoID: String,
        runtime: ModelRuntime,
        isFastVLM: Bool,
        directory: URL?,
        platformCompatibility: ModelPlatformCompatibility?
    ) -> Bool {
        guard AppStoreModelPolicy.restriction(for: repoID) == nil else { return false }
        guard platformCompatibility?.supportsCurrentPlatform ?? true else { return false }
        if isFastVLM {
            return !AppStoreModelPolicy.isPublicDistribution && AppSettings.shared.fastVLMEnabled
        }
        switch runtime {
        case .llamaCpp:
            let modelPath = directory.flatMap(LlamaCppVLMService.resolveLLMPath)
            let runtimeIdentity = MiniCPMV47Catalog.runtimeIdentity(
                repoID: repoID,
                modelPath: modelPath,
                hasStreamingReceipt: directory.map {
                    FileManager.default.fileExists(
                        atPath: $0.appendingPathComponent(MiniCPMV47Artifacts.receiptName).path
                    )
                } ?? false
            )
            if LFM3Catalog.unavailableReason(for: repoID) != nil
                || modelPath.flatMap({ LFM3Catalog.unavailableReason(for: $0) }) != nil
                || Qwen4Catalog.unavailableReason(for: repoID) != nil
                || modelPath.flatMap({ Qwen4Catalog.unavailableReason(for: $0) }) != nil
                || MiniCPM5Catalog.unavailableReason(for: repoID) != nil
                || modelPath.flatMap({ MiniCPM5Catalog.unavailableReason(for: $0) }) != nil
                || MiniCPMV47Catalog.unavailableReason(for: runtimeIdentity) != nil {
                return false
            }
            if MiniCPMV47Catalog.is35B(runtimeIdentity),
               MemoryAdvisor.deviceTotalRAM < MiniCPMV47Catalog.minimum35BPhysicalMemory {
                return false
            }
            return true
        case .mlx:
            let lower = repoID.lowercased()
            // MLX SmolVLM / Idefics3 crashes upstream in mlx-swift-examples.
            if lower.contains("smolvlm") || lower.contains("idefics3") {
                return false
            }
            if let directory,
               LocalModelRegistry.unsupportedVisionRuntimeReason(in: directory) != nil {
                return false
            }
            return true
        case .coreAI, .edge0MLX:
            return false
        }
    }
}
