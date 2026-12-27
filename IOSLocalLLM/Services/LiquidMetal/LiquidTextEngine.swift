import Foundation
import Metal

/// Liquid AI's lfm3-metal engine (lfm.h) for LFM3-1.7B text chat with its DFlash2 drafter.
///
/// `LlamaCppVLM` tries it first for exactly those two files. Every other model, device and failure stays on
/// llama.cpp: `open` returns nil and the normal load continues. One call at a time (the owner's generation gate).
final class LiquidTextEngine {
    /// Tokens a prompt and its reply may use together.
    let contextSize: Int
    private let handle: OpaquePointer

    private init(handle: OpaquePointer, contextSize: Int) {
        self.handle = handle
        self.contextSize = contextSize
    }

    deinit { lfm_close(handle) }

    // MARK: - Eligibility

    /// The published GGUFs the converter reads, by exact size (it checks every tensor's name, type and shape again).
    static func matches(modelPath: String, drafterPath: String?) -> Bool {
        guard let drafterPath else { return false }
        return fileBytes(modelPath) == LFM3Catalog.text.modelBytes
            && fileBytes(drafterPath) == LFM3Catalog.textDrafter.bytes
    }

    /// Measured on an M4 with the drafter: 1,266 MiB plus 32 KiB per context token. The weights stay file-backed.
    static func memoryBytes(contextSize: Int) -> Int64 {
        1_330_000_000 + Int64(contextSize) * kvBytesPerToken
    }
    static let kvBytesPerToken: Int64 = 32_768

    private static let prefillChunk: Int32 = 512
    /// The most the engine takes when sampling, and what Liquid's published speeds use.
    private static let draftNodes: Int32 = 15
    /// The engine keeps this many positions free past the reply.
    private static let reservedPositions = 64
    private static let convertedBytes: Int64 = 1_810_000_000

    /// The engine's kernels need the A19's GPU; older ones run them but print wrong tokens.
    private static var hasSupportedGPU: Bool {
        #if targetEnvironment(macCatalyst) || targetEnvironment(simulator)
        false
        #else
        MTLCreateSystemDefaultDevice()?.supportsFamily(.apple10) == true
        #endif
    }

    // MARK: - Opening

    /// Attempts this build began and did not finish, a crash included. After two it stays on llama.cpp.
    private static let attemptsKey = "liquidEngineAttempts."
        + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0")

    /// Converts the GGUFs on first use (seconds), opens the engine and has `isHealthy` try it. Nil: use llama.cpp.
    static func open(
        modelPath: String, drafterPath: String?, contextSize: Int, isHealthy: (LiquidTextEngine) -> Bool
    ) -> LiquidTextEngine? {
        guard let drafterPath, matches(modelPath: modelPath, drafterPath: drafterPath), hasSupportedGPU else { return nil }
        let available = MemoryAdvisor.availableMemoryForModel
        let needed = memoryBytes(contextSize: contextSize) + MemoryAdvisor.loadHeadroomReserve
        guard available <= 0 || available >= needed else {
            return skip("memory · available=\(available) · needed=\(needed)")
        }
        // Beside the GGUF, so deleting the model deletes them. ".lfm" because the memory estimates add up a model
        // folder's .bin files.
        let folder = URL(fileURLWithPath: modelPath).deletingLastPathComponent()
            .appendingPathComponent("LiquidMetal", isDirectory: true)
        let attempts = UserDefaults.standard.integer(forKey: attemptsKey)
        guard attempts < 2 else {
            try? FileManager.default.removeItem(at: folder)
            return skip("it failed twice in this build")
        }
        let model = folder.appendingPathComponent("target.lfm"), draft = folder.appendingPathComponent("draft.lfm")
        let converted = isCurrent(model, for: modelPath) && isCurrent(draft, for: drafterPath)
        if !converted, let free = freeBytes(near: modelPath), free < convertedBytes + 1_000_000_000 {
            return skip("storage · free=\(free)")
        }

        UserDefaults.standard.set(attempts + 1, forKey: attemptsKey)
        let start = Date()
        do {
            if !converted {
                try convert(modelPath: modelPath, drafterPath: drafterPath, folder: folder, model: model, draft: draft)
            }
            var error = [CChar](repeating: 0, count: 256)
            guard let handle = lfm_open(model.path, draft.path, Int32(contextSize + reservedPositions), prefillChunk,
                                        draftNodes, &error, error.count) else {
                throw Failure(message: String(cString: error))
            }
            let engine = LiquidTextEngine(handle: handle, contextSize: contextSize)
            guard isHealthy(engine) else { throw Failure(message: "the self-check's tokens were wrong") }
            lfm_forget(handle)
            UserDefaults.standard.set(0, forKey: attemptsKey)
            Diagnostics.shared.breadcrumb(
                "Liquid engine ready · context=\(contextSize) · converted=\(!converted) · ms=\(Int(Date().timeIntervalSince(start) * 1_000)) · footprint=\(MemoryAdvisor.physFootprint)",
                category: "assistant"
            )
            return engine
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return skip(error.localizedDescription)
        }
    }

