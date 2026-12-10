import XCTest
@testable import IOSLocalLLM

final class MiniCPM5SupportTests: XCTestCase {

    // MARK: - Family detection & isolation from MiniCPM-V 4.7

    func test_miniCPM5FamilyDetectionAndV47Isolation() {
        XCTAssertTrue(MiniCPM5Catalog.isFamily("openbmb/MiniCPM5-15B-A2.5B-GGUF"))
        XCTAssertTrue(MiniCPM5Catalog.isFamily("bartowski/MiniCPM5-15B-A2.5B-GGUF"))
        XCTAssertTrue(MiniCPM5Catalog.isFamily("minicpm5_moe"))
        XCTAssertTrue(MiniCPM5Catalog.isFamily("local_MiniCPM-5-15B-A2.5B-IQ4_XS"))

        // Must NEVER collide with MiniCPM-V 4.7 (1B / 35B) or older MiniCPM families.
        XCTAssertFalse(MiniCPM5Catalog.isFamily(MiniCPMV47Catalog.oneB.repoID))
        XCTAssertFalse(MiniCPM5Catalog.isFamily(MiniCPMV47Catalog.thirtyFiveB.repoID))
        XCTAssertFalse(MiniCPM5Catalog.isFamily("openbmb/MiniCPM3-4B"))
        XCTAssertFalse(MiniCPM5Catalog.isFamily("openbmb/MiniCPM4-8B"))

        // MiniCPM-V 4.7 helpers must NEVER claim MiniCPM5.
        XCTAssertFalse(MiniCPMV47Catalog.is35B(MiniCPM5Catalog.repoID))
        XCTAssertFalse(MiniCPMV47Catalog.usesInstructVisionPrompt(for: MiniCPM5Catalog.repoID))
    }

    // MARK: - Catalog metadata & allowlist

    func test_miniCPM5CatalogPresetMetadataAndAllowlist() {
        XCTAssertEqual(MiniCPM5Catalog.q4KMFileAllowlist, [MiniCPM5Catalog.q4KMFilename, "README.md"])
        XCTAssertEqual(MiniCPM5Catalog.minimumPhysicalMemory, 7_500_000_000)

        XCTAssertTrue(HFModelDownloadManager.matchesAllowlist(MiniCPM5Catalog.q4KMFilename, rules: MiniCPM5Catalog.q4KMFileAllowlist))
        XCTAssertTrue(HFModelDownloadManager.matchesAllowlist("README.md", rules: MiniCPM5Catalog.q4KMFileAllowlist))
        XCTAssertFalse(HFModelDownloadManager.matchesAllowlist("MiniCPM5-15B-A2.5B-BF16.gguf", rules: MiniCPM5Catalog.q4KMFileAllowlist))
        XCTAssertFalse(HFModelDownloadManager.matchesAllowlist("MiniCPM5-15B-A2.5B-Q8_0.gguf", rules: MiniCPM5Catalog.q4KMFileAllowlist))

        #if QWEN4_RUNTIME
        XCTAssertTrue(MiniCPM5Catalog.isEnabled)
        XCTAssertNil(MiniCPM5Catalog.unavailableReason(for: MiniCPM5Catalog.repoID))
        XCTAssertEqual(MiniCPM5Catalog.presets.count, 1)
        XCTAssertEqual(MiniCPM5Catalog.presets.first?.runtime, .llamaCpp)
        XCTAssertEqual(MiniCPM5Catalog.presets.first?.supportsTools, true)
        XCTAssertEqual(MiniCPM5Catalog.presets.first?.supportsThinking, true)
        XCTAssertTrue(AssistantModelCatalog.presets.contains { $0.repoID == MiniCPM5Catalog.repoID })
        #endif
    }

    // MARK: - Chat template

