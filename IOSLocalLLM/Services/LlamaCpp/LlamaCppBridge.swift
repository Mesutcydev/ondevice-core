import Foundation
import UIKit
import CoreImage
import os   // OSAllocatedUnfairLock

// MARK: - LlamaCppBridge
//
// Swift wrapper for llama.cpp + mtmd (multimodal) C APIs. Loads
// a GGUF LLM + mmproj pair and runs full image-prompt → tokens
// inference. The C calls below are bridged via
// IOSLocalLLM-Bridging-Header.h.
//
// Threading: this type isn't Sendable; the convention is that
// `LlamaCppVLMService` constructs and drives one instance from a
// background `Task.detached`. The cancellation flag is written from
// the MainActor and read from the inference thread, so it's guarded
// by an unfair lock.

/// Errors surfaced by the bridge.
enum LlamaCppError: Error, LocalizedError {
    case backendInitFailed
    case modelLoadFailed(String)
    case mmprojLoadFailed(String)
    case contextInitFailed
    case tokenizeFailed(Int32)
    case invalidToken(Int32)
    case decodeFailed(Int32)
    case bitmapInitFailed
    case visionUnsupported
    case promptTooLong(Int)
    case generationInProgress
    case noOutput
    case cancelled
    case samplerInitFailed
    case unsupportedModel(String)
    case visionMemoryUnavailable(Int64, Int64)

    var errorDescription: String? {
        switch self {
        case .backendInitFailed:           return "llama.cpp backend init failed"
        case .modelLoadFailed(let p):      return "Failed to load LLM at \(p)"
        case .mmprojLoadFailed(let p):     return "Failed to load mmproj at \(p)"
        case .contextInitFailed:           return "Failed to create llama context"
        case .samplerInitFailed:           return "Failed to create llama sampler"
        case .tokenizeFailed(let code):    return "mtmd_tokenize failed with code \(code)"
        case .invalidToken(let token):     return "Tokenizer produced invalid token id \(token)"
        case .decodeFailed(let code):      return "llama_decode failed with code \(code)"
        case .bitmapInitFailed:            return "Image RGB conversion failed (mtmd_bitmap_init)"
        case .visionUnsupported:           return "Loaded model does not support vision (mmproj mismatch?)"
        case .promptTooLong(let count):    return "Prompt is too long for the GGUF context (\(count) tokens)"
        case .generationInProgress:        return "A GGUF generation is already in progress"
        case .noOutput:                    return "Inference produced no output tokens"
        case .cancelled:                   return "Inference cancelled"
        case .unsupportedModel(let reason): return reason
        case .visionMemoryUnavailable(let needed, let available):
            return String(
                format: "Not enough memory for this model's vision encoder (needs ~%.0f MB, %.0f MB available).",
                Double(needed) / 1_048_576,
                Double(available) / 1_048_576
            )
        }
    }
}

extension LlamaCppError: Equatable {
    static func == (lhs: LlamaCppError, rhs: LlamaCppError) -> Bool {
        switch (lhs, rhs) {
        case (.backendInitFailed, .backendInitFailed),
             (.contextInitFailed, .contextInitFailed),
             (.bitmapInitFailed, .bitmapInitFailed),
             (.visionUnsupported, .visionUnsupported),
             (.generationInProgress, .generationInProgress),
             (.noOutput, .noOutput),
             (.cancelled, .cancelled),
             (.samplerInitFailed, .samplerInitFailed):
            return true
        case (.modelLoadFailed(let a), .modelLoadFailed(let b)):     return a == b
        case (.mmprojLoadFailed(let a), .mmprojLoadFailed(let b)):   return a == b
        case (.tokenizeFailed(let a), .tokenizeFailed(let b)):       return a == b
        case (.invalidToken(let a), .invalidToken(let b)):           return a == b
        case (.decodeFailed(let a), .decodeFailed(let b)):           return a == b
        case (.promptTooLong(let a), .promptTooLong(let b)):         return a == b
        case (.unsupportedModel(let a), .unsupportedModel(let b)): return a == b
        case (.visionMemoryUnavailable(let a1, let a2), .visionMemoryUnavailable(let b1, let b2)):
            return a1 == b1 && a2 == b2
        default: return false
        }
    }
}

/// One loaded VLM, ready for image + prompt → token streaming.
final class LlamaCppVLM: @unchecked Sendable {

    // MARK: - C handles

    private var model: OpaquePointer?      // llama_model *
    private var ctx: OpaquePointer?        // llama_context *
    private var mtmdCtx: OpaquePointer?    // mtmd_context *
    private var miniCPMText: MiniCPMV47StreamingVLM?
    /// Set only for LFM3-1.7B on an A19 or newer; then `model` holds just the tokenizer and `ctx` is nil.
    private var liquid: LiquidTextEngine?
    var usesMiniCPMStreamingText: Bool { miniCPMText != nil }
    var miniCPMStreamingCacheSlots: UInt32 { miniCPMText?.cacheSlots ?? 16 }
    // Swift bridges `llama_sampler` as a named C struct, so the
    // pointer type Swift expects is `UnsafeMutablePointer<llama_sampler>`,
    // not `OpaquePointer`. Same applies to llama_batch (handled
    // inline in describe).
    private var sampler: UnsafeMutablePointer<llama_sampler>?
    private let configuredThreads: Int32
    private let configuredThreadsBatch: Int32
    private let configuredContextSize: UInt32
    private let configuredPrefillBatchSize: Int
    private let usesMiniCPMInstructTemplate: Bool
    private let usesLFM3VisionTemplate: Bool
    private let usesQwen4VisionTemplate: Bool
    private let usesSmolVLMTemplate: Bool
    /// Companion `mmproj` projector loaded on demand for multimodal chat turns
    /// on a text-loaded GGUF model, keeping pure-text chat overhead at zero.
    private let onDemandMmprojPathState = OSAllocatedUnfairLock<String?>(initialState: nil)

    /// One cached on-demand projector, reused across consecutive image turns
    /// while live headroom still covers the app reserve plus its own footprint.
    private struct CachedOnDemandProjector {
        let path: String
        let ctx: OpaquePointer
    }
    private let onDemandProjectorCache = OSAllocatedUnfairLock<CachedOnDemandProjector?>(initialState: nil)
    /// Chunk layout of the last successfully evaluated on-demand multimodal
    /// prompt, whose prefix may still live in the KV cache for reuse on the
    /// next image-bearing turn.
    private let multimodalSequence = OSAllocatedUnfairLock<MultimodalSequenceState?>(initialState: nil)
    /// Hybrid recurrent architectures (e.g. Qwen4's 30 Gated DeltaNet + 10 QSA
    /// layers) refuse partial `llama_memory_seq_rm` rollbacks. Keeping up to two
    /// bounded sequence-state checkpoints (system prefix + last turn boundary)
    /// restores multi-turn and new-chat prefix caching without full re-prefill.
    private let usesStateCheckpoints: Bool
    /// LFM3-Omni can also answer in speech; text answers must not switch to it.
    private let isOmni: Bool
    /// MTP speculative-decoding support: true when the target model was
    /// loaded with the built-in NextN head (`load_mtp`) or a standalone
    /// MTP sidecar exists next to the GGUF.
    private let speculativeBuiltinMTP: Bool
    private let speculativeSidecarPath: String?
    /// Active DFlash2 companion drafter (LFM3 1.7B / LFM3 VL 2B on Metal).
    private var dflash2Spec: OpaquePointer?
    private var dflash2DraftMax: Int = 0
    private let dflash2EnabledState = OSAllocatedUnfairLock(initialState: false)
    var usesDFlash2: Bool { liquid != nil || dflash2EnabledState.withLock { $0 } }
    /// Small per-step scratch buffer for the verify batch (n_draft + 1).
    private let textGenerationActive = OSAllocatedUnfairLock(initialState: false)
    private enum CheckpointSlot: String {
        case baseSystem = "system-base"
        case system = "system"
        case turn = "turn"
    }
    private struct StateCheckpoint {
        let tokens: [llama_token]
        let data: [UInt8]
        let slot: CheckpointSlot
    }
    private struct TokenCacheState {
        var sequence: [llama_token] = []
        var usableForContinue = false
        var checkpoints: [StateCheckpoint] = []
    }
    private let tokenCache = OSAllocatedUnfairLock(initialState: TokenCacheState())

    /// The window this instance decodes in; larger than the requested size
    /// when `ContextGrowth` found room for more.
    var contextSize: Int { Int(configuredContextSize) }

    /// True when this resident GGUF chat model has a verified companion vision
    /// projector ready to encode attached images on demand.
    var supportsOnDemandVision: Bool {
        miniCPMText == nil
            && model != nil
            && ctx != nil
            && onDemandMmprojPathState.withLock { $0 != nil }
    }

    /// Live admission check for the on-demand projector: the attached `mmproj`
    /// must still fit the current headroom right now, not only at load time.
    var canRunOnDemandVisionNow: Bool {
        guard let path = onDemandMmprojPathState.withLock({ $0 }) else { return false }
        let bytes = Int64(
            (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        )
        return AssistantVisionPolicy.canLoadGGUFProjectorOnDemand(
            projectorBytes: bytes,
            availableBytes: MemoryAdvisor.availableMemoryForModel,
            contextSize: Int(configuredContextSize)
        )
    }

    func attachOnDemandVisionProjector(_ path: String?) {
        let previousPath = onDemandMmprojPathState.withLock { state -> String? in
            let previous = state
            state = path
            return previous
        }
        if previousPath != path {
            multimodalSequence.withLock { $0 = nil }
        }
        // Detaching or re-pointing the projector frees a cached one, unless a
        // generation currently owns the native gate (it frees on exit).
        let busy = textGenerationActive.withLock { $0 }
        guard !busy else { return }
        let mismatched = onDemandProjectorCache.withLock { state -> OpaquePointer? in
            guard let current = state else { return nil }
            if let path, current.path == path { return nil }
            state = nil
            return current.ctx
        }
        if let mismatched { mtmd_free(mismatched) }
    }

    /// Frees the cached on-demand projector if present. Callers must hold the
    /// `textGenerationActive` gate (or be in `deinit`).
    private func freeCachedOnDemandProjector() {
        let removed = onDemandProjectorCache.withLock { state -> OpaquePointer? in
            let ctx = state?.ctx
            state = nil
            return ctx
        }
        if let removed { mtmd_free(removed) }
    }

    /// Keeps a cached projector through the decode phase only when live
    /// headroom covers the app reserve plus the projector's own footprint;
    /// otherwise frees it so decode and subsequent turns get the RAM back.
    private func trimCachedOnDemandProjector(projectorBytes: Int64) {
        let required = MemoryAdvisor.loadHeadroomReserve + max(0, projectorBytes)
        if MemoryAdvisor.availableMemoryForModel < required {
            freeCachedOnDemandProjector()
        }
    }

    /// False once the window is full: the caller then re-prefills the newest
    /// part of the reply instead of resuming a KV with no room left.
    var hasContinuableCache: Bool {
        guard ctx != nil || liquid != nil, mtmdCtx == nil else { return false }
        let limit = contextSize
        return tokenCache.withLock {
            $0.usableForContinue && !$0.sequence.isEmpty && $0.sequence.count + 1 < limit
        }
    }

    func invalidateTokenCache() {
        tokenCache.withLock {
            $0.sequence = []
            $0.usableForContinue = false
        }
        // Any KV invalidation also invalidates a reusable multimodal chunk
        // layout (the cached prefix is only valid while its KV positions live).
        multimodalSequence.withLock { $0 = nil }
    }

    /// Stop, or a tool call: "Continue" must not resume this reply (the user may
    /// have switched chats), but its tokens stay resident for the next prompt.
    func endContinuation() {
        tokenCache.withLock { $0.usableForContinue = false }
    }

    /// Drops serialized sequence-state checkpoints (called on memory warnings)
    /// while leaving the active model resident. Also frees an idle DFlash2
    /// drafter so subsequent turns fall back safely to plain decode.
    func dropDiscardableCheckpoints() {
        tokenCache.withLock {
            $0.checkpoints.removeAll(keepingCapacity: false)
        }
        // Free inside the gate's lock: a reply starting now waits for it instead
        // of using a freed drafter or failing as busy.
        textGenerationActive.withLock { active in
            if !active { releaseDFlash2() }
        }
    }

    private func releaseDFlash2() {
        if let spec = dflash2Spec {
            tokai_spec_free(spec)
            dflash2Spec = nil
        }
        dflash2DraftMax = 0
        dflash2EnabledState.withLock { $0 = false }
    }

    // MARK: - Cancellation

    private let cancelFlag = OSAllocatedUnfairLock(initialState: false)
    private let prewarmCancelFlag = OSAllocatedUnfairLock(initialState: false)

    /// Request the in-flight `describe` call to exit at the next
    /// token boundary. Safe from any thread.
    func cancelCurrent() { cancelFlag.withLock { $0 = true }; miniCPMText?.cancelCurrent() }

    /// Request an idle system-prompt prewarm to exit cleanly before a real turn.
    func cancelPrewarm() { prewarmCancelFlag.withLock { $0 = true } }

    /// Clears an earlier prewarm cancel before scheduling a new prewarm.
    /// `prewarmPrefix` itself must not clear it: a task that starts late would
    /// otherwise undo a cancel that a real generation has just sent.
    func armPrewarm() { prewarmCancelFlag.withLock { $0 = false } }

    // MARK: - Backend init (one-shot per process)

    private static var backendInitDone = false
    private static let backendInitLock = NSLock()
    private struct NativeErrorCapture {
        var active = false
        var messages: [String] = []
        /// When set, only error lines starting with this prefix are captured
        /// (for example `ggml_metal_` for the residency probe, so unrelated
        /// error-level chatter cannot masquerade as a Metal failure).
        var prefixFilter: String?
    }
    private static let nativeLoadErrorCapture = OSAllocatedUnfairLock(initialState: NativeErrorCapture())

    /// Latest `llama_moe_cache` INFO lines (direct-I/O state, expert cache
    /// hits/misses/hit rate). These lines contain only memory sizes and
    /// counters — never prompts or output — and are matched by exact prefix
    /// so nothing else can enter the buffer. Powers the MoE diagnostics
    /// breadcrumbs and the runtime sheet without leaking user content.
    private struct MoECacheLogCapture {
        var lines: [String] = []
    }
    private static let moeCacheLogCapture = OSAllocatedUnfairLock(initialState: MoECacheLogCapture())

    /// Snapshot of the latest MoE cache log lines (newest last), max 6 kept.
    static var latestMoECacheLines: [String] {
        moeCacheLogCapture.withLock { $0.lines }
    }

    /// Atomically returns and clears buffered MoE cache telemetry lines so load
    /// and teardown breadcrumbs never replay stale or duplicate entries.
    static func drainMoECacheLines() -> [String] {
        moeCacheLogCapture.withLock { state in
            let out = state.lines
            state.lines.removeAll(keepingCapacity: true)
            return out
        }
    }

    /// Strict filter for `llama-moe-cache.cpp` telemetry:
    /// - `llama_moe_cache:` (teardown hit-rate and direct-I/O totals)
    /// - `moe_cache_reader:` (direct-I/O reader init / fallback)
    /// - `impl:` lines emitted by `llama_moe_cache::impl::impl` reporting cache
    ///   size, host expert size, or direct-I/O state.
    /// Contains only memory sizes and counters — never prompts or model output.
    static func isMoECacheTelemetryLine(_ line: String) -> Bool {
        if line.hasPrefix("llama_moe_cache:") || line.hasPrefix("moe_cache_reader:") {
            return true
        }
        if line.hasPrefix("impl:") {
            return line.contains("MoE cache") || line.contains("mmap'd host experts")
        }
        return false
    }

    private static func recordMoECacheLogLine(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        moeCacheLogCapture.withLock { state in
            state.lines.append(String(trimmed.prefix(300)))
            if state.lines.count > 6 {
                state.lines.removeFirst(state.lines.count - 6)
            }
        }
    }

    private static func beginLoadErrorCapture(resetMoETelemetry: Bool = true, metalOnly: Bool = false) {
        nativeLoadErrorCapture.withLock {
            $0.active = true
            $0.messages.removeAll(keepingCapacity: true)
            $0.prefixFilter = metalOnly ? "ggml_metal_" : nil
        }
        if resetMoETelemetry {
            // A new model/context load starts a new MoE telemetry window: never
            // replay the previous load's cache lines into this load's breadcrumbs.
            moeCacheLogCapture.withLock { $0.lines.removeAll() }
        }
    }

    private static func endLoadErrorCapture() -> String? {
        let captured = nativeLoadErrorCapture.withLock { state -> [String] in
            state.active = false
            state.prefixFilter = nil
            let out = state.messages
            state.messages.removeAll(keepingCapacity: false)
            return out
        }
        let joined = captured
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " | ")
        return joined.isEmpty ? nil : String(joined.prefix(400))
    }

    /// Starts llama.cpp's backends before the first GGUF load needs them.
    /// Registering the Metal backend compiles the shader libraries embedded in
    /// the framework, which otherwise lands inside "Preparing". Safe to call
    /// more than once; a load that arrives mid-way waits on `backendInitLock`.
    static func warmUpBackend() { ensureBackendInit(reason: "warmup") }

    private static func ensureBackendInit(reason: String = "load") {
        backendInitLock.lock(); defer { backendInitLock.unlock() }
        if !backendInitDone {
            let start = DispatchTime.now().uptimeNanoseconds
            // Native mtmd debug output can contain the full image prompt.
            // Keep mtmd silent and only capture GGML_LOG_LEVEL_ERROR lines
            // during model/context load (never during prompt tokenization or
            // generation) so diagnostics show exact load failures without
            // ever recording user content.
            llama_log_set({ level, text, _ in
                guard let text else { return }
                // Fast C-prefix check before bridging to Swift String so normal
                // llama.cpp chatter never allocates in the log callback.
                let isMoECandidate = strncmp(text, "llama_moe_cache:", 16) == 0
                    || strncmp(text, "moe_cache_reader:", 17) == 0
                    || strncmp(text, "impl:", 5) == 0
                let isError = level == GGML_LOG_LEVEL_ERROR
                guard isMoECandidate || isError else { return }
                let line = String(cString: text)
                if isMoECandidate && LlamaCppVLM.isMoECacheTelemetryLine(line) {
                    LlamaCppVLM.recordMoECacheLogLine(line)
                }
                guard isError else { return }
                LlamaCppVLM.nativeLoadErrorCapture.withLock { state in
                    guard state.active, state.messages.count < 8 else { return }
                    if let filter = state.prefixFilter, !line.hasPrefix(filter) { return }
                    state.messages.append(line)
                }
            }, nil)
            mtmd_log_set({ _, _, _ in }, nil)
            llama_backend_init()
            backendInitDone = true
            Diagnostics.shared.breadcrumb(
                "GGUF backend init · ms=\((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) · reason=\(reason)",
                category: "assistant"
            )
        }
    }

    // MARK: - Init / deinit

    /// False when the model runs on CPU, including after a Metal fallback.
    let usesGPU: Bool
    /// True when attention/dense layers run on Metal while routed MoE experts
    /// stay file-backed on CPU via `tensor_buft_overrides`.
    let usesHybridMoEOffload: Bool
    /// Actual GPU MoE LRU expert cache size configured on the active context.
    let configuredMoECacheBytes: Int
    /// Routed MoE expert tensor bytes detected across model shards (0 if unknown).
    let configuredMoEExpertBytes: Int64
    /// True when Q8_0 or Q4_0 KV cache + Flash Attention is active on the context.
    let usesQuantizedKV: Bool
    /// True when Q4_0 KV cache is active on the context (vs Q8_0 or F16).
    let usesQ4KV: Bool

    /// Updates selection-only MoE cache-biased routing live between generations.
    func setMoERoutingBias(_ bias: Float) {
        #if QWEN4_RUNTIME
        guard let c = ctx, usesHybridMoEOffload, configuredMoECacheBytes > 0 else { return }
        let clamped: Float = bias.isFinite ? max(0, min(bias, 1.0)) : 0
        llama_set_moe_cache_routing_bias(c, clamped)
        #else
        _ = bias
        #endif
    }

    /// Lets a load widen its window past `contextSize`, up to `ceiling`,
    /// while the extra KV cache fits `kvBudgetBytes`.
    struct ContextGrowth: Sendable {
        let ceiling: UInt32
        let kvBudgetBytes: Int64
    }

    /// Exact byte size of `per_layer_token_embd.weight` across all shards of a
    /// GGUF model (read from GGUF headers only with `no_alloc: true`), or 0 if
    /// absent. On llama.cpp b13032+, this tensor is lazy-streamed from SSD and
    /// never pinned into RAM or Metal VRAM.
    static func lazyTensorBytes(forShards paths: [String]) -> Int64 {
        var total: Int64 = 0
        for path in paths {
            guard let gguf = gguf_init_from_file(path, gguf_init_params(no_alloc: true, ctx: nil)) else {
                continue
            }
            defer { gguf_free(gguf) }
            let tid = gguf_find_tensor(gguf, "per_layer_token_embd.weight")
            if tid >= 0 {
                total += Int64(gguf_get_tensor_size(gguf, tid))
            }
        }
        return total
    }

