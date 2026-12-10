import Foundation

/// Curated Qwen4 GGUF catalog and runtime helpers.
///
/// Qwen4-35B-A3B is a 35B MoE (3.8B active, 256 routed + 1 shared expert)
/// hybrid-attention model (30 Gated DeltaNet + 10 Qwen Sparse Attention layers)
/// with a 20.5B per-layer n-gram embedding (PLE) table.
///
/// Running it safely on a 12 GB iPhone (e.g. iPhone 17/18 Pro Max) or Apple
/// Silicon Mac relies on llama.cpp b13032+:
///   1. `LLAMA_LAZY_MODE_ON` streams `per_layer_token_embd.weight` (11.52 GB)
///      directly from SSD on demand without pinning it in RAM or Metal VRAM.
///   2. On devices whose Metal working set is smaller than the decoder weights,
///      routed experts (`\.ffn_.*_exps\.`) stay file-backed on CPU via
///      `tensor_buft_overrides` while attention, shared experts, embeddings,
///      and output stay on Metal (~2–3 GB) thanks to b13032's per-context
///      Metal mapping ranges.
///   3. On high-memory Macs (24 GB+), the full decoder runs on Metal while PLE
///      still streams lazily from SSD.
///
/// Presets are gated behind `QWEN4_RUNTIME` so any build switched back to
/// `b11960` never advertises a download its runtime cannot load.
enum Qwen4Catalog {
    static let udIQ1SRepoID = "unsloth/Qwen4-35B-A3B-GGUF"
    static let udIQ1SRevision = "85a51187d937d87d799be9a10fa30732ee31432c"
    static let udIQ1SDecoderFilename = "UD-IQ1_S/Qwen4-35B-A3B-UD-IQ1_S-00001-of-00002.gguf"
    static let udIQ1SPLEFilename = "UD-IQ1_S/Qwen4-35B-A3B-UD-IQ1_S-00002-of-00002.gguf"
    static let udIQ1SDecoderBytes: Int64 = 9_752_076_384
    static let udIQ1SPLEBytes: Int64 = 11_520_258_240
    static let udIQ1STotalBytes: Int64 = udIQ1SDecoderBytes + udIQ1SPLEBytes

    /// Only download the two UD-IQ1_S shards plus license/README instead of the
    /// entire multi-hundred-GB quantization repository.
    static let udIQ1SFileAllowlist = [
        udIQ1SDecoderFilename,
        udIQ1SPLEFilename,
        "LICENSE",
        "README.md",
    ]

    /// Bounded baseline context window; adaptive growth widens it on Macs or
    /// devices with spare memory using Qwen4's compact 20.5 KB/token KV cache.
    static let defaultContextTokens = 8_192
    static let defaultOutputTokens = 4_096

    /// Resident headroom when running hybrid Metal (attention + shared experts)
    /// with mmap-streamed CPU routed experts and SSD-lazy PLE.
    static let hybridLoadHeadroom: Int64 = 2_200_000_000

    /// Requires a 12 GB+ iPhone (e.g. iPhone 17/18 Pro Max) or Apple Silicon Mac.
    static let minimumPhysicalMemory: Int64 = 11_000_000_000
    static let memoryRequirement =
        "Qwen4-35B-A3B requires a device with at least 12 GB RAM (such as iPhone 18 Pro Max or Apple Silicon Mac) and ~22 GB of free storage for SSD-streamed inference."

    static var isEnabled: Bool {
        #if QWEN4_RUNTIME
        true
        #else
        false
        #endif
    }

    /// True for Qwen4 repo IDs, filenames, or GGUF architecture strings
    /// (`qwen4exp`). Guarded against matching `qwen-4b` / `qwen3-4b`.
    static func isFamily(_ identity: String) -> Bool {
        let lower = identity.lowercased()
        if lower.contains("qwen4exp") || lower.contains("qwen4_moe") || lower.contains("qwen4-moe") {
            return true
        }
        let pattern = #"qwen[-_]?4(?![0-9]?b\b)"#
        return lower.range(of: pattern, options: .regularExpression) != nil
    }

    static func isUDIQ1S(_ identity: String) -> Bool {
        identity.lowercased().contains("unsloth/qwen4-35b-a3b-gguf")
            || identity.lowercased().contains("qwen4-35b-a3b-ud-iq1_s")
    }

    static func unavailableReason(for identity: String) -> String? {
        guard !isEnabled, isFamily(identity) else { return nil }
        return "Qwen4 requires the llama.cpp b13032 runtime; this build uses an earlier one."
    }

    /// Non-thinking ChatML vision wrapper for Qwen4 + mmproj pairs in Lens.
    static func visionPrompt(_ prompt: String, marker: String) -> String {
        let content: String
        if prompt.contains(marker) {
            content = prompt
        } else if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            content = marker
        } else {
            content = "\(marker)\n\(prompt)"
        }
        return "<|im_start|>user\n\(content)<|im_end|>\n<|im_start|>assistant\n<think></think>"
    }

    /// Appended to `AssistantModelCatalog.sourcePresets`.
    static var presets: [AssistantModel] {
        guard isEnabled else { return [] }
        return [
            AssistantModel(
                id: "qwen4-35b-a3b-ud-iq1-s",
                repoID: udIQ1SRepoID,
                displayName: "Qwen4 35B A3B (UD-IQ1_S)",
                subtitle: "1.5-bit MoE · 21.3 GB · SSD-streamed PLE · 12 GB+ iOS & Mac",
                approxRAMBytes: 3_400_000_000,
                tags: ["reason", "thinking", "code", "moe", "quality"],
                contextWindowTokens: defaultContextTokens,
                downloadSizeBytes: udIQ1STotalBytes,
                platformCompatibility: .highMemoryMobileAndMac,
                capabilities: [.best, .newRelease, .thinking, .multilingual],
                supportsTools: true,
                runtime: .llamaCpp
            ),
        ]
    }
}
