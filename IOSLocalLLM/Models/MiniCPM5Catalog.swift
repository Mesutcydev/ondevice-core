import Foundation

/// Curated MiniCPM5-15B-A2.5B GGUF catalog and runtime helpers.
///
/// MiniCPM5-15B-A2.5B is OpenBMB's 15B sparse Mixture-of-Experts on-device
/// agent model (2.5B active parameters per token: 160 routed experts, 16
/// active, 1 shared expert, 1 leading dense layer, 28 total layers, 2 KV
/// heads with 128 head_dim → 28 KB/token KV cache).
///
/// Running it safely on 8 GB+ / 12 GB+ iPhones and Apple Silicon Macs relies
/// on `llama.cpp b13032+` (`LLM_ARCH_MINICPM5_MOE` / `minicpm5_moe`):
///   1. On iPhones whose Metal working set is smaller than the 9.12 GB Q4_K_M
///      file, routed experts (`\.ffn_.*_exps\.`) stay file-backed on CPU via
///      `tensor_buft_overrides` (`use_extra_bufts = false`, `no_host = true`)
///      while embeddings, gated attention, layer-0 dense FFN, and shared
///      experts stay on Metal (~1.1–1.4 GB).
///   2. On 16 GB+ Apple Silicon Macs, the full model fits directly on Metal.
///
/// Presets are gated behind `QWEN4_RUNTIME` (the `b13032` runtime flag) so any
/// build switched back to `b11960` never advertises a download its runtime
/// cannot load.
enum MiniCPM5Catalog {
    static let repoID = "openbmb/MiniCPM5-15B-A2.5B-GGUF"
    static let revision = "9f0e57b2c67d789c4d746ea10090653fa37886c9"
    static let q4KMFilename = "MiniCPM5-15B-A2.5B-Q4_K_M.gguf"
    static let q4KMBytes: Int64 = 9_115_883_936

    /// Fetch only the official Q4_K_M quant plus README instead of the 30 GB
    /// BF16 and 16 GB Q8_0 files in the same repository.
    static let q4KMFileAllowlist = [
        q4KMFilename,
        "README.md",
    ]

    /// Bounded baseline context window; adaptive growth widens it using
    /// MiniCPM5's compact 28 KB/token KV cache (28 layers × 2 KV heads × 128).
    static let defaultContextTokens = 8_192
    static let defaultOutputTokens = 4_096

    /// Resident headroom when running hybrid Metal (embeddings, gated
    /// attention, dense layer 0, shared experts) with mmap-streamed CPU routed
    /// experts.
    static let hybridLoadHeadroom: Int64 = 1_800_000_000

    /// Requires at least 8 GB physical RAM (iPhone 15 Pro / 16 / 17 / 18 or
    /// Apple Silicon Mac) and ~10 GB free storage.
    static let minimumPhysicalMemory: Int64 = 7_500_000_000
    static let memoryRequirement =
        "MiniCPM5-15B-A2.5B requires a device with at least 8 GB RAM (such as iPhone 15 Pro / 16 / 17 / 18 or Apple Silicon Mac) and ~10 GB of free storage."

    static var isEnabled: Bool {
        #if QWEN4_RUNTIME
        true
        #else
        false
        #endif
    }

    /// True for MiniCPM5 repo IDs, filenames, or GGUF architecture strings
    /// (`minicpm5_moe`). Explicitly never matches MiniCPM-V 4.7 or earlier
    /// MiniCPM 1/2/3/4 families.
    static func isFamily(_ identity: String) -> Bool {
        let lower = identity.lowercased()
        return lower.contains("minicpm5")
            || lower.contains("minicpm-5")
            || lower.contains("minicpm_5")
    }

    static func isCuratedQ4KM(_ identity: String) -> Bool {
        let lower = identity.lowercased()
        return lower.contains("openbmb/minicpm5-15b-a2.5b-gguf")
            || lower.contains("minicpm5-15b-a2.5b-q4_k_m")
    }

    static func unavailableReason(for identity: String) -> String? {
        guard !isEnabled, isFamily(identity) else { return nil }
        return "MiniCPM5 requires the llama.cpp b13032 runtime; this build uses an earlier one."
    }

    /// Appended to `AssistantModelCatalog.sourcePresets`.
    static var presets: [AssistantModel] {
        guard isEnabled else { return [] }
        return [
            AssistantModel(
                id: "minicpm5-15b-a2.5b-q4-k-m",
                repoID: repoID,
                displayName: "MiniCPM5 15B A2.5B (Q4_K_M)",
                subtitle: "4-bit MoE · 9.1 GB · 2.5B active · hybrid Metal/CPU · 8 GB+ iOS & Mac",
                approxRAMBytes: 2_200_000_000,
                tags: ["reason", "thinking", "code", "moe", "agent", "quality"],
                contextWindowTokens: defaultContextTokens,
                downloadSizeBytes: q4KMBytes,
                platformCompatibility: .mobileAndMac,
                capabilities: [.best, .newRelease, .thinking, .multilingual],
                supportsTools: true,
                runtime: .llamaCpp
            ),
        ]
    }
}
