import XCTest
@testable import IOSLocalLLM

final class AssistantVisionPolicyTests: XCTestCase {

    // MARK: - Shared MLX vision runtime admission

    func testSupportedAssistantDoesNotRequireALensSelection() {
        XCTAssertTrue(AssistantVisionPolicy.shouldLoadSharedRuntime(
            isSupportedMultimodal: true, requiredVisionBytes: 5_100_000_000, availableBytes: 6_080_000_000))
    }

    func testVisionCannotExceedTheProcessBudget() {
        XCTAssertFalse(AssistantVisionPolicy.shouldLoadSharedRuntime(
            isSupportedMultimodal: true, requiredVisionBytes: 8_700_000_000, availableBytes: 6_080_000_000))
    }

    func testTextOnlyOrUnsupportedRuntimeCannotClaimImages() {
        XCTAssertFalse(AssistantVisionPolicy.shouldLoadSharedRuntime(
            isSupportedMultimodal: false, requiredVisionBytes: 1, availableBytes: 6_080_000_000))
    }

    func testUnknownVisionFootprintIsNotAdmitted() {
        XCTAssertFalse(AssistantVisionPolicy.shouldLoadSharedRuntime(
            isSupportedMultimodal: true, requiredVisionBytes: 0, availableBytes: 6_080_000_000))
    }

    func testFullReservedEnvelopeCanFitExactly() {
        XCTAssertTrue(AssistantVisionPolicy.shouldLoadSharedRuntime(
            isSupportedMultimodal: true, requiredVisionBytes: 5_100_000_000, availableBytes: 5_100_000_000))
    }

    // MARK: - On-demand GGUF projector admission

    func testGGUFProjectorOnDemandAdmissionChecksHeadroomAndContext() {
        let projectorBytes: Int64 = 500_000_000
        let exactRequired = AssistantVisionPolicy.requiredGGUFProjectorBytes(projectorBytes: projectorBytes)
        XCTAssertEqual(exactRequired, 800_000_000 + MemoryAdvisor.loadHeadroomReserve)

        XCTAssertTrue(AssistantVisionPolicy.canLoadGGUFProjectorOnDemand(
            projectorBytes: projectorBytes,
            availableBytes: exactRequired,
            contextSize: 4_096
        ))
        XCTAssertFalse(AssistantVisionPolicy.canLoadGGUFProjectorOnDemand(
            projectorBytes: projectorBytes,
            availableBytes: exactRequired - 1,
            contextSize: 4_096
        ))
        XCTAssertFalse(AssistantVisionPolicy.canLoadGGUFProjectorOnDemand(
            projectorBytes: projectorBytes,
            availableBytes: exactRequired * 2,
            contextSize: 512
        ), "Compact 512-token recurrent contexts cannot safely hold image embeddings plus reply")
        XCTAssertFalse(AssistantVisionPolicy.canLoadGGUFProjectorOnDemand(
            projectorBytes: 0,
            availableBytes: exactRequired * 2,
            contextSize: 4_096
        ))
    }

    // MARK: - Chat grounding routing (capability-first, SmolVLM last-resort)

    private func makeSmolVLM() -> AssistantVisionPolicy.VisionCandidate {
        .init(
            id: BundledVLMInstaller.bundledRepoID,
            repoID: BundledVLMInstaller.bundledRepoID,
            displayName: "SmolVLM 2 500M (Q8 GGUF)",
            runtime: .llamaCpp,
            requiredVisionBytes: 1_670_000_000,
            capabilityRankBytes: 850_000_000,
            isInstalled: true,
            isBundledSmolVLM: true,
            isDefaultFastVLM: false
        )
    }

    private func makeFastVLM() -> AssistantVisionPolicy.VisionCandidate {
        .init(
            id: FastVLMService.modelID,
            repoID: FastVLMConfig.defaultRepoID,
            displayName: "FastVLM",
            runtime: .mlx,
            requiredVisionBytes: 1_400_000_000,
            capabilityRankBytes: 1_400_000_000,
            isInstalled: true,
            isBundledSmolVLM: false,
            isDefaultFastVLM: true
        )
    }