    /// KV bytes per context token from the GGUF's own header; 0 if a key is
    /// missing or oddly typed, which keeps the requested window. Read with
    /// ggml's reader because `llama_model_meta_val_str` drops arrays, and
    /// LFM's KV heads are one value per layer (zero for convolution blocks).
    private static func kvBytesPerToken(path: String) -> Int64 {
        guard let gguf = gguf_init_from_file(path, gguf_init_params(no_alloc: true, ctx: nil)) else {
            return 0
        }
        defer { gguf_free(gguf) }
        let archID = gguf_find_key(gguf, "general.architecture")
        guard archID >= 0, gguf_get_kv_type(gguf, archID) == GGUF_TYPE_STRING,
              let arch = gguf_get_val_str(gguf, archID).map({ String(cString: $0) })
        else { return 0 }
        // A scalar, or one value per layer.
        func numbers(_ suffix: String) -> [Int] {
            let id = gguf_find_key(gguf, "\(arch).\(suffix)")
            guard id >= 0 else { return [] }
            let type = gguf_get_kv_type(gguf, id)
            switch type {
            case GGUF_TYPE_UINT32:
                return [Int(gguf_get_val_u32(gguf, id))]
            case GGUF_TYPE_INT32:
                let v = gguf_get_val_i32(gguf, id)
                return v >= 0 ? [Int(v)] : []
            case GGUF_TYPE_UINT64:
                let v = gguf_get_val_u64(gguf, id)
                return v <= UInt64(Int.max) ? [Int(v)] : []
            case GGUF_TYPE_ARRAY:
                guard let data = gguf_get_arr_data(gguf, id) else { return [] }
                let count = gguf_get_arr_n(gguf, id)
                let arrType = gguf_get_arr_type(gguf, id)
                if arrType == GGUF_TYPE_UINT32 {
                    return UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt32.self), count: count)
                        .map { Int($0) }
                } else if arrType == GGUF_TYPE_INT32 {
                    let values = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Int32.self), count: count)
                    guard values.allSatisfy({ $0 >= 0 }) else { return [] }
                    return values.map { Int($0) }
                }
                return []
            default:
                return []
            }
        }
        guard let layers = numbers("block_count").first, layers > 0,
              let heads = numbers("attention.head_count").max(), heads > 0,
              let embedding = numbers("embedding_length").first
        else { return 0 }
        var kvHeads = numbers("attention.head_count_kv")
        if kvHeads.isEmpty { kvHeads = [heads] }
        if kvHeads.count == 1 { kvHeads = Array(repeating: kvHeads[0], count: layers) }
        // Hybrid recurrent architectures (such as qwen4exp with 30 Gated
        // DeltaNet + 10 Qwen Sparse Attention layers) declare a scalar
        // `attention.head_count_kv` alongside a boolean `attention.recurrent_layers`
        // array. Recurrent layers do not allocate attention KV cache.
        let recurrentID = gguf_find_key(gguf, "\(arch).attention.recurrent_layers")
        if recurrentID >= 0,
           gguf_get_kv_type(gguf, recurrentID) == GGUF_TYPE_ARRAY,
           gguf_get_arr_type(gguf, recurrentID) == GGUF_TYPE_BOOL,
           let raw = gguf_get_arr_data(gguf, recurrentID) {
            let count = min(kvHeads.count, Int(gguf_get_arr_n(gguf, recurrentID)))
            let flags = UnsafeBufferPointer(start: raw.assumingMemoryBound(to: Bool.self), count: count)
            for i in 0..<count where flags[i] {
                kvHeads[i] = 0
            }
        }
        let headLength = embedding / heads
        return GGUFGenerationProfile.kvBytesPerToken(
            kvHeadsPerLayer: kvHeads,
            keyLength: numbers("attention.key_length").first ?? headLength,
            valueLength: numbers("attention.value_length").first ?? headLength)
    }

    private static func loadModel(
        llmPath: String,
        gpuLayers: Int32,
        moeExpertsOnCPU: Bool = false,
        loadMTP: Bool = false
    ) throws -> OpaquePointer {
        var modelParams = llama_model_default_params()
        modelParams.load_mode = LLAMA_LOAD_MODE_MMAP
        // Load the built-in MTP/NextN head for speculative decoding on
        // full-Metal loads (hybrid CPU-offloaded MoE runs stay MTP-free:
        // each verify pass multiplies flash expert sweeps).
        modelParams.load_mtp = loadMTP && !moeExpertsOnCPU
        // Keep CPU tensors zero-copy mmap-backed on iOS: extra CPU repack
        // buffer types otherwise heap-allocate and repack Q4_K/Q4_0/IQ4_XS
        // tensors into dirty RAM (critical for hybrid MoE models like Qwen4).
        modelParams.use_extra_bufts = false
        modelParams.no_host = moeExpertsOnCPU || gpuLayers == 0
        #if QWEN4_RUNTIME
        // Stream architecture-marked lazy tensors (Qwen4's per-layer n-gram
        // embedding table) directly from SSD via mmap instead of pinning them.
        modelParams.lazy_mode = LLAMA_LAZY_MODE_ON
        #endif
        modelParams.n_gpu_layers = gpuLayers
        let cpuOnly = gpuLayers == 0
        beginLoadErrorCapture()
        let loaded: OpaquePointer?
        if cpuOnly {
            // Newer llama.cpp still initializes available GPUs even with zero
            // offloaded layers unless an empty device list is passed.
            var devices: [ggml_backend_dev_t?] = [nil]
            loaded = devices.withUnsafeMutableBufferPointer { list in
                modelParams.devices = list.baseAddress
                return llama_model_load_from_file(llmPath, modelParams)
            }
        } else if gpuLayers > 0 && moeExpertsOnCPU {
            // Keep routed MoE experts file-backed on CPU while attention,
            // Gated DeltaNet, shared experts, and embeddings run on Metal.
            // b13032 maps each context's mmap ranges separately so CPU-bound
            // experts stay out of Metal's working-set budget.
            let expertPattern = #"\.ffn_.*_exps\."#
            let cpuBuft = ggml_backend_cpu_buffer_type()
            loaded = expertPattern.withCString { cPattern in
                let overrides: [llama_model_tensor_buft_override] = [
                    llama_model_tensor_buft_override(pattern: cPattern, buft: cpuBuft),
                    llama_model_tensor_buft_override(pattern: nil, buft: nil),
                ]
                return overrides.withUnsafeBufferPointer { buf in
                    modelParams.tensor_buft_overrides = buf.baseAddress
                    return llama_model_load_from_file(llmPath, modelParams)
                }
            }
        } else {
            loaded = llama_model_load_from_file(llmPath, modelParams)
        }
        let nativeLoadError = endLoadErrorCapture()
        guard let m = loaded else {
            if let nativeLoadError {
                Diagnostics.shared.error(
                    "llama_model_load_from_file failed · gpuLayers=\(gpuLayers) · hybridMoE=\(moeExpertsOnCPU) · \(nativeLoadError)",
                    category: "assistant"
                )
                throw LlamaCppError.modelLoadFailed("\(llmPath) (\(nativeLoadError))")
            }
            throw LlamaCppError.modelLoadFailed(llmPath)
        }
        if let arch = metaString(m, "general.architecture"),
           GGUFFileClassifier.isNonStandaloneArchitecture(arch) {
            llama_model_free(m)
            let name = URL(fileURLWithPath: llmPath).lastPathComponent
            throw LlamaCppError.unsupportedModel(
                "\(name) (\(arch) companion draft or projector, not a standalone LLM)"
            )
        }
        if let type = metaString(m, "general.type"),
           GGUFFileClassifier.isNonStandaloneType(type) {
            llama_model_free(m)
            let name = URL(fileURLWithPath: llmPath).lastPathComponent
            throw LlamaCppError.unsupportedModel(
                "\(name) (\(type) companion file, not a standalone LLM)"
            )
        }
        return m
    }

    private static func createContext(
        model m: OpaquePointer,
        kvBytesPerToken: Int64,
        nThreads: Int32,
        nThreadsBatch: Int32,
        contextSize: UInt32,
        contextBatchSize: UInt32,
        gpuLayers: Int32,
        moeExpertsOnCPU: Bool = false,
        moeCacheBytes: Int = 0,
        quantizedKV: Bool = false,
        useQ4KV: Bool = false,
        moeRoutingBias: Float = 0,
        nRsSeq: UInt32 = 0,
        nSeqMax: UInt32 = 1,
        kvUnified: Bool = false,
        enableFlashAttn: Bool = false,
        growth: ContextGrowth? = nil
    ) throws -> (OpaquePointer, UInt32, Bool) {
        let cpuOnly = gpuLayers == 0
        let contextSize = growth.map {
            UInt32(GGUFGenerationProfile.adaptiveContextTokens(
                baseline: Int(contextSize),
                trained: Int(llama_model_n_ctx_train(m)),
                kvBytesPerToken: kvBytesPerToken,
                kvBudgetBytes: $0.kvBudgetBytes,
                ceiling: Int($0.ceiling)))
        } ?? contextSize
        // n_batch is the max tokens per llama_decode call; image embeddings
        // and hybrid MoE prefill benefit from larger batches than the legacy
        // 128-token slice, avoiding redundant routed-expert sweeps per prompt.
        let resolvedBatch = max(512, contextBatchSize)
        #if QWEN4_RUNTIME
        // Lookahead expert prefetch ran Metal out of memory on a 12 GB iPhone
        // (xoxo7, Pack of Pups); keep it off unless explicitly enabled.
        setenv("LLAMA_MOE_CACHE_LOOKAHEAD", "0", 0)
        #endif
        var ctxParams = llama_context_default_params()
        ctxParams.n_ctx = contextSize
        ctxParams.n_batch = resolvedBatch
        ctxParams.n_ubatch = resolvedBatch
        ctxParams.n_threads = nThreads
        ctxParams.n_threads_batch = max(nThreads, nThreadsBatch)
        ctxParams.n_rs_seq = cpuOnly ? 0 : nRsSeq
        ctxParams.n_seq_max = cpuOnly ? 1 : max(1, nSeqMax)
        ctxParams.kv_unified = !cpuOnly && kvUnified
        #if QWEN4_RUNTIME
        if !cpuOnly, moeExpertsOnCPU, moeCacheBytes > 0 {
            ctxParams.moe_cache_size = moeCacheBytes
            ctxParams.moe_cache_routing_bias = moeRoutingBias.isFinite ? max(0, min(moeRoutingBias, 1.0)) : 0
        }
        #else
        _ = moeRoutingBias
        #endif
        if !cpuOnly, quantizedKV || enableFlashAttn {
            // Quantized V cache and DFlash2 FP16 attention both use Flash Attention.
            ctxParams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        }
        var activeQ4KV = !cpuOnly && quantizedKV && useQ4KV
        if !cpuOnly, quantizedKV {
            let kvType = activeQ4KV ? GGML_TYPE_Q4_0 : GGML_TYPE_Q8_0
            ctxParams.type_k = kvType
            ctxParams.type_v = kvType
        }
        if cpuOnly {
            ctxParams.offload_kqv = false
            ctxParams.op_offload = false
        }
        beginLoadErrorCapture()
        var maybeContext = llama_init_from_model(m, ctxParams)
        var nativeContextError = endLoadErrorCapture()
        if maybeContext == nil, activeQ4KV {
            Diagnostics.shared.breadcrumb(
                "Q4_0 KV context init refused — retrying once with Q8_0 KV · ctx=\(contextSize)",
                category: "assistant"
            )
            activeQ4KV = false
            ctxParams.type_k = GGML_TYPE_Q8_0
            ctxParams.type_v = GGML_TYPE_Q8_0
            beginLoadErrorCapture()
            maybeContext = llama_init_from_model(m, ctxParams)
            nativeContextError = endLoadErrorCapture()
        }
        guard let c = maybeContext else {
            if let nativeContextError {
                Diagnostics.shared.error(
                    "llama_init_from_model failed · ctx=\(contextSize) · gpuLayers=\(gpuLayers) · \(nativeContextError)",
                    category: "assistant"
                )
            }
            throw LlamaCppError.contextInitFailed
        }
        return (c, contextSize, activeQ4KV)
    }

    private static func metaString(_ model: OpaquePointer, _ key: String) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        let written = buffer.withUnsafeMutableBufferPointer { buf in
            llama_model_meta_val_str(model, key, buf.baseAddress, buf.count)
        }
        guard written > 0 else { return nil }
        if Int(written) >= buffer.count {
            buffer = [CChar](repeating: 0, count: Int(written) + 1)
            let retry = buffer.withUnsafeMutableBufferPointer { buf in
                llama_model_meta_val_str(model, key, buf.baseAddress, buf.count)
            }
            guard retry > 0 else { return nil }
        }
        return String(cString: buffer)
    }

    // MARK: - Speculative MTP (multi-token prediction)

    /// Off until the verify step in `generateText` stops re-decoding the
    /// anchor position, which b13145 rejects (KV positions must stay
    /// consecutive). While off, loads skip the NextN head (`load_mtp`) so its
    /// weights are never mapped. Enable together with the shim's
    /// `k_tokai_mtp_enabled` (Docs/HANDOFF-QWEN4-Q4KXL-2026-12-11.md §6).
    static let speculativeVerifyLoopReady = false

    /// Resolves a matching DFlash2 speculative drafter GGUF: first checks
    /// sibling `*dflash2*.gguf` beside the target model, then falls back to
    /// the curated `Documents/Drafters/<dir>/<file>` location.
    static func resolveDFlash2Drafter(for llmPath: String) -> String? {
        let dir = URL(fileURLWithPath: llmPath).deletingLastPathComponent()
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            let candidates = entries.filter { url in
                let lower = url.lastPathComponent.lowercased()
                return url.pathExtension.lowercased() == "gguf"
                    && lower.contains("dflash2")
                    && GGUFFileClassifier.isValidGGUFMagic(url)
            }
            if let sibling = candidates.min(by: { lhs, rhs in
                let lName = lhs.lastPathComponent.lowercased()
                let rName = rhs.lastPathComponent.lowercased()
                let lPref = lName.contains("q4_0") ? 0 : 1
                let rPref = rName.contains("q4_0") ? 0 : 1
                if lPref != rPref { return lPref < rPref }
                let lSize = (try? lhs.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                let rSize = (try? rhs.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                return lSize < rSize
            }) {
                return sibling.path
            }
        }
        let drafter: (storageDirectoryName: String, filename: String)? =
            LFM3Catalog.drafter(forTarget: llmPath).map { ($0.storageDirectoryName, $0.filename) }
            ?? Qwen4Catalog.drafter(forTarget: llmPath).map { ($0.storageDirectoryName, $0.filename) }
        guard let drafter else { return nil }
        let url = ModelStoragePaths.drafterDirectory(named: drafter.storageDirectoryName)
            .appendingPathComponent(drafter.filename)
        guard FileManager.default.fileExists(atPath: url.path),
              GGUFFileClassifier.isValidGGUFMagic(url) else {
            return nil
        }
        return url.path
    }

    /// True when a standalone `mtp-*.gguf` drafter sits beside the model.
    static func hasMTPSidecar(near llmPath: String) -> Bool {
        resolveMTPSidecar(near: llmPath) != nil
    }

    /// A standalone `mtp-*.gguf` drafter shipped beside the model
    /// (`unsloth/Qwen4-35B-A3B-GGUF`'s `MTP/mtp-…Q4_K.gguf`), or nil.
    /// Also accepts a user-dropped `mtp-` file in the model directory.
    private static func resolveMTPSidecar(near llmPath: String) -> String? {
        let dir = URL(fileURLWithPath: llmPath).deletingLastPathComponent()
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]) else { return nil }
        let candidates = entries.filter { url in
            url.lastPathComponent.lowercased().hasPrefix("mtp-")
                && url.pathExtension.lowercased() == "gguf"
        }
        // Prefer the deepest quant (Q4_K first, then Q5/Q6/Q8/BF16 by size).
        let best = candidates.min { lhs, rhs in
            let lSize = (try? lhs.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            let rSize = (try? rhs.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return lSize < rSize
        }
        return best?.path
    }

    /// True when speculative decoding can run: a sidecar GGUF exists, or the
    /// target model carries the built-in NextN head (`load_mtp = true`).
    private var useSpeculativeDecoding: Bool {
        guard mtmdCtx == nil, miniCPMText == nil else { return false }
        return speculativeSidecarPath != nil || speculativeBuiltinMTP
    }

    /// Builds the draft-mtp driver for one generation. `draftPath == nil`
    /// uses the target model's built-in MTP head (an MTP-only context over
    /// the same weights; requires `load_mtp = true` at load time).
    private static func initSpeculativeMTP(
        model: OpaquePointer,
        context: OpaquePointer,
        draftPath: String?,
        nThreads: Int32,
        nThreadsBatch: Int32,
        contextSize: UInt32
    ) -> OpaquePointer? {
        func run(_ path: UnsafePointer<CChar>?) -> OpaquePointer? {
            var params = tokai_spec_params()
            params.model_tgt = model
            params.ctx_tgt = context
            params.draft_path = path
            params.n_gpu_layers = -1
            params.n_threads = nThreads
            params.n_threads_batch = nThreadsBatch
            params.n_ctx = contextSize
            params.n_ubatch = 512
            // Depth 1 measured fastest on Metal for MoE models (llama.cpp
            // #33832): each extra drafted row re-runs the routed experts in
            // the verify pass, costing more than it saves.
            params.draft_n_max = 1
            params.builtin_mtp = path == nil ? 1 : 0
            return tokai_spec_init(&params)
        }
        if let draftPath {
            return draftPath.withCString { run($0) }
        }
        return run(nil)
    }

    /// Runs one token through every weight, KV, and compute buffer, which is
    /// when Metal makes them resident, then clears the cache again. Metal
    /// reports an asynchronous residency failure inside `ggml_metal_synchronize`
    /// by logging `GGML_LOG_ERROR` and setting `ctx->has_error = true`.
    /// Capturing errors across the single decode + synchronize detects that
    /// failure in one pass instead of running a redundant second full decode.
    private static func decodesOneToken(ctx: OpaquePointer, model: OpaquePointer) -> Bool {
        var token = max(0, llama_vocab_bos(llama_model_get_vocab(model)))
        // Only Metal backend errors count as a residency failure here; other
        // error-level logs during the probe must not force a GPU→CPU fallback.
        beginLoadErrorCapture(resetMoETelemetry: false, metalOnly: true)
        let decodeOK = withUnsafeMutablePointer(to: &token) { token -> Bool in
            guard llama_decode(ctx, llama_batch_get_one(token, 1)) == 0 else { return false }
            llama_synchronize(ctx)
            return true
        }
        let syncError = endLoadErrorCapture()
        llama_memory_clear(llama_get_memory(ctx), true)
        return decodeOK && syncError == nil
    }

    /// Loads LLM + mmproj into RAM/Metal, creates the inference
    /// context, prepares the sampler chain. Heavy — caller should
    /// dispatch on a background Task. Throws and cleans up on any
    /// step's failure.
    init(
        llmPath: String,
        mmprojPath: String? = nil,
        primaryArchitecture: String? = nil,
        nThreads: Int32 = Int32(ProcessInfo.processInfo.activeProcessorCount),
        nThreadsBatch: Int32? = nil,
        contextSize: UInt32 = 4096,
        contextGrowth: ContextGrowth? = nil,
        prefillBatchSize: Int = 256,
        gpuLayers: Int32 = 999,
        moeExpertsOnCPU: Bool = false,
        moeCacheBytes: Int = 0,
        moeExpertBytes: Int64 = 0,
        quantizedKV: Bool = false,
        useQ4KV: Bool = false,
        moeRoutingBias: Float = 0,
        speculativeMTP: Bool = false,
        dflash2DrafterPath: String? = nil,
        allowMiniCPMStreamingText: Bool = false,
        miniCPMTextCacheSlots: UInt32 = 16
    ) throws {
        self.configuredThreads = nThreads
        self.configuredThreadsBatch = max(nThreads, nThreadsBatch ?? nThreads)
        self.usesMiniCPMInstructTemplate = MiniCPMV47Catalog.usesInstructVisionPrompt(for: llmPath)
        self.usesLFM3VisionTemplate = LFM3Catalog.isVision(llmPath)
        self.isOmni = LFM3Catalog.isOmni(llmPath)
        self.usesSmolVLMTemplate = llmPath.lowercased().contains("smolvlm")
        let primaryArch = primaryArchitecture
            ?? GGUFFileClassifier.headerMetadata(at: URL(fileURLWithPath: llmPath))?.architecture
        let isQwen4Model = Qwen4Catalog.isFamily(llmPath)
            || (primaryArch.map(Qwen4Catalog.isFamily) ?? false)
        let isMiniCPM5Model = MiniCPM5Catalog.isFamily(llmPath)
            || (primaryArch.map(MiniCPM5Catalog.isFamily) ?? false)
        let supportsHybridMoE = isQwen4Model || isMiniCPM5Model
        self.usesQwen4VisionTemplate = isQwen4Model
        // LFM3's shortconv state also refuses partial rollback, so stripped
        // thinking would otherwise re-prefill the whole chat every turn.
        self.usesStateCheckpoints = isQwen4Model
            || (LFM3Catalog.isFamily(llmPath) && !LFM3Catalog.isDrafter(llmPath))
        // Speculative MTP: a standalone `mtp-*.gguf` sidecar wins over the
        // built-in NextN head (the loader strips `mtp-…` tensors unless the
        // model itself was loaded with `load_mtp`).
        self.speculativeSidecarPath = Self.resolveMTPSidecar(near: llmPath)
        self.speculativeBuiltinMTP = isQwen4Model
        if MiniCPMV47Catalog.is35B(llmPath)
            || MiniCPMV47Catalog.embeddedRuntimeIdentity(modelPath: llmPath) == MiniCPMV47Catalog.thirtyFiveBRepoID {
            guard allowMiniCPMStreamingText else {
                throw LlamaCppError.unsupportedModel(MiniCPMV47Catalog.streaming35BRequirement)
            }
            let directory = URL(fileURLWithPath: llmPath).deletingLastPathComponent()
            let candidates = MiniCPM35BTextProfile.cacheFallbacks(from: miniCPMTextCacheSlots)
            for (index, slots) in candidates.enumerated() {
                do {
                    // The failed native candidate is destroyed before returning.
                    miniCPMText = try MiniCPMV47StreamingVLM(directory: directory, contextSize: contextSize,
                                                           textOnly: true, cacheSlots: slots)
                    if index > 0 {
                        Diagnostics.shared.breadcrumb("MiniCPM text cache fallback · cache=\(slots)", category: "assistant")
                    }
                    break
                } catch {
                    guard index + 1 < candidates.count, !Task.isCancelled else { throw error }
                }
            }
            usesGPU = true
            usesHybridMoEOffload = false
            configuredMoECacheBytes = 0
            configuredMoEExpertBytes = 0
            usesQuantizedKV = false
            usesQ4KV = false
            configuredPrefillBatchSize = max(64, prefillBatchSize)
            configuredContextSize = contextSize
            return
        }
        Self.ensureBackendInit()

        // LFM3-1.7B with its drafter runs on Liquid's own engine where it can. Nil (any other model, device or
        // problem) goes on to the llama.cpp load below.
        if mmprojPath == nil, gpuLayers > 0,
           let (engine, tokenizer) = Self.openLiquid(
               llmPath: llmPath, drafterPath: dflash2DrafterPath, contextSize: contextSize, growth: contextGrowth) {
            liquid = engine
            model = tokenizer
            usesGPU = true
            usesHybridMoEOffload = false
            configuredMoECacheBytes = 0
            configuredMoEExpertBytes = 0
            usesQuantizedKV = false
            usesQ4KV = false
            configuredPrefillBatchSize = max(64, prefillBatchSize)
            configuredContextSize = UInt32(engine.contextSize)
            return
        }

        // 1–2. Load the text LLM (mmap: weights stay file-backed and are not
        //      charged to the app's jetsam footprint on Metal or CPU) and
        //      create the inference context.
        // Metal has its own residency cap (~6.8–7.7 GiB on a 12 GB iPhone,
        // below `recommendedMaxWorkingSetSize`), enforced at context init or
        // when a command buffer runs. Prove the placement with one decode; if
        // Metal refuses (either during init or decode), shed optional speed
        // accelerators first (MoE cache → Q8 KV → oversized ubatch → grown
        // window), step down to hybrid Metal + CPU MoE for Qwen4 when possible,
        // then reload on CPU, which is slower but keeps the same small
        // footprint.
        var growth = contextGrowth
        var layers = gpuLayers
        var hybridMoE = moeExpertsOnCPU && layers > 0
        var activeMoECacheBytes = (supportsHybridMoE && hybridMoE && layers > 0) ? max(0, moeCacheBytes) : 0
        var activeQuantizedKV = quantizedKV && layers > 0
        var activeUseQ4KV = activeQuantizedKV && useQ4KV
        var activeContextBatch = max(512, UInt32(max(64, prefillBatchSize)))
        var activeLoadMTP = speculativeMTP && speculativeSidecarPath == nil
        let isLFM3Target = LFM3Catalog.isFamily(llmPath) && !LFM3Catalog.isOmni(llmPath) && !LFM3Catalog.isDrafter(llmPath)
        let isQwen4Target = isQwen4Model && !Qwen4Catalog.isDrafter(llmPath)
        let isDFlash2Target = isLFM3Target || isQwen4Target
        var targetDFlash2DraftMax = Self.defaultDFlash2DraftMax(
            isQwen4HybridMoE: isQwen4Target && hybridMoE,
            moeCacheBytes: activeMoECacheBytes,
            moeExpertBytes: moeExpertBytes
        )
        var activeNRsSeq: UInt32 = (dflash2DrafterPath != nil && isDFlash2Target && layers > 0) ? UInt32(targetDFlash2DraftMax + 1) : 0
        // Parse KV geometry at most once (only when adaptive context growth is
        // requested) instead of re-opening the primary GGUF on fallback retries.
        let cachedKVBytesPerToken: Int64 = growth != nil ? Self.kvBytesPerToken(path: llmPath) : 0
        // Keep the loaded `llama_model` alive across context-parameter retries
        // (shedding MoE cache, Q8 KV, ubatch, or context growth) so a fallback
        // never reloads a 20–44 GB model from storage unless placement changes.
        struct ModelConfig: Equatable {
            let layers: Int32
            let hybridMoE: Bool
            let loadMTP: Bool
        }
        var currentModel: OpaquePointer?
        var currentModelConfig: ModelConfig?
        defer {
            if let leftover = currentModel {
                llama_model_free(leftover)
            }
        }
        var loaded: (OpaquePointer, OpaquePointer, UInt32, Bool)?
        while true {
            do {
                let desiredConfig = ModelConfig(layers: layers, hybridMoE: hybridMoE, loadMTP: activeLoadMTP)
                if currentModel == nil || currentModelConfig != desiredConfig {
                    if let oldModel = currentModel {
                        llama_model_free(oldModel)
                        currentModel = nil
                        currentModelConfig = nil
                    }
                    currentModel = try Self.loadModel(
                        llmPath: llmPath,
                        gpuLayers: layers,
                        moeExpertsOnCPU: hybridMoE,
                        loadMTP: activeLoadMTP
                    )
                    currentModelConfig = desiredConfig
                }
                guard let m = currentModel else {
                    throw LlamaCppError.modelLoadFailed(llmPath)
                }
                let useTwoBranchForLFM3 = isLFM3Target && dflash2DrafterPath != nil && layers > 0 && !hybridMoE && activeNRsSeq > 0
                let (c, resolvedCtx, usedQ4KV) = try Self.createContext(
                    model: m,
                    kvBytesPerToken: cachedKVBytesPerToken,
                    nThreads: nThreads,
                    nThreadsBatch: configuredThreadsBatch,
                    contextSize: contextSize,
                    contextBatchSize: activeContextBatch,
                    gpuLayers: layers,
                    moeExpertsOnCPU: hybridMoE,
                    moeCacheBytes: activeMoECacheBytes,
                    quantizedKV: activeQuantizedKV,
                    useQ4KV: activeUseQ4KV,
                    moeRoutingBias: moeRoutingBias,
                    nRsSeq: activeNRsSeq,
                    nSeqMax: useTwoBranchForLFM3 ? 2 : 1,
                    kvUnified: useTwoBranchForLFM3,
                    enableFlashAttn: useTwoBranchForLFM3,
                    growth: growth
                )
                if layers == 0 || Self.decodesOneToken(ctx: c, model: m) {
                    currentModel = nil // ownership transfers to `loaded`
                    loaded = (m, c, resolvedCtx, usedQ4KV)
                    break
                }
                llama_free(c)
                if activeMoECacheBytes > 0 {
                    activeMoECacheBytes = GGUFPerformanceTuning.reducedMoECacheBytes(
                        after: activeMoECacheBytes, requested: moeCacheBytes)
                    targetDFlash2DraftMax = Self.defaultDFlash2DraftMax(
                        isQwen4HybridMoE: isQwen4Target && hybridMoE,
                        moeCacheBytes: activeMoECacheBytes,
                        moeExpertBytes: moeExpertBytes
                    )
                    if activeNRsSeq > 0 {
                        activeNRsSeq = min(activeNRsSeq, UInt32(targetDFlash2DraftMax + 1))
                    }
                } else if activeNRsSeq > 0 {
                    activeNRsSeq = 0
                } else if activeUseQ4KV {
                    activeUseQ4KV = false
                } else if activeQuantizedKV {
                    activeQuantizedKV = false
                } else if activeContextBatch > 512 {
                    activeContextBatch = 512
                } else if resolvedCtx > contextSize {
                    growth = nil
                } else if supportsHybridMoE && !hybridMoE {
                    hybridMoE = true
                } else {
                    layers = 0
                    hybridMoE = false
                    activeMoECacheBytes = 0
                    activeNRsSeq = 0
                    activeQuantizedKV = false
                    activeUseQ4KV = false
                    activeContextBatch = 512
                }
            } catch LlamaCppError.contextInitFailed {
                if activeMoECacheBytes > 0 {
                    activeMoECacheBytes = GGUFPerformanceTuning.reducedMoECacheBytes(
                        after: activeMoECacheBytes, requested: moeCacheBytes)
                    targetDFlash2DraftMax = Self.defaultDFlash2DraftMax(
                        isQwen4HybridMoE: isQwen4Target && hybridMoE,
                        moeCacheBytes: activeMoECacheBytes,
                        moeExpertBytes: moeExpertBytes
                    )
                    if activeNRsSeq > 0 {
                        activeNRsSeq = min(activeNRsSeq, UInt32(targetDFlash2DraftMax + 1))
                    }
                } else if activeNRsSeq > 0 {
                    activeNRsSeq = 0
                } else if activeUseQ4KV {
                    activeUseQ4KV = false
                } else if activeQuantizedKV {
                    activeQuantizedKV = false
                } else if activeContextBatch > 512 {
                    activeContextBatch = 512
                } else if growth != nil {
                    growth = nil
                } else if layers > 0 && supportsHybridMoE && !hybridMoE {
                    hybridMoE = true
                } else if layers > 0 {
                    layers = 0
                    hybridMoE = false
                    activeMoECacheBytes = 0
                    activeNRsSeq = 0
                    activeQuantizedKV = false
                    activeUseQ4KV = false
                    activeContextBatch = 512
                } else {
                    throw LlamaCppError.contextInitFailed
                }
            } catch LlamaCppError.modelLoadFailed(let reason) {
                if activeLoadMTP {
                    // No built-in MTP tensors in this GGUF: shed and retry
                    // (a standalone sidecar still enables spec later).
                    activeLoadMTP = false
                } else if layers > 0 && supportsHybridMoE && !hybridMoE {
                    hybridMoE = true
                    activeMoECacheBytes = 0
                    targetDFlash2DraftMax = Self.defaultDFlash2DraftMax(
                        isQwen4HybridMoE: isQwen4Target && hybridMoE,
                        moeCacheBytes: activeMoECacheBytes,
                        moeExpertBytes: moeExpertBytes
                    )
                    if activeNRsSeq > 0 {
                        activeNRsSeq = min(activeNRsSeq, UInt32(targetDFlash2DraftMax + 1))
                    }
                } else if layers > 0 {
                    layers = 0
                    hybridMoE = false
                    activeMoECacheBytes = 0
                    activeNRsSeq = 0
                    activeQuantizedKV = false
                    activeUseQ4KV = false
                    activeContextBatch = 512
                } else {
                    throw LlamaCppError.modelLoadFailed(reason)
                }
            }
        }
        guard let (m, c, context, usedQ4KV) = loaded else {
            throw LlamaCppError.contextInitFailed
        }
        self.usesGPU = layers > 0
        self.usesHybridMoEOffload = layers > 0 && hybridMoE
        self.configuredMoECacheBytes = (layers > 0 && hybridMoE) ? activeMoECacheBytes : 0
        self.configuredMoEExpertBytes = moeExpertBytes
        self.usesQuantizedKV = layers > 0 && activeQuantizedKV
        self.usesQ4KV = layers > 0 && activeQuantizedKV && usedQ4KV
        self.configuredPrefillBatchSize = min(max(64, prefillBatchSize), Int(activeContextBatch))
        self.configuredContextSize = context
        self.model = m
        self.ctx = c

        // A standalone text GGUF is complete without an mmproj. Keep the
        // llama context and build the normal sampler, then return before the
        // multimodal setup. This chain serves describe()-less text fallback
        // paths; per-request chains with user settings are built in
        // generateText().
        guard let mmprojPath else {
            let samplerParams = llama_sampler_chain_default_params()
            guard let chain = llama_sampler_chain_init(samplerParams) else {
                llama_free(c)
                llama_model_free(m)
                self.ctx = nil; self.model = nil
                throw LlamaCppError.samplerInitFailed
            }
            llama_sampler_chain_add(chain, llama_sampler_init_temp(0.7))
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(0.9, 1))
            llama_sampler_chain_add(chain, llama_sampler_init_dist(UInt32.random(in: 1...UInt32.max)))
            self.sampler = chain
            attachDFlash2IfEligible(
                draftPath: dflash2DrafterPath,
                isDFlash2Target: isDFlash2Target,
                requestedDraftMax: targetDFlash2DraftMax,
                usesGPU: usesGPU,
                activeNRsSeq: activeNRsSeq,
                model: m,
                ctx: c,
                nThreads: nThreads,
                configuredThreadsBatch: configuredThreadsBatch,
                context: context,
                activeContextBatch: activeContextBatch
            )
            return
        }

        // 3. Load the multimodal projector. mtmd_init_from_file
        //    binds it to the LLM and returns a context that
        //    handles tokenization + image-to-embedding as one unit.
        var mtmdParams = mtmd_context_params_default()
        mtmdParams.use_gpu = usesGPU
        mtmdParams.print_timings = false
        mtmdParams.n_threads = nThreads
        mtmdParams.image_marker = nil           // deprecated; use media_marker
        mtmdParams.media_marker = mtmd_default_marker()
        mtmdParams.warmup = true                // run a dummy encode to flush Metal pipelines
        guard let mc = mtmd_init_from_file(mmprojPath, m, mtmdParams) else {
            llama_free(c)
            llama_model_free(m)
            self.ctx = nil; self.model = nil
            throw LlamaCppError.mmprojLoadFailed(mmprojPath)
        }
        self.mtmdCtx = mc

        // 4. Vision-support sanity check — catches the case where
        //    the user paired a wrong mmproj (e.g. audio) with the
        //    LLM. Better to fail load than to hit a confusing
        //    decode error later.
        guard mtmd_support_vision(mc) else {
            mtmd_free(mc)
            llama_free(c)
            llama_model_free(m)
            self.mtmdCtx = nil; self.ctx = nil; self.model = nil
            throw LlamaCppError.visionUnsupported
        }

        // 5. Sampler chain: temperature 0.7 + top-p 0.9 + dist
        //    seeding (random per-instance). Mirrors mtmd-cli's
        //    defaults — produces grounded, low-repetition captions
        //    without runaway top-k weirdness.
        let samplerParams = llama_sampler_chain_default_params()
        guard let chain = llama_sampler_chain_init(samplerParams) else {
            mtmd_free(mc)
            llama_free(c)
            llama_model_free(m)
            self.mtmdCtx = nil; self.ctx = nil; self.model = nil
            throw LlamaCppError.samplerInitFailed
        }
        addTextOnlyBias(chain, model: m)
        if usesLFM3VisionTemplate {
            llama_sampler_chain_add(chain, llama_sampler_init_penalties(
                llama_vocab_n_tokens(llama_model_get_vocab(m)), 64, 1.1, 0, 0
            ))
            llama_sampler_chain_add(chain, llama_sampler_init_top_k(50))
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(1.0, 1))
            llama_sampler_chain_add(chain, llama_sampler_init_temp(0.1))
        } else {
            llama_sampler_chain_add(chain, llama_sampler_init_temp(0.7))
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(0.9, 1))
        }
        llama_sampler_chain_add(chain, llama_sampler_init_dist(UInt32.random(in: 1...UInt32.max)))
        self.sampler = chain
        attachDFlash2IfEligible(
            draftPath: dflash2DrafterPath,
            isDFlash2Target: isDFlash2Target,
            requestedDraftMax: targetDFlash2DraftMax,
            usesGPU: usesGPU,
            activeNRsSeq: activeNRsSeq,
            model: m,
            ctx: c,
            nThreads: nThreads,
            configuredThreadsBatch: configuredThreadsBatch,
            context: context,
            activeContextBatch: activeContextBatch
        )
    }

    /// Coverage-aware DFlash2 draft cap for hybrid Qwen4 MoE streaming (5 when
    /// the Metal expert cache covers >= 25% of routed experts or size is
    /// unknown, else 4). Non-MoE targets (LFM3) keep 7 on iOS / 15 on Mac
    /// Catalyst. Override via `TOKAI_DFLASH2_N_MAX` (clamped 1...15).
    private static func defaultDFlash2DraftMax(
        isQwen4HybridMoE: Bool,
        moeCacheBytes: Int = 0,
        moeExpertBytes: Int64 = 0
    ) -> Int32 {
        if let raw = ProcessInfo.processInfo.environment["TOKAI_DFLASH2_N_MAX"],
           let parsed = Int32(raw.trimmingCharacters(in: .whitespaces)) {
            return min(max(parsed, 1), 15)
        }
        if isQwen4HybridMoE {
            return Int32(GGUFPerformanceTuning.dflashMoEStreamingMaxDraftTokens(
                moeCacheBytes: Int64(moeCacheBytes),
                moeExpertBytes: moeExpertBytes
            ))
        }
        #if targetEnvironment(macCatalyst)
        return 15
        #else
        return 7
        #endif
    }

    private func attachDFlash2IfEligible(
        draftPath: String?,
        isDFlash2Target: Bool,
        requestedDraftMax: Int32,
        usesGPU: Bool,
        activeNRsSeq: UInt32,
        model m: OpaquePointer,
        ctx c: OpaquePointer,
        nThreads: Int32,
        configuredThreadsBatch: Int32,
        context: UInt32,
        activeContextBatch: UInt32
    ) {
        // Attach companion DFlash2 drafter for LFM3/Qwen4 targets on Metal when
        // recurrent-state rollback covers the full verify batch.
        guard let draftPath, isDFlash2Target, usesGPU,
              activeNRsSeq >= UInt32(requestedDraftMax),
              llama_n_rs_seq(c) >= UInt32(requestedDraftMax) else {
            return
        }
        let draftFileBytes = (((try? FileManager.default.attributesOfItem(atPath: draftPath))?[.size] as? NSNumber)?.int64Value) ?? 0
        let requiredLiveHeadroom = draftFileBytes + 450_000_000
        let liveHeadroom = MemoryAdvisor.availableMemoryForModel
        if liveHeadroom > 0, liveHeadroom < requiredLiveHeadroom {
            Diagnostics.shared.breadcrumb(
                "GGUF DFlash2 skipped · low live headroom=\(liveHeadroom) · required=\(requiredLiveHeadroom)",
                category: "assistant"
            )
            return
        }
        let specHandle: OpaquePointer? = draftPath.withCString { cPath in
            var params = tokai_spec_params()
            params.model_tgt = m
            params.ctx_tgt = c
            params.draft_path = cPath
            params.n_gpu_layers = -1
            params.n_threads = nThreads
            params.n_threads_batch = configuredThreadsBatch
            params.n_ctx = context
            params.n_ubatch = max(512, activeContextBatch)
            params.draft_n_max = requestedDraftMax
            params.builtin_mtp = 0
            params.spec_kind = Int32(TOKAI_SPEC_KIND_DFLASH2.rawValue)
            params.probabilistic = 1
            return tokai_spec_init(&params)
        }
        if let specHandle {
            let maxDraft = Int(tokai_spec_n_max(specHandle))
            if maxDraft > 0 {
                self.dflash2Spec = specHandle
                self.dflash2DraftMax = maxDraft
                self.dflash2EnabledState.withLock { $0 = true }
                Diagnostics.shared.breadcrumb(
                    "GGUF DFlash2 enabled · draft_n_max=\(maxDraft) · n_rs_seq=\(llama_n_rs_seq(c)) · metal4Tensor=\(tokai_spec_has_metal4_tensor() != 0) · drafter=\(URL(fileURLWithPath: draftPath).lastPathComponent)",
                    category: "assistant"
                )
            } else {
                tokai_spec_free(specHandle)
                Diagnostics.shared.breadcrumb("GGUF DFlash2 disabled · invalid n_max", category: "assistant")
            }
        } else {
            Diagnostics.shared.breadcrumb("GGUF DFlash2 disabled · init failed (plain decode)", category: "assistant")
        }
    }

    deinit {
        releaseDFlash2()
        freeCachedOnDemandProjector()
        if let s = sampler { llama_sampler_free(s) }
        if let mc = mtmdCtx { mtmd_free(mc) }
        if let c = ctx { llama_free(c) }
        if let m = model { llama_model_free(m) }
    }

    // MARK: - Text generation

    /// Tokens the repetition penalty looks back over: llama.cpp's default,
    /// which is what a model card's bare `--repeat-penalty` assumes. This was
    /// -1, which `llama_sampler_init_penalties` clamps to 0 and treats as
    /// "disabled" (only llama.cpp's CLI layer reads -1 as the whole context),
    /// so the setting never reached a GGUF chat.
    private static let repetitionWindow: Int32 = 64

    /// Sampler settings for one text-generation request. Built into a fresh
    /// llama.cpp chain per call in the canonical order (penalties → top-k →
    /// top-p → temp → dist), so the user's settings actually reach imported
    /// GGUF models — the previous init-time chain hardcoded temp 0.7 /
    /// top-p 0.9 and silently ignored every sampler knob.
    struct GGUFSamplerSpec: Sendable {
        var temperature: Float = 0.7
        var topP: Float = 0.9
        var topK: Int32 = 0                // 0 = disabled
        var repetitionPenalty: Float = 1.0 // 1.0 = disabled
        var seed: UInt32? = nil            // nil = random per request
    }

    /// Result of a text-generation run.
    struct GGUFTextResult: Sendable {
        let tokensPerSecond: Double
        /// True when the run ended because the output/context budget ran out
        /// rather than at an end-of-generation token — the reply is truncated
        /// and the UI should say so instead of presenting it as complete.
        let hitTokenLimit: Bool
        let promptTokens: Int
        let outputTokens: Int
    }

    /// Idle background prefill of a static prompt prefix (typically the
    /// formatted system prompt). Leaves the decoded KV/recurrent state live
    /// in the context AND captures a reusable checkpoint on hybrid models so
    /// the user's first send skips system-prompt prefill.
    @discardableResult
    func prewarmPrefix(systemBody: String, systemSuffix: String) -> Bool {
        if let liquid { return prewarmLiquid(liquid, prefix: systemBody + systemSuffix) }
        guard miniCPMText == nil, mtmdCtx == nil, let m = model, let c = ctx else {
            return Self.prewarmSkipped("unsupported or uninitialized")
        }
        let acquired = textGenerationActive.withLock { active -> Bool in
            guard !active else { return false }
            active = true
            return true
        }
        guard acquired else { return Self.prewarmSkipped("context busy") }
        defer { textGenerationActive.withLock { $0 = false } }
        if Task.isCancelled || prewarmCancelFlag.withLock({ $0 }) || cancelFlag.withLock({ $0 }) {
            return Self.prewarmSkipped("cancelled before start")
        }
        freeCachedOnDemandProjector()
        multimodalSequence.withLock { $0 = nil }

        let vocab = llama_model_get_vocab(m)
        let fullPrefix = systemBody + systemSuffix
        guard let tokens = Self.tokenize(fullPrefix, vocab: vocab),
              tokens.count >= 16,
              tokens.count + 256 < Int(configuredContextSize) else {
            return Self.prewarmSkipped("prefix out of bounds")
        }
        let alreadyWarm = tokenCache.withLock { state -> Bool in
            guard state.sequence.count >= tokens.count, state.sequence.starts(with: tokens) else { return false }
            // Recurrent memory gets back to this prefix only through a checkpoint.
            return !usesStateCheckpoints || state.sequence.count == tokens.count
                || state.checkpoints.contains { $0.tokens == tokens }
        }
        if alreadyWarm { return true }

        // Compute the BPE-safe token boundary before `systemSuffix` where a
        // per-turn addendum (`\n\n` + answer cards / JSON mode / repo tools)
        // can diverge. Saving a `.baseSystem` checkpoint here ensures even
        // turns that append per-turn instructions reuse the entire base system
        // prompt instead of falling back to offset 0 on hybrid DeltaNet models.
        // On hybrid MoE models, skip the extra split so idle prewarm completes
        // in one flash expert sweep instead of two.
        let openSplit: Int? = {
            guard usesStateCheckpoints, !usesHybridMoEOffload, !systemSuffix.isEmpty,
                  let extended = Self.tokenize(systemBody + "\n\nA", vocab: vocab) else {
                return nil
            }
            let limit = min(tokens.count, extended.count)
            var common = 0
            while common < limit, tokens[common] == extended[common] {
                common += 1
            }
            return (common >= 16 && common < tokens.count) ? common : nil
        }()

        let mem = llama_get_memory(c)
        llama_memory_clear(mem, false)
        if let dflash2Spec { tokai_spec_clear(dflash2Spec) }
        invalidateTokenCache()

        Diagnostics.shared.breadcrumb(
            "GGUF prewarm start · tokens=\(tokens.count)",
            category: "assistant"
        )

        let batchSize = configuredPrefillBatchSize
        var promptBatch = llama_batch_init(Int32(batchSize), 0, 1)
        defer { llama_batch_free(promptBatch) }

        var decodedCount = 0
        var decodeFailed = false
        func decodeRange(from start: Int, to end: Int) -> Bool {
            var offset = start
            while offset < end {
                if Task.isCancelled || prewarmCancelFlag.withLock({ $0 }) || cancelFlag.withLock({ $0 }) {
                    return false
                }
                let count = min(batchSize, end - offset)
                promptBatch.n_tokens = Int32(count)
                for localIndex in 0..<count {
                    let globalIndex = offset + localIndex
                    promptBatch.token[localIndex] = tokens[globalIndex]
                    promptBatch.pos[localIndex] = llama_pos(globalIndex)
                    promptBatch.n_seq_id[localIndex] = 1
                    promptBatch.seq_id[localIndex]?.pointee = 0
                    promptBatch.logits[localIndex] = 0
                }
                let status = llama_decode(c, promptBatch)
                guard status == 0 else {
                    decodeFailed = true
                    Self.prewarmSkipped("decode failed · status=\(status)")
                    return false
                }
                if let spec = dflash2Spec {
                    let sliceTokens = Array(tokens[offset..<(offset + count)])
                    let slicePos = (offset..<(offset + count)).map { llama_pos($0) }
                    let rc = sliceTokens.withUnsafeBufferPointer { tBuf in
                        slicePos.withUnsafeBufferPointer { pBuf in
                            tokai_spec_process(spec, tBuf.baseAddress, pBuf.baseAddress, Int32(count))
                        }
                    }
                    if rc != 0 {
                        releaseDFlash2()
                        Diagnostics.shared.breadcrumb("GGUF DFlash2 disabled · prewarm process failed", category: "assistant")
                    }
                }
                decodedCount = offset + count
                offset += count
            }
            return true
        }

        func handleInterruptedPrewarm() -> Bool {
            let hardCancelled = cancelFlag.withLock({ $0 })
            if !decodeFailed, !hardCancelled, decodedCount > 0 {
                tokenCache.withLock { state in
                    state.sequence = Array(tokens[0..<decodedCount])
                    state.usableForContinue = false
                }
                Diagnostics.shared.breadcrumb(
                    "GGUF prewarm preserved partial · decoded=\(decodedCount)/\(tokens.count)",
                    category: "assistant"
                )
                return false
            }
            llama_memory_clear(mem, false)
            if let dflash2Spec { tokai_spec_clear(dflash2Spec) }
            invalidateTokenCache()
            return false
        }

        var cursor = 0
        if let split = openSplit {
            guard decodeRange(from: 0, to: split) else {
                return handleInterruptedPrewarm()
            }
            saveCheckpoint(ctx: c, tokens: Array(tokens[0..<split]), slot: .baseSystem)
            cursor = split
        }
        guard decodeRange(from: cursor, to: tokens.count) else {
            return handleInterruptedPrewarm()
        }

        if Task.isCancelled || prewarmCancelFlag.withLock({ $0 }) || cancelFlag.withLock({ $0 }) {
            let hardCancelled = cancelFlag.withLock({ $0 })
            if !hardCancelled, decodedCount > 0 {
                tokenCache.withLock { state in
                    state.sequence = Array(tokens[0..<decodedCount])
                    state.usableForContinue = false
                }
                Diagnostics.shared.breadcrumb(
                    "GGUF prewarm preserved partial · decoded=\(decodedCount)/\(tokens.count)",
                    category: "assistant"
                )
                return false
            }
            llama_memory_clear(mem, false)
            if let dflash2Spec { tokai_spec_clear(dflash2Spec) }
            invalidateTokenCache()
            return Self.prewarmSkipped("cancelled before commit")
        }

        tokenCache.withLock { state in
            state.sequence = tokens
            state.usableForContinue = false
        }
        if usesStateCheckpoints {
            saveCheckpoint(ctx: c, tokens: tokens, slot: .system)
        }
        Diagnostics.shared.breadcrumb(
            "GGUF prewarm complete · tokens=\(tokens.count)",
            category: "assistant"
        )
        return true
    }

    @discardableResult
    private static func prewarmSkipped(_ reason: String) -> Bool {
        Diagnostics.shared.breadcrumb("GGUF prewarm skipped · \(reason)", category: "assistant")
        return false
    }

    private static func tokenize(_ text: String, vocab: OpaquePointer?) -> [llama_token]? {
        let promptCString = text.utf8CString
        let promptByteCount = Int32(promptCString.count - 1)
        var tokens = [llama_token](repeating: 0, count: max(64, Int(promptByteCount) + 4))
        var written: Int32 = promptCString.withUnsafeBufferPointer { ptr in
            tokens.withUnsafeMutableBufferPointer { buffer in
                llama_tokenize(
                    vocab, ptr.baseAddress, promptByteCount, buffer.baseAddress,
                    Int32(buffer.count), true, true
                )
            }
        }
        if written < 0 {
            guard written != Int32.min else { return nil }
            let required = -Int(written)
            tokens = [llama_token](repeating: 0, count: required)
            written = promptCString.withUnsafeBufferPointer { ptr in
                tokens.withUnsafeMutableBufferPointer { buffer in
                    llama_tokenize(
                        vocab, ptr.baseAddress, promptByteCount, buffer.baseAddress,
                        Int32(buffer.count), true, true
                    )
                }
            }
        }
        guard written > 0 else { return nil }
        tokens.removeSubrange(Int(written)..<tokens.count)
        let vocabularySize = llama_vocab_n_tokens(vocab)
        guard !tokens.contains(where: { $0 < 0 || $0 >= vocabularySize }) else { return nil }
        return tokens
    }

    /// Saves a bounded sequence-0 state snapshot for hybrid recurrent models
    /// (e.g. Qwen4) so multi-turn chats and new conversations reuse prefilled
    /// prefixes even when `llama_memory_seq_rm` refuses partial rollbacks.
    private func saveCheckpoint(ctx c: OpaquePointer, tokens: [llama_token], slot: CheckpointSlot) {
        guard usesStateCheckpoints, !tokens.isEmpty else { return }
        // Keep generous headroom; never allocate checkpoint buffers under pressure.
        guard MemoryAdvisor.availableMemoryForModel >= 1_200_000_000 else { return }
        let maxCheckpointBytes = 180_000_000
        let stateSize = llama_state_seq_get_size_ext(c, 0, 0)
        guard stateSize > 0, stateSize <= maxCheckpointBytes else { return }
        var buffer = [UInt8](repeating: 0, count: stateSize)
        let written = buffer.withUnsafeMutableBufferPointer { buf in
            llama_state_seq_get_data_ext(c, buf.baseAddress, buf.count, 0, 0)
        }
        guard written == stateSize else { return }
        let snapshot = StateCheckpoint(tokens: tokens, data: buffer, slot: slot)
        tokenCache.withLock { state in
            if let existing = state.checkpoints.firstIndex(where: { $0.slot == slot }) {
                state.checkpoints[existing] = snapshot
            } else {
                state.checkpoints.append(snapshot)
                if state.checkpoints.count > 3 {
                    state.checkpoints.removeFirst()
                }
            }
        }
        Diagnostics.shared.breadcrumb(
            "GGUF checkpoint saved · slot=\(slot.rawValue) · tokens=\(tokens.count) · bytes=\(stateSize)",
            category: "assistant"
        )
    }

    /// - parameter shared: prefix of `tokens` still resident from the last turn.
    private func restoreBestCheckpoint(ctx c: OpaquePointer, next tokens: [llama_token], shared: Int) -> Int {
        guard usesStateCheckpoints else { return 0 }
        let matched: StateCheckpoint? = tokenCache.withLock { state in
            let prefixes = state.checkpoints.map(\.tokens)
            guard let index = GGUFPrefixCache.bestCheckpointIndex(checkpoints: prefixes, next: tokens) else {
                return nil
            }
            return state.checkpoints[index]
        }
        guard let checkpoint = matched else { return 0 }
        // Checkpoints hold only the target's state. The drafter keeps its own KV,
        // so it must be trimmable to the same point; otherwise a full prefill
        // (which realigns both) beats losing speculation for the session.
        if let spec = dflash2Spec {
            let count = checkpoint.tokens.count
            guard count <= shared,
                  tokai_spec_pos_max(spec) >= llama_pos(count - 1),
                  tokai_spec_seq_rm(spec, llama_pos(count)) == 0 else { return 0 }
        }
        let mem = llama_get_memory(c)
        llama_memory_clear(mem, false)
        let restored = checkpoint.data.withUnsafeBufferPointer { buf in
            llama_state_seq_set_data_ext(c, buf.baseAddress, buf.count, 0, 0)
        }
        guard restored == checkpoint.data.count else {
            llama_memory_clear(mem, false)
            Diagnostics.shared.breadcrumb(
                "GGUF checkpoint restore mismatch · expected=\(checkpoint.data.count) · got=\(restored)",
                category: "assistant"
            )
            return 0
        }
        Diagnostics.shared.breadcrumb(
            "GGUF checkpoint restored · slot=\(checkpoint.slot.rawValue) · reused=\(checkpoint.tokens.count) · next=\(tokens.count)",
            category: "assistant"
        )
        return checkpoint.tokens.count
    }

    /// Runs an already chat-formatted prompt through a standalone text GGUF.
    ///
    /// - parameter reuseContext: standard (non-recurrent) models clear and
    ///   reuse the load-time context instead of freeing/recreating it per
    ///   request. The recreate exists only for the recurrent Gemma quants
    ///   whose per-layer input path aborts on physical batches above 64.
    func generateText(
        prompt: String,
        maxTokens: Int,
        sampler spec: GGUFSamplerSpec = .init(),
        reuseContext: Bool = false,
        checkpointBeforeCue: Bool = false,
        speculativeMTP: Bool = false,
        miniCPMMaximumMicrobatch: UInt32 = 128,
        miniCPMAllowPrefixCache: Bool = false,
        onToken: @escaping (String) -> Void
    ) throws -> GGUFTextResult {
        if let miniCPMText {
            return try miniCPMText.generateText(prompt: prompt, maxTokens: maxTokens, sampler: spec,
                                               maximumMicrobatch: miniCPMMaximumMicrobatch,
                                               allowPrefixCache: miniCPMAllowPrefixCache, onToken: onToken)
        }
        guard mtmdCtx == nil, let m = model else {
            throw LlamaCppError.contextInitFailed
        }
        let acquired = textGenerationActive.withLock { active -> Bool in
            guard !active else { return false }
            active = true
            return true
        }
        guard acquired else { throw LlamaCppError.generationInProgress }
        defer { textGenerationActive.withLock { $0 = false } }
        cancelFlag.withLock { $0 = false }
        // Pure-text decoding never needs the on-demand projector resident.
        freeCachedOnDemandProjector()
        multimodalSequence.withLock { $0 = nil }

        // Per-request sampler chain in llama.cpp's canonical order
        // (penalties → top-k → top-p → temp → dist).
        guard let samp = llama_sampler_chain_init(llama_sampler_chain_default_params()) else {
            throw LlamaCppError.samplerInitFailed
        }
        defer { llama_sampler_free(samp) }
        addTextOnlyBias(samp, model: m)
        if spec.repetitionPenalty != 1.0 {
            llama_sampler_chain_add(samp, llama_sampler_init_penalties(
                llama_vocab_n_tokens(llama_model_get_vocab(m)), Self.repetitionWindow,
                spec.repetitionPenalty, 0.0, 0.0
            ))
        }
        if spec.topK > 0 {
            llama_sampler_chain_add(samp, llama_sampler_init_top_k(spec.topK))
        }
        llama_sampler_chain_add(samp, llama_sampler_init_top_p(spec.topP, 1))
        llama_sampler_chain_add(samp, llama_sampler_init_temp(spec.temperature))
        llama_sampler_chain_add(samp, llama_sampler_init_dist(spec.seed ?? LLAMA_DEFAULT_SEED))

        let vocab = llama_model_get_vocab(m)
        // The caller supplies the fully chat-formatted prompt (template or
        // plain role prefixes, depending on the model profile);
        // add_special=true below still supplies BOS.
        let formattedPrompt = prompt

        // utf8CString + explicit byte count: withCString/strlen would
        // silently truncate a prompt containing an embedded NUL. Pre-allocate
        // an upper bound so tokenization finishes in one C++ pass instead of
        // scanning and regex-splitting twice.
        let promptCString = formattedPrompt.utf8CString
        let promptByteCount = Int32(promptCString.count - 1)
        var tokens = [llama_token](repeating: 0, count: max(64, Int(promptByteCount) + 4))
        var written: Int32 = promptCString.withUnsafeBufferPointer { ptr in
            tokens.withUnsafeMutableBufferPointer { buffer in
                llama_tokenize(
                    vocab, ptr.baseAddress, promptByteCount, buffer.baseAddress,
                    Int32(buffer.count), true, true
                )
            }
        }
        if written < 0 {
            guard written != Int32.min else { throw LlamaCppError.tokenizeFailed(written) }
            let required = -Int(written)
            tokens = [llama_token](repeating: 0, count: required)
            written = promptCString.withUnsafeBufferPointer { ptr in
                tokens.withUnsafeMutableBufferPointer { buffer in
                    llama_tokenize(
                        vocab, ptr.baseAddress, promptByteCount, buffer.baseAddress,
                        Int32(buffer.count), true, true
                    )
                }
            }
        }
        guard written > 0 else { throw LlamaCppError.tokenizeFailed(written) }
        tokens.removeSubrange(Int(written)..<tokens.count)
        let tokenizedPromptCount = tokens.count
        Diagnostics.shared.breadcrumb(
            "GGUF tokenized · characters=\(formattedPrompt.count) · tokens=\(tokenizedPromptCount) · context=\(configuredContextSize)",
            category: "assistant"
        )

        // Retain the newest conversational tokens when an existing thread is
        // longer than this bounded context. Message-level trimming in the
        // service keeps normal requests small; this tokenizer-exact clamp is
        // the final guard because character estimates vary substantially by
        // language and community tokenizer.
        //
        // Reserve up to half the context for the reply (the caller's
        // maxTokens permitting) rather than a flat quarter — with the old /4
        // policy a 4K-context GGUF could never emit more than 1024 tokens,
        // even when the user asked for more and the prompt was tiny, so
        // answers stopped mid-sentence. When trimming is needed, keep the
        // first turn (system prompt) and the newest whole turns.
        let requestedOutputTokens = max(1, min(maxTokens, Int(configuredContextSize) / 2))
        let promptTokenLimit = max(1, Int(configuredContextSize) - requestedOutputTokens - 1)
        if tokens.count > promptTokenLimit {
            tokens = PromptWindow.trim(tokens, limit: promptTokenLimit) { llama_vocab_is_eog(vocab, $0) }
            Diagnostics.shared.breadcrumb(
                "GGUF prompt trimmed · before=\(tokenizedPromptCount) · after=\(tokens.count) · outputReserve=\(requestedOutputTokens)",
                category: "assistant"
            )
        }
        let vocabularySize = llama_vocab_n_tokens(vocab)
        if let invalid = tokens.first(where: { $0 < 0 || $0 >= vocabularySize }) {
            throw LlamaCppError.invalidToken(invalid)
        }
        // The user's output preference may equal/exceed this GGUF's bounded
        // runtime context (for example 4096). Clamp output to the space left
        // after prompt tokenization instead of failing every first send —
        // and when the prompt is shorter than the reserve, let the reply use
        // the slack (still bounded by the caller's maxTokens).
        let generationLimit = min(maxTokens, Int(configuredContextSize) - tokens.count - 1)
        guard generationLimit > 0 else { throw LlamaCppError.promptTooLong(tokens.count) }

        if let liquid {
            return try runLiquid(liquid, tokens: tokens, limit: generationLimit, sampler: spec, vocab: vocab, onToken: onToken)
        }

        // Context strategy per model family:
        //  • Standard / hybrid MoE models reuse the load-time context and
        //    prefill with their profile-tuned physical batch size (512 on
        //    12 GB iPhones for Qwen4/MiniCPM5, 1024–2048 on high-RAM Macs)
        //    so CPU-offloaded MoE experts are swept once per full batch
        //    rather than 4x per 512 tokens.
        //  • Recurrent Gemma quants recreate the cheap context per request
        //    with n_batch/n_ubatch capped at 64: their per-layer input path
        //    aborts inside ggml_backend_blas_graph_compute on larger
        //    physical batches, before Swift can catch it.
        let physicalBatchSize = reuseContext ? configuredPrefillBatchSize : 64
        if !reuseContext {
            invalidateTokenCache()
        }
        let c: OpaquePointer
        var decodeFrom = 0
        if reuseContext, let existing = ctx {
            let (priorSequence, checkpointCount) = tokenCache.withLock { ($0.sequence, $0.checkpoints.count) }
            let shared = GGUFPrefixCache.reuseOffset(
                cached: priorSequence,
                next: tokens,
                reuseContext: true
            )
            let mem = llama_get_memory(existing)
            if shared > 0, llama_memory_seq_rm(mem, 0, llama_pos(shared), -1) {
                if let spec = dflash2Spec {
                    if tokai_spec_pos_max(spec) >= llama_pos(shared - 1),
                       tokai_spec_seq_rm(spec, llama_pos(shared)) == 0 {
                        c = existing
                        decodeFrom = shared
                    } else {
                        llama_memory_clear(mem, false)
                        tokai_spec_clear(spec)
                        c = existing
                        decodeFrom = 0
                    }
                } else {
                    c = existing
                    decodeFrom = shared
                }
                if decodeFrom > 0 {
                    Diagnostics.shared.breadcrumb(
                        "GGUF prefix reuse · shared=\(shared) · next=\(tokens.count)",
                        category: "assistant"
                    )
                }
            } else {
                let restored = restoreBestCheckpoint(ctx: existing, next: tokens, shared: shared)
                if restored > 0 {
                    c = existing
                    decodeFrom = restored
                } else {
                    if !priorSequence.isEmpty || checkpointCount > 0 {
                        let reason = shared > 0 ? "trim refused" : "no shared prefix"
                        Diagnostics.shared.breadcrumb(
                            "GGUF prefix miss · \(reason) · cached=\(priorSequence.count) · shared=\(shared) · next=\(tokens.count) · checkpoints=\(checkpointCount)",
                            category: "assistant"
                        )
                    }
                    llama_memory_clear(mem, false)
                    if let spec = dflash2Spec { tokai_spec_clear(spec) }
                    c = existing
                    decodeFrom = 0
                }
            }
        } else {
            // Destroy DFlash2 before freeing the target context it references.
            releaseDFlash2()
            if let oldContext = ctx {
                llama_free(oldContext)
                ctx = nil
            }
            var requestParams = llama_context_default_params()
            requestParams.n_ctx = configuredContextSize
            requestParams.n_batch = UInt32(physicalBatchSize)
            requestParams.n_ubatch = UInt32(physicalBatchSize)
            requestParams.n_threads = configuredThreads
            requestParams.n_threads_batch = configuredThreadsBatch
            guard let fresh = llama_init_from_model(m, requestParams) else {
                throw LlamaCppError.contextInitFailed
            }
            ctx = fresh
            c = fresh
        }

        var generatedIDs: [llama_token] = []
        var deferredDFlash2Slice: (tokens: [llama_token], startPos: Int)? = nil
        if decodeFrom < tokens.count {
            var promptBatch = llama_batch_init(Int32(physicalBatchSize), 0, 1)
            defer { llama_batch_free(promptBatch) }

            // Optional checkpoint split points for hybrid recurrent models
            // (system turn boundary on cold long prompts; user-turn boundary
            // before an open thinking cue so turn N+1 restores prior turns
            // even after reasoning blocks are stripped).
            var checkpointSplits: [(offset: Int, slot: CheckpointSlot)] = []
            if usesStateCheckpoints, reuseContext {
                let isNewlineToken: (llama_token) -> Bool = { token in
                    guard let bytes = Self.tokenPieceBytes(vocab: vocab, token: token, special: false) else {
                        return false
                    }
                    return bytes == [0x0A]
                }
                let remainingTokens = tokens.count - decodeFrom
                // On hybrid MoE models, never split a single-batch prefill into
                // multiple 10 GiB NVMe expert sweeps just to save checkpoints.
                let allowMidPrefillSplits = !usesHybridMoEOffload || remainingTokens > physicalBatchSize
                if allowMidPrefillSplits,
                   (decodeFrom == 0 || remainingTokens > physicalBatchSize),
                   tokens.count >= 256,
                   let sysEnd = GGUFPrefixCache.systemTurnBoundary(
                    in: tokens,
                    isEndOfTurn: { llama_vocab_is_eog(vocab, $0) },
                    isTrailingNewline: isNewlineToken
                   ),
                   sysEnd > decodeFrom {
                    let sysPrefix = Array(tokens[0..<sysEnd])
                    let hasSystemCheckpoint = tokenCache.withLock { state in
                        state.checkpoints.contains { $0.slot == .system && $0.tokens == sysPrefix }
                    }
                    if !hasSystemCheckpoint {
                        checkpointSplits.append((offset: sysEnd, slot: .system))
                    }
                }
                if allowMidPrefillSplits,
                   checkpointBeforeCue,
                   let turnEnd = GGUFPrefixCache.turnEndBoundaryBeforeCue(
                    in: tokens,
                    isEndOfTurn: { llama_vocab_is_eog(vocab, $0) },
                    isTrailingNewline: isNewlineToken
                   ),
                   turnEnd >= decodeFrom + 128,
                   turnEnd < tokens.count,
                   checkpointSplits.last?.offset != turnEnd {
                    checkpointSplits.append((offset: turnEnd, slot: .turn))
                }
            }

            let remaining = tokens.count - decodeFrom
            let chunkCount = (remaining + physicalBatchSize - 1) / physicalBatchSize
            Diagnostics.shared.breadcrumb(
                "GGUF prefill start · tokens=\(tokens.count) · from=\(decodeFrom) · batch=\(physicalBatchSize) · chunks=\(chunkCount) · checkpoints=\(checkpointSplits.count)",
                category: "assistant"
            )

            var promptOffset = decodeFrom
            var chunkIndex = 0
            func prefillRange(upTo endOffset: Int, computeFinalLogit: Bool) throws {
                while promptOffset < endOffset {
                    if cancelFlag.withLock({ $0 }) {
                        invalidateTokenCache()
                        throw LlamaCppError.cancelled
                    }
                    let count = min(physicalBatchSize, endOffset - promptOffset)
                    promptBatch.n_tokens = Int32(count)
                    for localIndex in 0..<count {
                        let globalIndex = promptOffset + localIndex
                        promptBatch.token[localIndex] = tokens[globalIndex]
                        promptBatch.pos[localIndex] = llama_pos(globalIndex)
                        promptBatch.n_seq_id[localIndex] = 1
                        promptBatch.seq_id[localIndex]?.pointee = 0
                        promptBatch.logits[localIndex] = (computeFinalLogit && globalIndex == tokens.count - 1) ? 1 : 0
                    }
                    chunkIndex += 1
                    // chunkIndex runs across all checkpoint-split ranges of
                    // this prefill; the per-range estimate is only the
                    // "chunks=" on the start line, so don't pair them.
                    Diagnostics.shared.breadcrumb(
                        "GGUF prefill chunk · index=\(chunkIndex) · tokens=\(count) · offset=\(promptOffset)",
                        category: "assistant"
                    )
                    let promptStatus = llama_decode(c, promptBatch)
                    guard promptStatus == 0 else {
                        invalidateTokenCache()
                        throw LlamaCppError.decodeFailed(promptStatus)
                    }
                    if let spec = dflash2Spec {
                        let isFinalChunk = computeFinalLogit && (promptOffset + count == tokens.count)
                        if isFinalChunk {
                            // Defer final-chunk drafter injection until after token 0 is emitted to the UI.
                            deferredDFlash2Slice = (Array(tokens[promptOffset..<(promptOffset + count)]), promptOffset)
                        } else {
                            let sliceTokens = Array(tokens[promptOffset..<(promptOffset + count)])
                            let slicePos = (promptOffset..<(promptOffset + count)).map { llama_pos($0) }
                            let rc = sliceTokens.withUnsafeBufferPointer { tBuf in
                                slicePos.withUnsafeBufferPointer { pBuf in
                                    tokai_spec_process(spec, tBuf.baseAddress, pBuf.baseAddress, Int32(count))
                                }
                            }
                            if rc != 0 {
                                releaseDFlash2()
                                Diagnostics.shared.breadcrumb("GGUF DFlash2 disabled · prefill process failed", category: "assistant")
                            }
                        }
                    }
                    promptOffset += count
                }
            }

            for split in checkpointSplits where split.offset > promptOffset && split.offset < tokens.count {
                try prefillRange(upTo: split.offset, computeFinalLogit: false)
                saveCheckpoint(ctx: c, tokens: Array(tokens[0..<split.offset]), slot: split.slot)
            }
            try prefillRange(upTo: tokens.count, computeFinalLogit: true)
            if deferredDFlash2Slice != nil {
                // Keep GPU prefill wait out of decode tok/s timing.
                llama_synchronize(c)
            }

            Diagnostics.shared.breadcrumb(
                "GGUF prefill complete · tokens=\(tokens.count) · reused=\(decodeFrom) · chunks=\(chunkIndex)",
                category: "assistant"
            )
        } else {
            Diagnostics.shared.breadcrumb(
                "GGUF prefill skipped · prefix already resident · tokens=\(tokens.count)",
                category: "assistant"
            )
        }

        let startTime = Date()
        var tokensGenerated = 0
        var pendingUTF8: [UInt8] = []
        var batch = llama_batch_init(1, 0, 1)
        defer { llama_batch_free(batch) }

        if let dflashSpec = dflash2Spec, dflash2DraftMax > 0 {
            let expectedSpecPosMax = llama_pos((deferredDFlash2Slice?.startPos ?? tokens.count) - 1)
            let specAligned = deferredDFlash2Slice?.startPos == 0
                ? true
                : (tokai_spec_pos_max(dflashSpec) == expectedSpecPosMax)
            if specAligned {
                let outcome = try decodeWithDFlash2(
                    spec: dflashSpec,
                    model: m,
                    ctx: c,
                    samplerSpec: spec,
                    promptTokensForBegin: tokens,
                    deferredPrefillSlice: deferredDFlash2Slice,
                    startPast: tokens.count,
                    generationLimit: generationLimit,
                    reuseContext: reuseContext,
                    onToken: onToken
                )
                tokenCache.withLock { state in
                    state.sequence = tokens + outcome.kvDecodedIDs
                    state.usableForContinue = outcome.canContinue
                }
                return GGUFTextResult(
                    tokensPerSecond: Self.tokensPerSec(tokens: outcome.tokensGenerated, start: startTime),
                    hitTokenLimit: outcome.hitTokenLimit,
                    promptTokens: tokens.count,
                    outputTokens: outcome.tokensGenerated
                )
            }
        }

        // --- Speculative MTP decoding (lossless, greedy drafting) ---
        // The shim drives llama.cpp's draft-mtp driver against a sidecar
        // `mtp-*.gguf` (or the model's built-in NextN head) and proposes
        // up to `spec.nMax` tokens per verify step; the target samples and
        // accepts the matching prefix, so output is bit-identical to
        // standard decoding. Disabled cleanly at any step that fails.
        var spec: OpaquePointer?
        var specDraft: [llama_token] = []
        var specDraftPos0: llama_pos = 0
        var specDraftMax = 0
        var specAcceptedTotal = 0
        var specSteps = 0
        defer {
            if let spec { tokai_spec_free(spec) }
        }
        if speculativeMTP, let modelHandle = model, useSpeculativeDecoding {
            spec = try? Self.initSpeculativeMTP(
                model: modelHandle, context: c, draftPath: speculativeSidecarPath,
                nThreads: configuredThreads, nThreadsBatch: configuredThreadsBatch,
                contextSize: configuredContextSize
            )
            if let specHandle = spec {
                specDraftMax = Int(tokai_spec_n_max(specHandle))
                if specDraftMax <= 0 {
                    tokai_spec_free(specHandle)
                    spec = nil
                } else {
                    tokens.withUnsafeBufferPointer { pBuf in
                        tokai_spec_begin(specHandle, pBuf.baseAddress, Int32(tokens.count))
                    }
                    Diagnostics.shared.breadcrumb(
                        "GGUF MTP spec enabled · draft_n_max=\(specDraftMax) · sidecar=\(speculativeSidecarPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "builtin")",
                        category: "assistant"
                    )
                }
            }
        }
        func specProcess(_ batchTokens: [llama_token], _ batchPos: [llama_pos]) {
            guard let specHandle = spec else { return }
            batchTokens.withUnsafeBufferPointer { tBuf in
                batchPos.withUnsafeBufferPointer { pBuf in
                    if tokai_spec_process(specHandle, tBuf.baseAddress, pBuf.baseAddress, Int32(batchTokens.count)) != 0 {
                        tokai_spec_free(specHandle)
                        spec = nil
                        Diagnostics.shared.breadcrumb("GGUF MTP spec disabled · process failed", category: "assistant")
                    }
                }
            }
            if let specHandle = spec, tokai_spec_n_max(specHandle) <= 0 { spec = nil }
        }
        // Feed the prompt through the drafter so its KV mirrors the target.
        if spec != nil {
            var pos = [llama_pos](repeating: 0, count: tokens.count)
            for i in 0..<tokens.count { pos[i] = llama_pos(i) }
            specProcess(tokens, pos)
        }

        var hitTokenLimit = true
        for _ in 0..<generationLimit {
            if cancelFlag.withLock({ $0 }) {
                // Every token here is decoded, so the next prompt can extend it.
                tokenCache.withLock { state in
                    state.sequence = tokens + generatedIDs
                    state.usableForContinue = false
                }
                throw LlamaCppError.cancelled
            }

            // Draft-and-verify: only when a full step can fit in the window.
            if let spec, specDraft.isEmpty, specDraftMax > 0,
               tokens.count + tokensGenerated + specDraftMax + 1 < Int(configuredContextSize) {
                let lastID: llama_token
                let lastPos: llama_pos
                if let prev = generatedIDs.last {
                    lastID = prev
                    lastPos = llama_pos(tokens.count + tokensGenerated - 1)
                } else {
                    lastID = tokens[tokens.count - 1]
                    lastPos = llama_pos(tokens.count - 1)
                }
                var draft = [llama_token](repeating: 0, count: specDraftMax)
                let nDraft = tokai_spec_draft(spec, lastID, llama_pos(lastPos + 1), &draft)
                if nDraft > 0 {
                    specDraft = Array(draft[0..<Int(nDraft)])
                    specDraftPos0 = llama_pos(lastPos + 1)
                }
            }

            if !specDraft.isEmpty {
                // Append [id_last, draft...] to one batch and sample/accept.
                var batchTokens: [llama_token] = []
                var batchPos: [llama_pos] = []
                let lastID: llama_token = generatedIDs.last ?? tokens[tokens.count - 1]
                let lastPos: llama_pos = generatedIDs.last == nil
                    ? llama_pos(tokens.count - 1)
                    : llama_pos(tokens.count + tokensGenerated - 1)
                batchTokens.append(lastID)
                batchPos.append(lastPos)
                for (i, d) in specDraft.enumerated() {
                    batchTokens.append(d)
                    batchPos.append(llama_pos(specDraftPos0 + llama_pos(i)))
                }
                // Verify through the target: sample with the app sampler at
                // each index and accept the matching prefix.
                var accepted: [llama_token] = []
                var mismatchAccepted = false
                var verifyBatch = llama_batch_init(Int32(batchTokens.count), 0, 1)
                defer { llama_batch_free(verifyBatch) }
                verifyBatch.n_tokens = Int32(batchTokens.count)
                for (i, t) in batchTokens.enumerated() {
                    verifyBatch.token[i] = t
                    verifyBatch.pos[i] = batchPos[i]
                    verifyBatch.n_seq_id[i] = 1
                    verifyBatch.seq_id[i]?.pointee = 0
                    verifyBatch.logits[i] = 1
                }
                let status = llama_decode(c, verifyBatch)
                guard status == 0 else {
                    specDraft.removeAll()
                    invalidateTokenCache()
                    throw LlamaCppError.decodeFailed(status)
                }
                specProcess(batchTokens, batchPos)
                specSteps += 1
                // Sample each verify position against the target logits and
                // stop at the first mismatch (greedy app sampler semantics:
                // penalties → top-k → top-p → temp → dist are already in `samp`).
                // Logits index i predicts the token FOLLOWING batchTokens[i],
                // so the draft token d_i (index i+1) is verified by sampling
                // logits[i]. Index 0 (lastID) re-confirms the anchor and is
                // skipped as a comparison.
                for (i, _) in batchTokens.enumerated() {
                    if i + 1 >= batchTokens.count { break }
                    let target = llama_sampler_sample(samp, c, Int32(i))
                    let expected = batchTokens[i + 1]
                    if target == expected {
                        accepted.append(target)
                    } else {
                        // Mismatch at index i: the draft token was rejected,
                        // but `target` is the true sample from the target's
                        // logits at this position (context = lastID + the i
                        // verified tokens before it). Keep KV for positions
                        // < this one (the verified prefix), drop this and
                        // beyond, emit `target` as the normal next token and
                        // tell the drafter the i verified tokens. Mirrors
                        // llama.cpp common/speculative.cpp loop behavior.
                        llama_memory_seq_rm(llama_get_memory(c), 0, batchPos[i + 1], -1)
                        accepted.append(target)
                        tokai_spec_accept(spec, UInt16(i))
                        specAcceptedTotal += i
                        mismatchAccepted = true
                        if let bytes = Self.tokenPieceBytes(vocab: vocab, token: target, special: true) {
                            pendingUTF8.append(contentsOf: bytes)
                            let (piece, tail) = Self.splitCompleteUTF8Prefix(pendingUTF8)
                            pendingUTF8 = tail
                            if !piece.isEmpty { onToken(piece) }
                        }
                        tokensGenerated += 1
                        generatedIDs.append(target)
                        // Mirror the target's KV rollback in the drafter so
                        // its positions stay aligned (keep everything before
                        // the rejected position).
                        _ = tokai_spec_seq_rm(spec, batchPos[i + 1])
                        specDraft.removeAll()
                        if llama_vocab_is_eog(vocab, target) {
                            hitTokenLimit = false
                        }
                        break
                    }
                    if llama_vocab_is_eog(vocab, target) {
                        accepted.append(target)
                        break
                    }
                }
                // Drop EOG tail if the loop closed on it.
                if let last = accepted.last, llama_vocab_is_eog(vocab, last) {
                    accepted.removeLast()
                }
                // Accept into the drafter (all verified, none drafted past
                // a mismatch — the mismatch branch already told the drafter)
                // and stream the accepted tokens.
                if !mismatchAccepted {
                    // accepted holds exactly the verified draft tokens here.
                    tokai_spec_accept(spec, UInt16(max(0, accepted.count)))
                    specAcceptedTotal += max(0, accepted.count)
                }
                var emittedEOG = false
                for t in accepted {
                    if llama_vocab_is_eog(vocab, t) { emittedEOG = true; break }
                    if let bytes = Self.tokenPieceBytes(vocab: vocab, token: t, special: true) {
                        pendingUTF8.append(contentsOf: bytes)
                        let (piece, tail) = Self.splitCompleteUTF8Prefix(pendingUTF8)
                        pendingUTF8 = tail
                        if !piece.isEmpty { onToken(piece) }
                    }
                    tokensGenerated += 1
                    generatedIDs.append(t)
                }
                if emittedEOG { hitTokenLimit = false; specDraft.removeAll(); break }
                // Keep only the still-unverified tail of the draft for the
                // next step (the app re-drafts from the accepted state).
                specDraft.removeAll()
                if accepted.isEmpty {
                    // Mismatch at position 0: nothing accepted; the target
                    // KV was rolled back above. Sample normally this step.
                    continue
                }
                continue
            }

            let tokenID = llama_sampler_sample(samp, c, -1) // also accepts
            if llama_vocab_is_eog(vocab, tokenID) {
                hitTokenLimit = false
                break
            }

            if let bytes = Self.tokenPieceBytes(vocab: vocab, token: tokenID, special: true) {
                pendingUTF8.append(contentsOf: bytes)
                let (piece, tail) = Self.splitCompleteUTF8Prefix(pendingUTF8)
                pendingUTF8 = tail
                if !piece.isEmpty { onToken(piece) }
            }
            tokensGenerated += 1
            generatedIDs.append(tokenID)

            batch.n_tokens = 1
            batch.token[0] = tokenID
            batch.pos[0] = llama_pos(tokens.count + tokensGenerated - 1)
            batch.n_seq_id[0] = 1
            batch.seq_id[0]?.pointee = 0
            batch.logits[0] = 1
            let status = llama_decode(c, batch)
            guard status == 0 else {
                invalidateTokenCache()
                throw LlamaCppError.decodeFailed(status)
            }
            specProcess([tokenID], [llama_pos(tokens.count + tokensGenerated - 1)])
        }
        if spec != nil {
            Diagnostics.shared.breadcrumb(
                "GGUF MTP spec stats · steps=\(specSteps) · accepted=\(specAcceptedTotal) · tokens=\(tokensGenerated)",
                category: "assistant"
            )
        }

        if !pendingUTF8.isEmpty {
            onToken(String(decoding: pendingUTF8, as: UTF8.self))
        }
        tokenCache.withLock { state in
            state.sequence = tokens + generatedIDs
            state.usableForContinue = reuseContext && hitTokenLimit
        }
        return GGUFTextResult(
            tokensPerSecond: Self.tokensPerSec(tokens: tokensGenerated, start: startTime),
            hitTokenLimit: hitTokenLimit,
            promptTokens: tokens.count,
            outputTokens: tokensGenerated
        )
    }

    // MARK: - On-demand multimodal chat

    /// Transforms conversation messages for an `mtmd` multimodal pass,
    /// injecting `marker` once per valid attached image in exact turn order and
    /// stripping any literal `marker` text from user content so `mtmd_tokenize`
    /// never sees a placeholder/bitmap count mismatch.
    static func prepareMultimodalMessages(
        _ messages: [ChatMessage],
        marker: String
    ) -> (messages: [ChatMessage], imageDatas: [Data]) {
        var prepared: [ChatMessage] = []
        var imageDatas: [Data] = []
        prepared.reserveCapacity(messages.count)
        for msg in messages {
            let cleanText = marker.isEmpty
                ? msg.contentForModel
                : msg.contentForModel.replacingOccurrences(of: marker, with: "")
            if msg.role == .user, !msg.imageThumbnails.isEmpty {
                let imgs = msg.imageThumbnails.map(\.data).filter { !$0.isEmpty }
                if !imgs.isEmpty {
                    let markers = Array(repeating: marker, count: imgs.count).joined(separator: "\n")
                    let combined = cleanText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? markers
                        : "\(markers)\n\(cleanText)"
                    imageDatas.append(contentsOf: imgs)
                    var copy = msg
                    copy.modelContent = combined
                    prepared.append(copy)
                    continue
                }
            }
            if cleanText != msg.contentForModel {
                var copy = msg
                copy.modelContent = cleanText
                prepared.append(copy)
            } else {
                prepared.append(msg)
            }
        }
        return (prepared, imageDatas)
    }

    /// Formats a multimodal chat prompt from already-marked messages.
    static func formatMultimodalPrompt(
        messages: [ChatMessage],
        profile: GGUFGenerationProfile,
        template: ChatTemplate,
        enableThinking: Bool
    ) -> String {
        profile.prompt(
            from: messages,
            template: template,
            enableThinking: enableThinking,
            leaveLastAssistantOpen: false
        )
    }

    /// Pure message-pruning decision for a multimodal attempt: when prompt +
    /// reply reserve exceed the context window, drop the oldest non-system turn
    /// (keeping the newest turn intact) or fail once only the newest turn
    /// remains and the prompt alone fills the window.
    enum MultimodalFitDecision: Equatable {
        case fits
        case dropOldestMessage(Int)
        case tooLong
    }

    /// Identity of one tokenized multimodal prompt chunk used to detect a
    /// reusable KV prefix across turns. Text chunks compare by token IDs;
    /// image chunks compare by a content hash plus their position span (which
    /// encodes the encoded resolution/token count).
    struct MultimodalChunkSignature: Equatable {
        enum Kind: Equatable {
            case text([llama_token])
            case image(hash: UInt64)
        }
        let kind: Kind
        let nPos: Int
    }

    /// Cached prompt chunk layout whose prefix is still live in the KV cache.
    struct MultimodalSequenceState: Equatable {
        let projectorPath: String
        let chunks: [MultimodalChunkSignature]
    }

    /// Longest complete-chunk prefix shared by two prompt layouts, plus the
    /// number of KV positions that prefix occupies.
    static func commonMultimodalPrefix(
        cached: [MultimodalChunkSignature],
        current: [MultimodalChunkSignature]
    ) -> (chunks: Int, positions: Int) {
        var chunks = 0
        var positions = 0
        let limit = min(cached.count, current.count)
        while chunks < limit, cached[chunks] == current[chunks] {
            positions += max(0, current[chunks].nPos)
            chunks += 1
        }
        return (chunks, positions)
    }

    private static func imageContentHash(_ data: Data) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in data {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return hash
    }

    /// Builds signatures for every chunk of a tokenized prompt, or nil when
    /// the chunk list is not cacheable (unknown chunk type, image count
    /// mismatch, or null chunk handles).
    static func multimodalChunkSignatures(
        chunks: OpaquePointer?,
        imageDatas: [Data]
    ) -> [MultimodalChunkSignature]? {
        guard let chunks else { return nil }
        let nChunks = Int(mtmd_input_chunks_size(chunks))
        var signatures: [MultimodalChunkSignature] = []
        signatures.reserveCapacity(nChunks)
        var imageOrdinal = 0
        for index in 0..<nChunks {
            guard let chunk = mtmd_input_chunks_get(chunks, index) else { return nil }
            let type = mtmd_input_chunk_get_type(chunk)
            let nPos = Int(mtmd_input_chunk_get_n_pos(chunk))
            if type == MTMD_INPUT_CHUNK_TYPE_TEXT {
                var count = 0
                let tokensPtr = mtmd_input_chunk_get_tokens_text(chunk, &count)
                let tokens: [llama_token]
                if let tokensPtr {
                    tokens = Array(UnsafeBufferPointer(start: tokensPtr, count: count))
                } else {
                    tokens = []
                }
                signatures.append(MultimodalChunkSignature(kind: .text(tokens), nPos: nPos))
            } else if type == MTMD_INPUT_CHUNK_TYPE_IMAGE, imageOrdinal < imageDatas.count {
                signatures.append(MultimodalChunkSignature(
                    kind: .image(hash: imageContentHash(imageDatas[imageOrdinal])),
                    nPos: nPos
                ))
                imageOrdinal += 1
            } else {
                return nil
            }
        }
        guard imageOrdinal == imageDatas.count else { return nil }
        return signatures
    }

    static func multimodalFitDecision(
        roles: [ChatMessage.Role],
        promptTokens: Int,
        configuredContextSize: Int,
        maxTokens: Int
    ) -> MultimodalFitDecision {
        let minReplyReserve = min(max(64, min(maxTokens, 256)), configuredContextSize / 4)
        if promptTokens + minReplyReserve + 1 > configuredContextSize {
            if let idx = roles.firstIndex(where: { $0 != .system }), idx + 1 < roles.count {
                return .dropOldestMessage(idx)
            }
            if promptTokens + 1 >= configuredContextSize {
                return .tooLong
            }
        }
        return .fits
    }

    /// Runs a multi-turn chat request that carries attached user images
    /// directly through this GGUF model's companion `mmproj` projector. The
    /// projector is loaded on first use and cached across consecutive image
    /// turns while live headroom covers the app reserve plus its own footprint;
    /// it is freed before token decoding when headroom is tight (or on a failed
    /// turn), so low-headroom decodes and pure-text turns keep zero extra
    /// projector residency.
    func generateMultimodal(
        messages: [ChatMessage],
        profile: GGUFGenerationProfile,
        template: ChatTemplate,
        enableThinking: Bool,
        maxTokens: Int,
        sampler spec: GGUFSamplerSpec = .init(),
        onToken: @escaping (String) -> Void
    ) throws -> GGUFTextResult {
        guard miniCPMText == nil, let m = model, let c = ctx else {
            throw LlamaCppError.contextInitFailed
        }
        guard let mmprojPath = onDemandMmprojPathState.withLock({ $0 }) else {
            throw LlamaCppError.visionUnsupported
        }
        let acquired = textGenerationActive.withLock { active -> Bool in
            guard !active else { return false }
            active = true
            return true
        }
        guard acquired else { throw LlamaCppError.generationInProgress }
        defer { textGenerationActive.withLock { $0 = false } }
        cancelFlag.withLock { $0 = false }
        // Detach the previous turn's reusable chunk layout for comparison and
        // clear it up front; a new layout is recorded only after this turn's
        // prompt evaluation and decode both succeed.
        let previousSequence = multimodalSequence.withLock { state -> MultimodalSequenceState? in
            let previous = state
            state = nil
            return previous
        }

        let projectorBytes = Int64(
            (try? URL(fileURLWithPath: mmprojPath).resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        )
        var evaluationCompleted = false
        defer {
            // A failed or cancelled turn releases the cached projector; a
            // completed evaluation keeps it only when headroom still allows.
            if evaluationCompleted {
                trimCachedOnDemandProjector(projectorBytes: projectorBytes)
            } else {
                freeCachedOnDemandProjector()
            }
        }

        // Reuse a cached projector for this path only while headroom still
        // covers the app reserve; otherwise release it first so the live
        // admission gate below sees the freed bytes.
        var cachedProjector: OpaquePointer? = onDemandProjectorCache.withLock { state in
            guard let state, state.path == mmprojPath else { return nil }
            return state.ctx
        }
        if cachedProjector != nil,
           MemoryAdvisor.availableMemoryForModel < MemoryAdvisor.loadHeadroomReserve {
            freeCachedOnDemandProjector()
            cachedProjector = nil
        }
        let availableBefore = MemoryAdvisor.availableMemoryForModel
        if cachedProjector == nil {
            guard AssistantVisionPolicy.canLoadGGUFProjectorOnDemand(
                projectorBytes: projectorBytes,
                availableBytes: availableBefore,
                contextSize: Int(configuredContextSize)
            ) else {
                let needed = AssistantVisionPolicy.requiredGGUFProjectorBytes(projectorBytes: projectorBytes)
                throw LlamaCppError.visionMemoryUnavailable(needed, availableBefore)
            }
        }
        if cancelFlag.withLock({ $0 }) { throw LlamaCppError.cancelled }

        // Load the projector on demand (Metal when the LLM is on GPU, with CPU
        // fallback if Metal allocation is tight). No warmup pass: we encode
        // the real user image(s) immediately.
        func openProjector(useGPU: Bool) -> OpaquePointer? {
            var params = mtmd_context_params_default()
            params.use_gpu = useGPU
            params.print_timings = false
            params.n_threads = configuredThreads
            params.image_marker = nil
            params.media_marker = mtmd_default_marker()
            params.warmup = false
            return mtmd_init_from_file(mmprojPath, m, params)
        }
        if let cached = cachedProjector {
            guard mtmd_support_vision(cached) else {
                freeCachedOnDemandProjector()
                onDemandMmprojPathState.withLock { $0 = nil }
                throw LlamaCppError.visionUnsupported
            }
        } else {
            freeCachedOnDemandProjector()
            var activeMtmd = openProjector(useGPU: usesGPU)
            if activeMtmd == nil, usesGPU {
                Diagnostics.shared.breadcrumb(
                    "GGUF on-demand mmproj Metal init failed — retrying on CPU",
                    category: "assistant"
                )
                activeMtmd = openProjector(useGPU: false)
            }
            guard let created = activeMtmd else {
                throw LlamaCppError.mmprojLoadFailed(mmprojPath)
            }
            guard mtmd_support_vision(created) else {
                mtmd_free(created)
                onDemandMmprojPathState.withLock { $0 = nil }
                throw LlamaCppError.visionUnsupported
            }
            onDemandProjectorCache.withLock { $0 = CachedOnDemandProjector(path: mmprojPath, ctx: created) }
            cachedProjector = created
        }
        guard let initialMtmd = cachedProjector else {
            throw LlamaCppError.mmprojLoadFailed(mmprojPath)
        }
        if cancelFlag.withLock({ $0 }) { throw LlamaCppError.cancelled }

        let marker = String(cString: mtmd_get_marker(initialMtmd))

        // Tokenize and progressively drop oldest non-system turns if prompt +
        // image embeddings exceed the context window. Always preserve the
        // system prompt (if any) and the newest user turn.
        var workingMessages = messages
        var evaluatedPast: llama_pos = 0
        var promptTokenCount = 0
        var promptChunkSignatures: [MultimodalChunkSignature]?

        while true {
            if cancelFlag.withLock({ $0 }) { throw LlamaCppError.cancelled }
            let prepared = Self.prepareMultimodalMessages(workingMessages, marker: marker)
            let formattedPrompt: String
            if usesSmolVLMTemplate,
               let embedded = Self.applyMultiTurnChatTemplate(model: m, messages: prepared.messages) {
                formattedPrompt = embedded
            } else {
                formattedPrompt = Self.formatMultimodalPrompt(
                    messages: prepared.messages,
                    profile: profile,
                    template: template,
                    enableThinking: enableThinking
                )
            }

            var bitmaps: [OpaquePointer?] = []
            bitmaps.reserveCapacity(prepared.imageDatas.count)
            defer {
                for b in bitmaps {
                    if let b { mtmd_bitmap_free(b) }
                }
            }
            for data in prepared.imageDatas {
                guard let image = UIImage(data: data) else { throw LlamaCppError.bitmapInitFailed }
                let rgb = try Self.makeRGBBitmap(from: image)
                let handle: OpaquePointer? = rgb.rgb.withUnsafeBufferPointer { buf -> OpaquePointer? in
                    guard let base = buf.baseAddress else { return nil }
                    return mtmd_bitmap_init(UInt32(rgb.width), UInt32(rgb.height), base)
                }
                guard let handle else { throw LlamaCppError.bitmapInitFailed }
                bitmaps.append(handle)
            }

            let chunks = try tokenizeMultimodal(initialMtmd, prompt: formattedPrompt, bitmaps: bitmaps)
            defer { mtmd_input_chunks_free(chunks) }

            let nTokens = Int(mtmd_helper_get_n_tokens(chunks))
            switch Self.multimodalFitDecision(
                roles: workingMessages.map(\.role),
                promptTokens: nTokens,
                configuredContextSize: Int(configuredContextSize),
                maxTokens: maxTokens
            ) {
            case .fits:
                break
            case .dropOldestMessage(let idx):
                workingMessages.remove(at: idx)
                continue
            case .tooLong:
                throw LlamaCppError.promptTooLong(nTokens)
            }

            if cancelFlag.withLock({ $0 }) { throw LlamaCppError.cancelled }

            // Detect whether the leading complete chunks of this prompt match
            // the previous image turn's cached chunk layout. Standard-profile
            // models support partial KV rollback, so matching chunks (often
            // every earlier image chunk) can be kept and only the new suffix
            // evaluated, skipping repeated vision-tower encodes.
            let signatures = Self.multimodalChunkSignatures(chunks: chunks, imageDatas: prepared.imageDatas)
            let allowPrefixReuse = profile == .standard && !usesQwen4VisionTemplate && signatures != nil
            let evalBatch = Int32(min(512, max(64, configuredPrefillBatchSize)))
            var reusedPrefix = false
            var dflash2Aligned = dflash2Spec != nil
            var nPast: llama_pos = 0

            if allowPrefixReuse, let signatures,
               let cached = previousSequence,
               cached.projectorPath == mmprojPath,
               !cached.chunks.isEmpty {
                let prefix = Self.commonMultimodalPrefix(cached: cached.chunks, current: signatures)
                let nChunks = Int(mtmd_input_chunks_size(chunks))
                let draftOK: Bool = {
                    guard let spec = dflash2Spec else { return true }
                    return tokai_spec_pos_max(spec) >= llama_pos(prefix.positions - 1)
                        && tokai_spec_seq_rm(spec, llama_pos(prefix.positions)) == 0
                }()
                if draftOK, prefix.chunks > 0, prefix.positions > 0, prefix.chunks < nChunks,
                   llama_memory_seq_rm(llama_get_memory(c), 0, llama_pos(prefix.positions), -1) {
                    invalidateTokenCache()
                    nPast = llama_pos(prefix.positions)
                    if let spec = dflash2Spec {
                        let chunkResult = evalChunksWithDFlash2(
                            mc: initialMtmd, c: c, chunks: chunks, spec: spec,
                            startChunk: prefix.chunks, startPast: nPast, evalBatch: evalBatch
                        )
                        if chunkResult.status == 0 {
                            nPast = chunkResult.nPast
                            dflash2Aligned = chunkResult.aligned
                            reusedPrefix = true
                            Diagnostics.shared.breadcrumb(
                                "GGUF multimodal prefix reuse · chunks=\(prefix.chunks)/\(nChunks) · kvPositions=\(prefix.positions) · promptTokens=\(nTokens)",
                                category: "assistant"
                            )
                        } else {
                            Diagnostics.shared.breadcrumb(
                                "GGUF multimodal prefix reuse failed (status=\(chunkResult.status)) — full prefill",
                                category: "assistant"
                            )
                        }
                    } else {
                        var evalOK = true
                        var evalStatus: Int32 = 0
                        for index in prefix.chunks..<nChunks {
                            guard let chunk = mtmd_input_chunks_get(chunks, index) else {
                                evalOK = false
                                evalStatus = -1
                                break
                            }
                            let isLast = index == nChunks - 1
                            // Pass the starting position by value and a separate
                            // inout result so the C call never aliases one variable
                            // (text chunks accumulate into new_n_past; image chunks
                            // assign it from n_past).
                            let startPast = nPast
                            var newPast = nPast
                            let status = mtmd_helper_eval_chunk_single(
                                initialMtmd,
                                c,
                                chunk,
                                startPast,
                                /* seq_id */ 0,
                                evalBatch,
                                /* logits_last */ isLast,
                                &newPast
                            )
                            if status != 0 {
                                evalOK = false
                                evalStatus = status
                                break
                            }
                            nPast = newPast
                        }
                        if evalOK {
                            reusedPrefix = true
                            Diagnostics.shared.breadcrumb(
                                "GGUF multimodal prefix reuse · chunks=\(prefix.chunks)/\(nChunks) · kvPositions=\(prefix.positions) · promptTokens=\(nTokens)",
                                category: "assistant"
                            )
                        } else {
                            Diagnostics.shared.breadcrumb(
                                "GGUF multimodal prefix reuse failed (status=\(evalStatus)) — full prefill",
                                category: "assistant"
                            )
                        }
                    }
                }
            }

            if !reusedPrefix {
                llama_memory_clear(llama_get_memory(c), false)
                if let spec = dflash2Spec { tokai_spec_clear(spec) }
                invalidateTokenCache()
                var freshPast: llama_pos = 0
                if let spec = dflash2Spec {
                    let chunkResult = evalChunksWithDFlash2(
                        mc: initialMtmd, c: c, chunks: chunks, spec: spec,
                        startChunk: 0, startPast: 0, evalBatch: evalBatch
                    )
                    guard chunkResult.status == 0 else {
                        throw LlamaCppError.decodeFailed(chunkResult.status)
                    }
                    freshPast = chunkResult.nPast
                    dflash2Aligned = chunkResult.aligned
                } else {
                    let evalStatus = mtmd_helper_eval_chunks(
                        initialMtmd,
                        c,
                        chunks,
                        /* n_past */ 0,
                        /* seq_id */ 0,
                        /* n_batch */ evalBatch,
                        /* logits_last */ true,
                        &freshPast
                    )
                    guard evalStatus == 0 else {
                        throw LlamaCppError.decodeFailed(evalStatus)
                    }
                }
                nPast = freshPast
            }
            evaluatedPast = nPast
            promptTokenCount = nTokens
            promptChunkSignatures = allowPrefixReuse ? signatures : nil
            _ = dflash2Aligned
            break
        }

        // All image embeddings now live in the LLM's KV cache. Keep the cached
        // projector only when live headroom still covers the app reserve plus
        // its footprint; otherwise free it before token decoding starts.
        evaluationCompleted = true
        trimCachedOnDemandProjector(projectorBytes: projectorBytes)

        if cancelFlag.withLock({ $0 }) { throw LlamaCppError.cancelled }

        // Build per-request sampler chain matching `generateText`.
        guard let samp = llama_sampler_chain_init(llama_sampler_chain_default_params()) else {
            throw LlamaCppError.samplerInitFailed
        }
        defer { llama_sampler_free(samp) }
        addTextOnlyBias(samp, model: m)
        if spec.repetitionPenalty != 1.0 {
            llama_sampler_chain_add(samp, llama_sampler_init_penalties(
                llama_vocab_n_tokens(llama_model_get_vocab(m)), Self.repetitionWindow,
                spec.repetitionPenalty, 0.0, 0.0
            ))
        }
        if spec.topK > 0 {
            llama_sampler_chain_add(samp, llama_sampler_init_top_k(spec.topK))
        }
        llama_sampler_chain_add(samp, llama_sampler_init_top_p(spec.topP, 1))
        llama_sampler_chain_add(samp, llama_sampler_init_temp(spec.temperature))
        llama_sampler_chain_add(samp, llama_sampler_init_dist(spec.seed ?? LLAMA_DEFAULT_SEED))

        let startTime = Date()
        var tokensGenerated = 0
        var nPast = evaluatedPast
        let vocab = llama_model_get_vocab(m)
        var batch = llama_batch_init(1, 0, 1)
        defer { llama_batch_free(batch) }
        var pendingUTF8: [UInt8] = []

        let remainingSlots = max(0, Int(configuredContextSize) - Int(nPast))
        let decodeLimit = min(maxTokens, remainingSlots)
        var hitTokenLimit = decodeLimit > 0

        if let dflashSpec = dflash2Spec, dflash2DraftMax > 0, decodeLimit > 0,
           tokai_spec_pos_max(dflashSpec) == llama_pos(nPast - 1) {
            let outcome = try decodeWithDFlash2(
                spec: dflashSpec,
                model: m,
                ctx: c,
                samplerSpec: spec,
                promptTokensForBegin: nil,
                startPast: Int(nPast),
                generationLimit: decodeLimit,
                reuseContext: false,
                onToken: onToken
            )
            if let promptChunkSignatures {
                multimodalSequence.withLock { state in
                    state = MultimodalSequenceState(projectorPath: mmprojPath, chunks: promptChunkSignatures)
                }
            }
            return GGUFTextResult(
                tokensPerSecond: Self.tokensPerSec(tokens: outcome.tokensGenerated, start: startTime),
                hitTokenLimit: outcome.hitTokenLimit,
                promptTokens: promptTokenCount,
                outputTokens: outcome.tokensGenerated
            )
        }

        for _ in 0..<decodeLimit {
            if cancelFlag.withLock({ $0 }) {
                throw LlamaCppError.cancelled
            }
            let tokenID = llama_sampler_sample(samp, c, -1) // also accepts
            if llama_vocab_is_eog(vocab, tokenID) {
                hitTokenLimit = false
                break
            }
            if let bytes = Self.tokenPieceBytes(vocab: vocab, token: tokenID, special: true) {
                pendingUTF8.append(contentsOf: bytes)
                let (piece, tail) = Self.splitCompleteUTF8Prefix(pendingUTF8)
                pendingUTF8 = tail
                if !piece.isEmpty { onToken(piece) }
            }
            tokensGenerated += 1
            if Int(nPast) + 1 >= Int(configuredContextSize) {
                break
            }

            batch.n_tokens = 1
            batch.token[0] = tokenID
            batch.pos[0] = nPast
            batch.n_seq_id[0] = 1
            batch.seq_id[0]?.pointee = 0
            batch.logits[0] = 1
            let decRet = llama_decode(c, batch)
            if decRet != 0 {
                throw LlamaCppError.decodeFailed(decRet)
            }
            nPast += 1
        }

        if !pendingUTF8.isEmpty {
            let tail = String(decoding: pendingUTF8, as: UTF8.self)
            pendingUTF8.removeAll()
            if !tail.isEmpty { onToken(tail) }
        }

        // Record the successfully evaluated chunk layout so the next
        // image-bearing turn can reuse matching leading chunks from the KV.
        if let promptChunkSignatures {
            multimodalSequence.withLock { state in
                state = MultimodalSequenceState(projectorPath: mmprojPath, chunks: promptChunkSignatures)
            }
        }

        return GGUFTextResult(
            tokensPerSecond: Self.tokensPerSec(tokens: tokensGenerated, start: startTime),
            hitTokenLimit: hitTokenLimit,
            promptTokens: promptTokenCount,
            outputTokens: tokensGenerated
        )
    }

    // MARK: - Liquid's engine (LFM3-1.7B)

    /// The engine and the GGUF's tokenizer, or nil to load the model with llama.cpp.
    private static func openLiquid(
        llmPath: String, drafterPath: String?, contextSize: UInt32, growth: ContextGrowth?
    ) -> (LiquidTextEngine, OpaquePointer)? {
        guard LiquidTextEngine.matches(modelPath: llmPath, drafterPath: drafterPath) else { return nil }
        var params = llama_model_default_params()
        params.vocab_only = true
        params.n_gpu_layers = 0
        guard let tokenizer = llama_model_load_from_file(llmPath, params) else { return nil }
        let vocab = llama_model_get_vocab(tokenizer)
        let context = growth.map {
            GGUFGenerationProfile.adaptiveContextTokens(
                baseline: Int(contextSize), trained: Int($0.ceiling), kvBytesPerToken: LiquidTextEngine.kvBytesPerToken,
                kvBudgetBytes: $0.kvBudgetBytes, ceiling: Int($0.ceiling))
        } ?? Int(contextSize)
        let engine = LiquidTextEngine.open(modelPath: llmPath, drafterPath: drafterPath, contextSize: context) { engine in
            // Counting on is certain for the model. On a GPU whose tensor units give other results than the A19's
            // the engine reports no error and prints noise, so this is what keeps noise out of a chat.
            guard let prompt = tokenize((1...20).map(String.init).joined(separator: ", ") + ",", vocab: vocab) else { return false }
            var bytes: [UInt8] = []
            let stats = try? engine.run(prompt, limit: 24, eos: llama_vocab_eos(vocab), sampling: .greedy) { token in
                if token >= 0 { bytes += tokenPieceBytes(vocab: vocab, token: token, special: true) ?? [] }
                return false
            }
            return stats != nil && String(decoding: bytes, as: UTF8.self).contains("22, 23")
        }
        guard let engine else {
            llama_model_free(tokenizer)
            return nil
        }
        return (engine, tokenizer)
    }

    /// Generates on Liquid's engine, which finds the prefix shared with the last prompt itself.
    /// The caller holds the `textGenerationActive` gate.
    private func runLiquid(
        _ engine: LiquidTextEngine, tokens: [llama_token], limit: Int, sampler spec: GGUFSamplerSpec,
        vocab: OpaquePointer?, onToken: @escaping (String) -> Void
    ) throws -> GGUFTextResult {
        var generated: [llama_token] = []
        var pendingUTF8: [UInt8] = []
        var pacer = LiquidTextEngine.FramePacer()
        var ended = false, cancelled = false
        let stats: lfm_stats
        do {
            stats = try engine.run(
                tokens, limit: limit, eos: llama_vocab_eos(vocab), sampling: LiquidTextEngine.sampling(spec)
            ) { [cancelFlag] token in
                if cancelFlag.withLock({ $0 }) { cancelled = true; return true }
                guard token >= 0 else { return false }
                if llama_vocab_is_eog(vocab, token) { ended = true; return true }
                generated.append(token)
                if let bytes = Self.tokenPieceBytes(vocab: vocab, token: token, special: true) {
                    pendingUTF8.append(contentsOf: bytes)
                    let (piece, tail) = Self.splitCompleteUTF8Prefix(pendingUTF8)
                    pendingUTF8 = tail
                    if let text = pacer.add(piece) { onToken(text) }
                }
                return generated.count >= limit
            }
        } catch {
            invalidateTokenCache()
            Diagnostics.shared.error("Liquid engine failed · \(error.localizedDescription)", category: "assistant")
            throw LlamaCppError.decodeFailed(-1)
        }
        tokenCache.withLock { state in
            state.sequence = tokens + generated
            state.usableForContinue = !ended && !cancelled
        }
        let rest = pacer.take() + (cancelled ? "" : String(decoding: pendingUTF8, as: UTF8.self))
        if !rest.isEmpty { onToken(rest) }
        if cancelled { throw LlamaCppError.cancelled }
        // The prefill makes the first token, so it is not part of the decode rate.
        let rate = stats.decode_ms > 0 ? Double(max(0, stats.tokens - 1)) / stats.decode_ms * 1_000 : 0
        Diagnostics.shared.breadcrumb(
            "Liquid engine · prompt=\(stats.prompt_tokens) · reused=\(stats.reused_tokens) · prefillMs=\(Int(stats.prefill_ms)) · tokens=\(stats.tokens) · decodeMs=\(Int(stats.decode_ms)) · gpuMs=\(Int(stats.gpu_ms)) · cycles=\(stats.cycles) · accepted=\(stats.accepted)",
            category: "assistant"
        )
        return GGUFTextResult(
            tokensPerSecond: rate, hitTokenLimit: !ended, promptTokens: tokens.count, outputTokens: generated.count)
    }

    private func continueLiquid(
        _ engine: LiquidTextEngine, maxTokens: Int, sampler spec: GGUFSamplerSpec, onToken: @escaping (String) -> Void
    ) throws -> GGUFTextResult {
        let acquired = textGenerationActive.withLock { active -> Bool in
            guard !active else { return false }
            active = true
            return true
        }
        guard acquired else { throw LlamaCppError.generationInProgress }
        defer { textGenerationActive.withLock { $0 = false } }
        cancelFlag.withLock { $0 = false }
        let prior = tokenCache.withLock { state -> [llama_token] in
            guard state.usableForContinue else { return [] }
            state.usableForContinue = false
            return state.sequence
        }
        guard !prior.isEmpty, let model else { throw LlamaCppError.contextInitFailed }
        let limit = GGUFPrefixCache.continuationLimit(
            contextSize: contextSize, cachedTokenCount: prior.count, requested: maxTokens)
        guard limit > 0 else { throw LlamaCppError.promptTooLong(prior.count) }
        return try runLiquid(
            engine, tokens: prior, limit: limit, sampler: spec, vocab: llama_model_get_vocab(model), onToken: onToken)
    }

    private func prewarmLiquid(_ engine: LiquidTextEngine, prefix: String) -> Bool {
        let acquired = textGenerationActive.withLock { active -> Bool in
            guard !active else { return false }
            active = true
            return true
        }
        guard acquired else { return Self.prewarmSkipped("context busy") }
        defer { textGenerationActive.withLock { $0 = false } }
        guard let model, let tokens = Self.tokenize(prefix, vocab: llama_model_get_vocab(model)),
              tokens.count >= 16, tokens.count + 256 < contextSize else {
            return Self.prewarmSkipped("prefix out of bounds")
        }
        // A chat that starts with this prefix is warmer than the prefix alone.
        if tokenCache.withLock({ $0.sequence.starts(with: tokens) }) { return true }
        invalidateTokenCache()
        var stopped = false
        let stats = try? engine.run(tokens, limit: 0, eos: -1, sampling: .greedy) { [prewarmCancelFlag, cancelFlag] _ in
            stopped = Task.isCancelled || prewarmCancelFlag.withLock { $0 } || cancelFlag.withLock { $0 }
            return stopped
        }
        guard let stats, !stopped else { return Self.prewarmSkipped(stopped ? "cancelled" : "engine failed") }
        tokenCache.withLock { $0.sequence = tokens }
        Diagnostics.shared.breadcrumb(
            "Liquid engine prewarm · tokens=\(tokens.count) · reused=\(stats.reused_tokens) · ms=\(Int(stats.prefill_ms))",
            category: "assistant"
        )
        return true
    }

    /// Resume decoding from the KV left by the last `generateText` that hit
    /// the output budget. Compact / recreate runtimes never expose this.
    func continueText(
        maxTokens: Int,
        sampler spec: GGUFSamplerSpec = .init(),
        onToken: @escaping (String) -> Void
    ) throws -> GGUFTextResult {
        if let liquid { return try continueLiquid(liquid, maxTokens: maxTokens, sampler: spec, onToken: onToken) }
        guard mtmdCtx == nil, let m = model, let c = ctx else {
            throw LlamaCppError.contextInitFailed
        }
        let acquired = textGenerationActive.withLock { active -> Bool in
            guard !active else { return false }
            active = true
            return true
        }
        guard acquired else { throw LlamaCppError.generationInProgress }
        defer { textGenerationActive.withLock { $0 = false } }
        cancelFlag.withLock { $0 = false }
        freeCachedOnDemandProjector()
        multimodalSequence.withLock { $0 = nil }
        let limit = contextSize
        let priorSequence = tokenCache.withLock { state -> [llama_token]? in
            guard state.usableForContinue, !state.sequence.isEmpty,
                  state.sequence.count + 1 < limit else { return nil }
            state.usableForContinue = false
            return state.sequence
        }
        guard let priorSequence else {
            throw LlamaCppError.contextInitFailed
        }

        guard let samp = llama_sampler_chain_init(llama_sampler_chain_default_params()) else {
            throw LlamaCppError.samplerInitFailed
        }
        defer { llama_sampler_free(samp) }
        addTextOnlyBias(samp, model: m)
        if spec.repetitionPenalty != 1.0 {
            llama_sampler_chain_add(samp, llama_sampler_init_penalties(
                llama_vocab_n_tokens(llama_model_get_vocab(m)), Self.repetitionWindow,
                spec.repetitionPenalty, 0.0, 0.0
            ))
        }
        if spec.topK > 0 {
            llama_sampler_chain_add(samp, llama_sampler_init_top_k(spec.topK))
        }
        llama_sampler_chain_add(samp, llama_sampler_init_top_p(spec.topP, 1))
        llama_sampler_chain_add(samp, llama_sampler_init_temp(spec.temperature))
        llama_sampler_chain_add(samp, llama_sampler_init_dist(spec.seed ?? LLAMA_DEFAULT_SEED))

        for token in priorSequence.suffix(Int(Self.repetitionWindow)) {
            llama_sampler_accept(samp, token)
        }

        let vocab = llama_model_get_vocab(m)
        let promptTokenCount = priorSequence.count
        let generationLimit = GGUFPrefixCache.continuationLimit(
            contextSize: Int(configuredContextSize),
            cachedTokenCount: promptTokenCount,
            requested: maxTokens
        )
        guard generationLimit > 0 else { throw LlamaCppError.promptTooLong(promptTokenCount) }

        Diagnostics.shared.breadcrumb(
            "GGUF continue · n_past=\(promptTokenCount) · limit=\(generationLimit)",
            category: "assistant"
        )

        let startTime = Date()
        var tokensGenerated = 0
        var pendingUTF8: [UInt8] = []
        var batch = llama_batch_init(1, 0, 1)
        defer { llama_batch_free(batch) }

        if let dflashSpec = dflash2Spec, dflash2DraftMax > 0,
           tokai_spec_pos_max(dflashSpec) == llama_pos(priorSequence.count - 1) {
            let outcome = try decodeWithDFlash2(
                spec: dflashSpec,
                model: m,
                ctx: c,
                samplerSpec: spec,
                promptTokensForBegin: priorSequence,
                startPast: priorSequence.count,
                generationLimit: generationLimit,
                reuseContext: true,
                repetitionHistory: Array(priorSequence.suffix(Int(Self.repetitionWindow))),
                onToken: onToken
            )
            tokenCache.withLock { state in
                state.sequence = priorSequence + outcome.kvDecodedIDs
                state.usableForContinue = outcome.canContinue
            }
            return GGUFTextResult(
                tokensPerSecond: Self.tokensPerSec(tokens: outcome.tokensGenerated, start: startTime),
                hitTokenLimit: outcome.hitTokenLimit,
                promptTokens: priorSequence.count,
                outputTokens: outcome.tokensGenerated
            )
        }
        var generatedIDs: [llama_token] = []
        var hitTokenLimit = true
        for _ in 0..<generationLimit {
            if cancelFlag.withLock({ $0 }) {
                invalidateTokenCache()
                throw LlamaCppError.cancelled
            }
            let tokenID = llama_sampler_sample(samp, c, -1) // also accepts
            if llama_vocab_is_eog(vocab, tokenID) {
                hitTokenLimit = false
                break
            }
            if let bytes = Self.tokenPieceBytes(vocab: vocab, token: tokenID, special: true) {
                pendingUTF8.append(contentsOf: bytes)
                let (piece, tail) = Self.splitCompleteUTF8Prefix(pendingUTF8)
                pendingUTF8 = tail
                if !piece.isEmpty { onToken(piece) }
            }
            tokensGenerated += 1
            generatedIDs.append(tokenID)
            batch.n_tokens = 1
            batch.token[0] = tokenID
            // `tokensGenerated` was just incremented, so it already counts the
            // token being decoded; the position is the count of tokens that
            // precede it (matches the continueText path's `… - 1` above and
            // the prefill's absolute 0…count-1 positions).
            batch.pos[0] = llama_pos(
                GGUFPrefixCache.continuationDecodePosition(
                    cachedTokenCount: promptTokenCount,
                    generatedSinceResume: tokensGenerated - 1
                )
            )
            batch.n_seq_id[0] = 1
            batch.seq_id[0]?.pointee = 0
            batch.logits[0] = 1
            let status = llama_decode(c, batch)
            guard status == 0 else {
                invalidateTokenCache()
                throw LlamaCppError.decodeFailed(status)
            }
        }
        if !pendingUTF8.isEmpty {
            onToken(String(decoding: pendingUTF8, as: UTF8.self))
        }
        tokenCache.withLock { state in
            state.sequence = priorSequence + generatedIDs
            state.usableForContinue = hitTokenLimit
        }
        return GGUFTextResult(
            tokensPerSecond: Self.tokensPerSec(tokens: tokensGenerated, start: startTime),
            hitTokenLimit: hitTokenLimit,
            promptTokens: promptTokenCount,
            outputTokens: tokensGenerated
        )
    }

    // MARK: - Describe

    /// Encode the image, prepend the prompt, stream tokens via
    /// `onToken`, finish via `onComplete(tokensPerSec)`. Cancellable
    /// via `cancelCurrent()`. On error, throws and `onComplete`
    /// is NOT called.
    func describe(
        image: UIImage,
        prompt: String,
        maxTokens: Int = 256,
        onToken: @escaping (String) -> Void,
        onComplete: @escaping (Double) -> Void
    ) throws {
        guard let mc = mtmdCtx, let c = ctx, let samp = sampler, let m = model else {
            throw LlamaCppError.contextInitFailed
        }
        cancelFlag.withLock { $0 = false }

        // Reset the KV cache from the previous describe() call. mtmd_helper_
        // eval_chunks below feeds tokens starting at n_past = 0, but llama_
        // decode tracks the highest position it saw for each sequence and
        // refuses to accept a batch whose starting position isn't
        // (last_pos + 1). Without this clear, the second call fails with:
        //   "init: the tokens of sequence 0 in the input batch have
        //    inconsistent sequence positions … X = N, Y = 0"
        // and the caller is forced to tear down and reload the whole 780+ MB
        // model just to get a working context — observed in the crash log
        // before this fix. data: false drops only the position-tracking
        // metadata; the underlying KV tensor storage is reused.
        llama_memory_clear(llama_get_memory(c), false)
        if let spec = dflash2Spec { tokai_spec_clear(spec) }
        // The long-lived sampler's repetition window must not carry the
        // previous caption into this one.
        llama_sampler_reset(samp)
        invalidateTokenCache()

        // 1. Convert UIImage → RGB-packed bytes for mtmd_bitmap.
        let bitmap = try Self.makeRGBBitmap(from: image)
        let mtmdBitmap: OpaquePointer? = bitmap.rgb.withUnsafeBufferPointer { buf -> OpaquePointer? in
            guard let base = buf.baseAddress else { return nil }
            return mtmd_bitmap_init(UInt32(bitmap.width), UInt32(bitmap.height), base)
        }
        guard let mb = mtmdBitmap else { throw LlamaCppError.bitmapInitFailed }
        defer { mtmd_bitmap_free(mb) }

        // 2. Build a chat-template-shaped prompt with the media marker
        //    mtmd will replace with image-token placeholders during
        //    tokenize. SmolVLM2's GGUF weights carry a chat template
        //    (`<|im_start|>User: ...<end_of_utterance>\nAssistant:`).
        //    Feeding only "<__media__>\n<prompt>" used to limp along, but
        //    newer mtmd/template handling expects the real role wrapper.
        let marker = String(cString: mtmd_get_marker(mc))
        let fullPrompt: String
        if usesLFM3VisionTemplate {
            fullPrompt = LFM3Catalog.visionPrompt(prompt, marker: marker)
        } else if usesQwen4VisionTemplate {
            fullPrompt = Qwen4Catalog.visionPrompt(prompt, marker: marker)
        } else if usesMiniCPMInstructTemplate {
            fullPrompt = MiniCPMV47Catalog.instructVisionPrompt(prompt, marker: marker)
        } else {
            fullPrompt = Self.formatPrompt(prompt, marker: marker, model: m)
        }

        // 3. Tokenize text + bitmap into a chunks list.
        let chunks = try tokenizeMultimodal(mc, prompt: fullPrompt, bitmaps: [mb])
        defer { mtmd_input_chunks_free(chunks) }
        try evalAndGenerate(chunks: chunks, mc: mc, c: c, samp: samp, m: m, maxTokens: maxTokens,
                            onToken: onToken, onComplete: onComplete)
    }

    /// Text plus media into a chunk list the caller frees.
    private func tokenizeMultimodal(_ mc: OpaquePointer, prompt: String, bitmaps: [OpaquePointer?]) throws -> OpaquePointer? {
        let chunks = mtmd_input_chunks_init()
        let tokenizeStatus: Int32 = prompt.withCString { cstr -> Int32 in
            var inputText = mtmd_input_text()
            inputText.text = cstr
            inputText.text_len = strlen(cstr)
            inputText.add_special = true
            inputText.parse_special = true
            var media = bitmaps
            return media.withUnsafeMutableBufferPointer { bp -> Int32 in
                mtmd_tokenize(mc, chunks, &inputText, bp.baseAddress, bp.count)
            }
        }
        guard tokenizeStatus == 0 else {
            mtmd_input_chunks_free(chunks)
            throw LlamaCppError.tokenizeFailed(tokenizeStatus)
        }
        return chunks
    }

    private func evalAndGenerate(
        chunks: OpaquePointer?, mc: OpaquePointer, c: OpaquePointer, samp: UnsafeMutablePointer<llama_sampler>,
        m: OpaquePointer, maxTokens: Int,
        onToken: @escaping (String) -> Void, onComplete: @escaping (Double) -> Void
    ) throws {
        // 4. Eval the chunks. mtmd-helper handles the text+image
        //    interleave + non-causal attention setup for image
        //    chunks. n_past starts at 0 (fresh KV cache).
        var nPast: llama_pos = 0
        var dflash2Aligned = false
        if let spec = dflash2Spec, dflash2DraftMax > 0 {
            let chunkResult = evalChunksWithDFlash2(
                mc: mc, c: c, chunks: chunks, spec: spec,
                startChunk: 0, startPast: 0, evalBatch: 512
            )
            guard chunkResult.status == 0 else {
                throw LlamaCppError.decodeFailed(chunkResult.status)
            }
            nPast = chunkResult.nPast
            dflash2Aligned = chunkResult.aligned
        } else {
            let evalStatus = mtmd_helper_eval_chunks(
                mc,
                c,
                chunks,
                /* n_past */ 0,
                /* seq_id */ 0,
                /* n_batch */ 512,
                /* logits_last */ true,
                &nPast
            )
            guard evalStatus == 0 else {
                throw LlamaCppError.decodeFailed(evalStatus)
            }
        }

        // 5. Generate. Use DFlash2 when active and aligned, else one token per step.
        let startTime = Date()
        var tokensGenerated = 0
        let vocab = llama_model_get_vocab(m)
        var batch = llama_batch_init(1, 0, 1)
        defer { llama_batch_free(batch) }

        let remainingSlots = max(0, Int(configuredContextSize) - Int(nPast))
        let decodeLimit = min(maxTokens, remainingSlots)

        if dflash2Aligned, let dflashSpec = dflash2Spec, dflash2DraftMax > 0, decodeLimit > 0,
           tokai_spec_pos_max(dflashSpec) == llama_pos(nPast - 1) {
            let lensSampler = usesLFM3VisionTemplate
                ? GGUFSamplerSpec(temperature: 0.1, topP: 1.0, topK: 50, repetitionPenalty: 1.1)
                : GGUFSamplerSpec(temperature: 0.7, topP: 0.9, topK: 0, repetitionPenalty: 1.0)
            let outcome = try decodeWithDFlash2(
                spec: dflashSpec,
                model: m,
                ctx: c,
                samplerSpec: lensSampler,
                promptTokensForBegin: nil,
                startPast: Int(nPast),
                generationLimit: decodeLimit,
                reuseContext: false,
                onToken: onToken
            )
            onComplete(Self.tokensPerSec(tokens: outcome.tokensGenerated, start: startTime))
            return
        }

        // Raw UTF-8 bytes carried across tokens. A multi-byte character
        // (emoji, CJK) is routinely split across two pieces; decoding each
        // piece in isolation corrupts it. We accumulate bytes here, emit
        // the longest complete-UTF-8 prefix per token, and retain the
        // partial tail for the next piece.
        var pendingUTF8: [UInt8] = []
        for _ in 0..<decodeLimit {
            if cancelFlag.withLock({ $0 }) {
                // Contract (see doc-comment above): on throw, onComplete
                // is NOT called — the caller's catch handler owns the
                // finalisation in that case. Calling onComplete here
                // AND throwing caused a double-fire that crashed the
                // AnalysisService continuation ("SWIFT TASK CONTINUATION
                // MISUSE: tried to resume its continuation more than once").
                throw LlamaCppError.cancelled
            }

            let tokenID = llama_sampler_sample(samp, c, -1) // also accepts

            if llama_vocab_is_eog(vocab, tokenID) {
                break
            }

            if let bytes = Self.tokenPieceBytes(vocab: vocab, token: tokenID, special: true) {
                pendingUTF8.append(contentsOf: bytes)
                let (piece, tail) = Self.splitCompleteUTF8Prefix(pendingUTF8)
                pendingUTF8 = tail
                if !piece.isEmpty { onToken(piece) }
            }
            tokensGenerated += 1
            if Int(nPast) + 1 >= Int(configuredContextSize) {
                break
            }

            // Next batch: single token at position nPast, logits
            // requested on this position so the next iteration
            // can sample from them.
            batch.n_tokens = 1
            batch.token[0] = tokenID
            batch.pos[0] = nPast
            batch.n_seq_id[0] = 1
            batch.seq_id[0]?.pointee = 0
            batch.logits[0] = 1

            let decRet = llama_decode(c, batch)
            if decRet != 0 {
                throw LlamaCppError.decodeFailed(decRet)
            }
            nPast += 1
        }

        // Flush whatever bytes are still held back (a trailing split
        // sequence that never completed) — decode lossily so nothing is
        // silently dropped.
        if !pendingUTF8.isEmpty {
            let tail = String(decoding: pendingUTF8, as: UTF8.self)
            pendingUTF8.removeAll()
            if !tail.isEmpty { onToken(tail) }
        }

        onComplete(Self.tokensPerSec(tokens: tokensGenerated, start: startTime))
    }

    /// Omni's text-only rule (OmniSpeech.textOnlyBias): a text answer never
    /// opens an audio or mixed text+speech segment. No-op for other models,
    /// and Omni loads only in LFM3_OMNI builds.
    private func addTextOnlyBias(_ chain: UnsafeMutablePointer<llama_sampler>, model: OpaquePointer) {
        #if LFM3_OMNI
        guard isOmni else { return }
        let vocab = llama_model_get_vocab(model)
        var bias = OmniSpeech.textOnlyBias(vocab)
        guard !bias.isEmpty else { return }
        llama_sampler_chain_add(chain, llama_sampler_init_logit_bias(llama_vocab_n_tokens(vocab), Int32(bias.count), &bias))
        #endif
    }

    // MARK: - LFM3-Omni video
    // b11960-only API: normal (b11558) and rolled-back (b11938) builds do not
    // have these headers, so the code exists only in LFM3_OMNI builds.
    #if LFM3_OMNI

    /// The audio encoder's sample rate, or 0 without one.
    var audioSampleRate: Int {
        mtmdCtx.map { max(0, Int(mtmd_get_audio_sample_rate($0))) } ?? 0
    }

    /// mtmd's frame count and size for this video. Nil unless the projector
    /// takes LFM3 video and hears the soundtrack (LFM3-Omni).
    func omniVideoConfig(width: Int, height: Int, sourceFrames: Int, fps: Double) -> (frames: Int, width: Int, height: Int)? {
        guard let mc = mtmdCtx else { return nil }
        let config = mtmd_get_video_config(mc, Int32(width), Int32(height), Int32(sourceFrames), Float(fps))
        guard config.tmpl == MTMD_VIDEO_TEMPLATE_LFM3_OMNI, config.n_frames > 0 else { return nil }
        return (Int(config.n_frames), Int(config.frame_width), Int(config.frame_height))
    }

    /// Answers about a decoded clip. Throws `promptTooLong` with the exact
    /// token count when the clip does not fit beside `maxTokens`.
    func describeVideo(
        clip: OmniVideoClip, prompt: String, maxTokens: Int,
        onToken: @escaping (String) -> Void, onComplete: @escaping (Double) -> Void
    ) throws {
        guard let mc = mtmdCtx, let c = ctx, let samp = sampler, let m = model else {
            throw LlamaCppError.contextInitFailed
        }
        cancelFlag.withLock { $0 = false }
        llama_memory_clear(llama_get_memory(c), false)
        // The long-lived sampler's repetition window must not carry the
        // previous answer into this one.
        llama_sampler_reset(samp)
        invalidateTokenCache()

        let feed = OmniVideoFeed(clip)
        guard let video = feed.makeBitmap(mc) else { throw LlamaCppError.bitmapInitFailed }
        defer { mtmd_bitmap_free(video) }

        let marker = String(cString: mtmd_get_marker(mc))
        let chunks = try withExtendedLifetime(feed) {
            try tokenizeMultimodal(mc, prompt: LFM3Catalog.visionPrompt(prompt, marker: marker), bitmaps: [video])
        }
        defer { mtmd_input_chunks_free(chunks) }
        let promptTokens = mtmd_helper_get_n_tokens(chunks)
        guard promptTokens + maxTokens + 1 <= Int(configuredContextSize) else {
            throw LlamaCppError.promptTooLong(promptTokens)
        }
        try evalAndGenerate(chunks: chunks, mc: mc, c: c, samp: samp, m: m, maxTokens: maxTokens,
                            onToken: onToken, onComplete: onComplete)
    }

    /// A text-only turn on the loaded Omni model (voice chat), so listening,
    /// replying and speaking share one resident model. Throws `promptTooLong`
    /// when `prompt` does not fit beside `maxTokens`.
    func chat(prompt: String, maxTokens: Int,
              onToken: @escaping (String) -> Void, onComplete: @escaping (Double) -> Void) throws {
        guard let mc = mtmdCtx, let c = ctx, let samp = sampler, let m = model else {
            throw LlamaCppError.contextInitFailed
        }
        cancelFlag.withLock { $0 = false }
        llama_memory_clear(llama_get_memory(c), false)
        // The long-lived sampler's repetition window must not carry the
        // previous answer into this one.
        llama_sampler_reset(samp)
        invalidateTokenCache()
        let chunks = try tokenizeMultimodal(mc, prompt: prompt, bitmaps: [])
        defer { mtmd_input_chunks_free(chunks) }
        let promptTokens = mtmd_helper_get_n_tokens(chunks)
        guard promptTokens + maxTokens + 1 <= Int(configuredContextSize) else {
            throw LlamaCppError.promptTooLong(promptTokens)
        }
        try evalAndGenerate(chunks: chunks, mc: mc, c: c, samp: samp, m: m, maxTokens: maxTokens,
                            onToken: onToken, onComplete: onComplete)
    }

    /// Speech to text with LFM3-Omni's audio encoder (`samples` at `audioSampleRate`).
    func transcribe(samples: [Float], language: String?) throws -> String {
        guard let mc = mtmdCtx, let c = ctx, let m = model else { throw LlamaCppError.contextInitFailed }
        cancelFlag.withLock { $0 = false }
        invalidateTokenCache()
        return try OmniSpeech.transcribe(samples, language: language, model: m, context: c, mtmd: mc,
                                         isCancelled: { cancelFlag.withLock { $0 } })
    }

    /// LFM3-Omni's own voice: a 16-bit mono WAV.
    func speak(text: String, language: String?, voice: String?) throws -> OmniSpeech.Audio {
        guard let mc = mtmdCtx, let c = ctx, let m = model else { throw LlamaCppError.contextInitFailed }
        cancelFlag.withLock { $0 = false }
        invalidateTokenCache()
        return try OmniSpeech.synthesize(text, language: language, voice: voice, model: m, context: c, mtmd: mc,
                                         isCancelled: { cancelFlag.withLock { $0 } })
    }
    #endif

    // MARK: - DFlash2 speculative decoding

    private struct DFlash2DecodeOutcome {
        let tokensGenerated: Int
        let hitTokenLimit: Bool
        let kvDecodedIDs: [llama_token]
        let canContinue: Bool
    }

    private func evalChunksWithDFlash2(
        mc: OpaquePointer,
        c: OpaquePointer,
        chunks: OpaquePointer?,
        spec: OpaquePointer,
        startChunk: Int,
        startPast: llama_pos,
        evalBatch: Int32
    ) -> (status: Int32, nPast: llama_pos, aligned: Bool) {
        guard let chunks else { return (-1, startPast, false) }
        let nChunks = Int(mtmd_input_chunks_size(chunks))
        guard startChunk < nChunks else { return (0, startPast, true) }
        var nPast = startPast
        var aligned = true

        // Non-capturing C callback for mtmd_helper_decode_image_chunk.
        let imageCallback: mtmd_helper_post_decode_callback = { batchPtr, userData in
            // Always 0: a nonzero return aborts the target's image decode after
            // its KV is written, and those positions cannot be decoded twice.
            // A drafter failure is reported by clearing the pointer.
            guard let batch = batchPtr?.pointee, let userData else { return 0 }
            let holder = userData.assumingMemoryBound(to: OpaquePointer?.self)
            if let spec = holder.pointee,
               tokai_spec_process_embd(
                   spec, batch.embd, batch.n_embd, batch.pos, batch.n_pos, batch.n_tokens
               ) != 0 {
                holder.pointee = nil
            }
            return 0
        }

        let maxBatch = max(1, Int(evalBatch))
        for index in startChunk..<nChunks {
            if cancelFlag.withLock({ $0 }) { return (-1, nPast, false) }
            guard let chunk = mtmd_input_chunks_get(chunks, index) else {
                return (-1, nPast, false)
            }
            let isLast = index == nChunks - 1
            let type = mtmd_input_chunk_get_type(chunk)

            if type == MTMD_INPUT_CHUNK_TYPE_TEXT {
                var count = 0
                guard let tokensPtr = mtmd_input_chunk_get_tokens_text(chunk, &count) else {
                    return (-1, nPast, false)
                }
                var offset = 0
                var batch = llama_batch_init(Int32(maxBatch), 0, 1)
                defer { llama_batch_free(batch) }
                while offset < count {
                    if cancelFlag.withLock({ $0 }) { return (-1, nPast, false) }
                    let n = min(maxBatch, count - offset)
                    batch.n_tokens = Int32(n)
                    for i in 0..<n {
                        batch.token[i] = tokensPtr[offset + i]
                        batch.pos[i] = nPast + llama_pos(i)
                        batch.n_seq_id[i] = 1
                        batch.seq_id[i]?.pointee = 0
                        batch.logits[i] = (isLast && offset + n == count && i == n - 1) ? 1 : 0
                    }
                    let rc = llama_decode(c, batch)
                    if rc != 0 { return (rc, nPast, false) }
                    if aligned {
                        let sliceTokens = Array(UnsafeBufferPointer(start: tokensPtr + offset, count: n))
                        let slicePos = (0..<n).map { nPast + llama_pos($0) }
                        let specRC = sliceTokens.withUnsafeBufferPointer { tBuf in
                            slicePos.withUnsafeBufferPointer { pBuf in
                                tokai_spec_process(spec, tBuf.baseAddress, pBuf.baseAddress, Int32(n))
                            }
                        }
                        if specRC != 0 {
                            aligned = false
                            releaseDFlash2()
                            Diagnostics.shared.breadcrumb("GGUF DFlash2 disabled · multimodal text process failed", category: "assistant")
                        }
                    }
                    nPast += llama_pos(n)
                    offset += n
                }
            } else if type == MTMD_INPUT_CHUNK_TYPE_IMAGE {
                guard !isLast else {
                    // Image chunks do not expose logits_last via mtmd_helper_decode_image_chunk.
                    var newPast = nPast
                    let rc = mtmd_helper_eval_chunk_single(mc, c, chunk, nPast, 0, evalBatch, true, &newPast)
                    return (rc, newPast, false)
                }
                let encodeRC = mtmd_encode_chunk(mc, chunk)
                if encodeRC != 0 { return (encodeRC, nPast, false) }
                guard let embd = mtmd_get_output_embd(mc) else { return (-1, nPast, false) }
                var newPast = nPast
                var specHolder: OpaquePointer? = aligned ? spec : nil
                let decodeRC = withUnsafeMutablePointer(to: &specHolder) { ptr in
                    mtmd_helper_decode_image_chunk(
                        mc, c, chunk, embd, nPast, 0, evalBatch, &newPast, imageCallback, ptr
                    )
                }
                if decodeRC != 0 { return (decodeRC, newPast, false) }
                if aligned, specHolder == nil {
                    aligned = false
                    releaseDFlash2()
                    Diagnostics.shared.breadcrumb("GGUF DFlash2 disabled · multimodal image process failed", category: "assistant")
                }
                nPast = newPast
            } else {
                var newPast = nPast
                let rc = mtmd_helper_eval_chunk_single(mc, c, chunk, nPast, 0, evalBatch, isLast, &newPast)
                if rc != 0 { return (rc, newPast, false) }
                aligned = false
                releaseDFlash2()
                nPast = newPast
            }
        }
        return (0, nPast, aligned)
    }

    private func decodeWithDFlash2(
        spec: OpaquePointer,
        model m: OpaquePointer,
        ctx c: OpaquePointer,
        samplerSpec: GGUFSamplerSpec,
        promptTokensForBegin: [llama_token]?,
        deferredPrefillSlice: (tokens: [llama_token], startPos: Int)? = nil,
        startPast: Int,
        generationLimit: Int,
        reuseContext: Bool,
        repetitionHistory: [llama_token] = [],
        onToken: @escaping (String) -> Void
    ) throws -> DFlash2DecodeOutcome {
        let vocab = llama_model_get_vocab(m)
        let seed = samplerSpec.seed ?? UInt32.random(in: 1...UInt32.max)
        let useRejection = samplerSpec.temperature > 0

        var smplParams = tokai_spec_sampler_params()
        smplParams.temp = samplerSpec.temperature
        smplParams.top_k = samplerSpec.topK
        smplParams.top_p = samplerSpec.topP
        smplParams.penalty_repeat = samplerSpec.repetitionPenalty
        smplParams.penalty_last_n = Self.repetitionWindow
        smplParams.seed = seed

        var biasList: [llama_logit_bias] = []
        #if LFM3_OMNI
        if isOmni {
            biasList = OmniSpeech.textOnlyBias(vocab)
        }
        #endif

        let smplHandle: OpaquePointer? = biasList.withUnsafeBufferPointer { bBuf in
            smplParams.logit_bias = bBuf.isEmpty ? nil : bBuf.baseAddress
            smplParams.n_logit_bias = Int32(bBuf.count)
            return tokai_spec_sampler_init(m, &smplParams)
        }
        guard let smpl = smplHandle else {
            invalidateTokenCache()
            throw LlamaCppError.samplerInitFailed
        }
        defer { tokai_spec_sampler_free(smpl) }

        for token in repetitionHistory {
            tokai_spec_sampler_accept(smpl, token)
        }

        var pendingUTF8: [UInt8] = []
        func emit(_ token: llama_token) {
            if let bytes = Self.tokenPieceBytes(vocab: vocab, token: token, special: true) {
                pendingUTF8.append(contentsOf: bytes)
                let (piece, tail) = Self.splitCompleteUTF8Prefix(pendingUTF8)
                pendingUTF8 = tail
                if !piece.isEmpty { onToken(piece) }
            }
        }

        var kvDecodedIDs: [llama_token] = []
        var nPast = startPast
        var tokensGenerated = 0
        var hitTokenLimit = true
        var specAlive = true
        var specSteps = 0
        var specForkSteps = 0
        var specAcceptedTotal = 0
        var draftSec = 0.0
        var verifySec = 0.0
        var sampleSec = 0.0
        var injectSec = 0.0

        let firstToken = tokai_spec_sampler_sample(smpl, c, -1)
        guard firstToken != LLAMA_TOKEN_NULL else {
            invalidateTokenCache()
            throw LlamaCppError.noOutput
        }
        tokai_spec_sampler_accept(smpl, firstToken)
        if llama_vocab_is_eog(vocab, firstToken) {
            return DFlash2DecodeOutcome(tokensGenerated: 0, hitTokenLimit: false, kvDecodedIDs: [], canContinue: false)
        }
        // Emit token 0 to the UI immediately before injecting the final prefill chunk into DFlash2.
        emit(firstToken)
        tokensGenerated += 1
        var sampled = firstToken
        var lastEmittedWasPending = true
        var bonusWasUnemitted = false

        if let deferred = deferredPrefillSlice, !deferred.tokens.isEmpty {
            let tInject = CFAbsoluteTimeGetCurrent()
            let slicePos = (deferred.startPos..<(deferred.startPos + deferred.tokens.count)).map { llama_pos($0) }
            let rc = deferred.tokens.withUnsafeBufferPointer { tBuf in
                slicePos.withUnsafeBufferPointer { pBuf in
                    tokai_spec_process(spec, tBuf.baseAddress, pBuf.baseAddress, Int32(deferred.tokens.count))
                }
            }
            injectSec += CFAbsoluteTimeGetCurrent() - tInject
            if rc != 0 {
                specAlive = false
                Diagnostics.shared.breadcrumb("GGUF DFlash2 disabled · deferred prefill process failed", category: "assistant")
            }
        }
        if specAlive, let prompt = promptTokensForBegin, !prompt.isEmpty {
            prompt.withUnsafeBufferPointer { pBuf in
                tokai_spec_begin(spec, pBuf.baseAddress, Int32(prompt.count))
            }
        }

        let maxDraft = max(1, dflash2DraftMax)
        let canTwoBranch = !usesHybridMoEOffload && llama_n_seq_max(c) >= 2
        let effectivePMin: Float = usesHybridMoEOffload ? GGUFPerformanceTuning.dflashMoEStreamingPMin : 0.0
        let effectiveCumPMin: Float = usesHybridMoEOffload ? GGUFPerformanceTuning.dflashMoEStreamingCumulativePMin : 0.0
        var lastAcceptedDrafts = 0
        var ewmaAcceptedDrafts = 1.0
        var draftBuf = [llama_token](repeating: 0, count: maxDraft)
        var acceptedBuf = [llama_token](repeating: 0, count: max(8, maxDraft + 1))
        var verifyTokens = [llama_token](repeating: 0, count: max(8, maxDraft + 1))
        var verifyPos = [llama_pos](repeating: 0, count: max(8, maxDraft + 1))
        var verifyBatch = llama_batch_init(Int32(max(8, maxDraft + 1)), 0, 1)
        defer { llama_batch_free(verifyBatch) }

        while tokensGenerated < generationLimit {
            bonusWasUnemitted = false
            if cancelFlag.withLock({ $0 }) {
                if let prompt = promptTokensForBegin {
                    // Target and drafter both end at `nPast`: a tool call's
                    // follow-up prompt extends this instead of starting over.
                    tokenCache.withLock { state in
                        state.sequence = prompt + kvDecodedIDs
                        state.usableForContinue = false
                    }
                } else {
                    invalidateTokenCache()
                    if specAlive { tokai_spec_clear(spec) }
                }
                throw LlamaCppError.cancelled
            }

            let adaptiveCap = GGUFPerformanceTuning.dflashAdaptiveRoundDraftCap(
                maxDraft: maxDraft,
                lastAcceptedDrafts: lastAcceptedDrafts,
                ewmaAcceptedDrafts: ewmaAcceptedDrafts,
                streamMoEExpertsFromStorage: usesHybridMoEOffload
            )
            let draftBudget = min(adaptiveCap, generationLimit - tokensGenerated, Int(configuredContextSize) - nPast - 2)
            var plan = tokai_spec_dflash2_plan()
            var nDraft = 0
            if specAlive, draftBudget >= 1 {
                let tDraft = CFAbsoluteTimeGetCurrent()
                nDraft = Int(tokai_spec_draft_dflash2_plan_ex(
                    spec, smpl, sampled, llama_pos(nPast), Int32(draftBudget),
                    (canTwoBranch && draftBudget >= 3) ? 1 : 0,
                    effectivePMin, effectiveCumPMin, &plan
                ))
                draftSec += CFAbsoluteTimeGetCurrent() - tDraft
            }

            if plan.kind == Int32(TOKAI_SPEC_PLAN_TWO_BRANCH.rawValue), nDraft == 3,
               nPast + 4 < Int(configuredContextSize) {
                let forkDepth = Int(plan.fork_depth)
                let b0 = withUnsafePointer(to: &plan.branch0) {
                    $0.withMemoryRebound(to: llama_token.self, capacity: 3) { Array(UnsafeBufferPointer(start: $0, count: 3)) }
                }
                let b1 = withUnsafePointer(to: &plan.branch1) {
                    $0.withMemoryRebound(to: llama_token.self, capacity: 3) { Array(UnsafeBufferPointer(start: $0, count: 3)) }
                }
                let mem = llama_get_memory(c)
                llama_memory_seq_cp(mem, 0, 1, -1, -1)

                verifyBatch.n_tokens = 8
                for row in 0..<4 {
                    verifyBatch.token[row] = (row == 0) ? sampled : b0[row - 1]
                    verifyBatch.pos[row] = llama_pos(nPast + row)
                    verifyBatch.n_seq_id[row] = 1
                    verifyBatch.seq_id[row]?.pointee = 0
                    verifyBatch.logits[row] = 1
                }
                for row in 0..<4 {
                    let bIdx = 4 + row
                    verifyBatch.token[bIdx] = (row == 0) ? sampled : b1[row - 1]
                    verifyBatch.pos[bIdx] = llama_pos(nPast + row)
                    verifyBatch.n_seq_id[bIdx] = 1
                    verifyBatch.seq_id[bIdx]?.pointee = 1
                    verifyBatch.logits[bIdx] = (row > forkDepth) ? 1 : 0
                }

                let tVerify = CFAbsoluteTimeGetCurrent()
                let status = llama_decode(c, verifyBatch)
                if status == 0 {
                    // Separate GPU verify latency from CPU sampling/rejection latency.
                    llama_synchronize(c)
                }
                verifySec += CFAbsoluteTimeGetCurrent() - tVerify
                guard status == 0 else {
                    invalidateTokenCache()
                    if specAlive { tokai_spec_clear(spec) }
                    throw LlamaCppError.decodeFailed(status)
                }

                var winner: Int32 = 0
                let tSample = CFAbsoluteTimeGetCurrent()
                let verifiedCount = Int(tokai_spec_verify_two_branch(
                    spec, smpl, c, &plan, useRejection ? 1 : 0, &winner, &acceptedBuf
                ))
                sampleSec += CFAbsoluteTimeGetCurrent() - tSample
                guard verifiedCount >= 1, verifiedCount <= 4 else {
                    invalidateTokenCache()
                    if specAlive { tokai_spec_clear(spec) }
                    throw LlamaCppError.decodeFailed(-1)
                }
                let acceptedCount = GGUFPrefixCache.countThroughEndOfReply(
                    acceptedBuf[0..<verifiedCount],
                    isEndOfReply: { llama_vocab_is_eog(vocab, $0) }
                )

                let winBranch = (winner == 1) ? b1 : b0
                for i in 0..<acceptedCount {
                    verifyTokens[i] = (i == 0) ? sampled : winBranch[i - 1]
                    verifyPos[i] = llama_pos(nPast + i)
                }
                if specAlive {
                    let tInject = CFAbsoluteTimeGetCurrent()
                    let rowStart: Int32 = (winner == 1) ? 4 : 0
                    let rc = verifyTokens.withUnsafeBufferPointer { tBuf in
                        verifyPos.withUnsafeBufferPointer { pBuf in
                            tokai_spec_process_rows(spec, tBuf.baseAddress, pBuf.baseAddress, rowStart, Int32(acceptedCount))
                        }
                    }
                    injectSec += CFAbsoluteTimeGetCurrent() - tInject
                    if rc != 0 {
                        specAlive = false
                        Diagnostics.shared.breadcrumb("GGUF DFlash2 disabled · verify process failed", category: "assistant")
                    }
                }

                llama_memory_seq_keep(mem, winner)
                if acceptedCount < 4 {
                    let rollbackPos = llama_pos(nPast + acceptedCount)
                    guard llama_memory_seq_rm(mem, winner, rollbackPos, -1) else {
                        invalidateTokenCache()
                        if specAlive { tokai_spec_clear(spec) }
                        throw LlamaCppError.decodeFailed(-1)
                    }
                }
                if winner != 0 {
                    llama_memory_seq_cp(mem, winner, 0, -1, -1)
                    llama_memory_seq_keep(mem, 0)
                }

                kvDecodedIDs.append(sampled)
                if acceptedCount > 1 {
                    kvDecodedIDs.append(contentsOf: acceptedBuf[0..<(acceptedCount - 1)])
                }
                nPast += acceptedCount
                specSteps += 1
                specForkSteps += 1
                specAcceptedTotal += acceptedCount - 1

                var emittedCount = 0
                var emittedEOG = false
                for i in 0..<acceptedCount {
                    let t = acceptedBuf[i]
                    if llama_vocab_is_eog(vocab, t) {
                        hitTokenLimit = false
                        emittedEOG = true
                        break
                    }
                    emit(t)
                    tokensGenerated += 1
                    emittedCount += 1
                    if tokensGenerated >= generationLimit {
                        break
                    }
                }
                if emittedEOG {
                    lastEmittedWasPending = false
                    break
                }
                lastEmittedWasPending = (emittedCount == acceptedCount)
                bonusWasUnemitted = (acceptedCount == 4 && emittedCount == acceptedCount - 1 && tokensGenerated >= generationLimit)
                sampled = acceptedBuf[max(0, emittedCount - 1)]
                continue
            }

            if plan.kind == Int32(TOKAI_SPEC_PLAN_CHAIN.rawValue), nDraft > 0 {
                withUnsafePointer(to: &plan.branch0) {
                    $0.withMemoryRebound(to: llama_token.self, capacity: nDraft) { ptr in
                        for i in 0..<nDraft {
                            draftBuf[i] = ptr[i]
                        }
                    }
                }
            } else {
                nDraft = 0
            }

            let verifyCount = nDraft + 1
            guard nPast + verifyCount < Int(configuredContextSize) else {
                break
            }
            verifyTokens[0] = sampled
            verifyPos[0] = llama_pos(nPast)
            for i in 0..<nDraft {
                verifyTokens[i + 1] = draftBuf[i]
                verifyPos[i + 1] = llama_pos(nPast + i + 1)
            }
            verifyBatch.n_tokens = Int32(verifyCount)
            for i in 0..<verifyCount {
                verifyBatch.token[i] = verifyTokens[i]
                verifyBatch.pos[i] = verifyPos[i]
                verifyBatch.n_seq_id[i] = 1
                verifyBatch.seq_id[i]?.pointee = 0
                verifyBatch.logits[i] = 1
            }

            let tVerify = CFAbsoluteTimeGetCurrent()
            let status = llama_decode(c, verifyBatch)
            if status == 0 {
                // Separate GPU verify latency from CPU sampling/rejection latency.
                llama_synchronize(c)
            }
            verifySec += CFAbsoluteTimeGetCurrent() - tVerify
            guard status == 0 else {
                invalidateTokenCache()
                if specAlive { tokai_spec_clear(spec) }
                throw LlamaCppError.decodeFailed(status)
            }

            if nDraft == 0 {
                let tSample = CFAbsoluteTimeGetCurrent()
                let next = tokai_spec_sampler_sample(smpl, c, 0)
                sampleSec += CFAbsoluteTimeGetCurrent() - tSample
                guard next != LLAMA_TOKEN_NULL else {
                    invalidateTokenCache()
                    throw LlamaCppError.noOutput
                }
                if specAlive {
                    let tInject = CFAbsoluteTimeGetCurrent()
                    let rc = verifyTokens.withUnsafeBufferPointer { tBuf in
                        verifyPos.withUnsafeBufferPointer { pBuf in
                            tokai_spec_process(spec, tBuf.baseAddress, pBuf.baseAddress, 1)
                        }
                    }
                    injectSec += CFAbsoluteTimeGetCurrent() - tInject
                    if rc != 0 {
                        specAlive = false
                        Diagnostics.shared.breadcrumb("GGUF DFlash2 disabled · verify process failed", category: "assistant")
                    }
                }
                kvDecodedIDs.append(sampled)
                nPast += 1
                tokai_spec_sampler_accept(smpl, next)
                if llama_vocab_is_eog(vocab, next) {
                    hitTokenLimit = false
                    lastEmittedWasPending = false
                    break
                }
                emit(next)
                tokensGenerated += 1
                sampled = next
                lastEmittedWasPending = true
                continue
            }

            let tSample = CFAbsoluteTimeGetCurrent()
            let verifiedCount = Int(tokai_spec_verify(
                specAlive ? spec : nil, smpl, c, &draftBuf, Int32(nDraft),
                useRejection ? 1 : 0, &acceptedBuf
            ))
            sampleSec += CFAbsoluteTimeGetCurrent() - tSample
            guard verifiedCount >= 1, verifiedCount <= verifyCount else {
                invalidateTokenCache()
                if specAlive { tokai_spec_clear(spec) }
                throw LlamaCppError.decodeFailed(-1)
            }
            // The rejection verifier keeps accepting past end-of-reply. Drop
            // that tail here: recurrent memory allows one rollback per decode,
            // so the next turn could not trim it and would re-prefill.
            let acceptedCount = GGUFPrefixCache.countThroughEndOfReply(
                acceptedBuf[0..<verifiedCount],
                isEndOfReply: { llama_vocab_is_eog(vocab, $0) }
            )

            // Inject only the accepted prefix from ctx_tgt's layer_inp_dev
            // buffer BEFORE rolling back target memory, avoiding wasted draft
            // injection and per-step draft KV rollback.
            if specAlive {
                let tInject = CFAbsoluteTimeGetCurrent()
                let rc = verifyTokens.withUnsafeBufferPointer { tBuf in
                    verifyPos.withUnsafeBufferPointer { pBuf in
                        tokai_spec_process(spec, tBuf.baseAddress, pBuf.baseAddress, Int32(acceptedCount))
                    }
                }
                injectSec += CFAbsoluteTimeGetCurrent() - tInject
                if rc != 0 {
                    specAlive = false
                    Diagnostics.shared.breadcrumb("GGUF DFlash2 disabled · verify process failed", category: "assistant")
                }
            }

            if acceptedCount <= nDraft {
                let rollbackPos = llama_pos(nPast + acceptedCount)
                guard llama_memory_seq_rm(llama_get_memory(c), 0, rollbackPos, -1) else {
                    invalidateTokenCache()
                    if specAlive { tokai_spec_clear(spec) }
                    throw LlamaCppError.decodeFailed(-1)
                }
            }

            kvDecodedIDs.append(sampled)
            if acceptedCount > 1 {
                kvDecodedIDs.append(contentsOf: acceptedBuf[0..<(acceptedCount - 1)])
            }
            nPast += acceptedCount
            specSteps += 1
            let acceptedDrafts = max(0, acceptedCount - 1)
            specAcceptedTotal += acceptedDrafts
            lastAcceptedDrafts = acceptedDrafts
            ewmaAcceptedDrafts = ewmaAcceptedDrafts * 0.65 + Double(acceptedDrafts) * 0.35

            var emittedCount = 0
            var emittedEOG = false
            for i in 0..<acceptedCount {
                let t = acceptedBuf[i]
                if llama_vocab_is_eog(vocab, t) {
                    hitTokenLimit = false
                    emittedEOG = true
                    break
                }
                emit(t)
                tokensGenerated += 1
                emittedCount += 1
                if tokensGenerated >= generationLimit {
                    break
                }
            }
            if emittedEOG {
                lastEmittedWasPending = false
                break
            }
            lastEmittedWasPending = (emittedCount == acceptedCount)
            bonusWasUnemitted = (acceptedCount == verifyCount && emittedCount == acceptedCount - 1 && tokensGenerated >= generationLimit)
            sampled = acceptedBuf[max(0, emittedCount - 1)]
        }

        // Decode the final pending token so continueText() sees fresh logits at -1
        // and clears any pending recurrent rollback state.
        var canContinue = false
        if hitTokenLimit, reuseContext, !cancelFlag.withLock({ $0 }) {
            if lastEmittedWasPending, nPast < Int(configuredContextSize) {
                verifyBatch.n_tokens = 1
                verifyBatch.token[0] = sampled
                verifyBatch.pos[0] = llama_pos(nPast)
                verifyBatch.n_seq_id[0] = 1
                verifyBatch.seq_id[0]?.pointee = 0
                verifyBatch.logits[0] = 1
                if llama_decode(c, verifyBatch) == 0 {
                    if specAlive {
                        var tok = sampled
                        var pos = llama_pos(nPast)
                        if tokai_spec_process(spec, &tok, &pos, 1) != 0 {
                            specAlive = false
                        }
                    }
                    kvDecodedIDs.append(sampled)
                    canContinue = true
                }
            } else if bonusWasUnemitted {
                canContinue = true
            }
        }

        if !specAlive {
            releaseDFlash2()
        }

        if !pendingUTF8.isEmpty {
            let tail = String(decoding: pendingUTF8, as: UTF8.self)
            pendingUTF8.removeAll()
            if !tail.isEmpty { onToken(tail) }
        }

        let avg = specSteps > 0 ? Double(specAcceptedTotal + specSteps) / Double(specSteps) : 1.0
        let denom = Double(max(1, specSteps))
        let draftStepMs = String(format: "%.1f", (draftSec * 1000.0) / denom)
        let verifyStepMs = String(format: "%.1f", (verifySec * 1000.0) / denom)
        let sampleStepMs = String(format: "%.1f", (sampleSec * 1000.0) / denom)
        let injectStepMs = String(format: "%.1f", (injectSec * 1000.0) / denom)
        Diagnostics.shared.breadcrumb(
            "GGUF DFlash2 stats · steps=\(specSteps) · forkSteps=\(specForkSteps) · accepted=\(specAcceptedTotal) · tokens=\(tokensGenerated) · avg=\(String(format: "%.2f", avg)) · nMax=\(maxDraft) · pMin=\(String(format: "%.2f", effectivePMin)) cumP=\(String(format: "%.2f", effectiveCumPMin)) · ms/step draft=\(draftStepMs) verify=\(verifyStepMs) sample=\(sampleStepMs) inject=\(injectStepMs) · temp=\(String(format: "%.2f", samplerSpec.temperature)) topP=\(String(format: "%.2f", samplerSpec.topP)) rep=\(String(format: "%.2f", samplerSpec.repetitionPenalty)) · alive=\(specAlive)",
            category: "assistant"
        )

        return DFlash2DecodeOutcome(
            tokensGenerated: tokensGenerated,
            hitTokenLimit: hitTokenLimit,
            kvDecodedIDs: kvDecodedIDs,
            canContinue: canContinue
        )
    }

    // MARK: - Helpers

    /// Splits `bytes` into the longest prefix that ends on a complete
    /// UTF-8 character and the trailing bytes of an incomplete multi-byte
    /// sequence (0–3 bytes). llama.cpp tokens routinely split a character
    /// across pieces, so the tail is carried over to the next piece.
    static func splitCompleteUTF8Prefix(_ bytes: [UInt8]) -> (String, [UInt8]) {
        guard !bytes.isEmpty else { return ("", []) }
        // Walk back over at most 3 trailing continuation bytes to find the
        // lead byte of the final character, then check whether the sequence
        // it starts is complete.
        var cut = bytes.count
        var i = bytes.count - 1
        var continuations = 0
        while i >= 0, continuations < 3, bytes[i] & 0b1100_0000 == 0b1000_0000 {
            continuations += 1
            i -= 1
        }
        if i >= 0 {
            let lead = bytes[i]
            let expected: Int
            if lead & 0b1000_0000 == 0 { expected = 1 }
            else if lead & 0b1110_0000 == 0b1100_0000 { expected = 2 }
            else if lead & 0b1111_0000 == 0b1110_0000 { expected = 3 }
            else if lead & 0b1111_1000 == 0b1111_0000 { expected = 4 }
            else { expected = 1 }   // invalid lead — let lossy decoding handle it
            if continuations + 1 < expected {
                cut = i   // final character incomplete — hold it back
            }
        }
        let prefix = String(decoding: bytes[..<cut], as: UTF8.self)
        return (prefix, Array(bytes[cut...]))
    }

    private static func tokensPerSec(tokens: Int, start: Date) -> Double {
        let elapsed = Date().timeIntervalSince(start)
        return elapsed > 0 ? Double(tokens) / elapsed : 0
    }

    /// Apply the GGUF's own chat template around the user turn, keeping the
    /// mtmd media marker inside the user content. This mirrors
    /// llama-mtmd-cli's single-turn path and is especially important for
    /// SmolVLM/SmolVLM2, whose `<|im_start|>` token is BOS rather than ChatML.
    private static func formatPrompt(
        _ prompt: String,
        marker: String,
        model: OpaquePointer
    ) -> String {
        let userContent: String = {
            if prompt.contains(marker) { return prompt }
            if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return marker
            }
            return "\(marker)\n\(prompt)"
        }()

        guard let template = llama_model_chat_template(model, nil),
              let rendered = applyChatTemplate(template, userContent: userContent) else {
            return userContent
        }
        return rendered
    }

    private static func applyMultiTurnChatTemplate(
        model: OpaquePointer,
        messages: [ChatMessage]
    ) -> String? {
        guard let template = llama_model_chat_template(model, nil), !messages.isEmpty else {
            return nil
        }
        let pairs: [(role: [CChar], content: [CChar])] = messages.map { msg in
            let roleStr: String
            switch msg.role {
            case .system:    roleStr = "system"
            case .user:      roleStr = "user"
            case .assistant: roleStr = "assistant"
            case .tool:      roleStr = "user"
            }
            let contentStr = msg.role == .tool ? "Tool result:\n\(msg.contentForModel)" : msg.contentForModel
            return (Array(roleStr.utf8CString), Array(contentStr.utf8CString))
        }
        // Keep C string storage alive across the C call using explicit buffers.
        let roleBuffers = pairs.map { UnsafeMutableBufferPointer<CChar>.allocate(capacity: $0.role.count) }
        let contentBuffers = pairs.map { UnsafeMutableBufferPointer<CChar>.allocate(capacity: $0.content.count) }
        defer {
            roleBuffers.forEach { $0.deallocate() }
            contentBuffers.forEach { $0.deallocate() }
        }
        var cMessages: [llama_chat_message] = []
        cMessages.reserveCapacity(pairs.count)
        for i in pairs.indices {
            _ = roleBuffers[i].initialize(from: pairs[i].role)
            _ = contentBuffers[i].initialize(from: pairs[i].content)
            cMessages.append(llama_chat_message(
                role: UnsafePointer(roleBuffers[i].baseAddress),
                content: UnsafePointer(contentBuffers[i].baseAddress)
            ))
        }
        let required: Int32 = cMessages.withUnsafeBufferPointer { buf in
            llama_chat_apply_template(template, buf.baseAddress, buf.count, true, nil, 0)
        }
        guard required >= 0 else { return nil }
        var output = [CChar](repeating: 0, count: Int(required) + 1)
        let written: Int32 = cMessages.withUnsafeBufferPointer { buf in
            output.withUnsafeMutableBufferPointer { outBuf in
                llama_chat_apply_template(
                    template,
                    buf.baseAddress,
                    buf.count,
                    true,
                    outBuf.baseAddress,
                    Int32(outBuf.count)
                )
            }
        }
        guard written >= 0 else { return nil }
        let byteCount = min(Int(written), output.count - 1)
        let bytes = output.prefix(byteCount).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func applyChatTemplate(
        _ template: UnsafePointer<CChar>,
        userContent: String
    ) -> String? {
        "user".withCString { rolePtr in
            userContent.withCString { contentPtr in
                var message = llama_chat_message(role: rolePtr, content: contentPtr)
                let required = llama_chat_apply_template(
                    template,
                    &message,
                    1,
                    true,
                    nil,
                    0
                )
                guard required >= 0 else { return nil }

                var buffer = [CChar](repeating: 0, count: Int(required) + 1)
                let written = buffer.withUnsafeMutableBufferPointer { buf in
                    llama_chat_apply_template(
                        template,
                        &message,
                        1,
                        true,
                        buf.baseAddress,
                        Int32(buf.count)
                    )
                }
                guard written >= 0 else { return nil }
                let byteCount = min(Int(written), buffer.count - 1)
                let bytes = buffer.prefix(byteCount).map { UInt8(bitPattern: $0) }
                return String(decoding: bytes, as: UTF8.self)
            }
        }
    }

    /// UIImage → row-major RGB bytes (3 bytes per pixel) at the
    /// image's native pixel dimensions. mtmd resizes internally
    /// per the mmproj's metadata, so we don't pre-resize. We
    /// rasterize through a CGContext to flatten orientation and
    /// drop any alpha channel — mtmd_bitmap_init expects exactly
    /// `width * height * 3` bytes with no padding.
    ///
    /// Path: render into a 32bpp BGRA bitmap, then repack down to
    /// 24bpp RGB. We CANNOT render directly into 24bpp RGB —
    /// CGBitmapContext on iOS rejects packed 8-bit-per-component
    /// formats without an alpha channel and logs
    ///   "CGBitmapContextCreate: unsupported parameter combination:
    ///    RGB | 8 bits/component, integer | <N> bytes/row.
    ///    kCGImageAlphaNone | kCGImageByteOrderDefault | kCGImagePixelFormatPacked"
    /// before returning nil. The repack step is one O(w*h) pass over
    /// already-resident bytes, cheaper than even a single Metal upload.
    private struct RGBBitmap {
        let rgb: [UInt8]
        let width: Int
        let height: Int
    }

    /// Decode a llama token piece into raw UTF-8 bytes, resizing if the piece
    /// exceeds the initial stack-sized buffer (negative return = `-required`).
    static func tokenPieceBytes(
        vocab: OpaquePointer?,
        token: llama_token,
        special: Bool
    ) -> [UInt8]? {
        var pieceBuf = [Int8](repeating: 0, count: 256)
        var count = pieceBuf.withUnsafeMutableBufferPointer { buf in
            llama_token_to_piece(vocab, token, buf.baseAddress, Int32(buf.count), 0, special)
        }
        if count < 0 {
            let needed = Int(-count)
            guard needed > 0, needed <= 65_536 else { return nil }
            pieceBuf = [Int8](repeating: 0, count: needed)
            count = pieceBuf.withUnsafeMutableBufferPointer { buf in
                llama_token_to_piece(vocab, token, buf.baseAddress, Int32(buf.count), 0, special)
            }
        }
        guard count > 0 else { return nil }
        return pieceBuf.prefix(Int(count)).map { UInt8(bitPattern: $0) }
    }

    private static func makeRGBBitmap(from image: UIImage) throws -> RGBBitmap {
        let normalizedImage: UIImage
        if image.imageOrientation != .up, image.size.width > 0, image.size.height > 0 {
            let format = UIGraphicsImageRendererFormat()
            format.scale = image.scale
            format.opaque = true
            normalizedImage = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: image.size))
            }
        } else {
            normalizedImage = image
        }
        let cg: CGImage
        if let cgImage = normalizedImage.cgImage {
            cg = cgImage
        } else if let ciImage = normalizedImage.ciImage {
            let renderCtx = CIContext()
            guard let made = renderCtx.createCGImage(ciImage, from: ciImage.extent) else {
                throw LlamaCppError.bitmapInitFailed
            }
            cg = made
        } else {
            throw LlamaCppError.bitmapInitFailed
        }

        let width = cg.width
        let height = cg.height
        let bgraBytesPerRow = width * 4
        var bgra = [UInt8](repeating: 0, count: bgraBytesPerRow * height)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ok: Bool = bgra.withUnsafeMutableBufferPointer { buf -> Bool in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: width, height: height,
                bitsPerComponent: 8,
                bytesPerRow: bgraBytesPerRow,
                space: cs,
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue |
                            CGImageAlphaInfo.premultipliedFirst.rawValue
            ) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        if !ok { throw LlamaCppError.bitmapInitFailed }

        var rgb = [UInt8](repeating: 0, count: width * height * 3)
        rgb.withUnsafeMutableBufferPointer { rgbBuf in
            bgra.withUnsafeBufferPointer { bgraBuf in
                guard let rgbBase = rgbBuf.baseAddress,
                      let bgraBase = bgraBuf.baseAddress else { return }
                for i in 0..<(width * height) {
                    let s = bgraBase + i * 4
                    let d = rgbBase + i * 3
                    d[0] = s[2]   // R (from B-position in little-endian BGRA)
                    d[1] = s[1]   // G
                    d[2] = s[0]   // B
                }
            }
        }
        return RGBBitmap(rgb: rgb, width: width, height: height)
    }
}
