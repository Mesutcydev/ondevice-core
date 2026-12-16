import SwiftUI

/// Visual brand identity for local model families and remote API providers.
/// Vector icons live in `DesignAssets.xcassets/ModelBrands` (`@lobehub/icons-static-svg`, MIT).
public enum ODModelBrand: String, CaseIterable, Hashable, Sendable {
    case qwen
    case meta
    case gemma
    case gemini
    case google
    case mistral
    case huggingFace
    case microsoft
    case claude
    case anthropic
    case openai
    case deepseek
    case grok
    case ibm
    case nvidia
    case liquid
    case kimi
    case groq
    case openRouter
    case stability
    case tencent
    case longCat
    case openCode
    case minimax
    case zhipu
    case unsloth
    case cohere
    case perplexity
    case ollama
    case apple

    /// Asset name inside `OnDeviceUI`'s `DesignAssets.xcassets`, or `nil` when rendered via SF Symbols.
    public var assetName: String? {
        switch self {
        case .apple: return nil
        case .qwen: return "ODBrand_qwen"
        case .meta: return "ODBrand_meta"
        case .gemma: return "ODBrand_gemma"
        case .gemini: return "ODBrand_gemini"
        case .google: return "ODBrand_google"
        case .mistral: return "ODBrand_mistral"
        case .huggingFace: return "ODBrand_huggingface"
        case .microsoft: return "ODBrand_microsoft"
        case .claude: return "ODBrand_claude"
        case .anthropic: return "ODBrand_anthropic"
        case .openai: return "ODBrand_openai"
        case .deepseek: return "ODBrand_deepseek"
        case .grok: return "ODBrand_grok"
        case .ibm: return "ODBrand_ibm"
        case .nvidia: return "ODBrand_nvidia"
        case .liquid: return "ODBrand_liquid"
        case .kimi: return "ODBrand_kimi"
        case .groq: return "ODBrand_groq"
        case .openRouter: return "ODBrand_openrouter"
        case .stability: return "ODBrand_stability"
        case .tencent: return "ODBrand_tencent"
        case .longCat: return "ODBrand_longcat"
        case .openCode: return "ODBrand_opencode"
        case .minimax: return "ODBrand_minimax"
        case .zhipu: return "ODBrand_zhipu"
        case .unsloth: return "ODBrand_unsloth"
        case .cohere: return "ODBrand_cohere"
        case .perplexity: return "ODBrand_perplexity"
        case .ollama: return "ODBrand_ollama"
        }
    }

    /// True when the asset is monochrome and should tint to the current foreground ink.
    public var isTemplate: Bool {
        switch self {
        case .apple, .openai, .anthropic, .ibm, .grok, .liquid, .kimi, .groq,
             .openRouter, .longCat, .openCode, .ollama:
            return true
        case .qwen, .meta, .gemma, .gemini, .google, .mistral, .huggingFace,
             .microsoft, .claude, .deepseek, .nvidia, .stability, .tencent,
             .minimax, .zhipu, .unsloth, .cohere, .perplexity:
            return false
        }
    }

    /// Resolves the best-matching brand from optional vendor tag, display name, and repo/model ID.
    /// Model-family signals in `name` and `identifier` take priority over generic packaging orgs
    /// (such as `mlx-community`, `unsloth`, or `Core AI`) so e.g. `mlx-community/Qwen3-4B` resolves to `.qwen`.
    public static func resolve(vendor: String? = nil, name: String? = nil, identifier: String? = nil) -> ODModelBrand? {
        let combined = [name, identifier]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()

        // 1. Specific model families in display name or repo/model identifier.
        if !combined.isEmpty, let matched = matchModelFamily(in: combined) {
            return matched
        }

        // 2. Explicit vendor / API provider identifier.
        if let vendor = vendor?.trimmingCharacters(in: .whitespacesAndNewlines), !vendor.isEmpty,
           let matched = matchVendorToken(vendor.lowercased()) {
            return matched
        }

        // 3. Fallback hosting / aggregator / runtime org prefixes in identifier or name.
        if !combined.isEmpty {
            if combined.contains("unsloth") { return .unsloth }
            if combined.contains("openrouter") { return .openRouter }
            if combined.contains("opencode") { return .openCode }
            if combined.contains("groq") { return .groq }
            if combined.contains("ollama") { return .ollama }
            if combined.contains("huggingface") || combined.contains("hugging face") { return .huggingFace }
            if combined.contains("google") { return .google }
            if combined.contains("apple") { return .apple }
        }

        return nil
    }

