import Foundation

// MARK: - GGUFFileClassifier

/// Pure-Foundation classifier for GGUF files on disk and in remote Hugging Face
/// listings. Distinguishes standalone LLMs from companion artifacts (speculative
/// drafters like DSpark / DFlash / EAGLE-3 / LiliCorr, vision projectors, LoRA
/// adapters, and imatrix calibration tables).
enum GGUFFileClassifier {
    struct HeaderMetadata: Equatable {
        let architecture: String?
        let type: String?
        var tensorCount: UInt64 = 0
        var splitNo: UInt32? = nil
        var splitCount: UInt32? = nil
    }

    struct SplitInfo: Equatable, Sendable {
        let stem: String
        let index: Int
        let count: Int
    }

    /// Parses GGUF split shard suffixes (`<stem>-00001-of-00002.gguf`).
    static func splitInfo(for filename: String) -> SplitInfo? {
        let lower = filename.lowercased()
        guard lower.hasSuffix(".gguf") else { return nil }
        let pattern = #"^(.+)-(\d{5})-of-(\d{5})\.gguf$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: filename, range: NSRange(filename.startIndex..., in: filename)),
              match.numberOfRanges == 4,
              let stemRange = Range(match.range(at: 1), in: filename),
              let idxRange = Range(match.range(at: 2), in: filename),
              let cntRange = Range(match.range(at: 3), in: filename),
              let index = Int(filename[idxRange]),
              let count = Int(filename[cntRange]),
              count >= 2, index >= 1, index <= count
        else { return nil }
        return SplitInfo(stem: String(filename[stemRange]), index: index, count: count)
    }

    static func isNonPrimarySplitShard(_ filename: String) -> Bool {
        guard let info = splitInfo(for: filename) else { return false }
        return info.index != 1
    }

