import XCTest
@testable import IOSLocalLLM

final class LFM3CatalogTests: XCTestCase {
    func test_oldRuntimeRejectsLFM3WithoutBlockingExistingFamilies() {
        XCTAssertEqual(LFM3Catalog.unavailableReason(for: LFM3Catalog.text.repoID) != nil, !LFM3Catalog.isEnabled)
        XCTAssertEqual(LFM3Catalog.unavailableReason(for: LFM3Catalog.vision.modelFilename) != nil, !LFM3Catalog.isEnabled)
        XCTAssertNil(LFM3Catalog.unavailableReason(for: "LiquidAI/LFM2.5-1.2B"))
        XCTAssertNil(LFM3Catalog.unavailableReason(for: "ggml-org/SmolVLM2-500M-GGUF"))
    }
    func test_pinnedDownloadsContainOnlyTheMatchingArtifactsAndLicense() {
        XCTAssertEqual(LFM3Catalog.text.fileAllowlist,
                       ["LFM3-1.7B-QAD-Q4_0.gguf", "README.md", "LICENSE"])
        XCTAssertEqual(LFM3Catalog.vision.fileAllowlist,
                       ["LFM3-VL-2B-QAD-Q4_0.gguf", "mmproj-LFM3-VL-2B-Q8_0.gguf", "README.md", "LICENSE"])
        XCTAssertEqual(LFM3Catalog.omni.fileAllowlist,
                       ["LFM3-Omni-2B-Q4_0.gguf", "mmproj-LFM3-Omni-2B-Q8_0.gguf", "README.md", "LICENSE"])
        XCTAssertEqual(LFM3Catalog.text.downloadBytes, 1_049_615_680)
        XCTAssertEqual(LFM3Catalog.vision.downloadBytes, 1_252_647_520)
        XCTAssertEqual(LFM3Catalog.omni.downloadBytes, 1_556_460_448)
        for model in [LFM3Catalog.text, LFM3Catalog.vision, LFM3Catalog.omni] {
            XCTAssertEqual(model.revision.count, 40)
            XCTAssertTrue(model.revision.allSatisfy(\.isHexDigit))
        }
    }

    func test_visionPromptUsesOneMtmdMarkerAndTheNonThinkingCue() {
        let marker = "<__media__>"
        XCTAssertEqual(LFM3Catalog.visionPrompt("Describe this.", marker: marker),
                       "<|im_start|>user\n<__media__>\nDescribe this.<|im_end|>\n<|im_start|>assistant\n<think></think>")
        let existing = LFM3Catalog.visionPrompt("Read \(marker)", marker: marker)
        XCTAssertEqual(existing.components(separatedBy: marker).count, 2)
        XCTAssertTrue(LFM3Catalog.visionPrompt("  ", marker: marker).contains("user\n<__media__><|im_end|>"))
        XCTAssertTrue(LFM3Catalog.isVision(LFM3Catalog.vision.modelFilename))
        XCTAssertTrue(LFM3Catalog.isVision(LFM3Catalog.omni.modelFilename))
        XCTAssertTrue(LFM3Catalog.isVision(LFM3Catalog.omni.repoID))
        XCTAssertFalse(LFM3Catalog.isVision(LFM3Catalog.text.modelFilename))
    }