    private static func skip(_ reason: String) -> LiquidTextEngine? {
        Diagnostics.shared.breadcrumb("Liquid engine skipped, using llama.cpp · \(reason)", category: "assistant")
        return nil
    }

    private static func convert(modelPath: String, drafterPath: String, folder: URL, model: URL, draft: URL) throws {
        guard let vocabulary = Bundle.main.path(forResource: "LFM3DraftVocab", ofType: "bin") else {
            throw Failure(message: "LFM3DraftVocab.bin is not in the app")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.excludeFromBackup(folder)
        var error = [CChar](repeating: 0, count: 256)
        guard lfm_convert(modelPath, drafterPath, vocabulary, model.path, draft.path, nil, nil, &error, error.count) == 0 else {
            throw Failure(message: String(cString: error))
        }
    }

    private static func fileBytes(_ path: String) -> Int64? {
        // Resolved, because a downloaded file can be a link into the Hugging Face cache.
        let path = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value
    }

    /// False when the file is missing or older than the GGUF it came from.
    private static func isCurrent(_ converted: URL, for source: String) -> Bool {
        func modified(_ url: URL) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path))?[.modificationDate] as? Date
        }
        guard let made = modified(converted), let from = modified(URL(fileURLWithPath: source)) else { return false }
        return made >= from
    }

    private static func freeBytes(near path: String) -> Int64? {
        (try? URL(fileURLWithPath: path).deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    // MARK: - Running

    /// Joins the pieces that come within one screen frame. Every piece the chat gets makes the main thread search the
    /// whole reply for tags and tool calls, which cannot keep up with 500 tokens a second.
    struct FramePacer {
        private(set) var held = ""
        private var last: ContinuousClock.Instant?

        /// The text to show now, or nil while the frame lasts. The first piece never waits.
        mutating func add(_ piece: String, now: ContinuousClock.Instant = .now) -> String? {
            held += piece
            if let last, now - last < .milliseconds(16) { return nil }
            guard !held.isEmpty else { return nil }
            last = now
            return take()
        }

        mutating func take() -> String {
            defer { held = "" }
            return held
        }
    }

    /// The engine's own message; it never holds prompt or reply text.
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// llama.cpp's sampler settings in the ranges the engine takes.
    struct Sampling: Equatable {
        var temperature: Float = 0
        var topK: Int32 = 1
        var topP: Float = 1
        var repetitionPenalty: Float = 1
        var seed: UInt32 = 0

        static let greedy = Sampling()
    }

    static func sampling(_ spec: LlamaCppVLM.GGUFSamplerSpec) -> Sampling {
        Sampling(
            temperature: max(0, spec.temperature),
            // The engine ranks at most 64 candidates; "off" (0) means that many here.
            topK: spec.topK <= 0 ? 64 : min(spec.topK, 64),
            topP: spec.topP > 0 ? min(spec.topP, 1) : 0.01,
            repetitionPenalty: spec.repetitionPenalty > 0 ? spec.repetitionPenalty : 1,
            seed: spec.seed ?? .random(in: 0 ... .max)
        )
    }

    /// Runs `prompt` (reusing what it shares with the last one), then up to `limit` tokens; 0 only fills the caches.
    /// `onToken` gets each token, and -1 before each chunk of the prompt, and returns true to stop.
    func run(
        _ prompt: [Int32], limit: Int, eos: Int32, sampling: Sampling, onToken: @escaping (Int32) -> Bool
    ) throws -> lfm_stats {
        var stats = lfm_stats()
        var error = [CChar](repeating: 0, count: 256)
        var callback = onToken
        let status = withUnsafeMutablePointer(to: &callback) { callback in
            lfm_generate(
                handle, prompt, Int32(prompt.count), nil, 0, Int32(limit), eos, Self.draftNodes,
                sampling.temperature, sampling.topK, sampling.topP, sampling.seed, sampling.repetitionPenalty, 0,
                { token, user in user!.assumingMemoryBound(to: ((Int32) -> Bool).self).pointee(token) ? 1 : 0 },
                callback, &stats, &error, error.count
            )
        }
        guard status == 0 else { throw Failure(message: String(cString: error)) }
        return stats
    }
}
