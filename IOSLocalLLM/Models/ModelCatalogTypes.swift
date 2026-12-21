import SwiftUI
import os

// MARK: - ModelCatalogTypes
//
// Shared metadata enums for catalog entries. Lives at the Model layer
// (not Views/) so non-UI code — download manager, gated-repo probe,
// onboarding picker filters — can reason about capabilities and
// vendor without importing SwiftUI.
//
// `KCapabilityPill` and `KVendorThumb` in Views/Components/ consume
// these and own the visual rendering.

// MARK: - Platform compatibility

/// Curated platform support for models whose runtime requirements cannot be
/// inferred from RAM alone. `MemoryAdvisor` still decides whether a supported
/// model fits the exact device; this handles hard publisher constraints such
/// as a build explicitly marked as laptop-only.
enum ModelPlatformCompatibility: String, Codable, Hashable, Sendable {
    case mobileAndMac
    case highMemoryMobileAndMac
    case macOnly

    var label: String {
        switch self {
        case .mobileAndMac:           return "iPhone · iPad · Mac"
        case .highMemoryMobileAndMac: return "high-memory iOS · Mac"
        case .macOnly:                return "Mac only"
        }
    }

    var symbol: String {
        switch self {
        case .mobileAndMac:           return "iphone.and.arrow.forward"
        case .highMemoryMobileAndMac: return "memorychip"
        case .macOnly:                return "laptopcomputer"
        }
    }

    var detail: String {
        switch self {
        case .mobileAndMac:
            return "Runs on supported iPhone, iPad, and Apple silicon Mac devices."
        case .highMemoryMobileAndMac:
            return "Requires a high-memory iPhone or iPad; Apple silicon Macs are also supported. Exact fit depends on live memory."
        case .macOnly:
            return "This build exceeds the iOS per-app memory budget and is available only on Apple silicon Mac."
        }
    }

    var supportsCurrentPlatform: Bool {
        #if os(macOS) || targetEnvironment(macCatalyst)
        return true
        #else
        switch self {
        case .macOnly:
            return false
        case .highMemoryMobileAndMac:
            return ProcessInfo.processInfo.physicalMemory >= 11_000_000_000
        case .mobileAndMac:
            return true
        }
        #endif
    }
}

// MARK: - ModelCapability
//
// User-facing capability tags shown as colored pills on catalog rows.
// Multiple can apply per model (e.g. Qwen3-VL gets [.vision, .thinking,
// .best]).
//
// Ordering matches the display order on a row: status tags first
// (recommended/best/new), then capability tags (vision/thinking),
// then a gated lock last.

public enum ModelCapability: String, CaseIterable, Codable, Hashable, Sendable {
    case recommended    // we suggest this for the user's device
    case best           // peak quality at this size class
    case newRelease     // shipped recently — surface to discovery
    case vision         // multimodal (image + text in)
    case thinking       // emits reasoning trace (Qwen3 /think, DeepSeek-R1)
    case tools          // reliably emits/consumes tool-call JSON (function calling)
    case coder          // code-specialized weights (Qwen2.5-Coder, etc.)
    case fast           // sub-2B / latency-tuned — snappiest decode
    case multilingual   // strong non-English coverage (Qwen, Gemma, Kokoro voices)
    case gated          // requires HF token

    /// Title-cased label for the pill ("Vision", "Thinking", …).
    var label: String {
        switch self {
        case .recommended:  return "Recommended"
        case .best:         return "Best"
        case .newRelease:   return "New"
        case .vision:       return "Vision"
        case .thinking:     return "Thinking"
        case .tools:        return "Tools"
        case .coder:        return "Coder"
        case .fast:         return "Fast"
        case .multilingual: return "Multilingual"
        case .gated:        return "Gated"
        }
    }

    /// SF Symbol for the pill leading glyph.
    var symbol: String {
        switch self {
        case .recommended:  return "checkmark.seal.fill"
        case .best:         return "crown.fill"
        case .newRelease:   return "sparkles"
        case .vision:       return "eye.fill"
        case .thinking:     return "lightbulb.fill"
        case .tools:        return "wrench.and.screwdriver.fill"
        case .coder:        return "chevron.left.forwardslash.chevron.right"
        case .fast:         return "bolt.fill"
        case .multilingual: return "globe"
        case .gated:        return "lock.fill"
        }
    }

    /// Foreground hue for the pill — semantic-fixed so users can
    /// learn the color → meaning mapping across the app. The Kodu
    /// theme's rose palette doesn't apply here; semantic markers
    /// need to be distinct from brand color.
    var tint: Color {
        switch self {
        case .recommended: return Color(red: 0.255, green: 0.722, blue: 0.392)   // emerald
        case .best:        return Color(red: 0.196, green: 0.659, blue: 0.396)   // forest green
        case .newRelease:  return Color(red: 0.961, green: 0.486, blue: 0.149)   // pumpkin
        case .vision:      return Color(red: 0.557, green: 0.745, blue: 0.431)   // sage — matches T.accent2
        case .thinking:    return Color(red: 0.612, green: 0.420, blue: 0.871)   // amethyst
        case .tools:       return Color(red: 0.204, green: 0.553, blue: 0.898)   // azure
        case .coder:       return Color(red: 0.133, green: 0.600, blue: 0.553)   // teal
        case .fast:        return Color(red: 0.945, green: 0.769, blue: 0.204)   // amber
        case .multilingual:return Color(red: 0.400, green: 0.420, blue: 0.847)   // indigo
        case .gated:       return Color(red: 0.878, green: 0.443, blue: 0.498)   // rose (matches T.accent)
        }
    }

    // MARK: - Inference
    //
    // Capability markers inferable from a model's identity, surfaced as
    // pills in addition to any curated/explicit capabilities. Centralizes
    // the "does this row deserve a Tools / Coder / Fast / Multilingual
    // pill" decision so every render path (assistant picker rows, catalog
    // family cards) agrees instead of each re-deriving from substrings.
    //
    // `supportsTools` stays the single source of truth for the .tools pill
    // — we surface it here rather than duplicating it into every preset's
    // `capabilities` literal.

    static func inferred(repoID: String,
                         tags: [String] = [],
                         supportsTools: Bool = false) -> Set<ModelCapability> {
        var out: Set<ModelCapability> = []
        let lower = repoID.lowercased()
        let tagSet = Set(tags.map { $0.lowercased() })

        if supportsTools { out.insert(.tools) }
        if lower.contains("coder") || lower.contains("-code") || tagSet.contains("code") {
            out.insert(.coder)
        }
        if tagSet.contains("fast") || tagSet.contains("light") {
            out.insert(.fast)
        }
        // Multilingual: families with strong documented non-English coverage.
        // Deliberately narrow — a bare repo id with none of these markers
        // gets no multilingual pill rather than a guessed one.
        if lower.contains("qwen") || lower.contains("bonsai") || lower.contains("gemma")
            || lower.contains("aya") || lower.contains("bloom") {
            out.insert(.multilingual)
        }
        return out
    }
}

// MARK: - ModelRuntime
//
// Which on-device inference engine actually executes a model. This is a
// real, testable axis on iPhone: the same family can run through Apple's
// MLX (4/6/8-bit safetensors) or through llama.cpp (GGUF), with different
// speed / memory / quality trade-offs. Surfacing it lets the compare and
// benchmark surfaces label a result honestly ("Qwen3-4B · MLX 4-bit" vs
// "… · GGUF Q4_K_M") instead of pretending every number is comparable.

public enum ModelRuntime: String, Codable, Hashable, CaseIterable, Sendable {
    case mlx        // Apple MLX (MLXLLM / MLXVLM) — safetensors
    case llamaCpp   // llama.cpp + GGUF (LlamaCppBridge / mtmd)
    case coreAI     // Apple Core AI + .aimodel resource pack (iOS 27+)
    // Native Edge0 expert-streaming runtime. Catalog entries opt in explicitly;
    // installed models are detected from the declared config architecture.
    case edge0MLX

    /// Short badge label shown on picker rows and result cards.
    var label: String {
        switch self {
        case .mlx:      return "MLX"
        case .llamaCpp: return "GGUF"
        case .coreAI:   return "CORE AI"
        case .edge0MLX: return "EDGE0"
        }
    }