    private static func matchModelFamily(in text: String) -> ODModelBrand? {
        if text.contains("qwen") || text.contains("qwq") { return .qwen }
        if text.contains("claude") { return .claude }
        if text.contains("anthropic") { return .anthropic }
        if text.contains("gemini") { return .gemini }
        if text.contains("gemma") { return .gemma }
        if text.contains("deepseek") { return .deepseek }
        if text.contains("mistral") || text.contains("ministral") || text.contains("mixtral")
            || text.contains("pixtral") || text.contains("devstral") || text.contains("codestral") {
            return .mistral
        }
        if text.contains("llama") || text.contains("meta-llama") { return .meta }
        if text.contains("grok") || text.contains("x-ai/") || text.contains("xai/") { return .grok }
        if text.contains("gpt-") || text.contains("gpt ") || text.contains("chatgpt")
            || text.contains("openai") || text.contains("whisper")
            || hasToken(text, matching: #"(?:^|[^a-z0-9])o[134](?:[-.\s/]|$)"#) {
            return .openai
        }
        if hasToken(text, matching: #"(?:^|[^a-z0-9])phi[-.\s]?\d"#) || text.contains("microsoft") {
            return .microsoft
        }
        if text.contains("granite") || text.contains("ibm") { return .ibm }
        if text.contains("nemotron") || text.contains("nvidia") { return .nvidia }
        if text.contains("lfm2") || text.contains("lfm3") || text.contains("lfm-") || text.contains("liquidai") {
            return .liquid
        }
        if text.contains("smolvlm") || text.contains("smollm") || text.contains("huggingfacetb") {
            return .huggingFace
        }
        if text.contains("kimi") || text.contains("moonshot") { return .kimi }
        if text.contains("longcat") { return .longCat }
        if text.contains("minimax") { return .minimax }
        if text.contains("zhipu") || text.contains("chatglm") || hasToken(text, matching: #"(?:^|[^a-z0-9])glm[-.\s]?\d"#) {
            return .zhipu
        }
        if text.contains("youtu") || text.contains("hunyuan") || text.contains("tencent") { return .tencent }
        if text.contains("cohere") || text.contains("command-r") || text.contains("command-a") { return .cohere }
        if text.contains("perplexity") || text.contains("sonar") { return .perplexity }
        if text.contains("stable diffusion") || text.contains("sdxl") || text.contains("sd-turbo") || text.contains("stability") {
            return .stability
        }
        if text.contains("fastvlm") || text.contains("apple private cloud") || text.contains("apple intelligence") {
            return .apple
        }
        return nil
    }

    private static func matchVendorToken(_ raw: String) -> ODModelBrand? {
        switch raw {
        case "qwen", "qwencode", "qwen code": return .qwen
        case "meta", "meta-llama": return .meta
        case "gemma": return .gemma
        case "gemini", "google gemini": return .gemini
        case "google": return .google
        case "mistral", "mistralai", "mistral ai": return .mistral
        case "huggingface", "huggingfacetb", "hugging face": return .huggingFace
        case "microsoft": return .microsoft
        case "claude": return .claude
        case "anthropic": return .anthropic
        case "openai": return .openai
        case "deepseek": return .deepseek
        case "grok", "xai", "x.ai": return .grok
        case "ibm", "ibm-granite": return .ibm
        case "nvidia": return .nvidia
        case "liquid", "liquidai", "liquid ai": return .liquid
        case "kimi", "kimicode", "kimi code", "moonshot": return .kimi
        case "groq": return .groq
        case "openrouter", "openrouterfree", "openrouter free": return .openRouter
        case "stability", "stabilityai", "stability ai": return .stability
        case "tencent": return .tencent
        case "longcat": return .longCat
        case "opencode", "opencode go": return .openCode
        case "minimax": return .minimax
        case "zhipu", "glm": return .zhipu
        case "unsloth": return .unsloth
        case "cohere": return .cohere
        case "perplexity": return .perplexity
        case "ollama": return .ollama
        case "apple": return .apple
        default:
            return matchModelFamily(in: raw)
        }
    }

