import XCTest
@testable import IOSLocalLLM

final class GGUFGenerationProfileTests: XCTestCase {

    // MARK: - Profile resolution

    func test_recurrentGemma4ByRepoID_getsCompactProfile() {
        let profile = GGUFGenerationProfile.resolve(
            repoID: "local_gemma-4-e4b-it-Q4_K_M",
            displayName: "gemma-4-e4b-it-Q4_K_M"
        )
        XCTAssertEqual(profile, .compact)
    }

    func test_recurrentGemma4ByDisplayName_getsCompactProfile() {
        let profile = GGUFGenerationProfile.resolve(
            repoID: "local_import-2",
            displayName: "Gemma4 E4B instruct"
        )
        XCTAssertEqual(profile, .compact)
    }

    func test_qwenImport_getsStandardProfile() {
        // Regression: the compact Gemma workaround previously applied to
        // every imported GGUF, truncating Qwen replies to ~128 tokens
        // mid-sentence.
        let profile = GGUFGenerationProfile.resolve(
            repoID: "local_Qwen3.8-9B-Q4_K_M",
            displayName: "local_Qwen3.8-9B-Q4_K_M"
        )
        XCTAssertEqual(profile, .standard)
    }

    func test_bonsai25UsesLargerBoundedContextAndHonorsSafetyCap() {
        let profile = GGUFGenerationProfile.resolve(
            repoID: Bonsai25Catalog.ptq1RepoID,
            displayName: "Ternary Bonsai 2.5 27B"
        )
        XCTAssertEqual(profile, .bonsai25)
        XCTAssertEqual(profile.contextTokens, 8_192)
        XCTAssertEqual(profile.inputBudget(requestedOutputTokens: 4_096), 4_080)
        XCTAssertEqual(profile.clampedOutputTokens(4_096), 4_096)
        XCTAssertEqual(GGUFGenerationProfile.outputTokenCap(
            isGGUF: true, profile: profile, requested: 4_096, thermalCap: 1_536
        ), 1_536)
        XCTAssertGreaterThan(Bonsai25Catalog.ptq1AdditionalContextHeadroom, 0)
    }