    func test_omniIsBlockedUnlessTheRuntimeHasItsVideoAPI() {
        XCTAssertTrue(LFM3Catalog.isOmni(LFM3Catalog.omni.repoID))
        XCTAssertTrue(LFM3Catalog.isOmni(LFM3Catalog.omni.modelFilename))
        XCTAssertFalse(LFM3Catalog.isOmni(LFM3Catalog.vision.repoID))
        XCTAssertFalse(LFM3Catalog.isOmni(LFM3Catalog.text.repoID))
        let blocked = !LFM3Catalog.isEnabled || !LFM3Catalog.omniRuntimeAvailable
        XCTAssertEqual(LFM3Catalog.unavailableReason(for: LFM3Catalog.omni.repoID) != nil, blocked)
        // The other LFM3 models never depend on the Omni runtime.
        XCTAssertEqual(LFM3Catalog.unavailableReason(for: LFM3Catalog.vision.repoID) != nil, !LFM3Catalog.isEnabled)
        // Omni alone gets the larger video context; LFM3 VL keeps its 4K.
        let profile = LlamaCppVLMExecutionProfile.resolve(repoID: LFM3Catalog.omni.repoID)
        XCTAssertEqual(profile, .init(contextSize: 16_384, maxOutputTokens: 512, requiresSingleResidency: true))
        XCTAssertEqual(LlamaCppVLMExecutionProfile.resolve(repoID: LFM3Catalog.vision.repoID).contextSize, 4_096)
    }

    /// Rendered from the GGUF's tokenizer.chat_template.tts and the Omni card's ASR prompt.
    func test_omniSpeechPromptsFollowTheModelTemplates() {
        XCTAssertEqual(LFM3Catalog.speechPrompt("Hi there", language: "tr", voice: "male"),
                       "<|startoftext|><|im_start|>system\nPerform TTS in Turkish using a male voice.<|im_end|>\n"
                       + "<|im_start|>user\nHi there<|im_end|>\n<|im_start|>assistant\n<think></think><|audio_start|>")
        XCTAssertTrue(LFM3Catalog.speechPrompt("x", language: nil, voice: "robot")
            .contains("Perform TTS in American English using a female voice."))
        XCTAssertTrue(LFM3Catalog.speechPrompt("x", language: "EN-GB", voice: nil).contains("in British English using"))
        XCTAssertTrue(LFM3Catalog.speechPrompt("x", language: "sw", voice: nil).contains("in sw using"))
        // Recognisers report region variants; the template knows the base language.
        XCTAssertTrue(LFM3Catalog.speechPrompt("x", language: "zh-Hans", voice: nil).contains("in Chinese using"))
        XCTAssertTrue(LFM3Catalog.speechPrompt("x", language: "pt_BR", voice: nil).contains("in Portuguese using"))
        XCTAssertEqual(LFM3Catalog.transcriptionPrompt(marker: "<__media__>", language: "en"),
                       "<|im_start|>system\nPerform ASR in English.<|im_end|>\n<|im_start|>user\n<__media__><|im_end|>\n"
                       + "<|im_start|>assistant\n<think></think>")
        XCTAssertTrue(LFM3Catalog.transcriptionPrompt(marker: "<m>", language: "tr").contains("Perform ASR in Turkish."))
    }

    func test_textTemplateFollowsLiquidThinkingAndHistoryRules() {
        let template = ChatTemplate.detect(for: LFM3Catalog.text.repoID)
        XCTAssertEqual(template.format, "lfm3")
        let messages = [
            ChatMessage(role: .system, content: "Be brief."),
            ChatMessage(role: .user, content: "Hello"),
            ChatMessage(role: .assistant, content: "<think>private reasoning</think>Hi"),
            ChatMessage(role: .user, content: "Again"),
        ]
        let prompt = template.format(messages: messages, enableThinking: false)
        XCTAssertTrue(prompt.contains("<|im_start|>system\nBe brief.<|im_end|>\n"))
        XCTAssertTrue(prompt.contains("<|im_start|>assistant\n<think></think>Hi<|im_end|>\n"))
        XCTAssertFalse(prompt.contains("private reasoning"))
        XCTAssertTrue(prompt.hasSuffix("<|im_start|>assistant\n<think></think>"))
        XCTAssertTrue(template.format(messages: messages, enableThinking: true).hasSuffix("<|im_start|>assistant\n<think>"))
    }

    func test_continuationKeepsAnOpenReasoningBlock() {
        let messages = [ChatMessage(role: .user, content: "Hello"),
                        ChatMessage(role: .assistant, content: "<think>Let me consider")]
        let prompt = ChatTemplate.lfm3.format(messages: messages, leaveLastAssistantOpen: true)
        XCTAssertTrue(prompt.hasSuffix("<|im_start|>assistant\n<think>Let me consider"))
    }