    /// Stable lowercase runtime identifier for OpenAI/Ollama metadata.
    var apiFormat: String {
        switch self {
        case .mlx:      return "mlx"
        case .llamaCpp: return "gguf"
        case .coreAI:   return "coreai"
        case .edge0MLX: return "edge0mlx"
        }
    }
}

// MARK: - ModelVendor
//
// Issuer/publisher of the model — drives the thumbnail. Inferred from
// the repo ID prefix in most cases (apple/, google/, mlx-community/,
// ggml-org/, mistralai/, Qwen/, ibm-granite/) so existing catalog
// entries get a vendor for free without manual annotation.

enum ModelVendor: String, Codable, Hashable {
    case apple
    case google
    case mistral
    case qwen
    case ibm
    case meta
    case huggingFace
    case ggmlOrg
    case mlxCommunity
    case liquid
    case prism
    case generic

    /// Best-effort inference from a HuggingFace repo id.
    /// Model-family names take priority over packaging orgs (`mlx-community/`,
    /// `ggml-org/`, `unsloth/`) so `"mlx-community/Qwen3-4B"` resolves to `.qwen`.
    static func infer(from repoID: String) -> ModelVendor {
        let lower = repoID.lowercased()
        // 1. Model-family match (wins over community/quantizer packaging orgs)
        if lower.contains("qwen") || lower.contains("qwq")          { return .qwen }
        if lower.contains("gemma") || lower.contains("gemini")      { return .google }
        if lower.contains("llama")                                  { return .meta }
        if lower.contains("mistral") || lower.contains("ministral")
            || lower.contains("mixtral") || lower.contains("pixtral") { return .mistral }
        if lower.contains("granite")                                { return .ibm }
        if lower.contains("smolvlm") || lower.contains("smollm")    { return .huggingFace }
        if lower.contains("lfm2") || lower.contains("lfm3") || lower.contains("lfm-") { return .liquid }
        if lower.contains("bonsai")                                 { return .prism }
        if lower.contains("fastvlm")                                { return .apple }

        // 2. Org-prefix match (before the slash)
        let org = lower.split(separator: "/").first.map(String.init) ?? lower
        switch org {
        case "apple":                       return .apple
        case "google":                      return .google
        case "mistralai":                   return .mistral
        case "qwen":                        return .qwen
        case "ibm-granite", "ibm":          return .ibm
        case "meta-llama", "meta":          return .meta
        case "huggingfacetb", "huggingface":return .huggingFace
        case "ggml-org":                    return .ggmlOrg
        case "mlx-community":               return .mlxCommunity
        case "liquidai":                    return .liquid
        case "prism-ml":                    return .prism
        default: break
        }
        return .generic
    }

    // MARK: - Thumbnail rendering data
    //
    // We render thumbnails procedurally (monogram letter on a brand
    // gradient) rather than ship per-vendor assets. Reasons:
    //   • Zero binary bloat
    //   • Survives any future logo changes
    //   • Renders consistently in light/dark without dual assets

    /// Single character/short string drawn on the tile.
    var monogram: String {
        switch self {
        case .apple:        return ""    // SF Symbol used instead
        case .google:       return "G"
        case .mistral:      return "M"
        case .qwen:         return "Q"
        case .ibm:          return "IBM"
        case .meta:         return "M"
        case .huggingFace:  return "🤗"
        case .ggmlOrg:      return "g"
        case .mlxCommunity: return "x"
        case .liquid:       return "L"
        case .prism:        return "P"
        case .generic:      return "•"
        }
    }

    /// SF Symbol to draw instead of `monogram`, when one fits better
    /// (Apple).
    var systemSymbol: String? {
        switch self {
        case .apple: return "apple.logo"
        default:     return nil
        }
    }

    /// Gradient pair for the tile background. The two stops are the
    /// top-left → bottom-right corners.
    var gradient: (Color, Color) {
        switch self {
        case .apple:        return (Color(white: 0.18), Color(white: 0.04))
        case .google:       return (Color(red: 0.302, green: 0.561, blue: 0.992),    // #4d8fff
                                    Color(red: 0.169, green: 0.396, blue: 0.890))    // #2b65e3
        case .mistral:      return (Color(red: 0.992, green: 0.529, blue: 0.180),    // #FD872E
                                    Color(red: 0.875, green: 0.247, blue: 0.067))    // #DF3F11
        case .qwen:         return (Color(red: 0.475, green: 0.451, blue: 0.984),    // #7973FB
                                    Color(red: 0.341, green: 0.282, blue: 0.847))    // #5748D8
        case .ibm:          return (Color(red: 0.063, green: 0.388, blue: 0.984),    // #1063FB
                                    Color(red: 0.024, green: 0.180, blue: 0.580))    // #062E94
        case .meta:         return (Color(red: 0.314, green: 0.514, blue: 0.969),    // #5083F7
                                    Color(red: 0.106, green: 0.282, blue: 0.733))    // #1B48BB
        case .huggingFace:  return (Color(red: 1.000, green: 0.835, blue: 0.314),    // #FFD550
                                    Color(red: 0.969, green: 0.620, blue: 0.122))    // #F79E1F
        case .ggmlOrg:      return (Color(red: 0.231, green: 0.231, blue: 0.247),    // slate
                                    Color(red: 0.082, green: 0.082, blue: 0.106))
        case .mlxCommunity: return (Color(red: 0.196, green: 0.659, blue: 0.604),    // teal
                                    Color(red: 0.063, green: 0.392, blue: 0.392))
        case .liquid:       return (Color(red: 0.451, green: 0.694, blue: 0.969),    // sky
                                    Color(red: 0.235, green: 0.435, blue: 0.808))
        case .prism:        return (Color(red: 0.553, green: 0.353, blue: 0.969),    // violet
                                    Color(red: 0.255, green: 0.137, blue: 0.663))
        case .generic:      return (Color(red: 0.482, green: 0.475, blue: 0.529),
                                    Color(red: 0.282, green: 0.275, blue: 0.337))
        }
    }

    /// Display name for the vendor — surfaces in the "by Google",
    /// "by Mistral AI" caption under a model row when we want extra
    /// context.
    var displayName: String {
        switch self {
        case .apple:        return "Apple"
        case .google:       return "Google"
        case .mistral:      return "Mistral AI"
        case .qwen:         return "Qwen"
        case .ibm:          return "IBM"
        case .meta:         return "Meta"
        case .huggingFace:  return "Hugging Face"
        case .ggmlOrg:      return "ggml-org"
        case .mlxCommunity: return "MLX Community"
        case .liquid:       return "Liquid AI"
        case .prism:        return "Prism ML"
        case .generic:      return "Community"
        }
    }
}

enum LocalModelRole: String, CaseIterable, Codable, Hashable {
    case assistant
    case vision
    case voice
    case image      // text-to-image diffusion (SD / SDXL); not runnable through the LLM/VLM/voice runtimes
    case utility    // companion artifacts such as speculative drafters
}

/// Routing contract for a single model package that can serve Assistant and
/// Lens. A fitting VLM runtime may be shared, while oversized vision models
/// remain usable through an independently bounded Assistant text runtime.
enum DualRoleModelPolicy {
    static func isTextAndVision(repoID: String, directory: URL? = nil) -> Bool {
        if AssistantModelCatalog.presets.contains(where: {
            $0.repoID.caseInsensitiveCompare(repoID) == .orderedSame
                && $0.runtime == .mlx && $0.capabilities.contains(.vision)
        }) { return true }
        // Imported packs must have a type registered in both pinned factories.
        // A name or a vision badge alone is not an executable chat contract.
        guard let directory,
              LocalModelRegistry.isUnifiedTextVisionPack(in: directory),
              LocalModelRegistry.unsupportedTextRuntimeReason(in: directory) == nil,
              LocalModelRegistry.unsupportedVisionRuntimeReason(in: directory) == nil else { return false }
        return true
    }
}

enum LocalModelOrigin: String, CaseIterable, Codable, Hashable {
    case system
    case preset
    case bundled
    case downloaded
    case imported
    case custom
}

struct LocalModelDescriptor: Identifiable, Hashable {
    let id: String
    let repoID: String
    let displayName: String
    let subtitle: String
    let role: LocalModelRole
    let origin: LocalModelOrigin
    let vendor: ModelVendor
    let capabilities: Set<ModelCapability>
    let runtime: ModelRuntime?
    let approxRAMBytes: Int64
    let contextWindowTokens: Int
    let supportsTools: Bool
    let voiceEngine: VoiceEngineKind?