    private func makeQwen3VL4B() -> AssistantVisionPolicy.VisionCandidate {
        .init(
            id: "mlx-community/Qwen3-VL-4B-Instruct-4bit",
            repoID: "mlx-community/Qwen3-VL-4B-Instruct-4bit",
            displayName: "Qwen 3 VL 4B",
            runtime: .mlx,
            requiredVisionBytes: 5_100_000_000,
            capabilityRankBytes: 4_600_000_000
        )
    }

    private func makeQwen3VL2B() -> AssistantVisionPolicy.VisionCandidate {
        .init(
            id: "mlx-community/Qwen3-VL-2B-Instruct-4bit",
            repoID: "mlx-community/Qwen3-VL-2B-Instruct-4bit",
            displayName: "Qwen 3 VL 2B",
            runtime: .mlx,
            requiredVisionBytes: 3_200_000_000,
            capabilityRankBytes: 2_700_000_000
        )
    }

    private func makeMiniCPM1B() -> AssistantVisionPolicy.VisionCandidate {
        .init(
            id: MiniCPMV47Catalog.oneB.repoID,
            repoID: MiniCPMV47Catalog.oneB.repoID,
            displayName: "MiniCPM-V 4.7 1B",
            runtime: .llamaCpp,
            requiredVisionBytes: 3_280_000_000,
            capabilityRankBytes: 3_200_000_000
        )
    }

    private func makeMiniCPM35B() -> AssistantVisionPolicy.VisionCandidate {
        .init(
            id: MiniCPMV47Catalog.thirtyFiveBRepoID,
            repoID: MiniCPMV47Catalog.thirtyFiveBRepoID,
            displayName: "MiniCPM-V 4.7 35B",
            runtime: .llamaCpp,
            requiredVisionBytes: 4_800_000_000,
            capabilityRankBytes: 16_600_000_000
        )
    }

    private func makeBonsai27B() -> AssistantVisionPolicy.VisionCandidate {
        .init(
            id: "bonsai-27b-1bit",
            repoID: "prism-ml/Bonsai-27B-mlx-1bit",
            displayName: "Bonsai 27B",
            runtime: .mlx,
            requiredVisionBytes: 8_700_000_000,
            capabilityRankBytes: 5_500_000_000
        )
    }

    func testActiveVisionModelTakesPriorityOverSmolVLMAndLensSelection() {
        let minicpm35 = makeMiniCPM35B()
        let qwen2 = makeQwen3VL2B()
        let smol = makeSmolVLM()

        let plan = AssistantVisionPolicy.groundingPlan(
            activeModel: minicpm35,
            configuredLensSelectionID: qwen2.repoID,
            hasExplicitLensSelection: true,
            installedVisionModels: [smol, qwen2, minicpm35],
            deviceVisionCeilingBytes: 6_500_000_000,
            allowFastVLMFallback: false
        )

        XCTAssertEqual(plan.map(\.candidate.repoID), [minicpm35.repoID, qwen2.repoID, smol.repoID])
        XCTAssertEqual(plan.map(\.reason), [.activeVisionModel, .explicitLensSelection, .smolVLMFallback])
    }

