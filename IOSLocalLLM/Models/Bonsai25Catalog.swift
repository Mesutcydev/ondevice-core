import Foundation

/// PrismML's GGUF re-quantization of Ternary Bonsai 2.5 27B. The PTQ1_0 file is
/// the only variant small enough for the iPhone's Metal budget; the MLX pack of
/// the same model is Mac-only and lives in AssistantModelCatalog beside this
/// entry.
///
/// The file needs the patched llama.cpp runtime (GGML_TYPE_PTQ1_0), so the
/// preset only exists in builds compiled with `BONSAI25_PTQ1`. Those builds must
/// select `build/LFM3OmniPrismNative`; the project guard refuses any other pair.
enum Bonsai25Catalog {
    static let ptq1RepoID = "prism-ml/Ternary-Bonsai-2.5-27B-GGUF"
    static let ptq1Revision = "28a7093cc25bc151cc2b284c5570f12ce343fdcf"
    static let ptq1Filename = "Ternary-Bonsai-2.5-27B-PTQ1_0.gguf"
    static let ptq1Bytes: Int64 = 5_993_834_848

    /// Bounded runtime allocation, not the model's advertised maximum. The
    /// extra 256 MiB of KV compared with 4K is included in load admission.
    static let ptq1ContextTokens = 8_192
    static let ptq1AdditionalContextHeadroom: Int64 = 256 * 1_024 * 1_024
    static let ptq1DefaultOutputTokens = 4_096

    /// The repository also carries PQ2_0, Q2_0 and an mmproj projector. Only the
    /// PTQ1_0 text file is validated for this app.
    static let ptq1FileAllowlist = [ptq1Filename]

    /// The 5.99 GB file only fits the Metal budget (0.85 x the working set) on
    /// 12 GB phones; smaller devices would fall back to CPU and thrash on the
    /// file's pages, so the download is refused there. Same 12 GB line the
    /// MiniCPM 35B entry uses.
    static let ptq1MinimumPhysicalMemory: Int64 = 11_000_000_000
    static let ptq1MemoryRequirement = "Ternary Bonsai 2.5 27B needs a device with at least 12 GB RAM to keep the 6 GB model on the GPU."

    static func isPTQ1(_ identity: String) -> Bool {
        identity.lowercased().contains("ternary-bonsai-2.5-27b-gguf")
    }

    /// False in builds whose llama.cpp runtime predates the PTQ1_0 patch; the
    /// row is then absent instead of offering a 6 GB download the runtime
    /// cannot load.
    static var isEnabled: Bool {
        #if BONSAI25_PTQ1
        true
        #else
        false
        #endif
    }

    /// Appended to `AssistantModelCatalog.sourcePresets`.
    ///
    /// Weights stay mmap'd, so only the KV cache, compute buffers and runtime
    /// are charged to the process budget; Metal residency is what limits it to
    /// 12 GB phones (the file must stay under 0.85 x the working-set limit).
    static var ptq1Presets: [AssistantModel] {
        guard isEnabled else { return [] }
        return [
            AssistantModel(
                id: "bonsai-2.5-27b-ptq1",
                repoID: ptq1RepoID,
                displayName: "Ternary Bonsai 2.5 27B (PTQ1_0)",
                subtitle: "1.75-bit · 6.0 GB download · text only",
                approxRAMBytes: 2_200_000_000,
                tags: ["reason", "thinking", "code", "quality"],
                contextWindowTokens: ptq1ContextTokens,
                downloadSizeBytes: ptq1Bytes,
                platformCompatibility: .highMemoryMobileAndMac,
                capabilities: [.best, .newRelease, .thinking, .multilingual],
                supportsTools: true,
                runtime: .llamaCpp
            ),
        ]
    }
}
