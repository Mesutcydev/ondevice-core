import Foundation

/// Liquid's published GGUF artifacts. These are optional user downloads;
/// neither the weights nor the vision projector are bundled with the app.
enum LFM3Catalog {
    /// The production app keeps its validated shared runtime. An experimental
    /// build must explicitly select the separately bootstrapped LFM3 runtime.
    static var isEnabled: Bool {
        #if LFM3_EXPERIMENTAL
        true
        #else
        false
        #endif
    }

    struct Model: Equatable, Sendable {
        let repoID: String
        let revision: String
        let modelFilename: String
        let modelBytes: Int64
        let projectorFilename: String?
        let projectorBytes: Int64

        var downloadBytes: Int64 { modelBytes + projectorBytes }
        var fileAllowlist: [String] {
            [modelFilename] + (projectorFilename.map { [$0] } ?? []) + ["README.md", "LICENSE"]
        }
    }

    struct Drafter: Equatable, Sendable {
        let repoID: String
        let revision: String
        let filename: String
        let bytes: Int64
        let targetRepoID: String
        let storageDirectoryName: String

        var fileAllowlist: [String] { [filename, "README.md", "LICENSE"] }
    }

    static let text = Model(
        repoID: "LiquidAI/LFM3-1.7B-GGUF",
        revision: "b3f2ae5d73cd3c91bf40e8ba752c648aa05dffdf",
        modelFilename: "LFM3-1.7B-QAD-Q4_0.gguf",
        modelBytes: 1_049_615_680,
        projectorFilename: nil,
        projectorBytes: 0
    )

    static let vision = Model(
        repoID: "LiquidAI/LFM3-VL-2B-GGUF",
        revision: "7c3b4a43c9023e80bf234fec5e826a3365c8dda8",
        modelFilename: "LFM3-VL-2B-QAD-Q4_0.gguf",
        modelBytes: 1_049_615_648,
        projectorFilename: "mmproj-LFM3-VL-2B-Q8_0.gguf",
        projectorBytes: 203_031_872
    )

    /// Text, image, audio and video in one download. The projector also holds
    /// the audio encoder; image prompts use the same markup as LFM3 VL.
    static let omni = Model(
        repoID: "LiquidAI/LFM3-Omni-2B-GGUF",
        revision: "3d29af2ad166f8299c2d820937e47dc0add20ffc",
        modelFilename: "LFM3-Omni-2B-Q4_0.gguf",
        modelBytes: 1_049_617_920,
        projectorFilename: "mmproj-LFM3-Omni-2B-Q8_0.gguf",
        projectorBytes: 506_842_528
    )

    /// Companion DFlash2 speculative-decoding drafters (Q4_0 with Q8_0 selector
    /// tables). Not standalone LLMs; activated automatically on Metal when
    /// present alongside their matching target model.
    static let textDrafter = Drafter(
        repoID: "LiquidAI/LFM3-1.7B-DFlash2-GGUF",
        revision: "d061c25fbbc1c516a1e0ff077e0195bf860d2277",
        filename: "LFM3-1.7B-DFlash2-Q4_0.gguf",
        bytes: 231_948_000,
        targetRepoID: text.repoID,
        storageDirectoryName: "LFM3-1.7B-DFlash2-GGUF"
    )

    static let visionDrafter = Drafter(
        repoID: "LiquidAI/LFM3-VL-2B-DFlash2-GGUF",
        revision: "029d22bdaef815fd6ec44e9a6b01521b947a1729",
        filename: "LFM3-VL-2B-DFlash2-Q4_0.gguf",
        bytes: 231_948_064,
        targetRepoID: vision.repoID,
        storageDirectoryName: "LFM3-VL-2B-DFlash2-GGUF"
    )

    static let drafters: [Drafter] = [textDrafter, visionDrafter]

    /// Omni needs llama.cpp b11960 (`build/LFM3OmniNative`), which the build
    /// script ties to the LFM3_OMNI flag. A build switched back to b11938
    /// neither offers nor loads it.
    static var omniRuntimeAvailable: Bool {
        #if LFM3_OMNI
        true
        #else
        false
        #endif
    }