    static func isProjectorName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.hasPrefix("mmproj") { return true }
        return nameTokens(lower).contains("mmproj")
    }

    static func isAuxiliaryName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if isProjectorName(lower) || lower == "imatrix.gguf" { return true }
        let tokens = nameTokens(lower)
        // Sidecar MTP drafters (`mtp-Qwen4-...`), standalone PLE tables
        // (`ple-Qwen4-...`), engram tables (`...-engram-...`), and calibration
        // tables (`imatrix-...`, `...-imatrix.gguf`) are never standalone LLMs.
        // Note: `Model-imatrix-Q4_K_M.gguf` and `...-AD-IQ2_XS-PLE-00001-of-00002.gguf`
        // remain selectable because `imatrix`/`ple` is not a sidecar prefix/suffix.
        if tokens.first == "mtp" || tokens.first == "ple" { return true }
        if tokens.first == "imatrix" || tokens.last == "imatrix" { return true }
        if tokens.contains("engram") { return true }
        if splitInfo(for: lower) == nil, isStandalonePLETableName(tokens) { return true }
        let auxiliary: Set<String> = ["dspark", "dflash", "dflash2", "eagle3", "lilicorr"]
        if tokens.contains(where: auxiliary.contains) { return true }
        return containsSequence(tokens, ["eagle", "3"])
            || containsSequence(tokens, ["gemma4", "assistant"])
            || containsSequence(tokens, ["gemma", "4", "assistant"])
    }

    /// Catches standalone replacement PLE tables such as
    /// `Qwen4-35B-A3B-PLE-Q1_0.gguf` / `Qwen4-35B-A3B-PLE-Q4.gguf` while keeping
    /// full models whose names mention PLE after their quant (`...-IQ2_XS-PLE-...`).
    private static func isStandalonePLETableName(_ tokens: [String]) -> Bool {
        guard let pleIndex = tokens.firstIndex(of: "ple"), pleIndex + 1 < tokens.count else {
            return false
        }
        let quantPrefix: (String) -> Bool = { tok in
            tok == "bf16" || tok == "f16" || tok == "fp16" || tok == "f32"
                || (tok.hasPrefix("q") && tok.dropFirst().first?.isNumber == true)
                || (tok.hasPrefix("iq") && tok.dropFirst(2).first?.isNumber == true)
                || (tok.hasPrefix("tq") && tok.dropFirst(2).first?.isNumber == true)
        }
        let hasQuantBefore = tokens[..<pleIndex].contains(where: quantPrefix)
        let hasQuantAfter = quantPrefix(tokens[pleIndex + 1])
        return !hasQuantBefore && hasQuantAfter
    }

    static func isDeprioritizedName(_ name: String) -> Bool {
        let tokens = nameTokens(name.lowercased())
        let deprioritized: Set<String> = ["draft", "drafter", "lora", "adapter"]
        return tokens.contains(where: deprioritized.contains)
    }

    static func isNonStandaloneArchitecture(_ architecture: String) -> Bool {
        switch architecture.lowercased() {
        case "dflash", "eagle3", "gemma4-assistant", "clip":
            return true
        default:
            return false
        }
    }

    static func isNonStandaloneType(_ type: String) -> Bool {
        switch type.lowercased() {
        case "adapter", "imatrix":
            return true
        default:
            return false
        }
    }

    static func isValidStandaloneLLM(_ url: URL) -> Bool {
        guard isValidGGUFMagic(url),
              !isAuxiliaryName(url.lastPathComponent),
              !isNonPrimarySplitShard(url.lastPathComponent) else { return false }
        if let meta = headerMetadata(at: url) {
            if let splitNo = meta.splitNo, splitNo > 0 { return false }
            if let arch = meta.architecture, isNonStandaloneArchitecture(arch) { return false }
            if let type = meta.type, isNonStandaloneType(type) { return false }
        }
        return true
    }

    static func isValidGGUFMagic(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4), data.count == 4 else { return false }
        return data == Data([0x47, 0x47, 0x55, 0x46]) // "GGUF"
    }

    /// Reads `general.architecture` and `general.type` from the first 64 KB of
    /// a GGUF v2/v3 file. Returns `nil` for magic-only stubs or malformed headers.
    static func headerMetadata(at url: URL) -> HeaderMetadata? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 65_536), data.count >= 24 else { return nil }
        guard data[0] == 0x47, data[1] == 0x47, data[2] == 0x55, data[3] == 0x46 else { return nil }

        func readU32(_ offset: Int) -> UInt32? {
            guard offset >= 0, offset <= data.count - 4 else { return nil }
            return UInt32(data[offset])
                | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16)
                | (UInt32(data[offset + 3]) << 24)
        }
        func readU64(_ offset: Int) -> UInt64? {
            guard let lo = readU32(offset), let hi = readU32(offset + 4) else { return nil }
            return UInt64(lo) | (UInt64(hi) << 32)
        }
        func readString(_ offset: inout Int) -> String? {
            guard let rawLen = readU64(offset), rawLen <= UInt64(data.count) else { return nil }
            let len = Int(rawLen)
            offset += 8
            guard offset <= data.count - len else { return nil }
            let str = String(decoding: data[offset..<(offset + len)], as: UTF8.self)
            offset += len
            return str
        }
        func scalarWidth(_ t: UInt32) -> Int? {
            switch t {
            case 0, 1, 7: return 1
            case 2, 3: return 2
            case 4, 5, 6: return 4
            case 10, 11, 12: return 8
            default: return nil
            }
        }
        func skipValue(_ t: UInt32, _ offset: inout Int) -> Bool {
            if let w = scalarWidth(t) {
                guard offset <= data.count - w else { return false }
                offset += w
                return true
            }
            if t == 8 { return readString(&offset) != nil }
            if t == 9 {
                guard let elemType = readU32(offset), let count = readU64(offset + 4) else { return false }
                offset += 12
                if let w = scalarWidth(elemType) {
                    let (bytes, overflow) = count.multipliedReportingOverflow(by: UInt64(w))
                    guard !overflow, bytes <= UInt64(data.count - offset) else { return false }
                    offset += Int(bytes)
                    return true
                }
                guard count <= 256 else { return false }
                for _ in 0..<Int(count) {
                    guard skipValue(elemType, &offset) else { return false }
                }
                return true
            }
            return false
        }

        guard let version = readU32(4), version == 2 || version == 3,
              let tensorCount = readU64(8),
              let kvCount = readU64(16) else { return nil }
        var offset = 24
        var architecture: String?
        var type: String?
        var splitNo: UInt32?
        var splitCount: UInt32?
        func readUnsignedInt(_ t: UInt32, _ off: inout Int) -> UInt32? {
            switch t {
            case 2: // UINT16
                guard off <= data.count - 2 else { return nil }
                let v = UInt32(data[off]) | (UInt32(data[off + 1]) << 8)
                off += 2
                return v
            case 4: // UINT32
                guard let v = readU32(off) else { return nil }
                off += 4
                return v
            case 5: // INT32
                guard let raw = readU32(off) else { return nil }
                let signed = Int32(bitPattern: raw)
                off += 4
                return signed >= 0 ? UInt32(signed) : nil
            default:
                return nil
            }
        }
        for _ in 0..<Int(min(kvCount, 256)) {
            guard let key = readString(&offset), let valueType = readU32(offset) else { break }
            offset += 4
            if key == "general.architecture", valueType == 8 {
                guard let value = readString(&offset) else { break }
                architecture = value
            } else if key == "general.type", valueType == 8 {
                guard let value = readString(&offset) else { break }
                type = value
            } else if key == "split.no", let v = readUnsignedInt(valueType, &offset) {
                splitNo = v
            } else if key == "split.count", let v = readUnsignedInt(valueType, &offset) {
                splitCount = v
            } else {
                guard skipValue(valueType, &offset) else { break }
            }
            if architecture != nil && type != nil && splitNo != nil && splitCount != nil { break }
        }
        guard architecture != nil || type != nil || splitNo != nil || splitCount != nil else { return nil }
        return HeaderMetadata(
            architecture: architecture,
            type: type,
            tensorCount: tensorCount,
            splitNo: splitNo,
            splitCount: splitCount
        )
    }

    /// Lower rank means higher preference when choosing a single quantization
    /// variant on iOS (`Q4_K_M` → `Q4_0` → … → `Q8_0` → FP16/FP32).
    static func quantRank(for name: String) -> Int {
        let lower = name.lowercased()
        let stem = lower.hasSuffix(".gguf") ? String(lower.dropLast(5)) : lower
        let parts = Set(stem.split { $0 == "-" || $0 == "." || $0 == "/" || $0 == " " }.map(String.init))
        let ordered: [(String, Int)] = [
            ("q4_k_m", 0), ("q4_0", 1), ("iq4_xs", 2), ("iq4_nl", 3),
            ("q4_k_s", 4), ("q4_k_xl", 5), ("q4_k_l", 6), ("q4_k", 7), ("q4_1", 8),
            ("q5_k_m", 9), ("q5_k_s", 10), ("q5_k_xl", 11), ("q5_k_l", 12), ("q5_0", 13), ("q5_1", 14),
            ("q3_k_l", 15), ("q3_k_m", 16), ("q3_k_xl", 17), ("q3_k_s", 18),
            ("iq3_m", 19), ("iq3_s", 20), ("iq3_xxs", 21),
            ("q6_k", 22), ("q6_k_xl", 23),
            ("q8_0", 24), ("q8_k_xl", 25), ("q8_1", 26),
            ("q2_k", 27), ("q2_k_xl", 28), ("iq2_m", 29), ("iq2_s", 30), ("iq2_xs", 31), ("iq2_xxs", 32),
            ("iq1_m", 33), ("iq1_s", 34),
            ("bf16", 35), ("f16", 36), ("fp16", 36), ("f32", 37), ("fp32", 37),
        ]
        for (marker, rank) in ordered where parts.contains(marker) {
            return rank
        }
        let normalized = stem.replacingOccurrences(of: "-", with: "_")
        for (marker, rank) in ordered {
            if normalized == marker
                || normalized.hasSuffix("_" + marker)
                || normalized.contains("_" + marker + "_") {
                return rank
            }
        }
        return 100
    }

    /// Lower rank means higher preference when choosing a vision projector
    /// (`Q8_0` → `F16` → `BF16` → 4-bit → other → `F32`).
    static func projectorRank(for name: String) -> Int {
        let lower = name.lowercased()
        let stem = lower.hasSuffix(".gguf") ? String(lower.dropLast(5)) : lower
        let parts = Set(stem.split { $0 == "-" || $0 == "." || $0 == "/" || $0 == " " }.map(String.init))
        let ordered: [(String, Int)] = [
            ("q8_0", 0), ("f16", 1), ("fp16", 1), ("bf16", 2),
            ("q4_k_m", 3), ("q4_0", 4), ("f32", 6), ("fp32", 6),
        ]
        for (marker, rank) in ordered where parts.contains(marker) {
            return rank
        }
        let normalized = stem.replacingOccurrences(of: "-", with: "_")
        for (marker, rank) in ordered {
            if normalized == marker
                || normalized.hasSuffix("_" + marker)
                || normalized.contains("_" + marker + "_") {
                return rank
            }
        }
        return 5
    }

    /// True for non-GGUF weight artifacts (PyTorch / MLX / ONNX / shard indexes)
    /// that should be dropped from hybrid repos once a standalone GGUF is chosen.
    static func isNonGGUFWeightFile(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower == "model.safetensors.index.json" || lower == "pytorch_model.bin.index.json" {
            return true
        }
        let extensions = [
            ".safetensors", ".bin", ".npz", ".pt", ".pth",
            ".ckpt", ".onnx", ".h5", ".msgpack",
        ]
        return extensions.contains { lower.hasSuffix($0) }
    }

    private static func nameTokens(_ name: String) -> [String] {
        let stem = name.hasSuffix(".gguf") ? String(name.dropLast(5)) : name
        return stem.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
    }

    private static func containsSequence(_ tokens: [String], _ seq: [String]) -> Bool {
        guard !seq.isEmpty, tokens.count >= seq.count else { return false }
        for i in 0...(tokens.count - seq.count) {
            if Array(tokens[i..<(i + seq.count)]) == seq { return true }
        }
        return false
    }
}