    func test_miniCPM5ChatTemplateDetectionAndFormatting() {
        let template = ChatTemplate.detect(for: MiniCPM5Catalog.repoID)
        XCTAssertEqual(template.format, "minicpm5")
        XCTAssertTrue(template.supportsThinking)
        XCTAssertEqual(template.thinkTag, "<think>\n")
        XCTAssertEqual(template.noThinkTag, "<think>\n\n</think>\n\n")

        let messages = [
            ChatMessage(role: .system, content: "Be concise."),
            ChatMessage(role: .user, content: "Hi"),
            ChatMessage(role: .assistant, content: "<think>old thought</think>Hello!"),
            ChatMessage(role: .user, content: "2+2?"),
        ]

        // Thinking OFF emits `<think>\n\n</think>\n\n` and strips earlier reasoning.
        let offPrompt = template.format(messages: messages, enableThinking: false)
        XCTAssertTrue(offPrompt.hasSuffix("<|im_start|>assistant\n<think>\n\n</think>\n\n"))
        XCTAssertFalse(offPrompt.contains("old thought"))
        XCTAssertTrue(offPrompt.contains("<|im_start|>assistant\n<think>\n\n</think>\n\nHello!<|im_end|>\n"))

        // Thinking ON opens `<think>\n` so implicit live reasoning activates cleanly.
        let onPrompt = template.format(messages: messages, enableThinking: true)
        XCTAssertTrue(onPrompt.hasSuffix("<|im_start|>assistant\n<think>\n"))
        XCTAssertTrue(onPrompt.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("<think>"))

        // Tool turns match official `<|im_start|>user\n<tool_response>...</tool_response><|im_end|>\n`.
        let toolMessages = [
            ChatMessage(role: .user, content: "Check weather"),
            ChatMessage(role: .tool, content: #"{"temp":21}"#),
        ]
        let toolPrompt = template.format(messages: toolMessages, enableThinking: false)
        XCTAssertTrue(toolPrompt.contains("<|im_start|>user\n<tool_response>\n{\"temp\":21}\n</tool_response><|im_end|>\n"))
    }

    // MARK: - Hybrid MoE load policy, KV budget & publisher defaults

    @MainActor
    func test_miniCPM5LoadPolicyProfileAndSamplerDefaults() {
        // 8 GB iPhone (metalBudget ~4 GB, 9.12 GB Q4_K_M) -> hybrid Metal + CPU MoE.
        let iphone8GB = GGUFLoadPolicy.resolve(
            fileBytes: MiniCPM5Catalog.q4KMBytes,
            pagingEnabled: false,
            metalBudget: 4_000_000_000,
            isMiniCPM5MoE: true,
            physicalRAM: 8_000_000_000
        )
        XCTAssertEqual(iphone8GB.gpuLayers, 999)
        XCTAssertTrue(iphone8GB.moeExpertsOnCPU)
        XCTAssertTrue(iphone8GB.storageBacked)
        XCTAssertEqual(iphone8GB.minimumAvailableBytes, MiniCPM5Catalog.hybridLoadHeadroom)

        // 16 GB+ Mac (metalBudget 14 GB, 9.12 GB Q4_K_M) -> full Metal.
        let mac16GB = GGUFLoadPolicy.resolve(
            fileBytes: MiniCPM5Catalog.q4KMBytes,
            pagingEnabled: false,
            metalBudget: 14_000_000_000,
            isMiniCPM5MoE: true,
            physicalRAM: 16_000_000_000
        )
        XCTAssertEqual(mac16GB.gpuLayers, 999)
        XCTAssertFalse(mac16GB.moeExpertsOnCPU)

        // 6 GB iPhone without paging -> does not activate hybrid MoE.
        let iphone6GB = GGUFLoadPolicy.resolve(
            fileBytes: MiniCPM5Catalog.q4KMBytes,
            pagingEnabled: false,
            metalBudget: 3_000_000_000,
            isMiniCPM5MoE: true,
            physicalRAM: 6_000_000_000
        )
        XCTAssertEqual(iphone6GB.gpuLayers, 0)
        XCTAssertFalse(iphone6GB.moeExpertsOnCPU)

        // Profile & KV math: 28 layers × 2 KV heads × 128 head_dim × 2 (K+V) × 2 bytes = 28,672 B/tok.
        XCTAssertEqual(
            GGUFGenerationProfile.resolve(repoID: MiniCPM5Catalog.repoID, displayName: "MiniCPM5 15B A2.5B (Q4_K_M)"),
            .minicpm5
        )
        XCTAssertEqual(GGUFGenerationProfile.minicpm5.contextTokens, 8_192)
        let kvHeads = Array(repeating: 2, count: 28)
        XCTAssertEqual(
            GGUFGenerationProfile.kvBytesPerToken(kvHeadsPerLayer: kvHeads, keyLength: 128, valueLength: 128),
            28_672
        )

        // Official publisher sampling defaults.
        let defaults = AssistantModelGenerationSettings.publisherDefaults(
            for: MiniCPM5Catalog.repoID,
            from: .shared,
            supportsThinking: true
        )
        XCTAssertEqual(defaults?.temperature, 1.0)
        XCTAssertEqual(defaults?.topP, 0.95)
        XCTAssertEqual(defaults?.minP, 0.0)
        XCTAssertEqual(defaults?.maxTokens, 4_096)
        XCTAssertEqual(defaults?.thinkingEnabled, true)
    }
}