    private static func squashed(_ identity: String) -> String {
        identity.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func isFamily(_ identity: String) -> Bool {
        squashed(identity).contains("lfm3")
    }

    static func isOmni(_ identity: String) -> Bool {
        squashed(identity).contains("lfm3omni")
    }

    static func isDrafter(_ identity: String) -> Bool {
        let id = squashed(identity)
        return id.contains("lfm3") && id.contains("dflash2")
    }

    static func drafter(forTarget identity: String) -> Drafter? {
        guard !isOmni(identity), !isDrafter(identity) else { return nil }
        let id = squashed(identity)
        if id.contains("lfm3vl2b") { return visionDrafter }
        if id.contains("lfm317b") { return textDrafter }
        return nil
    }

    static func unavailableReason(for identity: String) -> String? {
        if isEnabled, isOmni(identity), !omniRuntimeAvailable {
            return "LFM3-Omni needs the llama.cpp b11960 runtime; this build uses an earlier one."
        }
        guard !isEnabled, isFamily(identity) else { return nil }
        return "LFM3 needs the experimental LFM3 runtime; this build uses the existing llama.cpp runtime."
    }

    /// LFM3 models that take images through mtmd with Liquid's vision markup.
    static func isVision(_ identity: String) -> Bool {
        guard !isDrafter(identity) else { return false }
        let id = squashed(identity)
        return id.contains("lfm3vl2b") || id.contains("lfm3omni2b")
    }

    /// Language names from LFM3-Omni's "tts" chat template
    /// (GGUF `tokenizer.chat_template.tts`); other codes pass through.
    static let omniLanguageNames: [String: String] = [
        "ar": "Arabic", "da": "Danish", "de": "German", "el": "Greek", "en": "American English",
        "en-us": "American English", "en-gb": "British English", "fi": "Finnish", "fr": "French",
        "he": "Hebrew", "it": "Italian", "ja": "Japanese", "ko": "Korean", "nl": "Dutch",
        "pl": "Polish", "pt": "Portuguese", "es": "Spanish", "sv": "Swedish", "tr": "Turkish",
        "zh": "Chinese",
    ]

    private static func omniLanguage(_ code: String?) -> String {
        let code = (code?.isEmpty == false ? code! : "en").lowercased()
        // Recognisers report "zh-hans", "pt-br" …; the template knows the base.
        let base = String(code.prefix { $0 != "-" && $0 != "_" })
        return omniLanguageNames[code] ?? omniLanguageNames[base] ?? code
    }

    /// The model's own "tts" template, rendered here because the app does not
    /// link llama.cpp's common library. Voice is "female" (default) or "male".
    static func speechPrompt(_ text: String, language: String?, voice: String?) -> String {
        let voice = ["female", "male"].contains(voice?.lowercased() ?? "") ? voice!.lowercased() : "female"
        return "<|startoftext|><|im_start|>system\nPerform TTS in \(omniLanguage(language)) using a \(voice) voice.<|im_end|>\n"
            + "<|im_start|>user\n\(text)<|im_end|>\n<|im_start|>assistant\n<think></think><|audio_start|>"
    }

    /// Speech-to-text as on the LFM3-Omni card ("Perform ASR in English."),
    /// with the recording as the user turn.
    static func transcriptionPrompt(marker: String, language: String?) -> String {
        let name = omniLanguage(language) == "American English" ? "English" : omniLanguage(language)
        return "<|im_start|>system\nPerform ASR in \(name).<|im_end|>\n<|im_start|>user\n\(marker)<|im_end|>\n"
            + "<|im_start|>assistant\n<think></think>"
    }

    /// mtmd expands the marker to Liquid's vision-start/image/vision-end
    /// tokens. Lens uses the publisher's non-thinking assistant prefix so a
    /// short image request does not spend its answer budget on reasoning.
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
}