    var assistantModel: AssistantModel? {
        guard role == .assistant else { return nil }
        return AssistantModel(
            id: id,
            repoID: repoID,
            displayName: displayName,
            subtitle: subtitle,
            approxRAMBytes: approxRAMBytes,
            tags: assistantTags,
            contextWindowTokens: contextWindowTokens,
            capabilities: capabilities,
            supportsTools: supportsTools,
            runtime: runtime ?? .mlx
        )
    }

    private var assistantTags: [String] {
        var tags: [String] = []
        switch origin {
        case .preset:
            break
        case .imported:
            tags.append("local")
        case .downloaded:
            tags.append("downloaded")
        case .custom:
            tags.append("custom")
        case .system:
            tags.append("system")
        case .bundled:
            tags.append("bundled")
        }
        if capabilities.contains(.thinking) { tags.append("thinking") }
        if supportsTools { tags.append("tools") }
        return tags
    }
}

enum LocalModelRegistry {
    static let assistantSelectionPrefixes = ["downloaded:", "imported:", "custom:"]
    static let defaultVisionSelectionID = FastVLMService.modelID

    /// Repository IDs that shipped as selectable visual models in older
    /// builds but now have a safer, API-compatible runtime representation.
    /// Keep this at the selection boundary so every caller (Lens, narrator,
    /// residency advisor, picker, and LocalAIController) sees one canonical
    /// model/backend without each feature maintaining its own migration.
    private static let legacyVisionSelectionAliases: [String: String] = [
        "mlx-community/gemma-3-4b-it-4bit": "ggml-org/gemma-3-4b-it-GGUF",
    ]

    private static let voiceKeywords = [
        "kitten", "kokoro", "kittentts", "kitten-tts", "kitten_tts",
        "whisper", "tts", "voicedesign", "voice-design", "voice_design",
        "speecht5", "speech-t5", "bark", "vits", "styletts", "style-tts",
        "parakeet", "moonshine", "piper",
    ]

    private static let visionKeywords = [
        "-vl", "_vl", "vision", "llava", "paligemma", "moondream",
        "smolvlm", "internvl", "minicpmv", "kosmos", "phi-3-v", "phi3v",
        "idefics",
    ]

    static func unwrapAssistantSelectionID(_ stored: String) -> String {
        for prefix in assistantSelectionPrefixes where stored.hasPrefix(prefix) {
            return String(stored.dropFirst(prefix.count))
        }
        return stored
    }

    static func assistantSelectionOrigin(for stored: String) -> LocalModelOrigin {
        if stored.hasPrefix("downloaded:") { return .downloaded }
        if stored.hasPrefix("imported:") { return .imported }
        if stored.hasPrefix("custom:") { return .custom }
        return .preset
    }

    static func assistantSelectionID(for repoID: String, origin: LocalModelOrigin) -> String {
        switch origin {
        case .preset:
            if let preset = AssistantModelCatalog.presets.first(where: { $0.repoID == repoID }) {
                return preset.id
            }
            return repoID
        case .imported:
            return "imported:\(repoID)"
        case .custom:
            return "custom:\(repoID)"
        case .downloaded:
            return "downloaded:\(repoID)"
        case .system, .bundled:
            return repoID
        }
    }

    static func assistantSelectionID(for model: DownloadableModel) -> String {
        if let preset = AssistantModelCatalog.preset(id: model.id, repoID: model.sourceRepoID) {
            return preset.id
        }
        return assistantSelectionID(for: model.sourceRepoID, origin: origin(for: model))
    }

    static func storedVisionSelectionID(_ storedRepoID: String) -> String {
        let migrated = AppStoreModelPolicy.visionSelection(storedRepoID)
        if migrated != storedRepoID { return migrated }
        guard !storedRepoID.isEmpty else { return defaultVisionSelectionID }
        return legacyVisionSelectionAliases[storedRepoID.lowercased()] ?? storedRepoID
    }

    static func isDefaultVisionSelection(_ selectionID: String) -> Bool {
        !AppStoreModelPolicy.isPublicDistribution && (selectionID.isEmpty || selectionID == defaultVisionSelectionID)
    }

    static func persistedVisionRepoID(for selectionID: String) -> String {
        isDefaultVisionSelection(selectionID) ? "" : selectionID
    }

    static func setVisionSelection(_ selectionID: String, settings: AppSettings = .shared) {
        settings.cameraVisualModelID = persistedVisionRepoID(for: selectionID)
    }

    static func visionRuntime(forStoredSelectionID storedRepoID: String,
                              catalog: [DownloadableModel]) -> ModelRuntime {
        visualDescriptor(forStoredSelectionID: storedRepoID, catalog: catalog).runtime ?? .mlx
    }

    static func visionMemoryAdvisorKey(for selectionID: String) -> String {
        let normalized = storedVisionSelectionID(selectionID)
        if isDefaultVisionSelection(normalized) { return defaultVisionSelectionID }
        return "vision:\(persistedVisionRepoID(for: normalized))"
    }

    static func visualSelectionID(for model: DownloadableModel) -> String {
        model.id == defaultVisionSelectionID ? defaultVisionSelectionID : model.sourceRepoID
    }

    static func visualDescriptor(forStoredSelectionID storedRepoID: String,
                                 catalog: [DownloadableModel]) -> LocalModelDescriptor {
        let selectionID = storedVisionSelectionID(storedRepoID)
        if selectionID == defaultVisionSelectionID {
            if let fastVLM = catalog.first(where: { $0.id == defaultVisionSelectionID }) {
                return descriptor(for: fastVLM, forcedRole: .vision, forcedOrigin: .bundled)
            }
            return LocalModelDescriptor(
                id: defaultVisionSelectionID,
                repoID: FastVLMConfig.defaultRepoID,
                displayName: "FastVLM (built-in)",
                subtitle: "Apple's encoder + MLX decoder — runs everywhere",
                role: .vision,
                origin: .bundled,
                vendor: .apple,
                capabilities: [.vision],
                runtime: .mlx,
                approxRAMBytes: 1_400_000_000,
                contextWindowTokens: 0,
                supportsTools: false,
                voiceEngine: nil
            )
        }
        if let entry = catalog.first(where: {
            $0.id == selectionID || $0.sourceRepoID == selectionID
        }) {
            return descriptor(for: entry, forcedRole: .vision)
        }
        return LocalModelDescriptor(
            id: selectionID,
            repoID: selectionID,
            displayName: selectionID.split(separator: "/").last.map(String.init) ?? selectionID,
            subtitle: selectionID,
            role: .vision,
            origin: .downloaded,
            vendor: ModelVendor.infer(from: selectionID),
            capabilities: [.vision],
            runtime: selectionID.lowercased().contains("gguf") ? .llamaCpp : .mlx,
            approxRAMBytes: 0,
            contextWindowTokens: 0,
            supportsTools: false,
            voiceEngine: nil
        )
    }

    static func origin(for model: DownloadableModel) -> LocalModelOrigin {
        if model.id == FastVLMService.modelID { return .bundled }
        if model.id.hasPrefix("local/") { return .imported }
        if model.id.contains("/") { return .downloaded }
        return .preset
    }

    static func role(for category: DownloadableModel.Category) -> LocalModelRole {
        switch category {
        case .assistant: return .assistant
        case .vlm:       return .vision
        case .voice:     return .voice
        case .imageGen:  return .image
        case .utility:   return .utility
        }
    }

    static func category(for summary: HFModelSummary) -> DownloadableModel.Category {
        category(repoID: summary.id, pipelineTag: summary.pipelineTag, tags: summary.tags)
    }