    func testOversizedActiveVisionModelSkipsToStrongestFittingVLMBeforeSmolVLM() {
        let bonsai27 = makeBonsai27B()
        let qwen4 = makeQwen3VL4B()
        let minicpm1 = makeMiniCPM1B()
        let smol = makeSmolVLM()

        // 12 GB iPhone process ceiling (~6.2 GB): Bonsai 27B vision (8.7 GB)
        // cannot fit, so it must be skipped in favor of Qwen3-VL 4B and
        // MiniCPM-V 1B before falling back to SmolVLM2.
        let plan = AssistantVisionPolicy.groundingPlan(
            activeModel: bonsai27,
            configuredLensSelectionID: smol.repoID,
            hasExplicitLensSelection: false,
            installedVisionModels: [smol, minicpm1, qwen4, bonsai27],
            deviceVisionCeilingBytes: 6_200_000_000,
            allowFastVLMFallback: false
        )

        XCTAssertEqual(plan.map(\.candidate.repoID), [qwen4.repoID, minicpm1.repoID, smol.repoID])
        XCTAssertEqual(plan.map(\.reason), [.bestInstalledVision, .bestInstalledVision, .smolVLMFallback])
    }

    func testTextOnlyAssistantIgnoresAutoDefaultSmolVLMWhenStrongerVLMIsInstalled() {
        let qwen4 = makeQwen3VL4B()
        let qwen2 = makeQwen3VL2B()
        let smol = makeSmolVLM()

        let plan = AssistantVisionPolicy.groundingPlan(
            activeModel: nil,
            configuredLensSelectionID: smol.repoID,
            hasExplicitLensSelection: false,
            installedVisionModels: [smol, qwen2, qwen4],
            deviceVisionCeilingBytes: 6_200_000_000,
            allowFastVLMFallback: false
        )

        XCTAssertEqual(plan.map(\.candidate.repoID), [qwen4.repoID, qwen2.repoID, smol.repoID])
        XCTAssertEqual(plan.map(\.reason), [.bestInstalledVision, .bestInstalledVision, .smolVLMFallback])
    }

    func testExplicitUserSmolVLMSelectionIsHonoredForTextOnlyAssistant() {
        let qwen4 = makeQwen3VL4B()
        let smol = makeSmolVLM()

        let plan = AssistantVisionPolicy.groundingPlan(
            activeModel: nil,
            configuredLensSelectionID: smol.repoID,
            hasExplicitLensSelection: true,
            installedVisionModels: [smol, qwen4],
            deviceVisionCeilingBytes: 6_200_000_000,
            allowFastVLMFallback: false
        )

        XCTAssertEqual(plan.map(\.candidate.repoID), [smol.repoID, qwen4.repoID])
        XCTAssertEqual(plan.map(\.reason), [.explicitLensSelection, .bestInstalledVision])
    }

    func testSmolVLMRemainsFallbackWhenNoStrongerModelIsInstalled() {
        let smol = makeSmolVLM()
        let fast = makeFastVLM()

        let plan = AssistantVisionPolicy.groundingPlan(
            activeModel: nil,
            configuredLensSelectionID: smol.repoID,
            hasExplicitLensSelection: false,
            installedVisionModels: [smol, fast],
            deviceVisionCeilingBytes: 4_000_000_000,
            allowFastVLMFallback: true
        )

        XCTAssertEqual(plan.map(\.candidate.repoID), [smol.repoID, fast.repoID])
        XCTAssertEqual(plan.map(\.reason), [.smolVLMFallback, .fastVLMFallback])
    }

    func testPublicBuildExcludesFastVLMFallback() {
        let smol = makeSmolVLM()
        let fast = makeFastVLM()

        let plan = AssistantVisionPolicy.groundingPlan(
            activeModel: nil,
            configuredLensSelectionID: fast.id,
            hasExplicitLensSelection: true,
            installedVisionModels: [smol, fast],
            deviceVisionCeilingBytes: 4_000_000_000,
            allowFastVLMFallback: false
        )

        XCTAssertEqual(plan.map(\.candidate.repoID), [smol.repoID])
    }

    // MARK: - Lens fallback & uninstalled auto-default resolution