    func test_visionExecutionKeepsABoundedExclusiveContext() {
        let profile = LlamaCppVLMExecutionProfile.resolve(repoID: LFM3Catalog.vision.repoID)
        XCTAssertEqual(profile.contextSize, 4_096)
        XCTAssertEqual(profile.maxOutputTokens, 256)
        XCTAssertTrue(profile.requiresSingleResidency)
    }

    func test_dflash2DraftersArePinnedAndMatchedToNonOmniTargets() {
        XCTAssertEqual(LFM3Catalog.drafters, [LFM3Catalog.textDrafter, LFM3Catalog.visionDrafter])
        XCTAssertEqual(LFM3Catalog.textDrafter.bytes, 231_948_000)
        XCTAssertEqual(LFM3Catalog.visionDrafter.bytes, 231_948_064)
        XCTAssertEqual(LFM3Catalog.textDrafter.fileAllowlist,
                       ["LFM3-1.7B-DFlash2-Q4_0.gguf", "README.md", "LICENSE"])
        XCTAssertEqual(LFM3Catalog.visionDrafter.fileAllowlist,
                       ["LFM3-VL-2B-DFlash2-Q4_0.gguf", "README.md", "LICENSE"])
        XCTAssertEqual(LFM3Catalog.textDrafter.targetRepoID, LFM3Catalog.text.repoID)
        XCTAssertEqual(LFM3Catalog.visionDrafter.targetRepoID, LFM3Catalog.vision.repoID)
        for drafter in LFM3Catalog.drafters {
            XCTAssertEqual(drafter.revision.count, 40)
            XCTAssertTrue(drafter.revision.allSatisfy(\.isHexDigit))
            XCTAssertTrue(LFM3Catalog.isDrafter(drafter.repoID))
            XCTAssertTrue(LFM3Catalog.isDrafter(drafter.filename))
            XCTAssertFalse(LFM3Catalog.isVision(drafter.repoID))
            XCTAssertFalse(LFM3Catalog.isVision(drafter.filename))
            XCTAssertNil(LFM3Catalog.drafter(forTarget: drafter.repoID))
            XCTAssertNil(LFM3Catalog.drafter(forTarget: drafter.filename))
            XCTAssertEqual(LFM3Catalog.unavailableReason(for: drafter.repoID) != nil, !LFM3Catalog.isEnabled)
        }
        XCTAssertFalse(LFM3Catalog.isDrafter(LFM3Catalog.text.repoID))
        XCTAssertFalse(LFM3Catalog.isDrafter(LFM3Catalog.vision.repoID))
        XCTAssertFalse(LFM3Catalog.isDrafter(LFM3Catalog.omni.repoID))
        XCTAssertEqual(LFM3Catalog.drafter(forTarget: LFM3Catalog.text.repoID), LFM3Catalog.textDrafter)
        XCTAssertEqual(LFM3Catalog.drafter(forTarget: LFM3Catalog.text.modelFilename), LFM3Catalog.textDrafter)
        XCTAssertEqual(LFM3Catalog.drafter(forTarget: LFM3Catalog.vision.repoID), LFM3Catalog.visionDrafter)
        XCTAssertEqual(LFM3Catalog.drafter(forTarget: LFM3Catalog.vision.modelFilename), LFM3Catalog.visionDrafter)
        XCTAssertNil(LFM3Catalog.drafter(forTarget: LFM3Catalog.omni.repoID))
        XCTAssertNil(LFM3Catalog.drafter(forTarget: LFM3Catalog.omni.modelFilename))
        XCTAssertNil(LFM3Catalog.drafter(forTarget: "LiquidAI/LFM2.5-1.2B"))
    }