    static func category(repoID: String, pipelineTag: String?, tags: [String] = []) -> DownloadableModel.Category {
        switch pipelineTag {
        case "text-to-speech",
             "automatic-speech-recognition":
            return .voice
        case "image-text-to-text",
             "image-to-text",
             "visual-question-answering":
            return .vlm
        case "text-to-image",
             "image-to-image",
             "unconditional-image-generation":
            return .imageGen
        default:
            break
        }

        let haystack = ([repoID] + tags).joined(separator: " ").lowercased()
        if voiceKeywords.contains(where: { haystack.contains($0) }) { return .voice }
        // Image-generation BEFORE vision: diffusion repos don't collide with
        // the VLM keyword list, and we want a text-to-image model recognized
        // as such rather than falling through to .assistant. `diffusers` is a
        // common tag on every SD/SDXL/FLUX repo.
        if tags.contains(where: { $0.lowercased() == "diffusers" })
            || OnDeviceCompatibility.looksLikeImageGenRepo(haystack) {
            return .imageGen
        }
        if visionKeywords.contains(where: { haystack.contains($0) }) { return .vlm }
        return .assistant
    }

    static func category(in directory: URL) -> DownloadableModel.Category {
        let repoShape = category(repoID: directory.lastPathComponent, pipelineTag: nil)
        if repoShape == .voice { return .voice }
        if repoShape == .imageGen { return .imageGen }

        // Diffusers layout on disk: a `model_index.json` at the root, or the
        // `unet/` + `vae/` subfolders that every SD/SDXL checkpoint ships.
        // Recognized so a previously-downloaded image model lists under its
        // own header instead of masquerading as an assistant.
        let fm = FileManager.default
        if let names = try? fm.contentsOfDirectory(atPath: directory.path),
           names.contains(where: {
               $0.hasPrefix("lora_edge0_") || $0.hasPrefix("prerouter_edge0_")
           }) {
            return .assistant
        }
        if fm.fileExists(atPath: directory.appendingPathComponent("model_index.json").path) {
            return .imageGen
        }
        var isDir: ObjCBool = false
        let hasUNet = fm.fileExists(atPath: directory.appendingPathComponent("unet").path, isDirectory: &isDir) && isDir.boolValue
        let hasVAE = fm.fileExists(atPath: directory.appendingPathComponent("vae").path, isDirectory: &isDir) && isDir.boolValue
        if hasUNet && hasVAE { return .imageGen }

        let configPath = directory.appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: configPath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            if LocalModelFileValidator.ggufProjector(in: directory) != nil {
                return .vlm
            }
            if let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
                let hasVoiceArtifact = names.contains { name in
                    let lower = name.lowercased()
                    return lower == "voices.npz" || lower == "voices"
                        || lower.contains("g2p") || lower.hasSuffix(".mlmodelc")
                        || lower.hasSuffix(".mlpackage")
                }
                if hasVoiceArtifact { return .voice }
            }
            return .assistant
        }

        if json["vision_config"] != nil || json["image_token_id"] != nil || json["image_token_index"] != nil {
            return .vlm
        }
        if let modelType = json["model_type"] as? String {
            let inferred = category(repoID: modelType, pipelineTag: nil)
            if inferred != .assistant { return inferred }
        }
        if let architectures = json["architectures"] as? [String] {
            let inferred = category(repoID: architectures.joined(separator: " "), pipelineTag: nil)
            if inferred != .assistant { return inferred }
            if architectures.contains(where: { $0.lowercased().contains("forconditionalgeneration") }) {
                return .vlm
            }
        }
        return .assistant
    }

    /// Some unified packs advertise both text and vision. Their primary
    /// category is vision, but a supported text component can also make them
    /// eligible for the Assistant picker.
    static func hasDeclaredTextComponent(in directory: URL) -> Bool {
        if MiniCPMV47Artifacts.isPrepared(in: directory) { return true }
        let config = directory.appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: config),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let components = json["components"] as? [String: Any]
        else { return false }
        return components["text"] as? Bool == true
    }

    static func hasDeclaredVisionComponent(in directory: URL) -> Bool {
        let config = directory.appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: config),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let components = json["components"] as? [String: Any]
        else { return false }
        return components["vision"] as? Bool == true
    }

    static func declaredCategories(in directory: URL) -> Set<DownloadableModel.Category> {
        let primary = category(in: directory)
        var roles: Set<DownloadableModel.Category> = [primary]
        guard primary == .assistant || primary == .vlm else { return roles }
        if hasDeclaredTextComponent(in: directory) { roles.insert(.assistant) }
        if hasDeclaredVisionComponent(in: directory) { roles.insert(.vlm) }
        if isUnifiedTextVisionPack(in: directory) { roles.formUnion([.assistant, .vlm]) }
        return roles
    }

    /// config.json model types that mlx-swift-lm 3.31.4 registers in BOTH its
    /// LLM and VLM factories, so one checkpoint serves Assistant and Lens
    /// (Qwen 3.5, Gemma 3 4B+, Gemma 4, Ministral 3). Keep in step with the
    /// pinned package when it moves. `qwen3_5_moe` is left out on purpose:
    /// every release is 35B+, which runs on iPhone only as Edge0.
    static let unifiedTextVisionModelTypes: Set<String> = [
        "qwen3_5", "prism_hadamard_qwen35", "gemma3", "gemma4", "gemma4_unified", "mistral3",
    ]

    /// A vision-primary folder (so never an Edge0 checkpoint, whose LoRA files
    /// make it `.assistant`) whose declared type both factories can load.
    /// Model roles are recomputed on every UI refresh, so the type lookup is
    /// cached and the folder scan only runs for the unified types.
    static func isUnifiedTextVisionPack(in directory: URL) -> Bool {
        guard let modelType = declaredModelType(in: directory),
              unifiedTextVisionModelTypes.contains(modelType)
        else { return false }
        return category(in: directory) == .vlm
    }

    private static let modelTypeCache = OSAllocatedUnfairLock<[String: String]>(initialState: [:])
    private static let textWeightCache = OSAllocatedUnfairLock<[String: Int64]>(initialState: [:])

    /// Bytes of the tensors a text-only load materializes, read from the
    /// safetensors headers (no weights are read). MLX loads lazily and the
    /// text models drop vision towers and MTP heads before evaluation, so a
    /// unified pack costs Assistant only its language weights: Ternary Bonsai
    /// 27B is 8.49 GB on disk but 7.57 GB of text. nil without safetensors.
    static func textWeightBytes(in directory: URL) -> Int64? {
        let key = directory.standardizedFileURL.path
        if let cached = textWeightCache.withLock({ $0[key] }) { return cached }
        guard let measured = ModelTensorFootprint.textBytes(in: directory, excluding: isNonTextTensor) else { return nil }
        textWeightCache.withLock { $0[key] = measured }
        return measured
    }

    static func invalidateMemoryMetadataCache() {
        textWeightCache.withLock { $0.removeAll(keepingCapacity: true) }
        modelTypeCache.withLock { $0.removeAll(keepingCapacity: true) }
    }

    /// Tensors the text runtimes drop before evaluation (mlx-swift-lm's
    /// `sanitize`): vision towers, projectors and multi-token-prediction heads.
    static func isNonTextTensor(_ name: String) -> Bool {
        name.hasPrefix("vision_tower") || name.hasPrefix("model.visual")
            || name.hasPrefix("visual.") || name.hasPrefix("vision_model")
            || name.hasPrefix("multi_modal_projector") || name.contains("mtp.")
    }

    /// config.json's `model_type`, cached once read: a written config never changes.
    static func declaredModelType(in directory: URL) -> String? {
        let key = directory.standardizedFileURL.path
        if let cached = modelTypeCache.withLock({ $0[key] }) { return cached.isEmpty ? nil : cached }
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("config.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let modelType = json["model_type"] as? String ?? ""
        modelTypeCache.withLock { $0[key] = modelType }
        return modelType.isEmpty ? nil : modelType
    }

    static func supportsAssistant(in directory: URL) -> Bool {
        declaredCategories(in: directory).contains(.assistant)
            && unsupportedTextRuntimeReason(in: directory) == nil
    }

    /// The current Bonsai 2 pack requires an activation transform and an
    /// inverse embedding lookup. A generic MLX load can produce plausible but
    /// incorrect text, so the declared text component alone is insufficient.
    static func unsupportedTextRuntimeReason(in directory: URL) -> String? {
        let config = directory.appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: config),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let modelType = json["model_type"] as? String else { return nil }
        if modelType == "prism_hadamard_qwen35", !Bonsai2Compatibility.supportsText(json) {
            return "This Bonsai 2 pack is not supported. Choose the verified Ternary Bonsai 2 9B MLX 2-bit pack."
        }
        return nil
    }

    /// Lens also lacks the pack's custom vision model integration.
    static func unsupportedVisionRuntimeReason(in directory: URL) -> String? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("config.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["model_type"] as? String == "prism_hadamard_qwen35" else { return nil }
        return Bonsai2Compatibility.supportsVision(json) ? nil
            : "This Bonsai 2 vision pack is not supported. Choose Ternary Bonsai 2 9B MLX 2-bit with its complete image encoder."
    }

    /// Prism's published language-weight size for the current MLX pack.
    /// This is a storage figure, not a measured iPhone peak RAM requirement.
    static func publishedBonsai2TextWeightBytes(for repoID: String) -> Int64? {
        repoID.caseInsensitiveCompare("prism-ml/Ternary-Bonsai-2-27B-mlx-2bit") == .orderedSame
            ? 7_670_000_000 : nil
    }

    static func voiceEngine(for model: DownloadableModel) -> VoiceEngineKind? {
        if let supported = model.supportedVoiceEngine { return supported }
        return voiceEngine(repoID: model.id, displayName: model.displayName)
    }

    static func voiceEngine(repoID: String, displayName: String = "") -> VoiceEngineKind? {
        let haystack = "\(repoID) \(displayName)".lowercased()
        if haystack.contains("kitten") { return .kittenTTS }
        if haystack.contains("kokoro") { return .kokoro }
        if haystack.contains("supertonic") { return .supertonic }
        if haystack.contains("paradee") { return .paradee }
        return nil
    }

    static func descriptor(for preset: AssistantModel) -> LocalModelDescriptor {
        LocalModelDescriptor(
            id: preset.id,
            repoID: preset.repoID,
            displayName: preset.displayName,
            subtitle: preset.subtitle,
            role: .assistant,
            origin: .preset,
            vendor: ModelVendor.infer(from: preset.repoID),
            capabilities: preset.capabilities,
            runtime: preset.runtime,
            approxRAMBytes: preset.approxRAMBytes,
            contextWindowTokens: preset.contextWindowTokens,
            supportsTools: preset.supportsTools,
            voiceEngine: nil
        )
    }

    static func descriptor(forStoredAssistantID stored: String,
                           catalog: [DownloadableModel]) -> LocalModelDescriptor? {
        if let preset = AssistantModelCatalog.presets.first(where: { $0.id == stored }) {
            return descriptor(for: preset)
        }

        let origin = assistantSelectionOrigin(for: stored)
        let repoID = unwrapAssistantSelectionID(stored)
        guard !repoID.isEmpty else { return nil }
        if let entry = catalog.first(where: {
            $0.id == repoID || $0.sourceRepoID == repoID
        }) {
            let base = descriptor(for: entry, forcedRole: .assistant, forcedOrigin: origin)
            return LocalModelDescriptor(
                id: stored,
                repoID: base.repoID,
                displayName: base.displayName,
                subtitle: base.subtitle,
                role: base.role,
                origin: origin,
                vendor: base.vendor,
                capabilities: base.capabilities,
                runtime: base.runtime,
                approxRAMBytes: base.approxRAMBytes,
                contextWindowTokens: base.contextWindowTokens,
                supportsTools: base.supportsTools,
                voiceEngine: nil
            )
        }
        return customAssistantDescriptor(repoID: repoID, origin: origin, storedID: stored)
    }

    static func descriptor(for model: DownloadableModel,
                           forcedRole: LocalModelRole? = nil,
                           forcedOrigin: LocalModelOrigin? = nil) -> LocalModelDescriptor {
        let role = forcedRole ?? self.role(for: model.category)
        let origin = forcedOrigin ?? origin(for: model)
        let repoID = model.sourceRepoID
        let runtime: ModelRuntime? = {
            if let explicit = model.runtime { return explicit }
            // An installed Edge0 checkpoint wins over naming heuristics.
            if Self.installedEdge0Directory(forRepoID: repoID) {
                return .edge0MLX
            }
            switch role {
            case .assistant, .vision:
                return repoID.lowercased().contains("gguf") ? .llamaCpp : .mlx
            case .voice, .image, .utility:
                return nil
            }
        }()
        var caps = model.capabilities
        if role == .vision || (role == .assistant && model.supportsCategory(.vlm)) { caps.insert(.vision) }
        if role == .assistant && supportsThinking(repoID: repoID) { caps.insert(.thinking) }
        if KnownGatedRepos.isGated(repoID: repoID) { caps.insert(.gated) }
        // Identity-inferred markers (tools/coder/fast/multilingual) so the
        // catalog family cards surface the same pills as the assistant picker.
        if role == .assistant {
            caps.formUnion(ModelCapability.inferred(
                repoID: repoID,
                supportsTools: inferredAssistantSupportsTools(for: repoID)
            ))
        }

        let approxRAMBytes: Int64 = {
            if let explicit = model.approxRAMBytes { return explicit }
            if role == .assistant { return inferredAssistantRAMBytes(for: repoID) }
            if let engine = voiceEngine(for: model) {
                switch engine {
                case .appleSystem: return 0
                case .kittenTTS:
                    return repoID.lowercased().contains("mini") ? 700_000_000 : 250_000_000
                case .kokoro:
                    return 400_000_000
                case .lfm3Omni:
                    return 0   // counted with the LFM3 Omni visual model
                case .supertonic:
                    return 700_000_000
                case .paradee:
                    return 60_000_000
                }
            }
            return 0
        }()

        let contextWindowTokens: Int = {
            if let explicit = model.contextWindowTokens { return explicit }
            if role == .assistant { return inferredAssistantContextWindow(for: repoID) }
            return 0
        }()

        return LocalModelDescriptor(
            id: role == .assistant ? assistantSelectionID(for: repoID, origin: origin) : repoID,
            repoID: repoID,
            displayName: model.displayName,
            subtitle: model.subtitle.isEmpty ? fallbackSubtitle(for: role, repoID: repoID, origin: origin) : model.subtitle,
            role: role,
            origin: origin,
            vendor: ModelVendor.infer(from: repoID),
            capabilities: caps,
            runtime: runtime,
            approxRAMBytes: approxRAMBytes,
            contextWindowTokens: contextWindowTokens,
            supportsTools: role == .assistant ? inferredAssistantSupportsTools(for: repoID) : false,
            voiceEngine: voiceEngine(for: model)
        )
    }

    static func customAssistantDescriptor(repoID: String,
                                          origin: LocalModelOrigin = .custom,
                                          storedID: String? = nil) -> LocalModelDescriptor {
        let basename = repoID.split(separator: "/").last.map(String.init) ?? repoID
        let selectionID = storedID ?? assistantSelectionID(for: repoID, origin: origin)
        var caps: Set<ModelCapability> = supportsThinking(repoID: repoID) ? [.thinking] : []
        if installedVisionDirectory(forRepoID: repoID) {
            caps.insert(.vision)
        }
        return LocalModelDescriptor(
            id: selectionID,
            repoID: repoID,
            displayName: basename,
            subtitle: fallbackSubtitle(for: .assistant, repoID: repoID, origin: origin),
            role: .assistant,
            origin: origin,
            vendor: ModelVendor.infer(from: repoID),
            capabilities: caps,
            runtime: installedEdge0Directory(forRepoID: repoID)
                ? .edge0MLX
                : (repoID.lowercased().contains("gguf") || installedGGUFDirectory(forRepoID: repoID)
                    ? .llamaCpp : .mlx),
            approxRAMBytes: inferredAssistantRAMBytes(for: repoID),
            contextWindowTokens: inferredAssistantContextWindow(for: repoID),
            supportsTools: inferredAssistantSupportsTools(for: repoID),
            voiceEngine: nil
        )
    }

    /// Nonisolated on-disk probe for the descriptor fallbacks: does an
    /// installed directory for `repoID` declare the Edge0 architecture?
    /// Mirrors validateDirectory's explicit signal without touching the
    /// MainActor registry, so picker descriptor construction stays safe.
    static func installedEdge0Directory(forRepoID repoID: String) -> Bool {
        let docs = ModelStoragePaths.documents
        let tail = ModelStoragePaths.directoryName(forRepoID: repoID)
        let flattened = ModelStoragePaths.flattenedRepoID(repoID)
        for root in ["LLMModels", "HFModels", "Edge0Models"] {
            for name in [tail, flattened] {
                let config = docs
                    .appendingPathComponent(root)
                    .appendingPathComponent(name)
                    .appendingPathComponent("config.json")
                guard let data = try? Data(contentsOf: config),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { continue }
                if InstalledModelRegistry.isEdge0Architecture(json) { return true }
            }
        }
        return false
    }

    /// The chat model is resolved at launch, before ModelDownloadCenter's
    /// deferred scan registers Files imports. An imported GGUF's folder
    /// (`local_<name>`) usually has no "gguf" in it, so the name check alone
    /// sent it to MLX, and voice mode failed reading a config.json it never had.
    static func installedGGUFDirectory(forRepoID repoID: String) -> Bool {
        let docs = ModelStoragePaths.documents
        let names = [ModelStoragePaths.directoryName(forRepoID: repoID),
                     ModelStoragePaths.flattenedRepoID(repoID)]
        return ["LLMModels", "HFModels"].contains { root in
            names.contains { name in
                LocalModelFileValidator.hasValidGGUFTextModel(
                    in: docs.appendingPathComponent(root).appendingPathComponent(name))
            }
        }
    }

    /// True when an installed folder for `repoID` carries a usable vision
    /// component (complete GGUF+mmproj pair or non-Edge0 MLX VLM whose runtime
    /// is supported). Keeps custom/imported vision models from losing `.vision`
    /// when resolved outside the catalog.
    static func installedVisionDirectory(forRepoID repoID: String) -> Bool {
        let docs = ModelStoragePaths.documents
        let names = [ModelStoragePaths.directoryName(forRepoID: repoID),
                     ModelStoragePaths.flattenedRepoID(repoID)]
        for root in ["LLMModels", "HFModels", "GGUFModels"] {
            for name in names {
                let dir = docs.appendingPathComponent(root).appendingPathComponent(name)
                if LocalModelFileValidator.hasCompleteGGUFVLMPair(in: dir) {
                    return true
                }
                if category(in: dir) == .vlm,
                   unsupportedVisionRuntimeReason(in: dir) == nil {
                    return true
                }
            }
        }
        return false
    }

    private static func fallbackSubtitle(for role: LocalModelRole,
                                         repoID: String,
                                         origin: LocalModelOrigin) -> String {
        switch role {
        case .assistant:
            switch origin {
            case .imported:  return "local · imported"
            case .downloaded:return "ready · on device"
            case .custom:    return "custom · \(repoID)"
            case .preset:    return repoID
            case .system:    return "built in"
            case .bundled:   return "bundled"
            }
        case .vision, .voice, .image, .utility:
            return repoID
        }
    }

    private static func inferredAssistantRAMBytes(for repoID: String) -> Int64 {
        if let params = OnDeviceCompatibility.paramCount(repoID: repoID) {
            return OnDeviceCompatibility.estimatedFootprint(
                params: params,
                tags: [],
                repoID: repoID
            )
        }
        return 0
    }

    private static func inferredAssistantContextWindow(for repoID: String) -> Int {
        if Qwen4Catalog.isFamily(repoID) { return Qwen4Catalog.defaultContextTokens }
        let lower = repoID.lowercased()
        if lower.contains("qwen3") { return 32768 }
        if lower.contains("qwen2.5") || lower.contains("llama-3") || lower.contains("phi-3.5") {
            return 8192
        }
        if lower.contains("gemma-2") { return 4096 }
        return 4096
    }

    private static func inferredAssistantSupportsTools(for repoID: String) -> Bool {
        if Qwen4Catalog.isFamily(repoID) || MiniCPM5Catalog.isFamily(repoID) { return true }
        let lower = repoID.lowercased()
        return [
            "qwen", "llama", "gemma", "mistral", "ministral",
            "smollm", "deepseek", "phi"
        ].contains(where: { lower.contains($0) })
    }

    private static func supportsThinking(repoID: String) -> Bool {
        if Qwen4Catalog.isFamily(repoID) || MiniCPM5Catalog.isFamily(repoID) { return true }
        let lower = repoID.lowercased()
        return lower.contains("qwen3")
            || lower.contains("thinking")
            || lower.contains("deepseek-r1")
            || lower.contains("phi-4")
    }
}