// MARK: - LocalModelFileValidator

enum LocalModelFileValidator {
    struct ValidationResult: Equatable {
        var isSupported: Bool
        var failures: [String]

        static let supported = ValidationResult(isSupported: true, failures: [])
    }

    static func validateModelRoot(_ dir: URL) -> ValidationResult {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir),
              isDir.boolValue else {
            return .init(isSupported: false, failures: ["Directory does not exist."])
        }

        if hasCompleteGGUFVLMPair(in: dir) || hasValidGGUFTextModel(in: dir) {
            return .supported
        }

        guard let files = recursiveFiles(in: dir) else {
            return .init(isSupported: false, failures: ["Could not enumerate model directory."])
        }

        let names = Set(files.map(\.lastPathComponent))
        let hasConfig = names.contains("config.json") || names.contains("model_index.json")
        let hasTokenizer = names.contains("tokenizer.json")
            || names.contains("tokenizer_config.json")
            || names.contains("vocab.json")
        let weightFiles = files.filter { isRecognizedWeightFile($0.lastPathComponent) }
        guard hasConfig || hasTokenizer else {
            return .init(isSupported: false, failures: ["Missing config.json or tokenizer companion file."])
        }
        guard !weightFiles.isEmpty else {
            return .init(isSupported: false, failures: ["Missing model weights."])
        }
        let emptyWeights = weightFiles.filter { !isNonEmptyFile($0) }
        guard emptyWeights.isEmpty else {
            return .init(
                isSupported: false,
                failures: emptyWeights.map { "\($0.lastPathComponent) is empty." }
            )
        }
        if let shardFailure = validateSafetensorShards(in: dir, files: files) {
            return .init(isSupported: false, failures: [shardFailure])
        }
        return .supported
    }

    /// True when `dir` holds a model the MLX/safetensors **text** loader can
    /// actually load. Stricter than `validateModelRoot` on purpose: the
    /// swift-transformers `Hub.loadConfig` path hard-requires `tokenizer.json`
    /// and throws `configurationMissing("tokenizer.json")` without it — even
    /// when `config.json`, `tokenizer_config.json`, and weights are all present.
    /// `validateModelRoot` deliberately accepts a `tokenizer_config.json` /
    /// `vocab.json` companion as "has a tokenizer", so a snapshot missing only
    /// `tokenizer.json` passed as usable and was then loaded as a LOCAL
    /// directory (giving the loader no chance to fetch the missing file) — the
    /// "Qwen3-4B failed to load: Required configuration file missing:
    /// tokenizer.json" regression. GGUF models embed their tokenizer, so
    /// they're exempt. Callers that resolve a *pre-staged* MLX text model must
    /// use this, not the generic validator, so a tokenizer-less dir is rejected
    /// and the loader falls back to the repo-id config (HubApi then re-fetches
    /// only the missing file).
    static func isUsableMLXTextModelDirectory(_ dir: URL) -> Bool {
        guard validateModelRoot(dir).isSupported else { return false }
        if hasValidGGUFTextModel(in: dir) { return true }  // GGUF embeds its tokenizer
        guard let files = recursiveFiles(in: dir) else { return false }
        let names = Set(files.map { $0.lastPathComponent.lowercased() })
        return names.contains("tokenizer.json")
    }

    static func hasCompleteGGUFVLMPair(in dir: URL) -> Bool {
        ggufLLM(in: dir) != nil && ggufProjector(in: dir) != nil
    }

    /// Best standalone LLM-weights GGUF anywhere under `dir`, or nil.
    /// Excludes companion artifacts (projectors, speculative drafters such as
    /// DSpark/DFlash/EAGLE-3/LiliCorr/MTP, standalone PLE/engram tables,
    /// adapters, imatrix) by both filename and GGUF header metadata. For split
    /// GGUFs (`-00001-of-00002.gguf`), selects shard 1 only when every sibling
    /// shard is present and valid. Single source of truth for readiness probes
    /// and the llama.cpp loader so they can never disagree.
    static func ggufLLM(in dir: URL) -> URL? {
        guard let files = recursiveFiles(in: dir) else { return nil }
        let candidates = files.filter { url in
            url.pathExtension.lowercased() == "gguf"
                && !GGUFFileClassifier.isAuxiliaryName(url.lastPathComponent)
                && !GGUFFileClassifier.isNonPrimarySplitShard(url.lastPathComponent)
        }
        let sorted = candidates.sorted { lhs, rhs in
            let lName = lhs.lastPathComponent
            let rName = rhs.lastPathComponent
            let lKey = (
                GGUFFileClassifier.isDeprioritizedName(lName) ? 1 : 0,
                GGUFFileClassifier.quantRank(for: lName),
                lName.lowercased()
            )
            let rKey = (
                GGUFFileClassifier.isDeprioritizedName(rName) ? 1 : 0,
                GGUFFileClassifier.quantRank(for: rName),
                rName.lowercased()
            )
            return lKey < rKey
        }
        return sorted.first { url in
            GGUFFileClassifier.isValidStandaloneLLM(url) && hasCompleteSplitSet(for: url)
        }
    }

    /// All shard URLs belonging to `primaryURL` in shard order (`[primaryURL]`
    /// for a single-file GGUF).
    static func ggufShards(for primaryURL: URL) -> [URL] {
        guard let info = GGUFFileClassifier.splitInfo(for: primaryURL.lastPathComponent),
              info.index == 1 else {
            return [primaryURL]
        }
        let parent = primaryURL.deletingLastPathComponent()
        let siblings = (try? FileManager.default.contentsOfDirectory(
            at: parent,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var byIndex: [Int: URL] = [1: primaryURL]
        for sibling in siblings {
            if let sibInfo = GGUFFileClassifier.splitInfo(for: sibling.lastPathComponent),
               sibInfo.count == info.count,
               sibInfo.stem.caseInsensitiveCompare(info.stem) == .orderedSame {
                byIndex[sibInfo.index] = sibling
            }
        }
        return (1...info.count).compactMap { byIndex[$0] }
    }

    static func hasCompleteSplitSet(for primaryURL: URL) -> Bool {
        guard let info = GGUFFileClassifier.splitInfo(for: primaryURL.lastPathComponent) else {
            return true
        }
        guard info.index == 1 else { return false }
        let shards = ggufShards(for: primaryURL)
        return shards.count == info.count && shards.allSatisfy(isValidGGUFFile)
    }

    /// Missing sibling shard filenames when a directory holds an incomplete
    /// split GGUF, or empty when complete (or not split).
    static func missingGGUFShards(in dir: URL) -> [String] {
        guard let files = recursiveFiles(in: dir) else { return [] }
        let splits = files.compactMap { url -> (URL, GGUFFileClassifier.SplitInfo)? in
            guard !GGUFFileClassifier.isAuxiliaryName(url.lastPathComponent),
                  let info = GGUFFileClassifier.splitInfo(for: url.lastPathComponent) else {
                return nil
            }
            return (url, info)
        }
        guard let (sampleURL, info) = splits.first else { return [] }
        let parent = sampleURL.deletingLastPathComponent()
        let present = Set(splits.filter {
            $0.0.deletingLastPathComponent().standardizedFileURL == parent.standardizedFileURL
                && $0.1.count == info.count
                && $0.1.stem.caseInsensitiveCompare(info.stem) == .orderedSame
        }.map { $0.1.index })
        return (1...info.count).compactMap { idx in
            present.contains(idx) ? nil : String(format: "%@-%05d-of-%05d.gguf", info.stem, idx, info.count)
        }
    }

    /// Disk and resident-weight accounting across all shards of a GGUF model.
    /// Separates SSD-lazy per-layer n-gram embedding (PLE) shards on Qwen4,
    /// routed MoE experts, dense non-expert trunk weights, and separate CPU
    /// input embeddings when `output.weight` is present.
    struct GGUFWeightSummary: Equatable, Sendable {
        let architecture: String?
        let totalBytes: Int64
        let lazyStreamedBytes: Int64
        let shardCount: Int
        let moeExpertBytes: Int64
        let denseNonExpertBytes: Int64
        let cpuInputEmbeddingBytes: Int64

        init(
            architecture: String?,
            totalBytes: Int64,
            lazyStreamedBytes: Int64,
            shardCount: Int,
            moeExpertBytes: Int64 = 0,
            denseNonExpertBytes: Int64 = 0,
            cpuInputEmbeddingBytes: Int64 = 0
        ) {
            self.architecture = architecture
            self.totalBytes = totalBytes
            self.lazyStreamedBytes = lazyStreamedBytes
            self.shardCount = shardCount
            self.moeExpertBytes = moeExpertBytes
            self.denseNonExpertBytes = denseNonExpertBytes
            self.cpuInputEmbeddingBytes = cpuInputEmbeddingBytes
        }

        var residentWeightBytes: Int64 { max(0, totalBytes - lazyStreamedBytes) }
        var isQwen4: Bool {
            architecture?.lowercased().hasPrefix("qwen4") == true
        }
        var isMiniCPM5: Bool {
            architecture?.lowercased().hasPrefix("minicpm5") == true
        }
    }

    static func isRoutedMoEExpertTensorName(_ name: String) -> Bool {
        name.contains(".ffn_") && name.contains("_exps.")
    }

    private static func lesCarrierTensorNames(in gguf: OpaquePointer) -> Set<String> {
        let keyID = gguf_find_key(gguf, "les.moe.layout")
        guard keyID >= 0,
              gguf_get_kv_type(gguf, keyID) == GGUF_TYPE_STRING,
              let rawPtr = gguf_get_val_str(gguf, keyID),
              let data = String(cString: rawPtr).data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let layers = root["layers"] as? [[String: Any]] else {
            return []
        }
        var carriers: Set<String> = []
        for layer in layers {
            guard let groups = layer["groups"] as? [[String: Any]] else { continue }
            for group in groups {
                if let name = group["tensor_name"] as? String, !name.isEmpty {
                    carriers.insert(name)
                }
            }
        }
        return carriers
    }

    static func ggufWeightSummary(for primaryURL: URL) -> GGUFWeightSummary {
        let shards = ggufShards(for: primaryURL)
        let primaryMeta = GGUFFileClassifier.headerMetadata(at: primaryURL)
        let arch = primaryMeta?.architecture
        let isQwen4 = arch?.lowercased().hasPrefix("qwen4") == true
        var total: Int64 = 0
        var lazy: Int64 = 0
        var lazyTensorBytes: Int64 = 0
        var moeExpertBytes: Int64 = 0
        var denseTensorBytes: Int64 = 0
        var tokenEmbeddingBytes: Int64 = 0
        var hasOutputHead = false
        var inspectedAny = false
        for (idx, shard) in shards.enumerated() {
            let size = ((try? FileManager.default.attributesOfItem(atPath: shard.path))?[.size] as? NSNumber)?.int64Value ?? 0
            total += size
            // In 2-shard Qwen4 GGUF layouts (Unsloth, AtomicChat, ISTA-DASLab),
            // shard 2 carries only `per_layer_token_embd.weight` (1-2 tensors,
            // >= 1 GB) which llama.cpp b13032 streams lazily from SSD.
            let isLazyShard: Bool
            if isQwen4, idx > 0, size >= 1_000_000_000,
               let meta = GGUFFileClassifier.headerMetadata(at: shard),
               meta.tensorCount > 0, meta.tensorCount <= 2 {
                lazy += size
                isLazyShard = true
            } else {
                isLazyShard = false
            }

            if isLazyShard {
                continue
            }

            guard let gguf = gguf_init_from_file(shard.path, gguf_init_params(no_alloc: true, ctx: nil)) else {
                continue
            }
            defer { gguf_free(gguf) }
            inspectedAny = true
            let lesCarriers = lesCarrierTensorNames(in: gguf)
            let count = gguf_get_n_tensors(gguf)
            for tensorIdx in 0..<count {
                guard let namePtr = gguf_get_tensor_name(gguf, tensorIdx) else { continue }
                let name = String(cString: namePtr)
                let tensorSize = Int64(gguf_get_tensor_size(gguf, tensorIdx))
                if name == "token_embd.weight" { tokenEmbeddingBytes = tensorSize }
                if name == "output.weight" { hasOutputHead = true }
                if name == "per_layer_token_embd.weight" {
                    lazyTensorBytes += tensorSize
                } else if lesCarriers.contains(name) || isRoutedMoEExpertTensorName(name) {
                    moeExpertBytes += tensorSize
                } else {
                    denseTensorBytes += tensorSize
                }
            }
        }
        let residentFileBytes = max(0, total - max(lazy, lazyTensorBytes))
        let denseBytes: Int64
        if !inspectedAny {
            denseBytes = 0
        } else if moeExpertBytes > 0 {
            denseBytes = min(residentFileBytes, denseTensorBytes)
        } else {
            denseBytes = residentFileBytes
        }
        return GGUFWeightSummary(
            architecture: arch,
            totalBytes: total,
            lazyStreamedBytes: lazy,
            shardCount: shards.count,
            moeExpertBytes: moeExpertBytes,
            denseNonExpertBytes: denseBytes,
            cpuInputEmbeddingBytes: hasOutputHead ? tokenEmbeddingBytes : 0
        )
    }

    /// Best vision-projector GGUF (`mmproj-*.gguf` or `*-mmproj-*.gguf`) under
    /// `dir`, or nil. Validated with magic bytes rather than
    /// `isValidStandaloneLLM` because projectors declare `general.architecture = "clip"`.
    static func ggufProjector(in dir: URL) -> URL? {
        guard let files = recursiveFiles(in: dir) else { return nil }
        let candidates = files.filter { url in
            url.pathExtension.lowercased() == "gguf"
                && GGUFFileClassifier.isProjectorName(url.lastPathComponent)
        }
        let sorted = candidates.sorted { lhs, rhs in
            let lName = lhs.lastPathComponent
            let rName = rhs.lastPathComponent
            let lKey = (GGUFFileClassifier.projectorRank(for: lName), lName.lowercased())
            let rKey = (GGUFFileClassifier.projectorRank(for: rName), rName.lowercased())
            return lKey < rKey
        }
        return sorted.first(where: isValidGGUFFile)
    }

    static func hasValidGGUFTextModel(in dir: URL) -> Bool {
        ggufLLM(in: dir) != nil
    }

    static func isValidGGUFFile(_ url: URL) -> Bool {
        isNonEmptyFile(url) && GGUFFileClassifier.isValidGGUFMagic(url)
    }

    static func isNonEmptyFile(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return false }
        return size.int64Value > 0
    }

    private static func recursiveFiles(in dir: URL) -> [URL]? {
        guard let enumerator = FileManager.default.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        var files: [URL] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            if values?.isRegularFile == true {
                files.append(url)
            }
        }
        return files
    }

    private static func isRecognizedWeightFile(_ name: String) -> Bool {
        let lower = name.lowercased()
        // Standalone GGUFs are already handled above via `hasValidGGUFTextModel(in:)`;
        // do not accept arbitrary companion/drafter/projector `.gguf` files here.
        return lower.hasSuffix(".safetensors")
            || lower.hasSuffix(".npz")
            || lower.hasSuffix(".bin")
    }

    private static func validateSafetensorShards(in dir: URL, files: [URL]) -> String? {
        guard let indexURL = files.first(where: { $0.lastPathComponent == "model.safetensors.index.json" }) else {
            return nil
        }
        guard let required = requiredSafetensorShards(indexURL: indexURL), !required.isEmpty else {
            return nil
        }
        let present = Set(files.map(\.lastPathComponent))
        let missing = required.subtracting(present)
        if missing.isEmpty { return nil }
        return "Missing safetensor shard(s): \(missing.sorted().joined(separator: ", "))."
    }

    private static func requiredSafetensorShards(indexURL: URL) -> Set<String>? {
        guard
            let data = try? Data(contentsOf: indexURL),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let weightMap = json["weight_map"] as? [String: String]
        else { return nil }
        return Set(weightMap.values)
    }
}