    #if canImport(UIKit)
    @MainActor
    func test_dflash2MarkingDistinguishesSupportedTargetsAndDraftersFromOmni() {
        guard LFM3Catalog.isEnabled else { return }
        let models = ModelDownloadCenter.shared.models
        if let text = models.first(where: { $0.sourceRepoID == LFM3Catalog.text.repoID }) {
            XCTAssertEqual(ODBridge.modelBadges(for: text).first, "DFlash2")
        } else {
            XCTFail("Missing LFM3 text catalog entry")
        }
        if let vision = models.first(where: { $0.sourceRepoID == LFM3Catalog.vision.repoID }) {
            XCTAssertEqual(ODBridge.modelBadges(for: vision), ["DFlash2", "Vision"])
        } else {
            XCTFail("Missing LFM3 vision catalog entry")
        }
        if let textDrafter = models.first(where: { $0.sourceRepoID == LFM3Catalog.textDrafter.repoID }) {
            XCTAssertEqual(ODBridge.modelBadges(for: textDrafter), ["DFlash2 Drafter"])
        } else {
            XCTFail("Missing LFM3 text drafter catalog entry")
        }
        if let visionDrafter = models.first(where: { $0.sourceRepoID == LFM3Catalog.visionDrafter.repoID }) {
            XCTAssertEqual(ODBridge.modelBadges(for: visionDrafter), ["DFlash2 Drafter", "Vision"])
        } else {
            XCTFail("Missing LFM3 vision drafter catalog entry")
        }
        if let omni = models.first(where: { $0.sourceRepoID == LFM3Catalog.omni.repoID }) {
            let badges = ODBridge.modelBadges(for: omni)
            XCTAssertFalse(badges.contains("DFlash2"))
            XCTAssertFalse(badges.contains("DFlash2 Drafter"))
        }
    }

    @MainActor
    func test_dflash2DraftersExposeUtilityEntriesOnlyWhenEnabled() {
        for drafter in LFM3Catalog.drafters {
            let entry = ModelDownloadCenter.shared.models.first { $0.sourceRepoID == drafter.repoID }
            XCTAssertEqual(entry != nil, LFM3Catalog.isEnabled)
            if let entry {
                XCTAssertEqual(entry.category, .utility)
                XCTAssertEqual(entry.runtime, .llamaCpp)
                XCTAssertFalse(entry.supportsCategory(.assistant))
                XCTAssertFalse(entry.supportsCategory(.vlm))
                XCTAssertEqual(entry.downloader?.branch, drafter.revision)
                XCTAssertEqual(entry.downloader?.fileAllowlist, drafter.fileAllowlist)
            }
        }
    }

    func test_dflash2PolicyEnforcesTargetGPUDrafterThermalAndMemoryGates() {
        XCTAssertEqual(
            GGUFPerformanceTuning.speculativeDFlash2(
                isLFM3Target: false, gpuLayers: 999, hasDrafter: true,
                availableMemory: 2_000_000_000, thermalState: .nominal, lowPowerMode: false),
            .init(enabled: false, reason: "unsupported-model")
        )
        XCTAssertEqual(
            GGUFPerformanceTuning.speculativeDFlash2(
                isLFM3Target: true, gpuLayers: 0, hasDrafter: true,
                availableMemory: 2_000_000_000, thermalState: .nominal, lowPowerMode: false),
            .init(enabled: false, reason: "cpu")
        )
        XCTAssertEqual(
            GGUFPerformanceTuning.speculativeDFlash2(
                isLFM3Target: true, gpuLayers: 999, hasDrafter: false,
                availableMemory: 2_000_000_000, thermalState: .nominal, lowPowerMode: false),
            .init(enabled: false, reason: "no-drafter")
        )
        for hot in [ProcessInfo.ThermalState.serious, .critical] {
            XCTAssertEqual(
                GGUFPerformanceTuning.speculativeDFlash2(
                    isLFM3Target: true, gpuLayers: 999, hasDrafter: true,
                    availableMemory: 2_000_000_000, thermalState: hot, lowPowerMode: false),
                .init(enabled: false, reason: "thermal")
            )
        }
        XCTAssertEqual(
            GGUFPerformanceTuning.speculativeDFlash2(
                isLFM3Target: true, gpuLayers: 999, hasDrafter: true,
                availableMemory: 2_000_000_000, thermalState: .nominal, lowPowerMode: true),
            .init(enabled: false, reason: "thermal")
        )
        XCTAssertEqual(
            GGUFPerformanceTuning.speculativeDFlash2(
                isLFM3Target: true, gpuLayers: 999, hasDrafter: true,
                availableMemory: 699_999_999, thermalState: .nominal, lowPowerMode: false),
            .init(enabled: false, reason: "memory")
        )
        XCTAssertEqual(
            GGUFPerformanceTuning.speculativeDFlash2(
                isLFM3Target: true, gpuLayers: 999, hasDrafter: true,
                availableMemory: 700_000_000, thermalState: .fair, lowPowerMode: false),
            .init(enabled: true, reason: "dflash2")
        )
    }