    func testSafeLensFallbackPrefersStrongestFittingVLMOverSmolVLM() {
        let bonsai27 = makeBonsai27B()
        let qwen4 = makeQwen3VL4B()
        let qwen2 = makeQwen3VL2B()
        let smol = makeSmolVLM()

        // 5.5 GB available: Qwen3-VL 4B fits (5.1 GB), so Lens should choose it
        // instead of dropping straight to SmolVLM2.
        let picked = AssistantVisionPolicy.safeLensFallback(
            excludingRepoID: bonsai27.repoID,
            availableBytes: 5_500_000_000,
            installedVisionModels: [bonsai27, smol, qwen2, qwen4],
            allowFastVLMFallback: true
        )
        XCTAssertEqual(picked?.repoID, qwen4.repoID)

        // Tighter memory (2.0 GB): Qwen3-VL 4B/2B don't fit, so SmolVLM2 wins.
        let tightPicked = AssistantVisionPolicy.safeLensFallback(
            excludingRepoID: bonsai27.repoID,
            availableBytes: 2_000_000_000,
            installedVisionModels: [bonsai27, smol, qwen2, qwen4],
            allowFastVLMFallback: true
        )
        XCTAssertEqual(tightPicked?.repoID, smol.repoID)
    }

    func testResolvedLensSelectionUpgradesUninstalledAutoDefaultToInstalledVLM() {
        let minicpm1 = makeMiniCPM1B()
        let qwen4 = makeQwen3VL4B()

        // Auto-default points to SmolVLM2 which is NOT installed, while the
        // user downloaded Qwen3-VL 4B and MiniCPM-V 1B.
        let resolved = AssistantVisionPolicy.resolvedLensSelection(
            storedSelectionID: BundledVLMInstaller.bundledRepoID,
            hasExplicitSelection: false,
            installedVisionModels: [minicpm1, qwen4],
            availableBytes: 6_000_000_000,
            allowFastVLMFallback: false
        )
        XCTAssertEqual(resolved?.repoID, qwen4.repoID)

        // An explicit user choice is never silently overridden.
        let explicit = AssistantVisionPolicy.resolvedLensSelection(
            storedSelectionID: BundledVLMInstaller.bundledRepoID,
            hasExplicitSelection: true,
            installedVisionModels: [minicpm1, qwen4],
            availableBytes: 6_000_000_000,
            allowFastVLMFallback: false
        )
        XCTAssertNil(explicit)
    }

    func testDownloadOfferIsSuppressedWhenActiveVisionModelAlreadyFits() {
        XCTAssertFalse(AssistantVisionPolicy.shouldOfferVisualModelDownload(
            activeModelSupportsVision: true,
            activeModelVisionFitsDevice: true,
            hasAnyInstalledFittingVisionModel: false
        ))
        XCTAssertTrue(AssistantVisionPolicy.shouldOfferVisualModelDownload(
            activeModelSupportsVision: true,
            activeModelVisionFitsDevice: false,
            hasAnyInstalledFittingVisionModel: false
        ))
        XCTAssertFalse(AssistantVisionPolicy.shouldOfferVisualModelDownload(
            activeModelSupportsVision: false,
            activeModelVisionFitsDevice: false,
            hasAnyInstalledFittingVisionModel: true
        ))
    }

    // MARK: - GGUF multimodal prompt preparation

    func testPrepareMultimodalMessagesAlignsMarkersAndStripsInjectedMarkers() {
        let img1 = Data([0x01, 0x02])
        let img2 = Data([0x03, 0x04])
        let img3 = Data([0x05, 0x06])
        let messages: [ChatMessage] = [
            ChatMessage(role: .system, content: "You are concise."),
            ChatMessage(
                role: .user,
                content: "Compare these <__media__> photos.",
                imageThumbnails: [
                    .init(data: img1, caption: nil),
                    .init(data: img2, caption: nil),
                ]
            ),
            ChatMessage(role: .assistant, content: "Both show laptops."),
            ChatMessage(
                role: .user,
                content: "And this one?",
                imageThumbnails: [.init(data: img3, caption: nil)]
            ),
        ]

        let prepared = LlamaCppVLM.prepareMultimodalMessages(messages, marker: "<__media__>")
        XCTAssertEqual(prepared.imageDatas, [img1, img2, img3])

        let prompt = LlamaCppVLM.formatMultimodalPrompt(
            messages: prepared.messages,
            profile: .standard,
            template: .qwen3,
            enableThinking: false
        )
        // Exact 1-to-1 match: 3 bitmaps == 3 markers, injected literal marker stripped.
        let markerCount = prompt.components(separatedBy: "<__media__>").count - 1
        XCTAssertEqual(markerCount, 3)
        XCTAssertTrue(prompt.contains("You are concise."))
        XCTAssertTrue(prompt.contains("<__media__>\n<__media__>\nCompare these  photos."))
        XCTAssertTrue(prompt.contains("<__media__>\nAnd this one?"))
        XCTAssertTrue(prompt.hasSuffix("<|im_start|>assistant\n<think>\n\n</think>\n\n"))
    }

