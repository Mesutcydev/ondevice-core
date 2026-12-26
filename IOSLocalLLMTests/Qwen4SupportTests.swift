import XCTest
@testable import IOSLocalLLM

final class Qwen4SupportTests: XCTestCase {

    // MARK: - Family identification & catalog

    func test_qwen4FamilyDetectionAndFalsePositiveSafety() {
        XCTAssertTrue(Qwen4Catalog.isFamily("unsloth/Qwen4-35B-A3B-GGUF"))
        XCTAssertTrue(Qwen4Catalog.isFamily("ggml-org/Qwen4-35B-A3B-GGUF"))
        XCTAssertTrue(Qwen4Catalog.isFamily("Qwen/Qwen4-35B-A3B"))
        XCTAssertTrue(Qwen4Catalog.isFamily("qwen4exp"))
        XCTAssertTrue(Qwen4Catalog.isFamily("local_Qwen-4-35B-A3B-UD-IQ1_S"))
        XCTAssertTrue(Qwen4Catalog.isFamily("Hugme06/Pack-of-Pups-GGUF"))
        XCTAssertTrue(Qwen4Catalog.isFamily("pack-of-pups-q2k-gguf"))
        XCTAssertTrue(Qwen4Catalog.isPackOfPups("Hugme06/Pack-of-Pups-GGUF"))
        XCTAssertTrue(Qwen4Catalog.isPackOfPups("Pack-of-Pups-Q2_K-00001-of-00004.gguf"))
        XCTAssertFalse(Qwen4Catalog.isPackOfPups("unsloth/Qwen4-35B-A3B-GGUF"))

        // Must NOT false-positive on 4B models from earlier Qwen generations.
        XCTAssertFalse(Qwen4Catalog.isFamily("mlx-community/Qwen3-4B-Instruct-2507-4bit"))
        XCTAssertFalse(Qwen4Catalog.isFamily("mlx-community/Qwen3.5-4B-4bit"))
        XCTAssertFalse(Qwen4Catalog.isFamily("Qwen2.5-4B-Instruct"))
        XCTAssertFalse(Qwen4Catalog.isFamily("local_qwen-4b-q4_k_m"))
    }

    func test_qwen4CatalogPresetMetadata() {
        XCTAssertEqual(Qwen4Catalog.udIQ1STotalBytes, Qwen4Catalog.udIQ1SDecoderBytes + Qwen4Catalog.udIQ1SPLEBytes)
        XCTAssertEqual(Qwen4Catalog.udIQ1SFileAllowlist.count, 4)
        XCTAssertTrue(Qwen4Catalog.udIQ1SFileAllowlist.contains(Qwen4Catalog.udIQ1SDecoderFilename))
        XCTAssertTrue(Qwen4Catalog.udIQ1SFileAllowlist.contains(Qwen4Catalog.udIQ1SPLEFilename))
        XCTAssertEqual(Qwen4Catalog.minimumPhysicalMemory, 11_000_000_000)

        #if QWEN4_RUNTIME
        XCTAssertTrue(Qwen4Catalog.isEnabled)
        XCTAssertNil(Qwen4Catalog.unavailableReason(for: Qwen4Catalog.udIQ1SRepoID))
        #if BONSAI25_PTQ1
        XCTAssertEqual(Qwen4Catalog.presets.count, 5)
        #else
        XCTAssertEqual(Qwen4Catalog.presets.count, 4)
        #endif
        XCTAssertEqual(Qwen4Catalog.presets.first?.runtime, .llamaCpp)
        XCTAssertTrue(AssistantModelCatalog.presets.contains { $0.repoID == Qwen4Catalog.udIQ1SRepoID })
        #endif
    }

    // MARK: - NVFP4 Q8-trunk preset (published Hugme06 repo)

    func test_qwen4NVFP4Q8TCatalogMetadata() {
        // Six coordinated shards + README (repo has no separate LICENSE file); engram-style extras out.
        XCTAssertEqual(Qwen4Catalog.nvfp4Q8TFilenames.count, 6)
        XCTAssertEqual(Qwen4Catalog.nvfp4Q8TFilenames.first, "Qwen4-35B-A3B-NVFP4-Q8T-00001-of-00006.gguf")
        XCTAssertEqual(Qwen4Catalog.nvfp4Q8TFilenames.last, "Qwen4-35B-A3B-NVFP4-Q8T-00006-of-00006.gguf")
        XCTAssertEqual(Qwen4Catalog.nvfp4Q8TFileAllowlist.count, 7)
        XCTAssertEqual(Qwen4Catalog.nvfp4Q8TLESFileAllowlist.count, 7)
        XCTAssertEqual(Qwen4Catalog.nvfp4Q8TBytes, 43_873_845_440)
        XCTAssertFalse(HFModelDownloadManager.matchesAllowlist("engram/Qwen4-35B-A3B-engram-Q8_0.gguf_file", rules: Qwen4Catalog.nvfp4Q8TFileAllowlist))

        #if QWEN4_RUNTIME
        let nv = Qwen4Catalog.presets.first { $0.id == Qwen4Catalog.nvfp4Q8TPresetID }
        XCTAssertNotNil(nv)
        XCTAssertEqual(nv?.repoID, Qwen4Catalog.nvfp4Q8TRepoID)
        XCTAssertEqual(nv?.runtime, .llamaCpp)
        XCTAssertEqual(nv?.downloadSizeBytes, Qwen4Catalog.nvfp4Q8TBytes)
        // 12 GB+ iPhone AND Mac — the whole point of the Q8_0 trunk export.
        XCTAssertEqual(nv?.platformCompatibility, .highMemoryMobileAndMac)
        // The hybrid residency must fit inside every 12 GB iPhone process
        // ceiling (this is what the BF16-trunk export could not do).
        XCTAssertLessThanOrEqual(nv?.approxRAMBytes ?? .max, MemoryAdvisor.maximumHighMemoryIPhoneProcessCeiling)
        XCTAssertTrue(Qwen4Catalog.isNVFP4Q8T(Qwen4Catalog.nvfp4Q8TRepoID))
        XCTAssertFalse(Qwen4Catalog.isUDIQ1S(Qwen4Catalog.nvfp4Q8TRepoID))
        XCTAssertTrue(Qwen4Catalog.isFamily(Qwen4Catalog.nvfp4Q8TRepoID))
        XCTAssertTrue(AssistantModelCatalog.presets.contains { $0.id == Qwen4Catalog.nvfp4Q8TPresetID })
        #endif
    }

    /// The Download Center row for the NVFP4 preset must pin the coordinated
    /// revision and fetch exactly the six published shards (+ LICENSE/README).
    @MainActor
    func test_qwen4NVFP4Q8TDownloadWiring() throws {
        #if QWEN4_RUNTIME
        let row = try XCTUnwrap(ModelDownloadCenter.shared.models.first {
            $0.id == Qwen4Catalog.nvfp4Q8TPresetID
        })
        XCTAssertEqual(row.sourceRepoID, Qwen4Catalog.nvfp4Q8TRepoID)
        XCTAssertEqual(row.downloader?.branch, Qwen4Catalog.nvfp4Q8TRevision)
        XCTAssertEqual(row.downloader?.fileAllowlist, Qwen4Catalog.nvfp4Q8TFileAllowlist)
        // Its own storage directory (repo-tail) must not collide with the
        // unsloth repo-tail directory used by the other Qwen4 presets.
        XCTAssertEqual(row.downloader?.destination.lastPathComponent, "Qwen4-35B-A3B-NVFP4-GGUF")
        XCTAssertNotEqual(row.downloader?.destination.lastPathComponent,
                          Qwen4Catalog.udIQ1SRepoID.split(separator: "/").last.map(String.init))
        #endif
    }

    // MARK: - Pack of Pups preset (LoyalAI ternary Qwen4-35B-A3B fine-tune)