// MARK: - KnownGatedRepos
//
// Hardcoded list of HF org/repo patterns known to require auth.
// Surface these with the .gated capability up-front so the user
// knows they need a token BEFORE tapping download. Falls back to
// a 401/403 probe at download time for anything not on this list
// (see HFModelDownloadManager).

// MARK: - ModelFamily
//
// Family grouping — multiple catalog entries that share a base
// model (different quantizations / sizes / variants) collapse to
// one row in the catalog UI ("Qwen 3 VL · 2 models"). The family
// id is derived from the repo basename, stripping size/quant
// suffixes so siblings hash to the same key.

enum ModelFamily {

    /// Returns a stable family identifier for `repoID`, used for
    /// grouping in catalog UI. Multiple repos collapse to the same
    /// family when they're variants (Qwen3-VL-2B-Instruct-4bit and
    /// Qwen3-VL-4B-Instruct-4bit both → "qwen3-vl").
    ///
    /// Conservative: when the basename doesn't match any known
    /// pattern, falls back to the basename itself, so unknown repos
    /// get a one-model family by default. The Catalog UI degrades
    /// gracefully to showing them as standalone rows.
    static func inferID(from repoID: String) -> String {
        let basename = repoID.split(separator: "/").last.map(String.init) ?? repoID
        let lower = basename.lowercased()

        // Order matters — longer prefixes first so "qwen3-vl" doesn't
        // get absorbed into "qwen3".
        let patterns: [(needle: String, family: String)] = [
            ("bonsai",         "bonsai"),
            ("qwen3-vl",        "qwen3-vl"),
            ("qwen2.5-vl",      "qwen2.5-vl"),
            ("qwen2-vl",        "qwen2-vl"),
            ("qwen3",           "qwen3"),
            ("qwen2.5-coder",   "qwen2.5-coder"),
            ("qwen2.5",         "qwen2.5"),
            ("qwen2",           "qwen2"),
            ("smolvlm2",        "smolvlm2"),
            ("smolvlm",         "smolvlm"),
            ("smollm3",         "smollm3"),
            ("smollm2",         "smollm2"),
            ("smollm",          "smollm"),
            ("gemma-3n",        "gemma-3n"),
            ("gemma-3",         "gemma-3"),
            ("gemma-2",         "gemma-2"),
            ("gemma",           "gemma"),
            ("ministral",       "ministral"),
            ("mistral",         "mistral"),
            ("llama-3.2",       "llama-3.2"),
            ("llama-3.1",       "llama-3.1"),
            ("llama-3",         "llama-3"),
            ("llama",           "llama"),
            ("phi-4",           "phi-4"),
            ("phi-3.5",         "phi-3.5"),
            ("phi-3",           "phi-3"),
            ("granite-vision",  "granite-vision"),
            ("granite",         "granite"),
            ("fastvlm",         "fastvlm"),
            ("paligemma",       "paligemma"),
        ]
        for (needle, family) in patterns where lower.contains(needle) {
            return family
        }
        return lower
    }