    // MARK: - Installed registry vision capability detection

    @MainActor
    func testInstalledRegistryMarksGGUFVLMPairWithVisionCapability() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let magic = Data([0x47, 0x47, 0x55, 0x46, 0x03, 0x00])
        try magic.write(to: dir.appendingPathComponent("MyVLM-Q4_K_M.gguf"))
        try magic.write(to: dir.appendingPathComponent("mmproj-MyVLM-f16.gguf"))

        let record = try XCTUnwrap(InstalledModelRegistry.validateDirectory(dir, repoID: "local/local_MyVLM"))
        XCTAssertEqual(record.engine, .llamaCpp)
        XCTAssertEqual(record.validationState, .valid)
        XCTAssertTrue(record.capabilities.contains(.vision))
    }

    // MARK: - Multimodal context-fit decisions

    func testMultimodalFitDecisionFitsWhenRoomIsAmple() {
        let decision = LlamaCppVLM.multimodalFitDecision(
            roles: [.system, .user],
            promptTokens: 512,
            configuredContextSize: 4_096,
            maxTokens: 1_024
        )
        XCTAssertEqual(decision, .fits)
    }

    func testMultimodalFitDecisionDropsOldestNonSystemTurnFirst() {
        let decision = LlamaCppVLM.multimodalFitDecision(
            roles: [.system, .user, .assistant, .user],
            promptTokens: 3_900,
            configuredContextSize: 4_096,
            maxTokens: 1_024
        )
        XCTAssertEqual(decision, .dropOldestMessage(1))

        // Without a leading system prompt the first user turn is droppable.
        let noSystem = LlamaCppVLM.multimodalFitDecision(
            roles: [.user, .assistant, .user],
            promptTokens: 3_900,
            configuredContextSize: 4_096,
            maxTokens: 1_024
        )
        XCTAssertEqual(noSystem, .dropOldestMessage(0))
    }

    func testMultimodalFitDecisionKeepsNewestTurnWhenOnlyReserveOverflowsPromptIsShort() {
        // Prompt itself fits comfortably; only reply reserve pushes it over the
        // window, and the newest turn is the only droppable turn left.
        let decision = LlamaCppVLM.multimodalFitDecision(
            roles: [.system, .user],
            promptTokens: 3_800,
            configuredContextSize: 4_096,
            maxTokens: 1_024
        )
        XCTAssertEqual(decision, .fits)
    }

    func testMultimodalFitDecisionFailsWhenNewestTurnAloneFillsWindow() {
        let decision = LlamaCppVLM.multimodalFitDecision(
            roles: [.system, .user],
            promptTokens: 4_096,
            configuredContextSize: 4_096,
            maxTokens: 1_024
        )
        XCTAssertEqual(decision, .tooLong)

        let singleTurn = LlamaCppVLM.multimodalFitDecision(
            roles: [.user],
            promptTokens: 4_200,
            configuredContextSize: 4_096,
            maxTokens: 1_024
        )
        XCTAssertEqual(singleTurn, .tooLong)
    }

    // MARK: - Multimodal message preparation edge cases

    func testPrepareMultimodalMessagesStripsMarkersFromAssistantAndPlainUserTurns() {
        let img = Data([0x0A, 0x0B])
        let messages: [ChatMessage] = [
            ChatMessage(role: .system, content: "System"),
            ChatMessage(role: .user, content: "Literal <__media__> text, no image"),
            ChatMessage(role: .assistant, content: "I kept <__media__> in my reply"),
            ChatMessage(
                role: .user,
                content: "Look",
                imageThumbnails: [
                    .init(data: Data(), caption: nil),   // invalid empty payload, ignored
                    .init(data: img, caption: nil),
                ]
            ),
        ]

        let prepared = LlamaCppVLM.prepareMultimodalMessages(messages, marker: "<__media__>")
        XCTAssertEqual(prepared.imageDatas, [img])
        XCTAssertEqual(prepared.messages.count, messages.count)
        XCTAssertEqual(prepared.messages[1].contentForModel, "Literal  text, no image")
        XCTAssertEqual(prepared.messages[2].contentForModel, "I kept  in my reply")
        XCTAssertEqual(prepared.messages[3].contentForModel, "<__media__>\nLook")
    }

    func testPrepareMultimodalMessagesKeepsImageOnlyTurn() {
        let img = Data([0x0C])
        let messages: [ChatMessage] = [
            ChatMessage(
                role: .user,
                content: "   ",
                imageThumbnails: [.init(data: img, caption: nil)]
            ),
        ]
        let prepared = LlamaCppVLM.prepareMultimodalMessages(messages, marker: "<__media__>")
        XCTAssertEqual(prepared.imageDatas, [img])
        XCTAssertEqual(prepared.messages.first?.contentForModel, "<__media__>")
    }

    // MARK: - Capability tier ranking

    func testParameterBillionsParsesCommonSizeMarkers() {
        XCTAssertEqual(AssistantVisionPolicy.parameterBillions(displayName: "Qwen 3 VL 4B", repoID: "mlx-community/Qwen3-VL-4B-Instruct-4bit"), 4)
        XCTAssertEqual(AssistantVisionPolicy.parameterBillions(displayName: "MiniCPM-V 4.7 1B", repoID: "openbmb/MiniCPM-V-4_7"), 1)
        XCTAssertEqual(AssistantVisionPolicy.parameterBillions(displayName: "SmolVLM 2 500M (Q8 GGUF)", repoID: "ggml-org/SmolVLM2-500M"), 0.5)
        XCTAssertEqual(AssistantVisionPolicy.parameterBillions(displayName: "Qwen 3.5 9B", repoID: "mlx-community/Qwen3.5-9B"), 9)
        XCTAssertNil(AssistantVisionPolicy.parameterBillions(displayName: "Mystery Vision", repoID: "local/mystery"))
    }

    func testCapabilityTierIgnoresQuantizationBytesWithinSameFamilySize() {
        let fourBit = AssistantVisionPolicy.inferredCapabilityTier(
            displayName: "Qwen 3 VL 4B", repoID: "mlx-community/Qwen3-VL-4B-Instruct-4bit", rankBytes: 4_600_000_000
        )
        let eightBit = AssistantVisionPolicy.inferredCapabilityTier(
            displayName: "Qwen 3 VL 4B", repoID: "mlx-community/Qwen3-VL-4B-Instruct-8bit", rankBytes: 9_800_000_000
        )
        XCTAssertEqual(fourBit, eightBit)

        let twoBit = AssistantVisionPolicy.inferredCapabilityTier(
            displayName: "Bonsai 27B", repoID: "prism-ml/Bonsai-27B-mlx-1bit", rankBytes: 5_500_000_000
        )
        let nineB = AssistantVisionPolicy.inferredCapabilityTier(
            displayName: "Qwen 3.5 9B", repoID: "mlx-community/Qwen3.5-9B", rankBytes: 9_000_000_000
        )
        XCTAssertGreaterThan(twoBit, nineB, "Capacity tier uses parameters, not quantized byte size")
    }

    func testGroundingPlanOrdersByCapabilityTierNotRawBytes() {
        // Gemma 3 4B (4.0 params, +25 family) ranks above Qwen3-VL 2B
        // (2.0 params, +30 family) even when the 2B quantization is larger on disk.
        let gemma4B = AssistantVisionPolicy.VisionCandidate(
            id: "mlx-community/gemma-3-4b-it-8bit",
            repoID: "mlx-community/gemma-3-4b-it-8bit",
            displayName: "Gemma 3 4B IT (8-bit)",
            runtime: .mlx,
            requiredVisionBytes: 5_900_000_000,
            capabilityRankBytes: 5_900_000_000
        )
        let qwen2B = AssistantVisionPolicy.VisionCandidate(
            id: "mlx-community/Qwen3-VL-2B-Instruct-8bit",
            repoID: "mlx-community/Qwen3-VL-2B-Instruct-8bit",
            displayName: "Qwen 3 VL 2B (8-bit)",
            runtime: .mlx,
            requiredVisionBytes: 6_000_000_000,
            capabilityRankBytes: 6_000_000_000
        )
        let smol = makeSmolVLM()
        let plan = AssistantVisionPolicy.groundingPlan(
            activeModel: nil,
            configuredLensSelectionID: smol.repoID,
            hasExplicitLensSelection: false,
            installedVisionModels: [smol, qwen2B, gemma4B],
            deviceVisionCeilingBytes: 6_200_000_000,
            allowFastVLMFallback: false
        )
        XCTAssertEqual(plan.map(\.candidate.repoID), [gemma4B.repoID, qwen2B.repoID, smol.repoID])
    }

    func testCapabilityTierFallsBackMonotonicallyToBytesWhenNameIsOpaque() {
        let small = AssistantVisionPolicy.inferredCapabilityTier(displayName: "CustomVLM", repoID: "local/a", rankBytes: 2_000_000_000)
        let large = AssistantVisionPolicy.inferredCapabilityTier(displayName: "CustomVLM", repoID: "local/b", rankBytes: 8_000_000_000)
        XCTAssertGreaterThan(large, small)
        XCTAssertGreaterThanOrEqual(AssistantVisionPolicy.inferredCapabilityTier(displayName: "CustomVLM", repoID: "local/c", rankBytes: 0), 0)
    }

    // MARK: - Multimodal prefix reuse

    func testCommonMultimodalPrefixKeepsMatchingTextAndImageChunks() {
        typealias Signature = LlamaCppVLM.MultimodalChunkSignature
        let header = Signature(kind: .text([1, 2, 3]), nPos: 3)
        let image = Signature(kind: .image(hash: 42), nPos: 64)
        let cached = [header, image, Signature(kind: .text([9, 10]), nPos: 2)]
        let current = [header, image, Signature(kind: .text([9, 10, 11]), nPos: 3)]

        let prefix = LlamaCppVLM.commonMultimodalPrefix(cached: cached, current: current)
        XCTAssertEqual(prefix.chunks, 2)
        XCTAssertEqual(prefix.positions, 67)

        // Different image bytes invalidate the image chunk and everything after.
        let changedImage = [header, Signature(kind: .image(hash: 43), nPos: 64), current[2]]
        let changed = LlamaCppVLM.commonMultimodalPrefix(cached: cached, current: changedImage)
        XCTAssertEqual(changed.chunks, 1)
        XCTAssertEqual(changed.positions, 3)

        // Completely different prompt reuses nothing.
        let none = LlamaCppVLM.commonMultimodalPrefix(
            cached: cached,
            current: [Signature(kind: .text([7]), nPos: 1)]
        )
        XCTAssertEqual(none.chunks, 0)
        XCTAssertEqual(none.positions, 0)
    }
}