    func test_packOfPupsCatalogMetadataAndDownloadGate() {
        XCTAssertEqual(Qwen4Catalog.packOfPupsFilenames.count, 4)
        XCTAssertEqual(Qwen4Catalog.packOfPupsFilenames.first, "Pack-of-Pups-Q2_K-00001-of-00004.gguf")
        XCTAssertEqual(Qwen4Catalog.packOfPupsFilenames.last, "Pack-of-Pups-Q2_K-00004-of-00004.gguf")
        XCTAssertEqual(Qwen4Catalog.packOfPupsFileAllowlist.count, 5)
        XCTAssertTrue(Qwen4Catalog.packOfPupsFileAllowlist.contains("LICENSE"))
        XCTAssertEqual(Qwen4Catalog.packOfPupsBytes, 18_641_671_064)
        XCTAssertEqual(Qwen4Catalog.packOfPupsRevision.count, 40)
        XCTAssertNotNil(OnDeviceCompatibility.recognizedFamily(repoID: Qwen4Catalog.packOfPupsRepoID, kind: .text))
        XCTAssertTrue(Qwen4Catalog.requiresHighMemoryDownload(
            id: Qwen4Catalog.packOfPupsPresetID,
            repoID: Qwen4Catalog.packOfPupsRepoID
        ))
        XCTAssertTrue(Qwen4Catalog.requiresHighMemoryDownload(
            id: Qwen4Catalog.packOfPupsRepoID,
            repoID: Qwen4Catalog.packOfPupsRepoID
        ))
        XCTAssertTrue(Qwen4Catalog.requiresHighMemoryDownload(
            id: Qwen4Catalog.nvfp4Q8TPresetID,
            repoID: Qwen4Catalog.nvfp4Q8TRepoID
        ))
        XCTAssertFalse(Qwen4Catalog.requiresHighMemoryDownload(
            id: Qwen4Catalog.udQ4KXLPresetID,
            repoID: Qwen4Catalog.udIQ1SRepoID
        ))

        #if QWEN4_RUNTIME && BONSAI25_PTQ1
        XCTAssertTrue(Qwen4Catalog.isPackOfPupsEnabled)
        XCTAssertNil(Qwen4Catalog.unavailableReason(for: Qwen4Catalog.packOfPupsRepoID))
        let pups = Qwen4Catalog.presets.first { $0.id == Qwen4Catalog.packOfPupsPresetID }
        XCTAssertNotNil(pups)
        XCTAssertEqual(pups?.repoID, Qwen4Catalog.packOfPupsRepoID)
        XCTAssertEqual(pups?.runtime, .llamaCpp)
        XCTAssertEqual(pups?.downloadSizeBytes, Qwen4Catalog.packOfPupsBytes)
        XCTAssertEqual(pups?.platformCompatibility, .highMemoryMobileAndMac)
        XCTAssertEqual(pups?.supportsTools, true)
        XCTAssertLessThanOrEqual(pups?.approxRAMBytes ?? .max, MemoryAdvisor.maximumHighMemoryIPhoneProcessCeiling)
        XCTAssertTrue(AssistantModelCatalog.presets.contains { $0.id == Qwen4Catalog.packOfPupsPresetID })
        #endif
    }

    @MainActor
    func test_packOfPupsDownloadWiring() throws {
        #if QWEN4_RUNTIME && BONSAI25_PTQ1
        let row = try XCTUnwrap(ModelDownloadCenter.shared.models.first {
            $0.id == Qwen4Catalog.packOfPupsPresetID
        })
        XCTAssertEqual(row.sourceRepoID, Qwen4Catalog.packOfPupsRepoID)
        XCTAssertEqual(row.downloader?.branch, Qwen4Catalog.packOfPupsRevision)
        XCTAssertEqual(row.downloader?.fileAllowlist, Qwen4Catalog.packOfPupsFileAllowlist)
        XCTAssertEqual(row.downloader?.destination.lastPathComponent, "Pack-of-Pups-GGUF")
        #endif
    }

    // MARK: - UD-Q4_K_XL sibling preset (same repo, isolated storage)

    func test_qwen4Q4KXLCatalogMetadata() {
        XCTAssertEqual(Qwen4Catalog.udQ4KXLTotalBytes, Qwen4Catalog.udQ4KXLDecoderBytes + Qwen4Catalog.udQ4KXLPLEBytes)
        XCTAssertEqual(Qwen4Catalog.udQ4KXLFileAllowlist.count, 4)
        XCTAssertTrue(Qwen4Catalog.udQ4KXLFileAllowlist.contains(Qwen4Catalog.udQ4KXLDecoderFilename))
        XCTAssertTrue(Qwen4Catalog.udQ4KXLFileAllowlist.contains(Qwen4Catalog.udQ4KXLPLEFilename))
        // The optional replacement engram tables must stay out of the download.
        XCTAssertFalse(HFModelDownloadManager.matchesAllowlist("engram/Qwen4-35B-A3B-engram-Q8_0.gguf_file", rules: Qwen4Catalog.udQ4KXLFileAllowlist))

        #if QWEN4_RUNTIME
        let q4 = Qwen4Catalog.presets.first { $0.id == Qwen4Catalog.udQ4KXLPresetID }
        XCTAssertNotNil(q4)
        XCTAssertEqual(q4?.repoID, Qwen4Catalog.udIQ1SRepoID) // same HF repo
        XCTAssertEqual(q4?.runtime, .llamaCpp)
        XCTAssertEqual(q4?.downloadSizeBytes, Qwen4Catalog.udQ4KXLTotalBytes)
        XCTAssertEqual(q4?.platformCompatibility, .macOnly)
        XCTAssertEqual(q4?.storageDirectoryName, Qwen4Catalog.udQ4KXLStorageDirectoryName)
        // Distinct storage directory keeps the two quants' shards apart so
        // ggufLLM(in:) can never load the higher-bit quant for the IQ1_S row.
        XCTAssertNotEqual(q4?.storageDirectoryName,
                          Qwen4Catalog.udIQ1SRepoID.split(separator: "/").last.map(String.init))
        // The ~10.5 GB resident budget must refuse every iPhone process ceiling.
        XCTAssertGreaterThan(q4?.approxRAMBytes ?? 0, MemoryAdvisor.maximumHighMemoryIPhoneProcessCeiling)

        // Every preset sharing the repo gets the right revision: the 4-bit
        // shards only exist from the MTP-update commit onward, so both
        // presets pinned to the original IQ1_S revision would 404.
        XCTAssertNotEqual(Qwen4Catalog.udQ4KXLRevision, Qwen4Catalog.udIQ1SRevision)
        XCTAssertEqual(q4?.id, Qwen4Catalog.udQ4KXLPresetID)
        XCTAssertTrue(AssistantModelCatalog.presets.contains { $0.id == Qwen4Catalog.udQ4KXLPresetID })
        #endif
    }

    /// Both quants share one HF repo, so every repo-keyed lookup must still
    /// land on the row's own preset: picking the 4-bit row must never select
    /// or load UD-IQ1_S, and a 4-bit folder must never take over its row.
    @MainActor
    func test_qwen4SiblingPresetsResolveByIDAndFolder() throws {
        #if QWEN4_RUNTIME
        let repo = Qwen4Catalog.udIQ1SRepoID
        let iq1sDir = ModelStoragePaths.llmModelDirectory(named: "Qwen4-35B-A3B-GGUF")
        let q4Dir = ModelStoragePaths.llmModelDirectory(named: Qwen4Catalog.udQ4KXLStorageDirectoryName)
        XCTAssertEqual(AssistantModelCatalog.preset(id: Qwen4Catalog.udQ4KXLPresetID, repoID: repo)?.id, Qwen4Catalog.udQ4KXLPresetID)
        XCTAssertEqual(AssistantModelCatalog.preset(repoID: repo)?.id, Qwen4Catalog.udIQ1SPresetID)
        XCTAssertEqual(AssistantModelCatalog.preset(repoID: repo, directory: q4Dir)?.id, Qwen4Catalog.udQ4KXLPresetID)
        XCTAssertEqual(AssistantModelCatalog.preset(repoID: repo, directory: iq1sDir)?.id, Qwen4Catalog.udIQ1SPresetID)
        // Custom rows of the shared repo keep resolving to the default preset.
        XCTAssertEqual(AssistantModelCatalog.preset(id: repo, repoID: repo)?.id, Qwen4Catalog.udIQ1SPresetID)

        let center = ModelDownloadCenter.shared
        let q4Row = try XCTUnwrap(center.models.first { $0.id == Qwen4Catalog.udQ4KXLPresetID })
        XCTAssertEqual(LocalModelRegistry.assistantSelectionID(for: q4Row), Qwen4Catalog.udQ4KXLPresetID)

        let record = InstalledModelRecord(
            id: UUID(), repoID: repo, displayName: "Qwen4 Q4", localURL: q4Dir, engine: .llamaCpp,
            capabilities: [], architecture: "qwen4exp", quantization: "Q4_K_XL", parameterCount: 35,
            installedAt: Date(), validationState: .valid, downloadBytes: Qwen4Catalog.udQ4KXLTotalBytes
        )
        center.reconcileInstalledRegistry(records: [record])
        let iq1sRow = try XCTUnwrap(center.models.first { $0.id == Qwen4Catalog.udIQ1SPresetID })
        XCTAssertEqual(iq1sRow.downloader?.destination.lastPathComponent, iq1sDir.lastPathComponent)
        let q4After = try XCTUnwrap(center.models.first { $0.id == Qwen4Catalog.udQ4KXLPresetID })
        XCTAssertEqual(q4After.downloader?.destination.lastPathComponent, q4Dir.lastPathComponent)
        #endif
    }