    @MainActor
    func test_bonsai25DefaultOutputAndSavedOverride() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: #function))
        defer { defaults.removePersistentDomain(forName: #function) }
        let store = AssistantModelSettingsStore(defaults: defaults)
        let app = AppSettings.shared
        let repo = Bonsai25Catalog.ptq1RepoID
        var profile = store.effectiveSettings(for: repo, supportsThinking: true, appSettings: app)
        XCTAssertEqual(profile.maxTokens, 4_096)
        profile.maxTokens = 1_024
        store.save(profile, for: repo, supportsThinking: true)
        XCTAssertEqual(store.effectiveSettings(for: repo, supportsThinking: true, appSettings: app).maxTokens, 1_024)
    }

    func test_llamaAndGemma3Imports_getStandardProfile() {
        XCTAssertEqual(
            GGUFGenerationProfile.resolve(
                repoID: "local_Llama-3.2-3B-Q4_K_M",
                displayName: "local_Llama-3.2-3B-Q4_K_M"
            ),
            .standard
        )
        // Gemma 3 is NOT the recurrent family that needs the workaround.
        XCTAssertEqual(
            GGUFGenerationProfile.resolve(
                repoID: "ggml-org/gemma-3-4b-it-GGUF",
                displayName: "Gemma 3 4B IT (Q4_K_M GGUF)"
            ),
            .standard
        )
    }

    func test_recurrentGemma3n_getsCompactProfile() {
        // Gemma 3n uses the same recurrent (MatFormer) architecture and needs
        // the same bounded-context workaround as Gemma 4 E-series.
        XCTAssertEqual(
            GGUFGenerationProfile.resolve(
                repoID: "ggml-org/gemma-3n-E2B-it-GGUF",
                displayName: "Gemma 3n E2B IT (Q4_K_M GGUF)"
            ),
            .compact
        )
        XCTAssertEqual(
            GGUFGenerationProfile.resolve(
                repoID: "local_gemma3n-e4b-it-q4_k_m",
                displayName: "local_gemma3n-e4b-it-q4_k_m"
            ),
            .compact
        )
    }

    func test_denseGemma4Imports_getStandardProfile() {
        // 12B / 31B Gemma 4 are not the recurrent E-series that abort on a
        // 4K context. Applying the compact 128-token cap to them would
        // silently truncate every reply.
        XCTAssertEqual(
            GGUFGenerationProfile.resolve(
                repoID: "bartowski/gemma-4-12B-it-Q4_K_M",
                displayName: "gemma-4-12B-it-Q4_K_M"
            ),
            .standard
        )
        XCTAssertEqual(
            GGUFGenerationProfile.resolve(
                repoID: "local_gemma-4-31B-it",
                displayName: "Gemma 4 31B"
            ),
            .standard
        )
    }

    // MARK: - Budgets

    func test_compactProfile_keepsBoundedBudgets() {
        let profile = GGUFGenerationProfile.compact
        XCTAssertEqual(profile.contextTokens, 512)
        XCTAssertEqual(profile.inputBudget(requestedOutputTokens: 2_048), 320)
        XCTAssertEqual(profile.clampedOutputTokens(2_048), 2_048)
        XCTAssertEqual(profile.clampedOutputTokens(8_192), 4_096)
    }

    func test_standardProfile_allowsFullUserOutputSetting() {
        let profile = GGUFGenerationProfile.standard
        XCTAssertEqual(profile.contextTokens, 4_096)
        XCTAssertEqual(profile.clampedOutputTokens(2_048), 2_048)
    }

    func test_standardInputBudget_reservesRequestedOutput() {
        let profile = GGUFGenerationProfile.standard
        // Default 2048-token reply setting: prompt gets the other half.
        XCTAssertEqual(profile.inputBudget(requestedOutputTokens: 2_048), 2_032)
        // A large request never takes more than half the window from the prompt.
        XCTAssertEqual(profile.inputBudget(requestedOutputTokens: 8_192), 2_032)
        // Small requests leave more room for the prompt.
        XCTAssertEqual(profile.inputBudget(requestedOutputTokens: 512), 3_568)
    }

    func test_outputTokenCap_compactPreservesUserSettingWithinRunawayBound() {
        XCTAssertEqual(
            GGUFGenerationProfile.outputTokenCap(
                isGGUF: true,
                profile: .compact,
                requested: 2_048,
                thermalCap: 4_096
            ),
            2_048
        )
    }

    func test_sourceRetentionKeepsContextWithoutLoweringRequestedOutput() {
        let profile = GGUFGenerationProfile.standard
        XCTAssertEqual(profile.inputBudget(requestedOutputTokens: 3_072), 2_032)
        XCTAssertEqual(profile.clampedOutputTokens(3_072), 3_072)
        XCTAssertEqual(GGUFGenerationProfile.compact.inputBudget(requestedOutputTokens: 3_072), 320)
    }

    func test_outputTokenCap_standardHonorsThermalCap() {
        XCTAssertEqual(
            GGUFGenerationProfile.outputTokenCap(
                isGGUF: true,
                profile: .standard,
                requested: 2_048,
                thermalCap: 512
            ),
            512
        )
    }

    // MARK: - Adaptive window

    /// LFM3-Omni 2B: 11 attention layers of 4 KV heads, 128-wide keys/values.
    private let lfm3KVBytes = GGUFGenerationProfile.kvBytesPerToken(
        kvHeadsPerLayer: [0, 0, 4, 0, 4, 0, 4, 0, 4, 0, 4, 0, 4, 0, 4, 0, 4, 0, 4, 0, 4, 0, 4, 0],
        keyLength: 128, valueLength: 128)
    /// Qwen3 4B: 36 layers of 8 KV heads, 128-wide.
    private let qwen4BKVBytes = GGUFGenerationProfile.kvBytesPerToken(
        kvHeadsPerLayer: Array(repeating: 8, count: 36), keyLength: 128, valueLength: 128)

    func test_adaptiveWindow_followsModelCostAndDeviceHeadroom() {
        XCTAssertEqual(lfm3KVBytes, 22_528)
        XCTAssertEqual(qwen4BKVBytes, 147_456)
        // 12 GB iPhone: ~4 GB spare after load headroom, ~5.8 GB Metal spare.
        let budget = GGUFGenerationProfile.kvGrowthBudget(
            spareMemory: 4_000_000_000, spareMetal: 5_800_000_000)
        XCTAssertEqual(budget, 1_000_000_000)
        func window(_ kv: Int64, trained: Int = 128_000, budget: Int64, ceiling: Int = 16_384) -> Int {
            GGUFGenerationProfile.adaptiveContextTokens(
                baseline: 4_096, trained: trained, kvBytesPerToken: kv,
                kvBudgetBytes: budget, ceiling: ceiling)
        }
        // The small model takes the whole device cap (277 MB of extra KV)...
        XCTAssertEqual(window(lfm3KVBytes, budget: budget), 16_384)
        // ...a 4B model stops at 8K (604 MB fits, 1.8 GB does not)...
        XCTAssertEqual(window(qwen4BKVBytes, budget: budget), 8_192)
        // ...and a 6 GB file that leaves Metal 400 MB keeps the validated 4K.
        XCTAssertEqual(window(qwen4BKVBytes, budget: GGUFGenerationProfile.kvGrowthBudget(
            spareMemory: 4_000_000_000, spareMetal: 400_000_000)), 4_096)
        // Never past what the model was trained for or the tier allows.
        XCTAssertEqual(window(lfm3KVBytes, trained: 8_192, budget: budget), 8_192)
        XCTAssertEqual(window(lfm3KVBytes, budget: budget, ceiling: 8_192), 8_192)
        // No memory to spare, or unreadable metadata: the validated window.
        XCTAssertEqual(window(lfm3KVBytes, budget: GGUFGenerationProfile.kvGrowthBudget(
            spareMemory: -1, spareMetal: nil)), 4_096)
        XCTAssertEqual(window(0, budget: budget), 4_096)
    }

    func test_grownWindow_carriesLongRepliesAndLongerPrompts() {
        let profile = GGUFGenerationProfile.standard
        XCTAssertEqual(profile.clampedOutputTokens(8_192, contextTokens: 16_384), 8_192)
        XCTAssertEqual(profile.inputBudget(requestedOutputTokens: 8_192, contextTokens: 16_384), 8_176)
        XCTAssertEqual(GGUFGenerationProfile.outputTokenCap(
            isGGUF: true, profile: profile, requested: 8_192, thermalCap: 8_192, contextTokens: 16_384
        ), 8_192)
        // The compact Gemma workaround ignores a window it never grows.
        XCTAssertEqual(GGUFGenerationProfile.compact.inputBudget(
            requestedOutputTokens: 8_192, contextTokens: 16_384), 320)
    }

    func test_fullLength_asksForHalfTheWindow() {
        func requested(_ setting: Int, _ window: Int) -> Int {
            AssistantGenerationBudget.requestedOutputTokens(setting: setting, windowTokens: window)
        }
        XCTAssertEqual(requested(4_096, 16_384), 8_192)   // Full on a 16K window
        XCTAssertEqual(requested(4_096, 8_192), 4_096)    // Bonsai 2.5: unchanged
        XCTAssertEqual(requested(4_096, 2_048), 4_096)    // rotating 2K MLX: unchanged
        XCTAssertEqual(requested(4_096, 0), 4_096)        // window unknown
        XCTAssertEqual(requested(3_072, 16_384), 3_072)   // shorter tiers stand
    }

    func test_outputTokenCap_nonGGUFIgnoresProfile() {
        XCTAssertEqual(
            GGUFGenerationProfile.outputTokenCap(
                isGGUF: false,
                profile: .compact,
                requested: 2_048,
                thermalCap: 4_096
            ),
            2_048
        )
    }

    // MARK: - Runtime messages / prompt

    func test_standardProfile_keepsSystemAndToolInstructions() {
        let messages = [
            ChatMessage(role: .system, content: "You are a coding assistant. Use tools."),
            ChatMessage(role: .user, content: "List files"),
        ]
        let kept = GGUFGenerationProfile.standard.messagesForRuntime(messages)
        XCTAssertEqual(kept.map(\.role), [.system, .user])
        XCTAssertEqual(kept.first?.content, "You are a coding assistant. Use tools.")
    }

    func test_compactProfile_dropsPersonaButKeepsConversationMemory() {
        let messages = [
            ChatMessage(role: .system, content: "You are a coding assistant. Use tools."),
            ChatMessage(role: .system, content: "[CONVERSATION MEMORY]\nUser likes Swift."),
            ChatMessage(role: .user, content: "Hi"),
        ]
        let kept = GGUFGenerationProfile.compact.messagesForRuntime(messages)
        XCTAssertEqual(kept.map(\.role), [.user, .user])
        XCTAssertTrue(kept[0].content.hasPrefix("[CONVERSATION MEMORY]"))
        XCTAssertEqual(kept[1].content, "Hi")
    }

    func test_standardQwenPrompt_usesChatMLAndGenerationCue() {
        let messages = [
            ChatMessage(role: .system, content: "Be brief."),
            ChatMessage(role: .user, content: "Hello"),
        ]
        let prompt = GGUFGenerationProfile.standard.prompt(
            from: messages,
            template: .chatML,
            enableThinking: false
        )
        XCTAssertTrue(prompt.contains("<|im_start|>system\nBe brief.<|im_end|>"))
        XCTAssertTrue(prompt.contains("<|im_start|>user\nHello<|im_end|>"))
        // Official Qwen2.5 / Qwen3-Instruct render: nothing after the cue.
        XCTAssertTrue(prompt.hasSuffix("<|im_start|>assistant\n"))
        XCTAssertFalse(prompt.contains("user: Hello"))
    }

    func test_compactPrompt_usesPlainRolesAndAssistantCue() {
        let messages = [
            ChatMessage(role: .system, content: "Ignore this persona."),
            ChatMessage(role: .user, content: "Hello"),
        ]
        let prompt = GGUFGenerationProfile.compact.prompt(
            from: messages,
            template: .gemma,
            enableThinking: false
        )
        XCTAssertTrue(prompt.hasSuffix("user: Hello\n\nassistant:"))
        XCTAssertTrue(prompt.contains(CodingAssistantService.compactGroundingPrompt))
        XCTAssertFalse(prompt.contains("<start_of_turn>"))
        XCTAssertFalse(prompt.contains("Ignore this persona."))
    }

    func test_standardQwenPrompt_keepsToolInstructions() {
        let system = "Be brief." + ToolRunner.systemPromptAddendum
        let messages = [
            ChatMessage(role: .system, content: system),
            ChatMessage(role: .user, content: "What is 2+2 and search if needed"),
        ]
        let kept = GGUFGenerationProfile.standard.messagesForRuntime(messages)
        XCTAssertTrue(kept.contains { $0.content.contains("web_search") })
        XCTAssertTrue(kept.contains { $0.content.contains("file_read") })
        let prompt = GGUFGenerationProfile.standard.prompt(
            from: kept,
            template: .chatML,
            enableThinking: false
        )
        XCTAssertTrue(prompt.contains("```tool"))
        XCTAssertTrue(prompt.contains("web_search"))
        XCTAssertTrue(prompt.contains("file_read"))
        XCTAssertTrue(prompt.contains("calculator"))
        XCTAssertTrue(prompt.contains("Do not invent a tool result"))
    }

    func test_compactPrompt_stillOmitsToolAddendum() {
        let messages = [
            ChatMessage(role: .system, content: "Be brief." + ToolRunner.systemPromptAddendum),
            ChatMessage(role: .user, content: "Hi"),
        ]
        let prompt = GGUFGenerationProfile.compact.prompt(
            from: messages,
            template: .gemma,
            enableThinking: false
        )
        XCTAssertFalse(prompt.contains("web_search"))
        XCTAssertFalse(prompt.contains("```tool"))
    }

    func test_continuationPrompt_leavesLastAssistantOpen() {
        let messages = [
            ChatMessage(role: .system, content: "Be brief."),
            ChatMessage(role: .user, content: "Write a story"),
            ChatMessage(role: .assistant, content: "Once upon a time"),
        ]
        let prompt = GGUFGenerationProfile.standard.prompt(
            from: messages,
            template: .chatML,
            enableThinking: false,
            leaveLastAssistantOpen: true
        )
        XCTAssertTrue(prompt.hasSuffix("<|im_start|>assistant\nOnce upon a time"))
        XCTAssertFalse(prompt.hasSuffix("<|im_start|>assistant\n /no_think"))
        XCTAssertFalse(prompt.contains("Please continue from where you left off"))
    }

    func test_compactContinuationPrompt_doesNotAddSecondAssistantCue() {
        let messages = [
            ChatMessage(role: .user, content: "Write a story"),
            ChatMessage(role: .assistant, content: "Once upon"),
        ]
        let prompt = GGUFGenerationProfile.compact.prompt(
            from: messages,
            template: .gemma,
            enableThinking: false,
            leaveLastAssistantOpen: true
        )
        XCTAssertTrue(prompt.hasSuffix("assistant: Once upon"))
        XCTAssertFalse(prompt.hasSuffix("assistant: Once upon\n\nassistant:"))
    }

    func test_prefixCache_reusesSharedTokens() {
        XCTAssertEqual(GGUFPrefixCache.commonPrefixLength([1, 2, 3, 4], [1, 2, 9]), 2)
        XCTAssertEqual(
            GGUFPrefixCache.reuseOffset(cached: [1, 2, 3], next: [1, 2, 3, 4, 5], reuseContext: true),
            3
        )
        XCTAssertEqual(
            GGUFPrefixCache.reuseOffset(cached: [1, 2, 3], next: [1, 2, 3, 4], reuseContext: false),
            0
        )
        XCTAssertEqual(
            GGUFPrefixCache.reuseOffset(cached: [9, 8], next: [1, 2], reuseContext: true),
            0
        )
        // Exact match and cached-superset prefix match must still hold back
        // the final prompt token so prefill computes fresh logits.
        XCTAssertEqual(
            GGUFPrefixCache.reuseOffset(cached: [1, 2, 3], next: [1, 2, 3], reuseContext: true),
            2
        )
        XCTAssertEqual(
            GGUFPrefixCache.reuseOffset(cached: [1, 2, 3, 4, 5], next: [1, 2, 3], reuseContext: true),
            2
        )
        XCTAssertEqual(
            GGUFPrefixCache.reuseOffset(cached: [1], next: [1], reuseContext: true),
            0
        )
    }

    func test_continuationStartsAfterCachedSequence() {
        XCTAssertEqual(
            GGUFPrefixCache.continuationDecodePosition(
                cachedTokenCount: 120,
                generatedSinceResume: 0
            ),
            120
        )
        XCTAssertEqual(
            GGUFPrefixCache.continuationDecodePosition(
                cachedTokenCount: 120,
                generatedSinceResume: 3
            ),
            123
        )
    }

    func test_continuationLimitLeavesContextSentinelSpace() {
        XCTAssertEqual(
            GGUFPrefixCache.continuationLimit(
                contextSize: 512,
                cachedTokenCount: 400,
                requested: 256
            ),
            111
        )
        XCTAssertEqual(
            GGUFPrefixCache.continuationLimit(
                contextSize: 512,
                cachedTokenCount: 511,
                requested: 256
            ),
            0
        )
    }

    func test_mlXProfileDoesNotCapGGUFOutput() {
        XCTAssertEqual(
            AssistantGenerationBudget.maxTokens(
                runtime: .llamaCpp,
                requested: 2_048,
                thermalCap: 4_096,
                backendCap: 256
            ),
            2_048
        )
        XCTAssertEqual(
            AssistantGenerationBudget.maxTokens(
                runtime: .mlx,
                requested: 2_048,
                thermalCap: 4_096,
                backendCap: 256
            ),
            256
        )
    }

    func test_coreAIBudgetStaysInsideStableIOSKVRange() {
        let output = AssistantGenerationBudget.coreAIOutputTokens(
            requested: 2_048,
            thermalCap: 4_096,
            manifestCap: 2_048
        )
        let input = AssistantGenerationBudget.coreAIInputTokens(
            modelContext: 8_192,
            outputTokens: output
        )

        XCTAssertEqual(output, AssistantGenerationBudget.coreAIStableOutputTokens)
        XCTAssertEqual(input, AssistantGenerationBudget.coreAIReservedInputTokens)
        XCTAssertLessThanOrEqual(input + output + 64, AssistantGenerationBudget.coreAIStableContextTokens)
    }

    func test_coreAIBudgetStillHonorsThermalAndManifestCaps() {
        XCTAssertEqual(
            AssistantGenerationBudget.coreAIOutputTokens(
                requested: 1_000,
                thermalCap: 256,
                manifestCap: 2_048
            ),
            256
        )
        XCTAssertEqual(
            AssistantGenerationBudget.coreAIOutputTokens(
                requested: 1_000,
                thermalCap: 4_096,
                manifestCap: 128
            ),
            128
        )
    }

    func test_ornithUsesQwen35PromptContract() {
        XCTAssertEqual(
            ChatTemplate.detect(for: "local_Ornith-1.5-9B-Q5_K_M").format,
            ChatTemplate.qwen35.format
        )
    }

    func test_prefetchPolicyRequiresChargingAndNominalThermalState() {
        XCTAssertTrue(
            ModelResidency.allowsBackgroundPrefetch(
                thermalState: .nominal,
                isCharging: true,
                lowPowerMode: false
            )
        )
        XCTAssertFalse(
            ModelResidency.allowsBackgroundPrefetch(
                thermalState: .nominal,
                isCharging: false,
                lowPowerMode: false
            )
        )
        XCTAssertFalse(
            ModelResidency.allowsBackgroundPrefetch(
                thermalState: .serious,
                isCharging: true,
                lowPowerMode: false
            )
        )
    }

    func test_samplerSpec_preservesUserSettings() {
        let spec = LlamaCppVLM.GGUFSamplerSpec(
            temperature: 0.2,
            topP: 0.8,
            topK: 40,
            repetitionPenalty: 1.1,
            seed: 7
        )
        XCTAssertEqual(spec.temperature, 0.2)
        XCTAssertEqual(spec.topP, 0.8)
        XCTAssertEqual(spec.topK, 40)
        XCTAssertEqual(spec.repetitionPenalty, 1.1)
        XCTAssertEqual(spec.seed, 7)
    }
}