    /// Human-readable display name for a family id. Title-cased and
    /// space-separated for the catalog row header ("Qwen 3 VL").
    static func displayName(forID id: String) -> String {
        let map: [String: String] = [
            "bonsai":          "Bonsai",
            "qwen3-vl":        "Qwen 3 VL",
            "qwen2.5-vl":      "Qwen 2.5 VL",
            "qwen2-vl":        "Qwen 2 VL",
            "qwen3":           "Qwen 3",
            "qwen2.5-coder":   "Qwen 2.5 Coder",
            "qwen2.5":         "Qwen 2.5",
            "qwen2":           "Qwen 2",
            "smolvlm2":        "SmolVLM 2",
            "smolvlm":         "SmolVLM",
            "smollm3":         "SmolLM 3",
            "smollm2":         "SmolLM 2",
            "smollm":          "SmolLM",
            "gemma-3n":        "Gemma 3n",
            "gemma-3":         "Gemma 3",
            "gemma-2":         "Gemma 2",
            "gemma":           "Gemma",
            "ministral":       "Ministral",
            "mistral":         "Mistral",
            "llama-3.2":       "Llama 3.2",
            "llama-3.1":       "Llama 3.1",
            "llama-3":         "Llama 3",
            "llama":           "Llama",
            "phi-4":           "Phi 4",
            "phi-3.5":         "Phi 3.5",
            "phi-3":           "Phi 3",
            "granite-vision":  "Granite Vision",
            "granite":         "Granite",
            "fastvlm":         "FastVLM",
            "paligemma":       "PaliGemma",
        ]
        if let known = map[id] { return known }
        // Fallback: title-case the id by splitting on '-' and '_'
        return id.split(whereSeparator: { $0 == "-" || $0 == "_" })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}

enum KnownGatedRepos {
    /// Prefixes (case-insensitive) that mark a repo as gated. Use
    /// org-level prefixes where every model in the org is gated
    /// (e.g. "meta-llama/", "mistralai/"), or full repo IDs for
    /// per-model gating (Google's pattern).
    static let prefixes: [String] = [
        // Meta — all Llama 3.x weights require accepting a license
        "meta-llama/",
        // Mistral — Ministral series and 7B/Nemo lines all gated
        "mistralai/",
        // Google — Gemma releases on the official org are gated;
        // mlx-community/gemma-* mirrors are not.
        "google/gemma-",
        "google/paligemma-",
        // IBM Granite Vision — Apache 2 but still gated by org policy
        "ibm-granite/granite-vision-",
    ]