    /// With both quants installed (Mac), the registry keeps one record per
    /// quant folder and each record lands on its own row; every other repo
    /// keeps one record per repo.
    @MainActor
    func test_qwen4BothQuantsCoexistInInstalledRegistry() throws {
        #if QWEN4_RUNTIME
        let repo = Qwen4Catalog.udIQ1SRepoID
        let iq1sDir = ModelStoragePaths.llmModelDirectory(named: "Qwen4-35B-A3B-GGUF")
        let q4Dir = ModelStoragePaths.llmModelDirectory(named: Qwen4Catalog.udQ4KXLStorageDirectoryName)
        XCTAssertEqual(InstalledModelRegistry.slot(repoID: repo, directory: iq1sDir), repo.lowercased())
        XCTAssertNotEqual(InstalledModelRegistry.slot(repoID: repo, directory: q4Dir),
                          InstalledModelRegistry.slot(repoID: repo, directory: iq1sDir))
        // Other repos stay one-record-per-repo whatever the folder.
        let other = "mlx-community/Qwen3-4B-Instruct-2507-4bit"
        XCTAssertEqual(InstalledModelRegistry.slot(repoID: other, directory: q4Dir), other.lowercased())

        func record(_ dir: URL) -> InstalledModelRecord {
            InstalledModelRecord(
                id: UUID(), repoID: repo, displayName: dir.lastPathComponent, localURL: dir, engine: .llamaCpp,
                capabilities: [], architecture: "qwen4exp", quantization: nil, parameterCount: 35,
                installedAt: Date(), validationState: .valid, downloadBytes: 0
            )
        }
        let center = ModelDownloadCenter.shared
        center.reconcileInstalledRegistry(records: [record(q4Dir), record(iq1sDir)])
        let iq1sRow = try XCTUnwrap(center.models.first { $0.id == Qwen4Catalog.udIQ1SPresetID })
        let q4Row = try XCTUnwrap(center.models.first { $0.id == Qwen4Catalog.udQ4KXLPresetID })
        XCTAssertEqual(iq1sRow.downloader?.destination.lastPathComponent, iq1sDir.lastPathComponent)
        XCTAssertEqual(q4Row.downloader?.destination.lastPathComponent, q4Dir.lastPathComponent)
        #endif
    }

    func test_qwen4IQ1SDownloadGateExcludesQ4Sibling() {
        // The 12 GB RAM gate applies to the IQ1_S preset row and to bare
        // custom downloads of the shared repo, but never to the 4-bit
        // sibling preset (its refusal path is `.macOnly`).
        XCTAssertTrue(Qwen4Catalog.isIQ1SPresetDownload(
            id: Qwen4Catalog.udIQ1SPresetID, repoID: Qwen4Catalog.udIQ1SRepoID))
        XCTAssertTrue(Qwen4Catalog.isIQ1SPresetDownload(
            id: "unsloth/Qwen4-35B-A3B-GGUF", repoID: Qwen4Catalog.udIQ1SRepoID))
        XCTAssertFalse(Qwen4Catalog.isIQ1SPresetDownload(
            id: Qwen4Catalog.udQ4KXLPresetID, repoID: Qwen4Catalog.udIQ1SRepoID))
    }

    func test_assistantModelCodableRoundTripsStorageDirectoryName() throws {
        // Old persisted payloads without the key decode with nil (memberwise
        // Codable synthesized decodeIfPresent for optionals).
        let plain = AssistantModel(
            id: "x", repoID: "a/b", displayName: "X", subtitle: "s",
            approxRAMBytes: 1, tags: [], contextWindowTokens: 1024
        )
        // Encoding a preset without the field omits the key entirely
        // (nil-optional encoding) — the resulting payload IS the legacy
        // shape every previously-persisted selection looks like, and it
        // must still decode (decodeIfPresent for the new optional).
        let plainData = try JSONEncoder().encode(plain)
        let plainDecoded = try JSONDecoder().decode(AssistantModel.self, from: plainData)
        XCTAssertNil(plainDecoded.storageDirectoryName)

        // A payload WITH the key round-trips.
        var named = plain
        named.storageDirectoryName = "Qwen4-35B-A3B-GGUF-UD-Q4_K_XL"
        let namedData = try JSONEncoder().encode(named)
        let namedDecoded = try JSONDecoder().decode(AssistantModel.self, from: namedData)
        XCTAssertEqual(namedDecoded.storageDirectoryName, "Qwen4-35B-A3B-GGUF-UD-Q4_K_XL")
    }

    // MARK: - Chat template