    @MainActor
    func test_catalogIsVisibleOnlyInTheExperimentalBuild() {
        let text = ModelDownloadCenter.shared.models.first { $0.sourceRepoID == LFM3Catalog.text.repoID }
        let vision = ModelDownloadCenter.shared.models.first { $0.sourceRepoID == LFM3Catalog.vision.repoID }
        let omni = ModelDownloadCenter.shared.models.first { $0.sourceRepoID == LFM3Catalog.omni.repoID }
        XCTAssertEqual(text != nil, LFM3Catalog.isEnabled)
        XCTAssertEqual(vision != nil, LFM3Catalog.isEnabled)
        XCTAssertEqual(omni != nil, LFM3Catalog.isEnabled && LFM3Catalog.omniRuntimeAvailable)
        if let omni {
            XCTAssertEqual(omni.downloader?.branch, LFM3Catalog.omni.revision)
            XCTAssertEqual(omni.downloader?.fileAllowlist, LFM3Catalog.omni.fileAllowlist)
            XCTAssertTrue(omni.supportsCategory(.assistant))
            XCTAssertTrue(omni.supportsCategory(.vlm))
            XCTAssertFalse(omni.capabilities.contains(.thinking))
        }
        if !LFM3Catalog.isEnabled {
            XCTAssertNil(AssistantModelCatalog.selection(forStoredID: "lfm3-1.7b-qad"))
            XCTAssertNil(AssistantModelCatalog.selection(forStoredID: "downloaded:LiquidAI/LFM3-VL-2B-GGUF"))
        }
        if let text, let vision {
            XCTAssertEqual(text.runtime, .llamaCpp)
            XCTAssertEqual(text.downloader?.branch, LFM3Catalog.text.revision)
            XCTAssertEqual(text.downloader?.fileAllowlist, LFM3Catalog.text.fileAllowlist)
            XCTAssertEqual(vision.downloader?.branch, LFM3Catalog.vision.revision)
            XCTAssertEqual(vision.downloader?.fileAllowlist, LFM3Catalog.vision.fileAllowlist)
            XCTAssertTrue(vision.supportsCategory(.assistant))
            XCTAssertTrue(vision.supportsCategory(.vlm))
        }
        XCTAssertEqual(AssistantModelCatalog.presets.first?.id, "qwen3-4b-2507")
    }