    static func isGated(repoID: String) -> Bool {
        let lower = repoID.lowercased()
        for p in prefixes where lower.hasPrefix(p.lowercased()) {
            return true
        }
        return false
    }
}

// MARK: - Installed model record

/// A locally-installed model discovered on disk — community downloads,
/// HF Search results, local imports, and catalog-preset downloads all
/// converge to this type. Unlike `DownloadableModel` (which represents
/// "what CAN be downloaded"), `InstalledModelRecord` represents "what
/// EXISTS locally and can be selected."
///
/// The registry (`InstalledModelRegistry`) is the single observable
/// source of truth consumed by every model picker.
struct InstalledModelRecord: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    let repoID: String                // canonical "author/name"
    let displayName: String
    let localURL: URL
    let engine: ModelRuntime           // .mlx or .llamaCpp
    let capabilities: Set<ModelCapability>
    let architecture: String?          // from config.json "architectures"
    let quantization: String?          // e.g. "ternary", "4bit", "1bit"
    let parameterCount: Double?        // billions
    let installedAt: Date
    let validationState: ValidationState
    let downloadBytes: Int64

    enum ValidationState: Codable, Hashable, Sendable {
        case valid
        case missingConfig
        case missingTokenizer
        case missingWeights
        case incomplete
        case unsupportedArchitecture(String)
        case unknown(String)

        var isActivatable: Bool {
            if case .valid = self { return true }
            return false
        }

        var description: String {
            switch self {
            case .valid:                  return "Ready"
            case .missingConfig:          return "Missing config.json"
            case .missingTokenizer:       return "Missing tokenizer files"
            case .missingWeights:         return "Missing model weights"
            case .incomplete:             return "Download incomplete"
            case .unsupportedArchitecture(let a): return "Unsupported architecture: \(a)"
            case .unknown(let reason):    return reason
            }
        }
    }
}

// MARK: - Installed model registry

/// Single shared observable registry of every model installed on disk.
/// Every model picker observes this registry. Freshly-downloaded models
/// appear immediately — no relaunch, no screen-leave, no manual rescan.
@MainActor
final class InstalledModelRegistry: ObservableObject {
    static let shared = InstalledModelRegistry()

    @Published private(set) var records: [InstalledModelRecord] = []

