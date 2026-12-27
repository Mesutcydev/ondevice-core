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
    static let udIQ1SPresetID = "qwen4-35b-a3b-ud-iq1-s"

    // MARK: - UD-Q4_K_XL (4-bit Mac tier)
    //
    // Unsloth's Dynamic 4-bit quantization of the same model. The routed
    // experts carry ~4.8 effective bits per weight instead of IQ1_S's ~1.7,
    // which is the same quality tier as the NVFP4 W4A4 + FP8 checkpoint
    // recipes (NVIDIA Model Optimizer) that SGLang-class runtimes ship.
    // The shards only exist from the 2026-12 "official Qwen4 MTP" update
    // onward — UD-IQ1_S's original pin predates them — so this preset pins
    // the verified commit that carries BOTH quant directories. The optional
    // `engram/` replacement tables stay out of the allowlist: each quant
    // directory's shard 2 already embeds the complete per-layer n-gram
    // table that `LLAMA_LAZY_MODE_ON` streams from SSD.
    //
    // Resident budget: the non-expert decoder half is ~7.2 GB in Q4_K
    // (attention, shared experts, routers, embeddings, output), plus the
    // 2.2 GB hybrid-load headroom and bounded KV — hence ~10.5 GB
    // approxRAMBytes, above every iPhone per-app budget (Mac-only, like
    // Bonsai 27B ternary).
    static let udQ4KXLPresetID = "qwen4-35b-a3b-ud-q4-k-xl"
    static let udQ4KXLRevision = "3260a77d6f04ad2a5b227b1915b6a1d148140fad"
    static let udQ4KXLDecoderFilename = "UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf"
    static let udQ4KXLPLEFilename = "UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00002-of-00002.gguf"
    static let udQ4KXLDecoderBytes: Int64 = 24_719_106_144
    static let udQ4KXLPLEBytes: Int64 = 11_520_258_240
    static let udQ4KXLTotalBytes: Int64 = udQ4KXLDecoderBytes + udQ4KXLPLEBytes
    static let udQ4KXLFileAllowlist = [
        udQ4KXLDecoderFilename,
        udQ4KXLPLEFilename,
        "LICENSE",
        "README.md",
    ]
    /// Dedicated `LLMModels/` directory. Both quants share one HF repo, so
    /// the default repo-tail destination would mix two quantizations in one
    /// directory and `ggufLLM(in:)` would always load the higher-bit one.
    static let udQ4KXLStorageDirectoryName = "Qwen4-35B-A3B-GGUF-UD-Q4_K_XL"

    // MARK: - NVFP4 Q8-trunk (4-bit W4A4 iPhone & Mac tier)
    //
    // RadixArk's Model Optimizer NVFP4 checkpoint (routed experts NVFP4
    // W4A4 with FP8-E4M3 scales, FP8 per-layer embedding table) exported as
    // a self-hosted GGUF with the non-expert trunk requantized to Q8_0.
    // The original BF16 trunk (~7.4 GB resident) sits above the ~7.3 GB
    // Metal budget of a 12 GB iPhone, which forces the CPU-only ladder;
    // with the Q8_0 trunk the hybrid load fits (~3.7 GB Metal trunk +
    // hybrid headroom + KV). Shards 1–5 carry the original NVFP4 experts
    // and FP8 PLE; the tail shard carries the requantized trunk.
    //
    // Runtime verification (this repo's llama.cpp, M4): ggml mul_mat_ext
    // with NVFP4 weights + F32 activations + the checkpoint's input scale
    // reproduces the F32 reference at rel-RMS ≈ 1.01 on both the CPU and
    // Metal backends.
    //
    // Revision and filenames are coordinated with the sibling app's
    // catalog (same published repo); re-uploading to the repo invalidates
    // the pin for both apps.
    //
    // ONE revision for the whole repo: public builds replace any per-preset
    // pin with the single AuditedModelRevisions.json entry for the repo
    // (HFModelDownloadManager.init). b50fdb3f carries the plain Q8T shards
    // byte-identical to the earlier 5199bf8c pin, plus the LES set.
    static let nvfp4Q8TPresetID = "qwen4-35b-a3b-nvfp4-q8t"
    static let nvfp4Q8TRepoID = "Hugme06/Qwen4-35B-A3B-NVFP4-GGUF"
    static let nvfp4Q8TRevision = "b50fdb3f2ae4f188b42e325f92dcd30e642206e6"
    static let nvfp4Q8TFilenames: [String] = (1...6).map {
        String(format: "Qwen4-35B-A3B-NVFP4-Q8T-%05d-of-00006.gguf", $0)
    }
    static let nvfp4Q8TBytes: Int64 = 43_873_845_440
    // Hugme06/Qwen4-35B-A3B-NVFP4-GGUF ships README.md and no separate LICENSE file.
    static let nvfp4Q8TFileAllowlist = nvfp4Q8TFilenames + ["README.md"]

    // ── LES in-place variant ────────────────────────────────────────────────
    // Same weights, byte-moved into the LES expert-major layout (per-layer I8
    // carrier + per-family strided views). Published at the same revision as
    // the plain Q8T set (see nvfp4Q8TRevision).
    static let nvfp4Q8TLESPresetID = "qwen4-35b-a3b-nvfp4-q8t-les"
    static let nvfp4Q8TLESStorageDirectoryName = "Qwen4-35B-A3B-NVFP4-Q8T-LES-GGUF"
    // Shards 1-4 are LES-packed expert-major; shards 5-6 (the SSD-lazy PLE
    // table and the remainder) carry no routed experts and ship byte-identical
    // to the plain Q8T set.
    static let nvfp4Q8TLESRevision = nvfp4Q8TRevision
    static let nvfp4Q8TLESFilenames: [String] = (1...6).map {
        String(format: "Qwen4-35B-A3B-NVFP4-Q8T-LES-%05d-of-00006.gguf", $0)
    }
    // Sum of the six published shard sizes at b50fdb3f.
    static let nvfp4Q8TLESBytes: Int64 = 43_874_603_712
    static let nvfp4Q8TLESFileAllowlist = nvfp4Q8TLESFilenames + ["README.md"]

    // ── NVFP4 Fast (Q2_K experts + Q8_0 trunk) ──────────────────────────────
    // Same Q8_0 non-expert trunk (~3.7 GB on Metal) with Q2_K routed experts
    // for faster SSD streaming and higher Metal expert-cache coverage.
    static let nvfp4FastPresetID = "qwen4-35b-a3b-nvfp4-fast"
    static let nvfp4FastRevision = "eb38b555e86eac8b0f30cee5c716397e21029f15"
    static let nvfp4FastStorageDirectoryName = "Qwen4-35B-A3B-NVFP4-Fast-GGUF"
    static let nvfp4FastFilenames: [String] = (1...6).map {
        String(format: "Qwen4-35B-A3B-NVFP4-Fast-%05d-of-00006.gguf", $0)
    }
    static let nvfp4FastBytes: Int64 = 36_324_098_240
    static let nvfp4FastFileAllowlist = nvfp4FastFilenames

    // MARK: - Pack of Pups (LoyalAI ternary Qwen4-35B-A3B fine-tune)
    //
    // LoyalAI's ternary fine-tune of Qwen4-35B-A3B (Apache-2.0). Loyal ships a
    // custom pack for vLLM; this self-hosted GGUF starts from DogukanUrker's
    // bit-exact PTQ1_S repack (checked against Loyal's files): routed experts
    // are un-rotated (Loyal's signs + block-512 Hadamard) and stored as Q2_K,
    // while the Q8_0 trunk (~3.7 GB on Metal) and the 4.5 GB ternary (PTQ1_0)
    // n-gram table are kept byte for byte. Same SSD-streamed MoE residency as
    // the Qwen4 presets with a lazy n-gram table.
    static let packOfPupsPresetID = "pack-of-pups-q2k-gguf"
    static let packOfPupsRepoID = "Hugme06/Pack-of-Pups-GGUF"
    static let packOfPupsRevision = "364d0f8aa8e71092dfddc8c2fe13369fb9beda31"
    static let packOfPupsFilenames: [String] = (1...4).map {
        String(format: "Pack-of-Pups-Q2_K-%05d-of-00004.gguf", $0)
    }
    static let packOfPupsBytes: Int64 = 18_641_671_064
    static let packOfPupsFileAllowlist = packOfPupsFilenames + ["LICENSE"]

    // MARK: - Qwen4-35B-A3B DFlash2 speculative drafter (optional download)
    //
    // Block-diffusion parallel drafter (~395M params, Q4_K_M ~240 MB) trained
    // by RadixArk / Inco AI (Apache-2.0) and quantized to GGUF by maternion.
    // Taps target layers [20, 24, 28, 32, 36] with `dflash.target_feature_tap
    // = attn_input` (wired via PR #33695). Activates automatically on Metal
    // when installed alongside any Qwen4-35B-A3B / Pack of Pups target.
    struct Drafter: Equatable, Sendable {
        let repoID: String
        let revision: String
        let filename: String
        let bytes: Int64
        let targetRepoID: String
        let storageDirectoryName: String

        var fileAllowlist: [String] { [filename, "README.md"] }
    }

    static let dflash2Drafter = Drafter(
        repoID: "maternion/Qwen4-35B-A3B-DFlash2-GGUF",
        revision: "7be07e1b0043b6de7365249638ff8444041f6c9c",
        filename: "Qwen4-35B-A3B-DFlash2-Q4_K_M.gguf",
        bytes: 240_358_912,
        targetRepoID: udIQ1SRepoID,
        storageDirectoryName: "Qwen4-35B-A3B-DFlash2-GGUF"
    )

    static let drafters: [Drafter] = [dflash2Drafter]

    private static func squashed(_ identity: String) -> String {
        identity.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func isDrafter(_ identity: String) -> Bool {
        let id = squashed(identity)
        return id.contains("qwen4") && id.contains("dflash2")
    }

    static func drafter(forTarget identity: String) -> Drafter? {
        guard isFamily(identity), !isDrafter(identity) else { return nil }
        return dflash2Drafter
    }

    /// The 12 GB minimum RAM gate applies to the UD-IQ1_S preset row and to
    /// bare custom downloads of the shared repo — but never to the 4-bit
    /// sibling preset, which is gated by `.macOnly` instead, nor to the small
    /// DFlash2 companion drafter.
    static func isIQ1SPresetDownload(id: String, repoID: String) -> Bool {
        guard !isDrafter(id), !isDrafter(repoID) else { return false }
        return id == udIQ1SPresetID || (isUDIQ1S(repoID) && id != udQ4KXLPresetID)
    }

    /// True for any Qwen4-family mobile/high-RAM preset or bare custom download
    /// (UD-IQ1_S, NVFP4 Q8T / LES / Fast, Pack of Pups) that requires a 12 GB+ device.
    /// Excludes the `.macOnly` UD-Q4_K_XL sibling and the 240 MB DFlash2 drafter.
    static func requiresHighMemoryDownload(id: String, repoID: String) -> Bool {
        guard !isDrafter(id), !isDrafter(repoID) else { return false }
        return isIQ1SPresetDownload(id: id, repoID: repoID)
            || id == nvfp4Q8TPresetID
            || id == nvfp4Q8TLESPresetID
            || id == nvfp4FastPresetID
            || id == packOfPupsPresetID
            || isNVFP4Q8T(repoID)
            || isPackOfPups(repoID)
    }

    /// True for the published NVFP4 Q8-trunk repo (a different repo from
    /// unsloth's multi-quantization GGUF collection).
    static func isNVFP4Q8T(_ identity: String) -> Bool {
        let lower = identity.lowercased()
        return lower.contains("hugme06/qwen4-35b-a3b-nvfp4-gguf")
            || lower.contains("qwen4-35b-a3b-nvfp4-q8t")
            || lower.contains("qwen4-35b-a3b-nvfp4-fast")
    }

    /// True for the NVFP4 Fast (Q2_K experts + Q8_0 trunk) preset or shard names.
    static func isNVFP4Fast(_ identity: String) -> Bool {
        let lower = identity.lowercased()
        return lower == nvfp4FastPresetID
            || lower.contains("qwen4-35b-a3b-nvfp4-fast")
    }

    /// True for LoyalAI's Pack of Pups Qwen4-35B-A3B fine-tune repo, preset ID,
    /// or shard filenames.
    static func isPackOfPups(_ identity: String) -> Bool {
        let lower = identity.lowercased()
        return lower.contains("pack-of-pups")
            || lower.contains("pack_of_pups")
            || lower.contains("pack of pups")
    }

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
        "Qwen4-35B-A3B and Pack of Pups require a device with at least 12 GB RAM (such as iPhone 18 Pro Max or Apple Silicon Mac) and 19–44 GB of free storage (depending on the version) for SSD-streamed inference."

    static var isEnabled: Bool {
        #if QWEN4_RUNTIME
        true
        #else
        false
        #endif
    }

    /// Pack of Pups relies on both `qwen4exp` + lazy PLE (`QWEN4_RUNTIME`) and
    /// the PTQ1_0 ternary tensor type (`BONSAI25_PTQ1`) for its 4.5 GB n-gram table.
    static var isPackOfPupsEnabled: Bool {
        isEnabled && Bonsai25Catalog.isEnabled
    }

    /// True for Qwen4 repo IDs, filenames, or GGUF architecture strings
    /// (`qwen4exp`), including Pack of Pups (a Qwen4-35B-A3B fine-tune).
    /// Guarded against matching `qwen-4b` / `qwen3-4b`.
    static func isFamily(_ identity: String) -> Bool {
        let lower = identity.lowercased()
        if isPackOfPups(lower)
            || lower.contains("qwen4exp")
            || lower.contains("qwen4_moe")
            || lower.contains("qwen4-moe") {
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
        if isPackOfPups(identity), !isPackOfPupsEnabled {
            return "Pack of Pups requires the llama.cpp Qwen4 + PTQ1_0 runtime; this build uses an earlier one."
        }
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
        var list: [AssistantModel] = [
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
            AssistantModel(
                id: udQ4KXLPresetID,
                repoID: udIQ1SRepoID,
                displayName: "Qwen4 35B A3B (UD-Q4_K_XL)",
                subtitle: "4-bit MoE · 36.2 GB · SSD-streamed PLE · Mac",
                // Resident non-expert decoder (~7.2 GB) + hybrid load
                // headroom + bounded KV. Refuses on every iPhone per-app
                // budget; the `.macOnly` badge matches.
                approxRAMBytes: 10_500_000_000,
                tags: ["reason", "thinking", "code", "moe", "quality"],
                contextWindowTokens: defaultContextTokens,
                downloadSizeBytes: udQ4KXLTotalBytes,
                platformCompatibility: .macOnly,
                capabilities: [.best, .newRelease, .thinking, .multilingual],
                supportsTools: true,
                runtime: .llamaCpp,
                storageDirectoryName: udQ4KXLStorageDirectoryName
            ),
            AssistantModel(
                id: nvfp4Q8TPresetID,
                repoID: nvfp4Q8TRepoID,
                displayName: "Qwen4 35B A3B (NVFP4 Q8 trunk)",
                subtitle: "NVFP4 experts · Q8_0 trunk · 43.9 GB · SSD MoE · 12 GB+ iOS & Mac",
                // Q8_0 non-expert trunk (~3.7 GB Metal residency) + hybrid
                // load headroom + bounded KV — inside the 12 GB iPhone
                // budget, unlike the BF16-trunk export this replaces.
                approxRAMBytes: 4_600_000_000,
                tags: ["reason", "thinking", "code", "moe", "quality"],
                contextWindowTokens: defaultContextTokens,
                downloadSizeBytes: nvfp4Q8TBytes,
                platformCompatibility: .highMemoryMobileAndMac,
                capabilities: [.best, .newRelease, .thinking, .multilingual],
                supportsTools: true,
                runtime: .llamaCpp
            ),
            AssistantModel(
                id: nvfp4Q8TLESPresetID,
                repoID: nvfp4Q8TRepoID,
                displayName: "Qwen4 35B A3B (NVFP4 · LES stream)",
                subtitle: "LES streamed experts · 12 GB+ iOS & Mac",
                // Same weights as the Q8 trunk preset, byte-moved into the
                // LES expert-major layout. The runtime pages experts in on
                // demand (no Metal LRU cache); the MiniCPM5 15B equivalent
                // measured 8.7-10.3 tok/s where the plain layout could not
                // even load on a 12 GB iPhone.
                approxRAMBytes: 4_600_000_000,
                tags: ["reason", "thinking", "code", "moe", "quality", "new"],
                contextWindowTokens: defaultContextTokens,
                downloadSizeBytes: nvfp4Q8TLESBytes,
                platformCompatibility: .highMemoryMobileAndMac,
                capabilities: [.best, .newRelease, .thinking, .multilingual],
                supportsTools: true,
                runtime: .llamaCpp,
                storageDirectoryName: nvfp4Q8TLESStorageDirectoryName
            ),
            AssistantModel(
                id: nvfp4FastPresetID,
                repoID: nvfp4Q8TRepoID,
                displayName: "Qwen4 35B A3B (NVFP4 Fast)",
                subtitle: "Q2_K experts · Q8_0 trunk · 36.3 GB · SSD MoE · 12 GB+ iOS & Mac",
                approxRAMBytes: 4_600_000_000,
                tags: ["reason", "thinking", "code", "moe", "quality", "fast"],
                contextWindowTokens: defaultContextTokens,
                downloadSizeBytes: nvfp4FastBytes,
                platformCompatibility: .highMemoryMobileAndMac,
                capabilities: [.best, .fast, .newRelease, .thinking, .multilingual],
                supportsTools: true,
                runtime: .llamaCpp,
                storageDirectoryName: nvfp4FastStorageDirectoryName
            ),
        ]
        if isPackOfPupsEnabled {
            list.append(
                AssistantModel(
                    id: packOfPupsPresetID,
                    repoID: packOfPupsRepoID,
                    displayName: "Pack of Pups",
                    subtitle: "Q2_K experts · ternary n-gram · 18.6 GB · SSD MoE · 12 GB+ iOS & Mac",
                    approxRAMBytes: 4_600_000_000,
                    tags: ["reason", "thinking", "code", "moe", "agent", "fast"],
                    contextWindowTokens: defaultContextTokens,
                    downloadSizeBytes: packOfPupsBytes,
                    platformCompatibility: .highMemoryMobileAndMac,
                    capabilities: [.newRelease, .thinking],
                    supportsTools: true,
                    runtime: .llamaCpp
                )
            )
        }
        return list
    }
}