    func test_qwen4ChatTemplateDetectionAndFormatting() {
        let template = ChatTemplate.detect(for: "unsloth/Qwen4-35B-A3B-GGUF")
        XCTAssertEqual(template.format, "qwen4")
        XCTAssertTrue(template.supportsThinking)
        XCTAssertEqual(template.thinkTag, "<think>")
        XCTAssertEqual(template.noThinkTag, "<think></think>")

        let messages = [
            ChatMessage(role: .system, content: "Be concise."),
            ChatMessage(role: .user, content: "Hi"),
            ChatMessage(role: .assistant, content: "<think>old thought</think>Hello!"),
            ChatMessage(role: .user, content: "2+2?"),
        ]

        // Thinking OFF emits leading effort turn + `<think></think>` and strips reasoning before the latest user turn.
        let offPrompt = template.format(messages: messages, enableThinking: false)
        XCTAssertTrue(offPrompt.hasPrefix("<|im_start|>system\nReasoning effort is set to off.<|im_end|>\n"))
        XCTAssertTrue(offPrompt.hasSuffix("<|im_start|>assistant\n<think></think>"))
        XCTAssertFalse(offPrompt.contains("old thought"))
        XCTAssertTrue(offPrompt.contains("<|im_start|>assistant\n<think></think>Hello!<|im_end|>\n"))

        // Thinking ON emits high effort turn and opens `<think>`.
        let onPrompt = template.format(messages: messages, enableThinking: true)
        XCTAssertTrue(onPrompt.hasPrefix("<|im_start|>system\nReasoning effort is set to high.<|im_end|>\n"))
        XCTAssertTrue(onPrompt.hasSuffix("<|im_start|>assistant\n<think>"))

        // Pack of Pups resolves to Qwen 4's template and prewarm prefixes match Turn 1 verbatim for both thinking modes.
        let pupsTemplate = ChatTemplate.detect(for: Qwen4Catalog.packOfPupsRepoID)
        XCTAssertEqual(pupsTemplate.format, "qwen4")
        let systemContent = "You are a helpful on-device assistant."
        let turn1 = [
            ChatMessage(role: .system, content: systemContent),
            ChatMessage(role: .user, content: "Hello"),
        ]
        for tpl in [template, pupsTemplate] {
            for thinking in [false, true] {
                let parts = tpl.systemPromptPrefixParts(systemContent: systemContent, enableThinking: thinking)
                XCTAssertNotNil(parts)
                let prewarmPrefix = (parts?.body ?? "") + (parts?.suffix ?? "")
                let fullPrompt = tpl.format(messages: turn1, enableThinking: thinking)
                XCTAssertTrue(
                    fullPrompt.hasPrefix(prewarmPrefix),
                    "prewarm mismatch for \(tpl.format) thinking=\(thinking)"
                )
            }
        }

        // Tool turns use ChatML tool role.
        let toolMessages = [
            ChatMessage(role: .user, content: "Check weather"),
            ChatMessage(role: .tool, content: #"{"temp":21}"#),
        ]
        let toolPrompt = template.format(messages: toolMessages, enableThinking: false)
        XCTAssertTrue(toolPrompt.contains("<|im_start|>tool\n{\"temp\":21}\n<|im_end|>\n"))
    }

    // MARK: - Auxiliary GGUF filtering & split shards

    func test_qwen4SidecarFilesExcludedWithoutFalsePositives() {
        // Sidecars must be excluded.
        XCTAssertTrue(GGUFFileClassifier.isAuxiliaryName("mtp-Qwen4-35B-A3B-Q4_0.gguf"))
        XCTAssertTrue(GGUFFileClassifier.isAuxiliaryName("mtp-Qwen4-35B-A3B-BF16.gguf"))
        XCTAssertTrue(GGUFFileClassifier.isAuxiliaryName("ple-Qwen4-35B-A3B-IQ4_NL.gguf"))
        XCTAssertTrue(GGUFFileClassifier.isAuxiliaryName("Qwen4-35B-A3B-PLE-Q1_0.gguf"))
        XCTAssertTrue(GGUFFileClassifier.isAuxiliaryName("Qwen4-35B-A3B-PLE-Q4.gguf"))
        XCTAssertTrue(GGUFFileClassifier.isAuxiliaryName("Qwen4-35B-A3B-engram-IQ4_NL.gguf"))
        XCTAssertTrue(GGUFFileClassifier.isAuxiliaryName("imatrix-Qwen4-35B-A3B.gguf"))
        XCTAssertTrue(GGUFFileClassifier.isAuxiliaryName("Qwen4-35B-A3B-imatrix.gguf"))

        // Real standalone Qwen4 GGUFs (including ones with "PLE" after quant or "-mtp") must stay selectable.
        XCTAssertFalse(GGUFFileClassifier.isAuxiliaryName("Qwen4-35B-A3B-UD-IQ1_S-00001-of-00002.gguf"))
        XCTAssertFalse(GGUFFileClassifier.isAuxiliaryName("Qwen4-35B-A3B-AD-IQ2_XS-PLE-00001-of-00002.gguf"))
        XCTAssertFalse(GGUFFileClassifier.isAuxiliaryName("Qwen4-35B-A3B-Q4_K_M-mtp.gguf"))
        XCTAssertFalse(GGUFFileClassifier.isAuxiliaryName("Model-imatrix-Q4_K_M.gguf"))
    }

    func test_splitGGUFSelectionRequiresCompleteShardSet() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("qwen4-split-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let magic = Data([0x47, 0x47, 0x55, 0x46, 0x03, 0x00])
        let mtp = dir.appendingPathComponent("mtp-Qwen4-35B-A3B-Q4_0.gguf")
        let shard1 = dir.appendingPathComponent("Qwen4-35B-A3B-UD-IQ1_S-00001-of-00002.gguf")
        let shard2 = dir.appendingPathComponent("Qwen4-35B-A3B-UD-IQ1_S-00002-of-00002.gguf")

        // MTP sidecar + only shard 1 -> incomplete split, must NOT be treated as valid standalone LLM.
        try magic.write(to: mtp)
        try magic.write(to: shard1)
        XCTAssertNil(LocalModelFileValidator.ggufLLM(in: dir))
        XCTAssertEqual(
            LocalModelFileValidator.missingGGUFShards(in: dir),
            ["Qwen4-35B-A3B-UD-IQ1_S-00002-of-00002.gguf"]
        )

        // Adding shard 2 completes the split and picks shard 1 (never shard 2 or MTP).
        try magic.write(to: shard2)
        XCTAssertEqual(LocalModelFileValidator.ggufLLM(in: dir)?.lastPathComponent, shard1.lastPathComponent)
        XCTAssertEqual(LocalModelFileValidator.ggufShards(for: shard1).count, 2)
        XCTAssertTrue(LocalModelFileValidator.missingGGUFShards(in: dir).isEmpty)
    }

    func test_remoteVariantSelectionDropsMTPAndKeepsAllShards() {
        let files: [HFModelDownloadManager.HFFileMeta] = [
            .init(path: "README.md", name: "README.md", size: 1_000),
            .init(path: "mtp-Qwen4-35B-A3B-Q4_0.gguf", name: "mtp-Qwen4-35B-A3B-Q4_0.gguf", size: 1_090_000_000),
            .init(path: "mmproj-Qwen4-35B-A3B-Q8_0.gguf", name: "mmproj-Qwen4-35B-A3B-Q8_0.gguf", size: 610_000_000),
            .init(path: "Qwen4-35B-A3B-Q2_K-00001-of-00003.gguf", name: "Qwen4-35B-A3B-Q2_K-00001-of-00003.gguf", size: 10_000_000),
            .init(path: "Qwen4-35B-A3B-Q2_K-00002-of-00003.gguf", name: "Qwen4-35B-A3B-Q2_K-00002-of-00003.gguf", size: 23_460_000_000),
            .init(path: "Qwen4-35B-A3B-Q2_K-00003-of-00003.gguf", name: "Qwen4-35B-A3B-Q2_K-00003-of-00003.gguf", size: 4_390_000_000),
        ]

        let selected = HFModelDownloadManager.selectingOneGGUFVariant(from: files).map(\.name)
        XCTAssertFalse(selected.contains("mtp-Qwen4-35B-A3B-Q4_0.gguf"))
        XCTAssertTrue(selected.contains("mmproj-Qwen4-35B-A3B-Q8_0.gguf"))
        XCTAssertTrue(selected.contains("Qwen4-35B-A3B-Q2_K-00001-of-00003.gguf"))
        XCTAssertTrue(selected.contains("Qwen4-35B-A3B-Q2_K-00002-of-00003.gguf"))
        XCTAssertTrue(selected.contains("Qwen4-35B-A3B-Q2_K-00003-of-00003.gguf"))
    }

    // MARK: - Hybrid Metal + SSD-streamed MoE policy & sampler defaults

    func test_qwen4LoadPolicyUsesHybridMetalMoEOn12GBiPhoneAndFullMetalOnMac() {
        let decoderBytes: Int64 = 9_752_076_384 // UD-IQ1_S decoder without 11.5 GB lazy PLE

        // 12 GB iPhone (e.g. iPhone 18 Pro Max): ~6.8 GiB Metal budget -> hybrid Metal + CPU MoE.
        let iphonePolicy = GGUFLoadPolicy.resolve(
            fileBytes: decoderBytes,
            pagingEnabled: false,
            metalBudget: 7_300_000_000,
            isQwen4MoE: true,
            physicalRAM: 12_000_000_000
        )
        XCTAssertEqual(iphonePolicy.gpuLayers, 999)
        XCTAssertTrue(iphonePolicy.moeExpertsOnCPU)
        XCTAssertTrue(iphonePolicy.storageBacked)
        XCTAssertEqual(iphonePolicy.minimumAvailableBytes, Qwen4Catalog.hybridLoadHeadroom)

        // High-memory Mac (36 GB): ~24 GiB Metal budget -> full Metal, no CPU MoE override.
        let macPolicy = GGUFLoadPolicy.resolve(
            fileBytes: decoderBytes,
            pagingEnabled: false,
            metalBudget: 24_000_000_000,
            isQwen4MoE: true,
            physicalRAM: 36_000_000_000
        )
        XCTAssertEqual(macPolicy.gpuLayers, 999)
        XCTAssertFalse(macPolicy.moeExpertsOnCPU)
        XCTAssertTrue(macPolicy.storageBacked)

        // 8 GB iPhone without paging opt-in -> refuses cleanly instead of thrashing.
        let lowRAMPolicy = GGUFLoadPolicy.resolve(
            fileBytes: decoderBytes,
            pagingEnabled: false,
            metalBudget: 4_500_000_000,
            isQwen4MoE: true,
            physicalRAM: 8_000_000_000
        )
        XCTAssertEqual(lowRAMPolicy.gpuLayers, 0)
        XCTAssertFalse(lowRAMPolicy.moeExpertsOnCPU)
        XCTAssertFalse(lowRAMPolicy.storageBacked)
    }

    func test_qwen4GenerationProfileAndSamplerDefaults() {
        let profile = GGUFGenerationProfile.resolve(
            repoID: Qwen4Catalog.udIQ1SRepoID,
            displayName: "Qwen4 35B A3B (UD-IQ1_S)"
        )
        XCTAssertEqual(profile, .qwen4)
        XCTAssertEqual(profile.contextTokens, 8_192)

        // Qwen4 hybrid KV cost: 10 sparse attention layers of 2 KV heads, K=256, V=256 = 20,480 B/tok.
        var kvHeads = Array(repeating: 0, count: 40)
        for i in stride(from: 3, to: 40, by: 4) { kvHeads[i] = 2 }
        XCTAssertEqual(
            GGUFGenerationProfile.kvBytesPerToken(kvHeadsPerLayer: kvHeads, keyLength: 256, valueLength: 256),
            20_480
        )

        let defaults = AssistantModelGenerationSettings.publisherDefaults(
            for: Qwen4Catalog.udIQ1SRepoID,
            from: .shared,
            supportsThinking: true
        )
        XCTAssertEqual(defaults?.temperature, 1.0)
        XCTAssertEqual(defaults?.topP, 0.95)
        XCTAssertEqual(defaults?.topK, 20)
        XCTAssertEqual(defaults?.minP, 0.0)
        XCTAssertEqual(defaults?.maxTokens, 4_096)
        XCTAssertEqual(defaults?.thinkingEnabled, true)

        let nonThinking = AssistantModelGenerationSettings.publisherDefaults(
            for: Qwen4Catalog.udIQ1SRepoID,
            from: .shared,
            supportsThinking: false
        )
        XCTAssertEqual(nonThinking?.thinkingEnabled, false)
    }

    func test_qwen4LiveImplicitReasoningStreamsOpenThenClosesOnAnswer() {
        // Prompt opened `<think>`, so tokens arrive before any closing tag.
        let streaming = AssistantReplyPresentation(
            content: "Checking the two constraints carefully.",
            isStreaming: true,
            expectsImplicitThinking: true
        )
        XCTAssertTrue(streaming.hasReasoning)
        XCTAssertTrue(streaming.isReasoningOpen)
        XCTAssertEqual(streaming.liveReasoningTail, "Checking the two constraints carefully.")
        XCTAssertTrue(streaming.answer.isEmpty)

        // Once `</think>` arrives, reasoning closes and answer streams separately.
        let answering = AssistantReplyPresentation(
            content: "Checking the two constraints carefully.\n</think>\nThe answer is 42.",
            isStreaming: true,
            expectsImplicitThinking: true
        )
        XCTAssertTrue(answering.hasReasoning)
        XCTAssertFalse(answering.isReasoningOpen)
        XCTAssertEqual(answering.reasoning, "Checking the two constraints carefully.")
        XCTAssertEqual(answering.answer, "The answer is 42.")
    }

    func test_qwen4AllowlistExcludesNestedEngramReadmeAndValidatesBackgroundJob() throws {
        let rules = Qwen4Catalog.udIQ1SFileAllowlist
        XCTAssertTrue(HFModelDownloadManager.matchesAllowlist("README.md", rules: rules))
        XCTAssertTrue(HFModelDownloadManager.matchesAllowlist("LICENSE", rules: rules))
        XCTAssertTrue(HFModelDownloadManager.matchesAllowlist(Qwen4Catalog.udIQ1SDecoderFilename, rules: rules))
        XCTAssertTrue(HFModelDownloadManager.matchesAllowlist(Qwen4Catalog.udIQ1SPLEFilename, rules: rules))
        // Regression: `engram/README.md` previously matched `f.name == "README.md"`
        // and then failed `BackgroundDownloadJob.validate` with CocoaError(.fileReadCorruptFile).
        XCTAssertFalse(HFModelDownloadManager.matchesAllowlist("engram/README.md", rules: rules))

        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qwen4-bg-\(UUID().uuidString)", isDirectory: true)
        let root = home.appendingPathComponent("Documents/HFModels/unsloth_Qwen4-35B-A3B-GGUF", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let owner = BackgroundDownloadOwner(
            kind: .hub,
            id: Qwen4Catalog.udIQ1SRepoID,
            repoID: Qwen4Catalog.udIQ1SRepoID,
            revision: Qwen4Catalog.udIQ1SRevision,
            displayName: "Qwen4 35B A3B (UD-IQ1_S)",
            fileAllowlist: rules
        )
        let transferFiles = try rules.map { path -> BackgroundDownloadFile in
            let url = try XCTUnwrap(URL(string: "https://huggingface.co/\(Qwen4Catalog.udIQ1SRepoID)/resolve/\(Qwen4Catalog.udIQ1SRevision)/\(path)"))
            return BackgroundDownloadFile(relativePath: path, source: url, expectedBytes: 1_024)
        }
        let job = try BackgroundDownloadJob(owner: owner, root: root, files: transferFiles, home: home)
        XCTAssertEqual(job.files.count, 4)
    }

    func test_promptWindowTrimPreservesSystemTurnWhenBOSAliasesEOG() {
        // Token 248044 is both BOS and EOG in Qwen4; trimming must skip index 0
        // so the system turn [248044, 1, 2, 3, 248045] survives instead of being dropped.
        let bos: Int32 = 248044
        let eot: Int32 = 248045
        let tokens: [Int32] = [bos, 1, 2, 3, eot, 10, 11, 12, eot, 20, 21, 22, eot, 30, 31]
        let trimmed = PromptWindow.trim(tokens, limit: 10) { $0 == bos || $0 == eot }
        XCTAssertEqual(Array(trimmed.prefix(5)), [bos, 1, 2, 3, eot])
        XCTAssertLessThanOrEqual(trimmed.count, 10)
    }

    // MARK: - First-answer latency (TTFT) tuning & hybrid checkpoints

    func test_ggufPerformanceTuningPrefillBatchAndThreads() {
        // Compact recurrent Gemma must stay capped at 64.
        XCTAssertEqual(GGUFPerformanceTuning.prefillBatchSize(profile: .compact, physicalRAM: 36_000_000_000), 64)

        // Qwen4 / MiniCPM5 scale up to avoid redundant CPU-offloaded MoE expert sweeps.
        XCTAssertEqual(GGUFPerformanceTuning.prefillBatchSize(profile: .qwen4, physicalRAM: 8_000_000_000), 512)
        XCTAssertEqual(GGUFPerformanceTuning.prefillBatchSize(profile: .qwen4, physicalRAM: 12_000_000_000), 1_024)
        XCTAssertEqual(GGUFPerformanceTuning.prefillBatchSize(profile: .qwen4, physicalRAM: 16_000_000_000), 1_024)
        XCTAssertEqual(GGUFPerformanceTuning.prefillBatchSize(profile: .qwen4, physicalRAM: 36_000_000_000), 2_048)
        XCTAssertEqual(GGUFPerformanceTuning.prefillBatchSize(profile: .standard, physicalRAM: 8_000_000_000), 256)
        XCTAssertEqual(GGUFPerformanceTuning.prefillBatchSize(profile: .standard, physicalRAM: 12_000_000_000), 512)
        XCTAssertEqual(GGUFPerformanceTuning.prefillBatchSize(profile: .standard, physicalRAM: 16_000_000_000), 512)
        XCTAssertEqual(GGUFPerformanceTuning.contextBatchSize(forPrefillBatch: 256), 512)
        XCTAssertEqual(GGUFPerformanceTuning.contextBatchSize(forPrefillBatch: 2_048), 2_048)

        // Prefill batch threads use more cores than decode threads on multi-core chips.
        XCTAssertEqual(GGUFPerformanceTuning.decodeThreads(processorCount: 6), 4)
        XCTAssertEqual(GGUFPerformanceTuning.batchThreads(processorCount: 6), 6)
        XCTAssertEqual(GGUFPerformanceTuning.decodeThreads(processorCount: 12), 8)
        XCTAssertEqual(GGUFPerformanceTuning.batchThreads(processorCount: 12), 12)

        // Q8_0 KV cache enabled only for Qwen4 on Metal.
        XCTAssertTrue(GGUFPerformanceTuning.usesQuantizedKV(profile: .qwen4, gpuLayers: 999))
        XCTAssertFalse(GGUFPerformanceTuning.usesQuantizedKV(profile: .qwen4, gpuLayers: 0))
        XCTAssertFalse(GGUFPerformanceTuning.usesQuantizedKV(profile: .standard, gpuLayers: 999))
    }

    func test_ggufPerformanceTuningMoECacheBudgetRespectsHeadroomAndCaps() {
        // Full Metal (no CPU MoE) or non-MoE -> 0.
        XCTAssertEqual(
            GGUFPerformanceTuning.moeCacheBytes(
                isHybridMoE: true, moeExpertsOnCPU: false,
                availableMemory: 8_000_000_000, minimumHeadroom: 2_200_000_000,
                spareMetal: 5_000_000_000, physicalRAM: 12_000_000_000
            ),
            0
        )

        // 12 GB iPhone with comfortable headroom -> 3/4 of spare, bounded
        // <= 3.25 GiB, >= 256 MiB, 64 MiB aligned.
        let iphoneBudget = GGUFPerformanceTuning.moeCacheBytes(
            isHybridMoE: true, moeExpertsOnCPU: true,
            availableMemory: 6_350_000_000, minimumHeadroom: 2_200_000_000,
            spareMetal: 4_800_000_000, physicalRAM: 12_000_000_000
        )
        XCTAssertGreaterThanOrEqual(iphoneBudget, 1_536 * 1_024 * 1_024)
        XCTAssertLessThanOrEqual(iphoneBudget, 3_328 * 1_024 * 1_024)
        XCTAssertEqual(iphoneBudget % (64 * 1_024 * 1_024), 0)

        // Tight headroom (< 256 MiB spare share) -> disabled cleanly.
        XCTAssertEqual(
            GGUFPerformanceTuning.moeCacheBytes(
                isHybridMoE: true, moeExpertsOnCPU: true,
                availableMemory: 2_500_000_000, minimumHeadroom: 2_200_000_000,
                spareMetal: 4_800_000_000, physicalRAM: 12_000_000_000
            ),
            0
        )

        // 500 MB spare -> stays inside 3/4 of spare (no 1 GiB floor above it).
        let tight = GGUFPerformanceTuning.moeCacheBytes(
            isHybridMoE: true, moeExpertsOnCPU: true,
            availableMemory: 2_700_000_000, minimumHeadroom: 2_200_000_000,
            spareMetal: 4_800_000_000, physicalRAM: 12_000_000_000
        )
        XCTAssertGreaterThan(tight, 0)
        XCTAssertLessThanOrEqual(tight, 500_000_000 * 3 / 4)
    }

    func test_ggufPerformanceTuningMoECacheOverrideClampedToSafeEnvelope() {
        // Manual 3 GB with an envelope big enough -> honored up to 64 MiB
        // alignment (envelope = 3/4 of the smaller spare).
        let override3GB = GGUFPerformanceTuning.moeCacheBytes(
            isHybridMoE: true, moeExpertsOnCPU: true,
            availableMemory: 8_500_000_000, minimumHeadroom: 2_200_000_000,
            spareMetal: 6_000_000_000, physicalRAM: 12_000_000_000,
            overrideMiB: 3_072
        )
        XCTAssertGreaterThanOrEqual(override3GB, 2_700 * 1_024 * 1_024)
        XCTAssertLessThanOrEqual(override3GB, 3_072 * 1_024 * 1_024)
        XCTAssertEqual(override3GB, 3_072 * 1_024 * 1_024)

        // Manual 3 GB with tight headroom -> clamped into the same envelope
        // the auto path uses (<= 3/4 of the smaller spare), never below the
        // 256 MiB useful minimum, still 64 MiB aligned.
        let clamped = GGUFPerformanceTuning.moeCacheBytes(
            isHybridMoE: true, moeExpertsOnCPU: true,
            availableMemory: 4_500_000_000, minimumHeadroom: 2_200_000_000,
            spareMetal: 4_800_000_000, physicalRAM: 12_000_000_000,
            overrideMiB: 3_072
        )
        XCTAssertGreaterThan(clamped, 0)
        XCTAssertLessThanOrEqual(clamped, (4_500_000_000 - 2_200_000_000) * 3 / 4)
        XCTAssertEqual(clamped % (64 * 1_024 * 1_024), 0)

        // Manual 3 GB on an 8 GB device -> the per-device 1 GiB cap applies
        // to manual picks too.
        XCTAssertEqual(
            GGUFPerformanceTuning.moeCacheBytes(
                isHybridMoE: true, moeExpertsOnCPU: true,
                availableMemory: 8_500_000_000, minimumHeadroom: 2_200_000_000,
                spareMetal: 6_000_000_000, physicalRAM: 8_000_000_000,
                overrideMiB: 3_072
            ),
            1_024 * 1_024 * 1_024
        )

        // Aggressive manual pick with almost no spare -> disabled cleanly,
        // never a Jetsam-crowding budget.
        XCTAssertEqual(
            GGUFPerformanceTuning.moeCacheBytes(
                isHybridMoE: true, moeExpertsOnCPU: true,
                availableMemory: 2_500_000_000, minimumHeadroom: 2_200_000_000,
                spareMetal: 4_800_000_000, physicalRAM: 12_000_000_000,
                overrideMiB: 3_072
            ),
            0
        )
    }

    func test_verifiedDraftIsCutAfterTheFirstEndOfReply() {
        let isEnd: (Int) -> Bool = { $0 == 9 }
        XCTAssertEqual(GGUFPrefixCache.countThroughEndOfReply([1, 2, 9, 4, 9][0..<5], isEndOfReply: isEnd), 3)
        XCTAssertEqual(GGUFPrefixCache.countThroughEndOfReply([9, 1][0..<2], isEndOfReply: isEnd), 1)
        // A marker beyond the verified slice is stale buffer content.
        XCTAssertEqual(GGUFPrefixCache.countThroughEndOfReply([1, 2, 9][0..<2], isEndOfReply: isEnd), 2)
    }

    func test_refusedExpertCacheIsHalvedOnceThenDropped() {
        let requested = 3_328 * 1_024 * 1_024
        let half = GGUFPerformanceTuning.reducedMoECacheBytes(after: requested, requested: requested)
        XCTAssertEqual(half, requested / 2)
        XCTAssertEqual(GGUFPerformanceTuning.reducedMoECacheBytes(after: half, requested: requested), 0)
        let small = 512 * 1_024 * 1_024
        XCTAssertEqual(GGUFPerformanceTuning.reducedMoECacheBytes(after: small, requested: small), 0)
    }

    func test_prefixCacheCheckpointsSelectDeepestStrictPrefixAndBoundaries() {
        let sys = [248044, 1, 2, 3, 248045, 198]
        let turn1 = sys + [10, 11, 12, 248045, 198]
        let next = turn1 + [20, 21, 22]

        // Picks the deeper turn1 checkpoint over sys.
        XCTAssertEqual(
            GGUFPrefixCache.bestCheckpointIndex(checkpoints: [sys, turn1], next: next),
            1
        )
        // Must reject exact-length match so at least one prompt token computes fresh logits.
        XCTAssertEqual(
            GGUFPrefixCache.bestCheckpointIndex(checkpoints: [sys, turn1], next: turn1),
            0
        )
        // New chat with same system prompt falls back to sys checkpoint.
        let newChat = sys + [99, 100, 101]
        XCTAssertEqual(
            GGUFPrefixCache.bestCheckpointIndex(checkpoints: [sys, turn1], next: newChat),
            0
        )

        // System & turn boundaries skip BOS aliasing EOG (248044) and include trailing newline (198).
        let bos: Int32 = 248044
        let eot: Int32 = 248045
        let nl: Int32 = 198
        var longPrompt: [Int32] = [bos] + Array(1...40) + [eot, nl] + Array(100...120) + [eot, nl, 500, 501, 502]
        let sysBoundary = GGUFPrefixCache.systemTurnBoundary(
            in: longPrompt,
            minimumTokens: 32,
            isEndOfTurn: { $0 == bos || $0 == eot },
            isTrailingNewline: { $0 == nl }
        )
        XCTAssertEqual(sysBoundary, 43) // [bos] + 40 tokens + [eot, nl]

        let turnBoundary = GGUFPrefixCache.turnEndBoundaryBeforeCue(
            in: longPrompt,
            isEndOfTurn: { $0 == bos || $0 == eot },
            isTrailingNewline: { $0 == nl }
        )
        XCTAssertEqual(turnBoundary, longPrompt.count - 3)

        // Leading short Qwen 4 reasoning-effort turn (~10 tokens) is skipped so
        // systemTurnBoundary lands after the real system prompt.
        let effortPrompt: [Int32] = [bos] + Array(1...9) + [eot, nl] + Array(10...49) + [eot, nl] + [500, 501, 502]
        let effortSysBoundary = GGUFPrefixCache.systemTurnBoundary(
            in: effortPrompt,
            minimumTokens: 32,
            isEndOfTurn: { $0 == bos || $0 == eot },
            isTrailingNewline: { $0 == nl }
        )
        XCTAssertEqual(effortSysBoundary, 54) // [bos] + 9 + [eot, nl] + 40 + [eot, nl]
        _ = longPrompt.removeLast()
    }

    // MARK: - MTP speculative decoding policy

    func test_mtpPolicyGatesOnProfileMemoryAndThermal() {
        // Full-Metal Qwen4 with cache -> enabled (builtin head).
        let mac = GGUFPerformanceTuning.speculativeMTP(
            profile: .qwen4, gpuLayers: 999, moeExpertsOnCPU: false,
            moeCacheBytes: 0, availableMemory: 20_000_000_000,
            hasSidecar: false, thermalState: .nominal, lowPowerMode: false
        )
        XCTAssertTrue(mac.enabled)
        XCTAssertEqual(mac.reason, "builtin")

        // Hybrid CPU-expert streaming on 12 GB iPhone -> disabled (verify
        // passes would re-sweep flash-streamed experts).
        let iphoneHybrid = GGUFPerformanceTuning.speculativeMTP(
            profile: .qwen4, gpuLayers: 999, moeExpertsOnCPU: true,
            moeCacheBytes: 3_328 * 1_024 * 1_024, availableMemory: 6_000_000_000,
            hasSidecar: false, thermalState: .nominal, lowPowerMode: false
        )
        XCTAssertFalse(iphoneHybrid.enabled)
        XCTAssertEqual(iphoneHybrid.reason, "hybrid-moe")

        // Sidecar drafter on the hybrid iPhone -> enabled with headroom.
        let iphoneSidecar = GGUFPerformanceTuning.speculativeMTP(
            profile: .qwen4, gpuLayers: 999, moeExpertsOnCPU: true,
            moeCacheBytes: 3_328 * 1_024 * 1_024, availableMemory: 3_400_000_000,
            hasSidecar: true, thermalState: .nominal, lowPowerMode: false
        )
        XCTAssertTrue(iphoneSidecar.enabled)
        XCTAssertEqual(iphoneSidecar.reason, "sidecar")

        // Thermal / low-power / CPU-only / non-MoE profiles never speculate.
        XCTAssertFalse(GGUFPerformanceTuning.speculativeMTP(
            profile: .qwen4, gpuLayers: 999, moeExpertsOnCPU: false,
            moeCacheBytes: 0, availableMemory: 20_000_000_000,
            hasSidecar: false, thermalState: .critical, lowPowerMode: false
        ).enabled)
        XCTAssertFalse(GGUFPerformanceTuning.speculativeMTP(
            profile: .qwen4, gpuLayers: 999, moeExpertsOnCPU: false,
            moeCacheBytes: 0, availableMemory: 20_000_000_000,
            hasSidecar: false, thermalState: .nominal, lowPowerMode: true
        ).enabled)
        XCTAssertFalse(GGUFPerformanceTuning.speculativeMTP(
            profile: .qwen4, gpuLayers: 0, moeExpertsOnCPU: false,
            moeCacheBytes: 0, availableMemory: 8_000_000_000,
            hasSidecar: true, thermalState: .nominal, lowPowerMode: false
        ).enabled)
        XCTAssertFalse(GGUFPerformanceTuning.speculativeMTP(
            profile: .standard, gpuLayers: 999, moeExpertsOnCPU: false,
            moeCacheBytes: 0, availableMemory: 20_000_000_000,
            hasSidecar: false, thermalState: .nominal, lowPowerMode: false
        ).enabled)
        // Sidecar under memory pressure stays off.
        XCTAssertFalse(GGUFPerformanceTuning.speculativeMTP(
            profile: .qwen4, gpuLayers: 999, moeExpertsOnCPU: true,
            moeCacheBytes: 0, availableMemory: 700_000_000,
            hasSidecar: true, thermalState: .nominal, lowPowerMode: false
        ).enabled)
    }

    // MARK: - LES probe, hybrid trunk sizing, container reconciliation, telemetry, ceiling

    func test_lesLayoutProbeHandlesSmallHeadersAndStringArrays() throws {
        func appendU32(_ d: inout Data, _ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        func appendU64(_ d: inout Data, _ v: UInt64) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        func appendStr(_ d: inout Data, _ s: String) {
            let utf8 = Data(s.utf8)
            appendU64(&d, UInt64(utf8.count))
            d.append(utf8)
        }
        func makeSmallGGUF(includeLES: Bool, lesIsString: Bool = true) -> Data {
            var d = Data("GGUF".utf8)
            appendU32(&d, 3) // version
            appendU64(&d, 0) // n_tensors
            appendU64(&d, includeLES ? 3 : 2) // n_kvs
            // KV 0: string
            appendStr(&d, "general.architecture")
            appendU32(&d, 8)
            appendStr(&d, "qwen4exp")
            // KV 1: string array (vocab-like)
            appendStr(&d, "tokenizer.ggml.tokens")
            appendU32(&d, 9)
            appendU32(&d, 8)
            appendU64(&d, 2)
            appendStr(&d, "<bos>")
            appendStr(&d, "<eos>")
            if includeLES {
                appendStr(&d, "les.moe.layout")
                if lesIsString {
                    appendU32(&d, 8)
                    appendStr(&d, #"{"layout":"expert_major_packed","layers":[]}"#)
                } else {
                    appendU32(&d, 4) // uint32 — invalid type
                    appendU32(&d, 1)
                }
            }
            return d
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("les-probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let lesURL = dir.appendingPathComponent("small-les.gguf")
        let lesData = makeSmallGGUF(includeLES: true)
        XCTAssertLessThan(lesData.count, 4096)
        try lesData.write(to: lesURL)
        XCTAssertTrue(LESLayoutProbe.declaresLESLayout(at: lesURL))

        let badTypeURL = dir.appendingPathComponent("bad-type.gguf")
        try makeSmallGGUF(includeLES: true, lesIsString: false).write(to: badTypeURL)
        XCTAssertFalse(LESLayoutProbe.declaresLESLayout(at: badTypeURL))

        let plainURL = dir.appendingPathComponent("plain.gguf")
        try makeSmallGGUF(includeLES: false).write(to: plainURL)
        XCTAssertFalse(LESLayoutProbe.declaresLESLayout(at: plainURL))
    }

    func test_estimatedHybridMetalTrunkBytesReflectsNVFP4AndQ4KXL() {
        XCTAssertEqual(
            GGUFPerformanceTuning.estimatedHybridMetalTrunkBytes(isMiniCPM5MoE: true),
            1_500_000_000
        )
        XCTAssertEqual(
            GGUFPerformanceTuning.estimatedHybridMetalTrunkBytes(isMiniCPM5MoE: false),
            2_500_000_000
        )
        XCTAssertEqual(
            GGUFPerformanceTuning.estimatedHybridMetalTrunkBytes(
                isMiniCPM5MoE: false, isQwen4NVFP4Q8T: true
            ),
            3_700_000_000
        )
        XCTAssertEqual(
            GGUFPerformanceTuning.estimatedHybridMetalTrunkBytes(
                isMiniCPM5MoE: false, isQwen4Q4KXL: true
            ),
            7_200_000_000
        )
    }

    func test_reconciledDestinationPreservesIsolatedStorageDirectoryAcrossContainerMove() {
        #if QWEN4_RUNTIME
        let oldContainer = URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/00000000-0000-0000-0000-000000000000/Documents/LLMModels")
        let lesRecord = InstalledModelRecord(
            id: UUID(),
            repoID: Qwen4Catalog.nvfp4Q8TRepoID,
            displayName: "Qwen4 LES",
            localURL: oldContainer.appendingPathComponent(Qwen4Catalog.nvfp4Q8TLESStorageDirectoryName),
            engine: .llamaCpp,
            capabilities: [],
            architecture: "qwen4exp",
            quantization: nil,
            parameterCount: 35,
            installedAt: Date(),
            validationState: .valid,
            downloadBytes: Qwen4Catalog.nvfp4Q8TLESBytes
        )
        XCTAssertEqual(
            ModelDownloadCenter.reconciledDestination(for: lesRecord).lastPathComponent,
            Qwen4Catalog.nvfp4Q8TLESStorageDirectoryName
        )

        let q4Record = InstalledModelRecord(
            id: UUID(),
            repoID: Qwen4Catalog.udIQ1SRepoID,
            displayName: "Qwen4 Q4",
            localURL: oldContainer.appendingPathComponent(Qwen4Catalog.udQ4KXLStorageDirectoryName),
            engine: .llamaCpp,
            capabilities: [],
            architecture: "qwen4exp",
            quantization: nil,
            parameterCount: 35,
            installedAt: Date(),
            validationState: .valid,
            downloadBytes: Qwen4Catalog.udQ4KXLTotalBytes
        )
        XCTAssertEqual(
            ModelDownloadCenter.reconciledDestination(for: q4Record).lastPathComponent,
            Qwen4Catalog.udQ4KXLStorageDirectoryName
        )
        #endif
    }

    func test_systemSnapshotAdmissionCeilingRespectsDeviceClassAndEntitlement() {
        // 8 GB iPhone stays capped at 6.2 GB even with the entitlement.
        XCTAssertEqual(
            SystemSnapshot.admissionCeiling(
                totalRAM: 8_000_000_000, isPhone: true, hasIncreasedMemoryEntitlement: true
            ),
            MemoryAdvisor.maximumIPhoneProcessCeiling
        )
        // 12 GB iPhone gets 8.5 GB with the entitlement, 6.2 GB without.
        XCTAssertEqual(
            SystemSnapshot.admissionCeiling(
                totalRAM: 12_000_000_000, isPhone: true, hasIncreasedMemoryEntitlement: true
            ),
            MemoryAdvisor.maximumHighMemoryIPhoneProcessCeiling
        )
        XCTAssertEqual(
            SystemSnapshot.admissionCeiling(
                totalRAM: 12_000_000_000, isPhone: true, hasIncreasedMemoryEntitlement: false
            ),
            MemoryAdvisor.maximumIPhoneProcessCeiling
        )
        // Mac uses physical RAM minus OS reserve regardless of provisioning profile.
        XCTAssertEqual(
            SystemSnapshot.admissionCeiling(
                totalRAM: 36_000_000_000, isPhone: false, hasIncreasedMemoryEntitlement: false
            ),
            34_500_000_000
        )
    }

    func test_moeCacheTelemetryLineFilterMatchesInitAndTeardownOnly() {
        XCTAssertTrue(LlamaCppVLM.isMoECacheTelemetryLine(
            "llama_moe_cache: MTL0: hits = 120, misses = 30 (0 on the CPU), hit rate = 80.00%, uploaded = 140.00 MiB"
        ))
        XCTAssertTrue(LlamaCppVLM.isMoECacheTelemetryLine(
            "moe_cache_reader: reading the uploaded experts with direct I/O, 4 threads, 2 pinned slots of 16 MiB per device"
        ))
        XCTAssertTrue(LlamaCppVLM.isMoECacheTelemetryLine(
            "impl:       MTL0 MoE cache size =  2048.00 MiB for 18000.00 MiB of host experts, 0% of the misses on the CPU"
        ))
        XCTAssertTrue(LlamaCppVLM.isMoECacheTelemetryLine(
            "impl: 18.00 GiB of mmap'd host experts, 5.20 GiB of memory available, direct I/O enabled"
        ))
        XCTAssertFalse(LlamaCppVLM.isMoECacheTelemetryLine("impl: some unrelated internal message"))
        XCTAssertFalse(LlamaCppVLM.isMoECacheTelemetryLine("user prompt text mentioning llama_moe_cache"))
    }

    @MainActor
    func test_qwen4NVFP4CheckIfReadySucceedsWithoutLicenseOrReadme() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("qwen4-ready-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let downloader = HFModelDownloadManager(
            repoID: Qwen4Catalog.nvfp4Q8TRepoID,
            destination: dir,
            branch: Qwen4Catalog.nvfp4Q8TLESRevision,
            fileAllowlist: Qwen4Catalog.nvfp4Q8TLESFilenames + ["LICENSE", "README.md"]
        )

        // Missing shards stay idle.
        for name in Qwen4Catalog.nvfp4Q8TLESFilenames.dropLast() {
            try Data("shard".utf8).write(to: dir.appendingPathComponent(name))
        }
        downloader.checkIfReady()
        XCTAssertEqual(downloader.state, .idle)

        // All 6 shards present — even with no LICENSE or README.md — must report `.ready`.
        if let last = Qwen4Catalog.nvfp4Q8TLESFilenames.last {
            try Data("shard".utf8).write(to: dir.appendingPathComponent(last))
        }
        downloader.checkIfReady()
        XCTAssertEqual(downloader.state, .ready)
        XCTAssertEqual(downloader.totalBytes, Int64(Qwen4Catalog.nvfp4Q8TLESFilenames.count * 5))
    }

    func test_optionalAllowlistMetadataRulesCoverCommonDocNames() {
        XCTAssertTrue(HFModelDownloadManager.isOptionalAllowlistMetadataRule("LICENSE"))
        XCTAssertTrue(HFModelDownloadManager.isOptionalAllowlistMetadataRule("LICENSE.md"))
        XCTAssertTrue(HFModelDownloadManager.isOptionalAllowlistMetadataRule("README"))
        XCTAssertTrue(HFModelDownloadManager.isOptionalAllowlistMetadataRule("README.md"))
        XCTAssertTrue(HFModelDownloadManager.isOptionalAllowlistMetadataRule("docs/README.txt"))
        XCTAssertFalse(HFModelDownloadManager.isOptionalAllowlistMetadataRule("model-00001-of-00002.gguf"))
        XCTAssertFalse(HFModelDownloadManager.isOptionalAllowlistMetadataRule("model.safetensors"))
        XCTAssertFalse(HFModelDownloadManager.isOptionalAllowlistMetadataRule("LICENSE/")) // directory rule
    }

    @MainActor
    func test_optionalDocsCountTowardReadyTotalButNeverGateReadiness() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("optional-docs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let weights = Data(repeating: 0x11, count: 16)
        let readme = Data(repeating: 0x22, count: 4)
        try weights.write(to: dir.appendingPathComponent("model.gguf"))

        let downloader = HFModelDownloadManager(
            repoID: "local/optional-doc-demo",
            destination: dir,
            branch: "main",
            fileAllowlist: ["model.gguf", "README.md", "LICENSE"]
        )

        // Required file present, optional docs missing → still ready, and the
        // recorded total matches only the file that exists.
        downloader.checkIfReady()
        XCTAssertEqual(downloader.state, .ready)
        XCTAssertEqual(downloader.totalBytes, Int64(weights.count))

        // Optional README that did land on disk is included in the ready total.
        try readme.write(to: dir.appendingPathComponent("README.md"))
        downloader.checkIfReady()
        XCTAssertEqual(downloader.state, .ready)
        XCTAssertEqual(downloader.totalBytes, Int64(weights.count + readme.count))
        XCTAssertEqual(downloader.downloadedBytes, downloader.totalBytes)
    }

    func test_directoryBelongsToRepoUsesSidecarWhenPresent() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("staged-identity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // No sidecar → legacy folder remains eligible.
        XCTAssertTrue(InstalledModelRegistry.directoryBelongsToRepo(root, repoID: "org/model-a"))

        // Matching sidecar → eligible (case-insensitive).
        try "org/Model-A".write(to: root.appendingPathComponent(".repoID"), atomically: true, encoding: .utf8)
        XCTAssertTrue(InstalledModelRegistry.directoryBelongsToRepo(root, repoID: "org/model-a"))

        // Different repository claiming the same folder name → collision rejected.
        XCTAssertFalse(InstalledModelRegistry.directoryBelongsToRepo(root, repoID: "other/model-a"))

        // Blank sidecar is treated as absent.
        try "  \n".write(to: root.appendingPathComponent(".repoID"), atomically: true, encoding: .utf8)
        XCTAssertTrue(InstalledModelRegistry.directoryBelongsToRepo(root, repoID: "other/model-a"))
    }
}