    @MainActor
    func test_unsavedLFM3ProfileUsesTheModelCardSampling() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: #function))
        defer { defaults.removePersistentDomain(forName: #function) }
        let store = AssistantModelSettingsStore(defaults: defaults)
        let app = AppSettings.shared
        let card = store.effectiveSettings(for: LFM3Catalog.text.repoID, supportsThinking: true, appSettings: app)
        XCTAssertEqual(card.temperature, 0.1)
        XCTAssertEqual(card.topK, 50)
        XCTAssertEqual(card.repetitionPenalty, 1.1)
        XCTAssertEqual(card.maxTokens, app.assistantMaxTokens)
        XCTAssertNil(AssistantModelGenerationSettings.publisherDefaults(
            for: "LiquidAI/LFM2.5-1.2B", from: app, supportsThinking: false))
        var saved = card
        saved.temperature = 0.7
        store.save(saved, for: LFM3Catalog.text.repoID, supportsThinking: true)
        XCTAssertEqual(store.effectiveSettings(for: LFM3Catalog.text.repoID, supportsThinking: true, appSettings: app).temperature, 0.7)
    }

    func test_lfm3SystemPrewarmMatchesTurn1PrefixWithNativeTools() throws {
        let basePrompt = CodingAssistantService.composeSystemPrompt(.init(
            persona: "Be concise.",
            memory: "",
            tools: .full,
            messages: [],
            inputBudget: 8_192
        ))
        let repoHint = "You may use the existing JSON tool format: {\"name\":\"read_file\",\"args\":{\"path\":\"README.md\"}}."
        let standardRepo = CodingAssistantService.formatGitHubPromptAddendum(repoHint, usesLFM3NativeTools: false)
        XCTAssertEqual(standardRepo, repoHint)
        let lfm3Repo = CodingAssistantService.formatGitHubPromptAddendum(repoHint, usesLFM3NativeTools: true)
        XCTAssertTrue(lfm3Repo.contains("<tool_call>"))
        XCTAssertFalse(lfm3Repo.contains("existing JSON tool format"))

        let systemContent = CodingAssistantService.applyingSystemPromptToolAddenda(
            basePrompt: basePrompt,
            offersTools: true,
            usesLFM3NativeTools: true,
            workspaceAddendum: lfm3Repo
        )
        XCTAssertFalse(systemContent.contains(ToolRunner.systemPromptAddendum))
        XCTAssertTrue(systemContent.hasSuffix(LFM3ToolProtocol.systemPrompt))

        let messages = [
            ChatMessage(role: .system, content: systemContent),
            ChatMessage(role: .user, content: "Hello")
        ]
        for thinking in [false, true] {
            let parts = try XCTUnwrap(
                ChatTemplate.lfm3.systemPromptPrefixParts(
                    systemContent: systemContent,
                    enableThinking: thinking
                )
            )
            let prewarmPrefix = parts.body + parts.suffix
            let turn1Prompt = ChatTemplate.lfm3.format(messages: messages, enableThinking: thinking)
            XCTAssertTrue(
                turn1Prompt.hasPrefix(prewarmPrefix),
                "LFM3 prewarm prefix mismatch for thinking=\(thinking)"
            )
        }
    }

    func test_ggufSystemPrewarmThermalPolicyAllowsFairOnlyForStandard() {
        XCTAssertTrue(CodingAssistantService.thermalAllowsGGUFSystemPrewarm(profile: .standard, thermalState: .nominal))
        XCTAssertTrue(CodingAssistantService.thermalAllowsGGUFSystemPrewarm(profile: .standard, thermalState: .fair))
        XCTAssertFalse(CodingAssistantService.thermalAllowsGGUFSystemPrewarm(profile: .standard, thermalState: .serious))
        XCTAssertFalse(CodingAssistantService.thermalAllowsGGUFSystemPrewarm(profile: .standard, thermalState: .critical))

        for heavy: GGUFGenerationProfile in [.qwen4, .minicpm5] {
            XCTAssertTrue(CodingAssistantService.thermalAllowsGGUFSystemPrewarm(profile: heavy, thermalState: .nominal))
            XCTAssertFalse(CodingAssistantService.thermalAllowsGGUFSystemPrewarm(profile: heavy, thermalState: .fair))
            XCTAssertFalse(CodingAssistantService.thermalAllowsGGUFSystemPrewarm(profile: heavy, thermalState: .serious))
            XCTAssertFalse(CodingAssistantService.thermalAllowsGGUFSystemPrewarm(profile: heavy, thermalState: .critical))
        }
    }
    #endif
}