    private static func hasToken(_ text: String, matching pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}

/// Crisp vector brand logo without a tile frame — ideal for inline pills and compact rows.
public struct ODModelBrandLogo: View {
    private let brand: ODModelBrand?
    private let size: CGFloat
    private let fallbackSymbol: String?
    private let fallbackStyle: Color

    public init(brand: ODModelBrand?, size: CGFloat = 18,
                fallbackSymbol: String? = "cube", fallbackStyle: Color = ODPalette.secondary) {
        self.brand = brand
        self.size = size
        self.fallbackSymbol = fallbackSymbol
        self.fallbackStyle = fallbackStyle
    }

    public init(vendor: String? = nil, name: String? = nil, identifier: String? = nil,
                size: CGFloat = 18, fallbackSymbol: String? = "cube",
                fallbackStyle: Color = ODPalette.secondary) {
        self.brand = ODModelBrand.resolve(vendor: vendor, name: name, identifier: identifier)
        self.size = size
        self.fallbackSymbol = fallbackSymbol
        self.fallbackStyle = fallbackStyle
    }

    public var body: some View {
        Group {
            if let brand {
                if brand == .apple {
                    Image(systemName: "apple.logo")
                        .resizable()
                        .scaledToFit()
                        .padding(size * 0.06)
                        .foregroundStyle(ODPalette.text)
                } else if let assetName = brand.assetName {
                    if brand.isTemplate {
                        Image(assetName, bundle: .module)
                            .resizable()
                            .renderingMode(.template)
                            .scaledToFit()
                            .foregroundStyle(ODPalette.text)
                    } else {
                        Image(assetName, bundle: .module)
                            .resizable()
                            .renderingMode(.original)
                            .scaledToFit()
                    }
                }
            } else if let fallbackSymbol {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.82, weight: .medium))
                    .foregroundStyle(fallbackStyle)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Rounded-square brand tile for model cards, picker rows, and detail headers.
/// Uses a quiet adaptive fill so full-color marks and monochrome template marks
/// stay legible across light, dark, and OLED appearances.
public struct ODModelBrandTile: View {
    private let brand: ODModelBrand?
    private let fallbackSymbol: String
    private let fallbackMonogram: String?
    private let size: CGFloat
    private let cornerRadius: CGFloat

    public init(vendor: String? = nil, name: String? = nil, identifier: String? = nil,
                fallbackSymbol: String = "cube", fallbackMonogram: String? = nil,
                size: CGFloat = 44, cornerRadius: CGFloat? = nil) {
        self.brand = ODModelBrand.resolve(vendor: vendor, name: name, identifier: identifier)
        self.fallbackSymbol = fallbackSymbol
        self.fallbackMonogram = fallbackMonogram
        self.size = size
        self.cornerRadius = cornerRadius ?? (size * 0.24)
    }

    public init(brand: ODModelBrand?, fallbackSymbol: String = "cube",
                fallbackMonogram: String? = nil, size: CGFloat = 44,
                cornerRadius: CGFloat? = nil) {
        self.brand = brand
        self.fallbackSymbol = fallbackSymbol
        self.fallbackMonogram = fallbackMonogram
        self.size = size
        self.cornerRadius = cornerRadius ?? (size * 0.24)
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(uiColor: .tertiarySystemFill))

            if let brand {
                ODModelBrandLogo(brand: brand, size: size * 0.56, fallbackSymbol: nil)
            } else if let monogram = fallbackMonogram, !monogram.isEmpty {
                let multiChar = monogram.count > 1
                Text(monogram)
                    .font(.system(size: size * (multiChar ? 0.34 : 0.48), weight: .bold, design: .rounded))
                    .foregroundStyle(ODPalette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 4)
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.44, weight: .medium))
                    .foregroundStyle(ODPalette.text)
            }
        }
        .frame(width: size, height: size)
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(ODPalette.line.opacity(0.6), lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }
}
