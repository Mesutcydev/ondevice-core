import XCTest
@testable import IOSLocalLLM

final class LocalAIFoundationTests: XCTestCase {
    func testUTF8DecoderHoldsIncompleteMultibyteTail() {
        let decoder = UTF8StreamDecoder()

        XCTAssertEqual(decoder.append([0xC3]), "")
        XCTAssertEqual(decoder.append([0xA9]), "é")
        XCTAssertEqual(decoder.finish(), "")
    }

    func testStreamingCoordinatorSendsFirstTokenAndCoalescedPartial() async throws {
        let events = LockedEvents()
        let coordinator = StreamingResponseCoordinator(uiBufferIntervalMs: 10) { event in
            events.append(event)
        }

        await coordinator.start()
        await coordinator.appendToken("Hel")
        await coordinator.appendToken("lo")
        try await Task.sleep(nanoseconds: 30_000_000)
        await coordinator.finish(tokensPerSecond: 12, inputTokens: 2, outputTokens: 1)

        let snapshot = events.snapshot()
        XCTAssertEqual(snapshot.first, .started)
        XCTAssertTrue(snapshot.contains(.token("Hel")))
        XCTAssertTrue(snapshot.contains(.partialText("Hello")))
        XCTAssertTrue(snapshot.contains(.usage(tokensPerSecond: 12, inputTokens: 2, outputTokens: 1)))
        XCTAssertEqual(snapshot.last, .completed)
    }

    func testPIIRedactorRemovesObviousSensitiveStrings() {
        let input = """
        Email me at person@example.com with Bearer abcdefghijklmnopqrstuvwxyz123.
        Local callback: http://127.0.0.1:8080/private.
        """

        let redacted = PIIRedactor.redact(input)

        XCTAssertFalse(redacted.contains("person@example.com"))
        XCTAssertFalse(redacted.contains("abcdefghijklmnopqrstuvwxyz123"))
        XCTAssertFalse(redacted.contains("127.0.0.1"))
        XCTAssertTrue(redacted.contains("[REDACTED_EMAIL]"))
        XCTAssertTrue(redacted.contains("[REDACTED_BEARER_TOKEN]"))
        XCTAssertTrue(redacted.contains("[REDACTED_PRIVATE_URL]"))
    }

    func testGGUFPairRequiresMagicBytes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data("NOPE".utf8).write(to: dir.appendingPathComponent("model.gguf"))
        try Data("NOPE".utf8).write(to: dir.appendingPathComponent("mmproj-model.gguf"))
        XCTAssertFalse(LocalModelFileValidator.hasCompleteGGUFVLMPair(in: dir))
        XCTAssertFalse(ModelCacheProbe.isUsableModelDirectory(dir))