    private let storageURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Registry", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("installed-models.json")
    }()

    private init() {
        loadFromDisk()
    }

    // MARK: - CRUD

    /// Record identity: one record per repo, except presets that share one HF
    /// repo with their own storage folder (Qwen4 UD-IQ1_S / UD-Q4_K_XL), which
    /// keep one record per quant folder so both can be installed at once.
    static func slot(repoID: String, directory: URL) -> String {
        let repo = repoID.lowercased()
        guard let folder = AssistantModelCatalog.preset(repoID: repoID, directory: directory)?
            .storageDirectoryName else { return repo }
        return repo + "#" + folder
    }

    private static func slot(_ record: InstalledModelRecord) -> String {
        slot(repoID: record.repoID, directory: record.localURL)
    }

    func register(_ record: InstalledModelRecord) {
        // Upsert: replace any existing record in the same slot.
        let slot = Self.slot(record)
        records.removeAll { Self.slot($0) == slot }
        records.append(record)
        saveToDisk()
        Diagnostics.shared.breadcrumb(
            "installed record created · repoID=\(record.repoID) · engine=\(record.engine) · validation=\(record.validationState)",
            category: "registry"
        )
    }

    /// Drops the repo's records; with `directory`, only the record in that
    /// folder's slot, so deleting one Qwen4 quant keeps the other installed.
    func remove(repoID: String, directory: URL? = nil) {
        if let directory {
            let slot = Self.slot(repoID: repoID, directory: directory)
            records.removeAll { Self.slot($0) == slot }
        } else {
            records.removeAll { $0.repoID.caseInsensitiveCompare(repoID) == .orderedSame }
        }
        saveToDisk()
    }

    func wipe() {
        records = []
        try? FileManager.default.removeItem(at: storageURL)
    }

    /// Identity check for staged folders resolved through lossy
    /// last-path-component candidates (`HFModels/<basename>`,
    /// `LLMModels/<basename>`, …). A `.repoID` sidecar written at download or
    /// import time must not name a different repository; folders without a
    /// sidecar (legacy layouts) remain eligible.
    static nonisolated func directoryBelongsToRepo(_ dir: URL, repoID: String) -> Bool {
        let sidecar = dir.appendingPathComponent(".repoID")
        guard let data = try? Data(contentsOf: sidecar),
              let raw = String(data: data, encoding: .utf8) else { return true }
        let recorded = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !recorded.isEmpty else { return true }
        return recorded.caseInsensitiveCompare(repoID) == .orderedSame
    }

    func record(forRepoID repoID: String) -> InstalledModelRecord? {
        records.first { $0.repoID.caseInsensitiveCompare(repoID) == .orderedSame }
    }

    /// Re-scans known disk locations and rebuilds the registry.
    /// Does NOT delete existing records that still validate — it's a
    /// reconciliation, not a wipe-and-rebuild.
    func reconcileWithDisk() {
        let existingBySlot = Dictionary(grouping: records) { Self.slot($0) }
        var updated = records

        // 1. Rescan LLMModels directory (catalog presets)
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let llmRoot = ModelStoragePaths.llmModels
        reconcileDirectory(llmRoot, existing: existingBySlot, into: &updated, fm: fm)

        // 2. Rescan HFModels directory (custom downloads)
        let hfRoot = docs.appendingPathComponent("HFModels")
        reconcileDirectory(hfRoot, existing: existingBySlot, into: &updated, fm: fm)

        let ggufRoot = docs.appendingPathComponent("GGUFModels")
        reconcileDirectory(ggufRoot, existing: existingBySlot, into: &updated, fm: fm)

        updated.removeAll { record in
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: record.localURL.path, isDirectory: &isDir),
                  isDir.boolValue else { return true }
            return !Self.hasModelWeights(in: record.localURL, engine: record.engine, repoID: record.repoID)
        }

        records = updated
        saveToDisk()
        Diagnostics.shared.breadcrumb(
            "registry reconciled · count=\(records.count)",
            category: "registry"
        )
    }

    private func reconcileDirectory(
        _ root: URL, existing: [String: [InstalledModelRecord]],
        into updated: inout [InstalledModelRecord], fm: FileManager
    ) {
        guard let entries = try? fm.contentsOfDirectory(atPath: root.path) else { return }
        for entry in entries {
            let dir = root.appendingPathComponent(entry)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }

            // Try to recover the repoID from the directory
            let sidecar = dir.appendingPathComponent(".repoID")
            guard let repoID = (try? String(contentsOf: sidecar, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !repoID.isEmpty else { continue }

            // Skip if already registered and directory still exists
            let slot = Self.slot(repoID: repoID, directory: dir)
            if let existingRecords = existing[slot],
               existingRecords.contains(where: { $0.validationState == .valid }) {
                continue
            }

            // Validate and create a new record
            if let record = Self.validateDirectory(dir, repoID: repoID) {
                updated.removeAll { Self.slot($0) == slot }
                updated.append(record)
            }
        }
    }

    /// Validates a model directory and returns an InstalledModelRecord.
    static func validateDirectory(_ dir: URL, repoID: String) -> InstalledModelRecord? {
        let fm = FileManager.default
        let configPath = dir.appendingPathComponent("config.json")

        // Detect engine BEFORE the config.json guard. A standalone text GGUF
        // or a GGUF VLM pair embeds its tokenizer and ships NO config.json, so
        // it is a complete model without one. The old hard `config.json`
        // requirement rejected every GGUF-only directory (local imports, HF
        // Search downloads, and manually-copied folders), so those models never
        // got an authoritative installed record and the pickers fell back to
        // treating them as not-downloaded / MLX.
        let isGGUFText = LocalModelFileValidator.hasValidGGUFTextModel(in: dir)
        let isGGUFPair = LocalModelFileValidator.hasCompleteGGUFVLMPair(in: dir)

        // Read config.json once: it decides both the engine and the metadata.
        let configJSON: [String: Any]? = {
            guard let data = try? Data(contentsOf: configPath) else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }()

        // Explicit Edge0 detection: the DECLARED architecture, never a
        // filename. BailingMoeV3ForCausalLM is the Edge0-8B MoE architecture
        // and no other supported runtime can execute it.
        let isEdge0 = Self.isEdge0Architecture(configJSON)
        let engine: ModelRuntime = isEdge0
            ? .edge0MLX
            : ((isGGUFText || isGGUFPair) ? .llamaCpp : .mlx)

        guard fm.fileExists(atPath: configPath.path) || engine == .llamaCpp else {
            return nil  // Not a valid MLX model directory
        }

        // Read config for architecture info
        var arch: String? = nil
        var quant: String? = nil
        if let json = configJSON {
            arch = (json["architectures"] as? [String])?.first
            quant = json["quantization"] as? String
                ?? json["quant_method"] as? String
                ?? inferQuantization(fromRepoID: repoID)
        }

        // Detect capabilities
        var capabilities = Set<ModelCapability>()
        capabilities.insert(.recommended) // Mark as user-selected since they downloaded it
        if repoID.lowercased().contains("coder") || (arch?.lowercased().contains("coder") ?? false) {
            capabilities.insert(.coder)
        }
        if isGGUFPair
            || (!isEdge0
                && LocalModelRegistry.category(in: dir) == .vlm
                && LocalModelRegistry.unsupportedVisionRuntimeReason(in: dir) == nil) {
            capabilities.insert(.vision)
        }

        // Validate required files
        var validation: InstalledModelRecord.ValidationState
        let hasTokenizer: Bool
        if engine == .llamaCpp {
            // GGUF embeds its tokenizer; no tokenizer.json on disk is expected.
            hasTokenizer = true
        } else {
            hasTokenizer = fm.fileExists(atPath: dir.appendingPathComponent("tokenizer.json").path)
                || fm.fileExists(atPath: dir.appendingPathComponent("tokenizer_config.json").path)
        }
        let hasWeights = Self.hasModelWeights(in: dir, engine: engine, repoID: repoID)

        switch (hasTokenizer, hasWeights) {
        case (false, _):     validation = .missingTokenizer
        case (_, false):     validation = .missingWeights
        case (true, true):   validation = .valid
        }

        if validation == .valid,
           let reason = LocalModelRegistry.unsupportedTextRuntimeReason(in: dir) {
            validation = .unsupportedArchitecture(reason)
        }

        // Native Edge0 execution requires the curated release identity. An
        // old local/* import must be adopted by its preset before it can be
        // selected; otherwise the runtime refuses that ID at load time.
        if isEdge0 && validation == .valid
            && Edge0ModelFamily.resolve(repoID: repoID) == nil {
            validation = .unsupportedArchitecture("Edge0 import needs its curated preset")
        }

        let displayName = repoID.split(separator: "/").last
            .map { $0.hasPrefix("local_") ? String($0.dropFirst("local_".count)) : String($0) } ?? repoID

        return InstalledModelRecord(
            id: UUID(),
            repoID: repoID,
            displayName: displayName,
            localURL: dir,
            engine: engine,
            capabilities: capabilities,
            architecture: arch,
            quantization: quant,
            parameterCount: nil,
            installedAt: Date(),
            validationState: validation,
            downloadBytes: (try? fm.allocatedSizeOfDirectory(at: dir)) ?? 0
        )
    }

    private static func hasModelWeights(in dir: URL, engine: ModelRuntime, repoID: String) -> Bool {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return false }
        switch engine {
        case .mlx:
            let hasSafetensors = names.contains { $0.hasSuffix(".safetensors") }
            let hasWeightIndex = names.contains("model.safetensors.index.json")
            return hasSafetensors || hasWeightIndex
        case .llamaCpp:
            // Recurse so a GGUF whose weights sit in a subfolder (a manually
            // copied directory that was never normalized) still validates.
            return LocalModelFileValidator.hasValidGGUFTextModel(in: dir)
                || LocalModelFileValidator.hasCompleteGGUFVLMPair(in: dir)
        case .coreAI:
            return names.contains { $0.hasSuffix(".aimodel") || $0.hasSuffix(".aimodelc") }
        case .edge0MLX:
            if Edge0ModelFamily.resolve(repoID: repoID) == .qwen35MoE {
                // 35B is a four-shard release with a pinned LoRA contract,
                // never a single model.safetensors file.
                return (try? Edge0_35BModelArtifacts.validateInstall(directory: dir)) != nil
            }
            return names.contains("model.safetensors")
        }
    }

    /// True when config.json declares the Edge0-8B MoE architecture. This is
    /// the only explicit, non-filename signal used to classify an installed
    /// directory as `.edge0MLX`.
    nonisolated static func isEdge0Architecture(_ json: [String: Any]?) -> Bool {
        Edge0_35BModelConfiguration.isEdge0Architecture(json)
    }

    private static func inferQuantization(fromRepoID repoID: String) -> String? {
        let lower = repoID.lowercased()
        if lower.contains("4bit") || lower.contains("-4b") == false && lower.hasSuffix("4b") { return "4bit" }
        if lower.contains("8bit") { return "8bit" }
        if lower.contains("ternary") { return "ternary" }
        if lower.contains("1bit") { return "1bit" }
        if lower.contains("int8") { return "int8" }
        return nil
    }

    // MARK: - Persistence

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([InstalledModelRecord].self, from: data) else {
            return
        }
        records = decoded.compactMap(Self.reanchoredRecord)
    }

    /// Persisted records carry an absolute container URL. When the app's data
    /// container changes (reinstall / re-sign / restored backup), those URLs
    /// point outside the CURRENT sandbox. They must never be used as a write
    /// destination: re-anchor to the current Documents root using the record's
    /// folder name, or drop the record.
    static func reanchoredRecord(
        _ record: InstalledModelRecord
    ) -> InstalledModelRecord? {
        let fm = FileManager.default
        if ModelStoragePaths.isInsideSandbox(record.localURL) {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: record.localURL.path, isDirectory: &isDir),
               isDir.boolValue {
                return record
            }
        }
        // Stale or missing: look for the same folder name under the known
        // app-owned roots in the CURRENT container.
        let name = record.localURL.lastPathComponent
        guard !name.isEmpty else { return nil }
        for root in ModelStoragePaths.modelRoots {
            let candidate = root.appendingPathComponent(name, isDirectory: true)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: candidate.path, isDirectory: &isDir),
                  isDir.boolValue else { continue }
            guard let rebuilt = validateDirectory(candidate, repoID: record.repoID) else {
                continue
            }
            Diagnostics.shared.breadcrumb(
                "registry re-anchored stale container path · repoID=\(record.repoID) · path=\(ModelStoragePaths.sandboxRelativePath(candidate))",
                category: "registry"
            )
            return rebuilt
        }
        Diagnostics.shared.breadcrumb(
            "registry dropped record outside current sandbox · repoID=\(record.repoID)",
            category: "registry"
        )
        return nil
    }

    private func saveToDisk() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: storageURL, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}