        try Data([0x47, 0x47, 0x55, 0x46, 0x03, 0x00]).write(to: dir.appendingPathComponent("model.gguf"))
        try Data([0x47, 0x47, 0x55, 0x46, 0x03, 0x00]).write(to: dir.appendingPathComponent("mmproj-model.gguf"))
        XCTAssertTrue(LocalModelFileValidator.hasCompleteGGUFVLMPair(in: dir))
        XCTAssertTrue(ModelCacheProbe.isUsableModelDirectory(dir))
    }

    func testShardedSafetensorsRequireEveryShard() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data("{}".utf8).write(to: dir.appendingPathComponent("config.json"))
        let index = #"{"weight_map":{"a":"model-00001-of-00002.safetensors","b":"model-00002-of-00002.safetensors"}}"#
        try Data(index.utf8).write(to: dir.appendingPathComponent("model.safetensors.index.json"))
        try Data([1, 2, 3]).write(to: dir.appendingPathComponent("model-00001-of-00002.safetensors"))

        XCTAssertFalse(ModelCacheProbe.isUsableModelDirectory(dir))

        try Data([4, 5, 6]).write(to: dir.appendingPathComponent("model-00002-of-00002.safetensors"))
        XCTAssertTrue(ModelCacheProbe.isUsableModelDirectory(dir))
    }

    // MARK: - GGUF Companion / Drafter Filtering (Layer A & Layer B)

    func testHybridRepoSelectsStandaloneGGUFAndDropsDrafterAndSafetensors() {
        let files: [HFModelDownloadManager.HFFileMeta] = [
            .init(path: "config.json", name: "config.json", size: 1_200),
            .init(path: "tokenizer.json", name: "tokenizer.json", size: 4_000_000),
            .init(path: "README.md", name: "README.md", size: 3_500),
            .init(path: "model.safetensors", name: "model.safetensors", size: 3_940_000_000),
            .init(path: "model.safetensors.index.json", name: "model.safetensors.index.json", size: 10_000),
            .init(path: "gguf/LFM3-1.7B-DSpark-loop-taps-Q8_0.gguf", name: "LFM3-1.7B-DSpark-loop-taps-Q8_0.gguf", size: 344_000_000),
            .init(path: "gguf/LFM3-1.7B-loop-8-11-Q8_0.gguf", name: "LFM3-1.7B-loop-8-11-Q8_0.gguf", size: 2_100_000_000),
        ]

        let selected = HFModelDownloadManager.selectingOneGGUFVariant(from: files)
        let paths = selected.map(\.path)

        XCTAssertEqual(
            paths,
            ["config.json", "tokenizer.json", "README.md", "gguf/LFM3-1.7B-loop-8-11-Q8_0.gguf"]
        )
        XCTAssertFalse(HFModelDownloadManager.containsOnlyCompanionGGUFs(allFiles: files, selectedFiles: selected))
    }

    func testRemoteVariantSelectionExcludesAuxiliaryAndMatchesSuffixProjector() {
        let files: [HFModelDownloadManager.HFFileMeta] = [
            .init(path: "README.md", name: "README.md", size: 1_000),
            .init(path: "imatrix.gguf", name: "imatrix.gguf", size: 5_000_000),
            .init(path: "Model-DFlash-Q4_K_M.gguf", name: "Model-DFlash-Q4_K_M.gguf", size: 200_000_000),
            .init(path: "Model-DFlash2-Q4_K_M.gguf", name: "Model-DFlash2-Q4_K_M.gguf", size: 200_000_000),
            .init(path: "Model-EAGLE3-Q4_K_M.gguf", name: "Model-EAGLE3-Q4_K_M.gguf", size: 200_000_000),
            .init(path: "Model-eagle-3-Q4_K_M.gguf", name: "Model-eagle-3-Q4_K_M.gguf", size: 200_000_000),
            .init(path: "Model-LiliCorr-Q4_K_M.gguf", name: "Model-LiliCorr-Q4_K_M.gguf", size: 200_000_000),
            .init(path: "Model-gemma4-assistant-Q4_K_M.gguf", name: "Model-gemma4-assistant-Q4_K_M.gguf", size: 200_000_000),
            .init(path: "Model-gemma-4-assistant-Q4_K_M.gguf", name: "Model-gemma-4-assistant-Q4_K_M.gguf", size: 200_000_000),
            .init(path: "Model-mmproj-Q8_0.gguf", name: "Model-mmproj-Q8_0.gguf", size: 120_000_000),
            .init(path: "Model-Q8_0.gguf", name: "Model-Q8_0.gguf", size: 2_000_000_000),
            .init(path: "Model-Q4_K_M.gguf", name: "Model-Q4_K_M.gguf", size: 1_200_000_000),
        ]

        let selected = HFModelDownloadManager.selectingOneGGUFVariant(from: files)
        XCTAssertEqual(selected.map(\.name), ["README.md", "Model-mmproj-Q8_0.gguf", "Model-Q4_K_M.gguf"])
    }

    func testRemoteVariantSelectionFalsePositiveSafetyAndDeprioritization() {
        // Standalone Eagle, imatrix-quantized, and DraftWriter models must stay selectable.
        for name in [
            "RWKV-5-Eagle-7B-Q4_K_M.gguf",
            "Model-imatrix-Q4_K_M.gguf",
            "DraftWriter-7B-Q4_K_M.gguf",
            "Draft-7B-Q4_K_M.gguf",
        ] {
            XCTAssertFalse(GGUFFileClassifier.isAuxiliaryName(name), "\(name) must not be hard-excluded")
            let files = [HFModelDownloadManager.HFFileMeta(path: name, name: name, size: 1_000_000)]
            let selected = HFModelDownloadManager.selectingOneGGUFVariant(from: files)
            XCTAssertEqual(selected.map(\.name), [name], "\(name) must remain selectable when standalone")
        }

        // Soft-deprioritized `draft` / `lora` / `adapter` loses to a primary GGUF even at equal quant and smaller size.
        let mixed: [HFModelDownloadManager.HFFileMeta] = [
            .init(path: "Model-draft-Q4_K_M.gguf", name: "Model-draft-Q4_K_M.gguf", size: 100_000_000),
            .init(path: "Model-lora-Q4_K_M.gguf", name: "Model-lora-Q4_K_M.gguf", size: 50_000_000),
            .init(path: "Model-Q8_0.gguf", name: "Model-Q8_0.gguf", size: 2_000_000_000),
        ]
        let selected = HFModelDownloadManager.selectingOneGGUFVariant(from: mixed)
        XCTAssertEqual(selected.map(\.name), ["Model-Q8_0.gguf"])
    }

    func testDrafterOnlyRepoGuardTriggersAndDoesNotBlockSafetensorsRepos() {
        let drafterOnly: [HFModelDownloadManager.HFFileMeta] = [
            .init(path: "README.md", name: "README.md", size: 1_000),
            .init(path: "config.json", name: "config.json", size: 800),
            .init(path: "LFM3-1.7B-DSpark-loop-taps-Q8_0.gguf", name: "LFM3-1.7B-DSpark-loop-taps-Q8_0.gguf", size: 344_000_000),
            .init(path: "mmproj-model-f16.gguf", name: "mmproj-model-f16.gguf", size: 120_000_000),
        ]
        let selectedDrafterOnly = HFModelDownloadManager.selectingOneGGUFVariant(from: drafterOnly)
        XCTAssertEqual(selectedDrafterOnly.map(\.path), ["README.md", "config.json"])
        XCTAssertTrue(HFModelDownloadManager.containsOnlyCompanionGGUFs(allFiles: drafterOnly, selectedFiles: selectedDrafterOnly))

        // If a repo ships MLX/safetensors weights plus a companion drafter GGUF, keep the safetensors weights.
        let safetensorsPlusDrafter: [HFModelDownloadManager.HFFileMeta] = [
            .init(path: "config.json", name: "config.json", size: 800),
            .init(path: "model.safetensors", name: "model.safetensors", size: 2_000_000_000),
            .init(path: "LFM3-1.7B-DSpark-Q8_0.gguf", name: "LFM3-1.7B-DSpark-Q8_0.gguf", size: 344_000_000),
        ]
        let selectedSafetensors = HFModelDownloadManager.selectingOneGGUFVariant(from: safetensorsPlusDrafter)
        XCTAssertEqual(selectedSafetensors.map(\.path), ["config.json", "model.safetensors"])
        XCTAssertFalse(HFModelDownloadManager.containsOnlyCompanionGGUFs(allFiles: safetensorsPlusDrafter, selectedFiles: selectedSafetensors))
    }

    func testShardedGGUFVariantKeepsAllPartsTogether() {
        let files: [HFModelDownloadManager.HFFileMeta] = [
            .init(path: "Q4_K_M/Model-Q4_K_M-00001-of-00002.gguf", name: "Model-Q4_K_M-00001-of-00002.gguf", size: 1_500_000_000),
            .init(path: "Q4_K_M/Model-Q4_K_M-00002-of-00002.gguf", name: "Model-Q4_K_M-00002-of-00002.gguf", size: 1_400_000_000),
            .init(path: "Q8_0/Model-Q8_0.gguf", name: "Model-Q8_0.gguf", size: 5_000_000_000),
        ]
        let selected = HFModelDownloadManager.selectingOneGGUFVariant(from: files)
        XCTAssertEqual(
            selected.map(\.path),
            ["Q4_K_M/Model-Q4_K_M-00001-of-00002.gguf", "Q4_K_M/Model-Q4_K_M-00002-of-00002.gguf"]
        )
    }

    @MainActor
    func testBinaryGGUFHeaderRejectsRenamedNonStandaloneCompanionFiles() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Renamed dflash drafter (no keyword in filename, sorts alphabetically before real model).
        let renamedDrafter = dir.appendingPathComponent("aaa-Q4_K_M.gguf")
        try makeGGUFv3Header(kvPairs: [
            ("general.block_count", .uint32(16)),
            ("general.architecture", .string("dflash")),
        ]).write(to: renamedDrafter)

        let renamedAdapter = dir.appendingPathComponent("aab-Q4_K_M.gguf")
        try makeGGUFv3Header(kvPairs: [
            ("general.architecture", .string("llama")),
            ("general.type", .string("adapter")),
        ]).write(to: renamedAdapter)

        let suffixProjector = dir.appendingPathComponent("LFM3-mmproj-Q8_0.gguf")
        try makeGGUFv3Header(kvPairs: [
            ("general.architecture", .string("clip")),
        ]).write(to: suffixProjector)

        // With config.json and ONLY non-standalone companion GGUFs, directory must NOT validate as ready.
        try Data("{}".utf8).write(to: dir.appendingPathComponent("config.json"))
        XCTAssertNil(LocalModelFileValidator.ggufLLM(in: dir))
        XCTAssertFalse(LocalModelFileValidator.hasValidGGUFTextModel(in: dir))
        XCTAssertFalse(LocalModelFileValidator.validateModelRoot(dir).isSupported)
        XCTAssertFalse(HFModelDownloadManager.looksReady(in: dir))

        // Suffix projector still resolves via ggufProjector despite general.architecture = "clip".
        XCTAssertEqual(LocalModelFileValidator.ggufProjector(in: dir)?.lastPathComponent, "LFM3-mmproj-Q8_0.gguf")

        // Adding a real standalone LLM makes the directory valid and picks it over the renamed drafter/adapter.
        let realLLM = dir.appendingPathComponent("LFM3-1.7B-loop-8-11-Q8_0.gguf")
        try makeGGUFv3Header(kvPairs: [
            ("general.architecture", .string("lfm3")),
            ("general.type", .string("model")),
        ]).write(to: realLLM)

        // Even with an unsatisfied safetensors index left behind from a hybrid repo, standalone GGUF takes precedence.
        let index = #"{"weight_map":{"a":"missing-00001-of-00002.safetensors"}}"#
        try Data(index.utf8).write(to: dir.appendingPathComponent("model.safetensors.index.json"))

        XCTAssertEqual(LocalModelFileValidator.ggufLLM(in: dir)?.lastPathComponent, "LFM3-1.7B-loop-8-11-Q8_0.gguf")
        XCTAssertTrue(LocalModelFileValidator.hasValidGGUFTextModel(in: dir))
        XCTAssertTrue(LocalModelFileValidator.hasCompleteGGUFVLMPair(in: dir))
        XCTAssertTrue(LocalModelFileValidator.validateModelRoot(dir).isSupported)
        XCTAssertTrue(HFModelDownloadManager.looksReady(in: dir))
    }

    private enum GGUFTestValue {
        case uint32(UInt32)
        case string(String)
    }

    private func makeGGUFv3Header(kvPairs: [(String, GGUFTestValue)]) -> Data {
        var data = Data([0x47, 0x47, 0x55, 0x46]) // "GGUF"
        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendU64(_ v: UInt64) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendStr(_ s: String) {
            let bytes = Data(s.utf8)
            appendU64(UInt64(bytes.count))
            data.append(bytes)
        }
        appendU32(3)                    // version = 3
        appendU64(0)                    // tensor_count = 0
        appendU64(UInt64(kvPairs.count))
        for (key, value) in kvPairs {
            appendStr(key)
            switch value {
            case .uint32(let n):
                appendU32(4)            // GGUF_TYPE_UINT32
                appendU32(n)
            case .string(let s):
                appendU32(8)            // GGUF_TYPE_STRING
                appendStr(s)
            }
        }
        return data
    }

    func testPendingIndexQueueProcessesOnlyWhenPolicyAllows() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("queue.json")
        let docURL = dir.appendingPathComponent("doc.txt")
        try Data("hello".utf8).write(to: docURL)

        let processed = LockedStrings()
        let blocked = PendingIndexQueue(
            storeURL: storeURL,
            policyProvider: {
                PendingIndexPolicySnapshot(
                    canProcessBulkIngestion: false,
                    blockedReason: "testing"
                )
            },
            processor: { job in
                processed.append(job.documentID)
            }
        )
        try await blocked.enqueue(documentURL: docURL, documentID: "doc-1")
        let blockedCount = try await blocked.processNextBatch(limit: 1)
        XCTAssertEqual(blockedCount, 0)
        XCTAssertEqual(processed.snapshot(), [])

        let allowed = PendingIndexQueue(
            storeURL: storeURL,
            policyProvider: { .allowed },
            processor: { job in
                processed.append(job.documentID)
            }
        )
        let allowedCount = try await allowed.processNextBatch(limit: 1)
        XCTAssertEqual(allowedCount, 1)
        XCTAssertEqual(processed.snapshot(), ["doc-1"])
        let pending = await allowed.pendingJobs()
        XCTAssertTrue(pending.isEmpty)
    }

    // MARK: - Local model folder import & external storage safety

    func testFolderImportCopyFiltersMacOSJunkAndPreservesNestedShards() throws {
        let fm = FileManager.default
        let src = try makeTempDir().appendingPathComponent("Qwen3.5-9B-External", isDirectory: true)
        let dst = try makeTempDir().appendingPathComponent("local_Qwen3.5-9B-External", isDirectory: true)
        defer {
            try? fm.removeItem(at: src.deletingLastPathComponent())
            try? fm.removeItem(at: dst.deletingLastPathComponent())
        }

        let nested = src.appendingPathComponent("UD-IQ1_S", isDirectory: true)
        let macosx = src.appendingPathComponent("__MACOSX", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try fm.createDirectory(at: macosx, withIntermediateDirectories: true)

        let magic = Data([0x47, 0x47, 0x55, 0x46, 0x03, 0x00])
        try magic.write(to: nested.appendingPathComponent("model-00001-of-00002.gguf"))
        try magic.write(to: nested.appendingPathComponent("model-00002-of-00002.gguf"))
        // External-drive AppleDouble / Finder junk must be skipped.
        try Data("appledouble".utf8).write(to: nested.appendingPathComponent("._model-00001-of-00002.gguf"))
        try Data("ds".utf8).write(to: src.appendingPathComponent(".DS_Store"))
        try Data("mac".utf8).write(to: macosx.appendingPathComponent("junk.gguf"))

        XCTAssertTrue(LocalModelImportService.isLikelyDirectory(src))
        try LocalModelImportService.copyDirectoryFilteringJunk(from: src, to: dst, displayName: "Qwen3.5-9B-External")

        XCTAssertTrue(fm.fileExists(atPath: dst.appendingPathComponent("UD-IQ1_S/model-00001-of-00002.gguf").path))
        XCTAssertTrue(fm.fileExists(atPath: dst.appendingPathComponent("UD-IQ1_S/model-00002-of-00002.gguf").path))
        XCTAssertFalse(fm.fileExists(atPath: dst.appendingPathComponent("UD-IQ1_S/._model-00001-of-00002.gguf").path))
        XCTAssertFalse(fm.fileExists(atPath: dst.appendingPathComponent(".DS_Store").path))
        XCTAssertFalse(fm.fileExists(atPath: dst.appendingPathComponent("__MACOSX").path))
        XCTAssertTrue(LocalModelFileValidator.hasValidGGUFTextModel(in: dst))
    }

    func testFolderImportCopyFailsClearlyOnICloudPlaceholder() throws {
        let fm = FileManager.default
        let src = try makeTempDir()
        let dst = try makeTempDir().appendingPathComponent("out", isDirectory: true)
        defer {
            try? fm.removeItem(at: src)
            try? fm.removeItem(at: dst.deletingLastPathComponent())
        }
        try Data("stub".utf8).write(to: src.appendingPathComponent(".model.safetensors.icloud"))

        XCTAssertThrowsError(
            try LocalModelImportService.copyDirectoryFilteringJunk(from: src, to: dst, displayName: "TestModel")
        ) { error in
            let ns = error as NSError
            XCTAssertEqual(ns.domain, "LocalImport")
            XCTAssertEqual(ns.code, -10)
            XCTAssertTrue(ns.localizedDescription.contains("iCloud"))
        }
    }

    func testResolveUniqueDestinationWorksThroughSymlinkedRootBeforeHFModelsExists() throws {
        let fm = FileManager.default
        let realBase = try makeTempDir()
        let linkParent = try makeTempDir()
        let symlinkBase = linkParent.appendingPathComponent("var-link", isDirectory: true)
        try fm.createSymbolicLink(at: symlinkBase, withDestinationURL: realBase)
        defer {
            try? fm.removeItem(at: realBase)
            try? fm.removeItem(at: linkParent)
        }

        let hfModelsRoot = symlinkBase.appendingPathComponent("HFModels", isDirectory: true)
        XCTAssertFalse(fm.fileExists(atPath: hfModelsRoot.path))

        let first = try LocalModelImportService.resolveUniqueDestination(
            cleanedName: "Qwen3.5-9B",
            under: hfModelsRoot
        )
        XCTAssertEqual(first.folderName, "local_Qwen3.5-9B")
        try fm.createDirectory(at: first.url, withIntermediateDirectories: true)

        let second = try LocalModelImportService.resolveUniqueDestination(
            cleanedName: "Qwen3.5-9B",
            under: hfModelsRoot
        )
        XCTAssertEqual(second.folderName, "local_Qwen3.5-9B-2")
    }

    @MainActor
    func testLooksReadyIgnoresHiddenAppleDoubleSafetensors() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data("{}".utf8).write(to: dir.appendingPathComponent("config.json"))
        try Data(repeating: 0xAB, count: 4_096).write(to: dir.appendingPathComponent("._model.safetensors"))

        XCTAssertFalse(HFModelDownloadManager.looksReady(in: dir))

        try Data(repeating: 0xCD, count: 64).write(to: dir.appendingPathComponent("model.safetensors"))
        XCTAssertTrue(HFModelDownloadManager.looksReady(in: dir))
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalAIFoundationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private final class LockedEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [TokenEvent] = []

    func append(_ event: TokenEvent) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }

    func snapshot() -> [TokenEvent] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

private final class LockedStrings: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    func append(_ value: String) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}
