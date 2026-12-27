import XCTest
@testable import IOSLocalLLM

final class LiquidTextEngineTests: XCTestCase {
    /// Only the two published LFM3-1.7B files may leave llama.cpp.
    func testOnlyThePublishedLFM3TextPairMatches() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func file(_ name: String, _ bytes: Int64) throws -> String {
            let url = folder.appendingPathComponent(name)
            XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(bytes)) // sparse: no storage used
            try handle.close()
            return url.path
        }
        let text = try file("text.gguf", LFM3Catalog.text.modelBytes)
        let drafter = try file("drafter.gguf", LFM3Catalog.textDrafter.bytes)
        let vision = try file("vision.gguf", LFM3Catalog.vision.modelBytes)
        let visionDrafter = try file("vision-drafter.gguf", LFM3Catalog.visionDrafter.bytes)
        let omni = try file("omni.gguf", LFM3Catalog.omni.modelBytes)

        XCTAssertTrue(LiquidTextEngine.matches(modelPath: text, drafterPath: drafter))
        XCTAssertFalse(LiquidTextEngine.matches(modelPath: text, drafterPath: nil))
        XCTAssertFalse(LiquidTextEngine.matches(modelPath: text, drafterPath: visionDrafter))
        XCTAssertFalse(LiquidTextEngine.matches(modelPath: vision, drafterPath: visionDrafter))
        XCTAssertFalse(LiquidTextEngine.matches(modelPath: omni, drafterPath: drafter))
        XCTAssertFalse(LiquidTextEngine.matches(modelPath: folder.path + "/missing.gguf", drafterPath: drafter))
    }

    func testPacerJoinsAFramesPiecesAndLosesNone() {
        var pacer = LiquidTextEngine.FramePacer()
        let start = ContinuousClock.now
        XCTAssertNil(pacer.add("", now: start)) // half a character: nothing to show yet
        let shown = (0..<100).compactMap { pacer.add("\($0),", now: start + .milliseconds(2 * $0)) }
        XCTAssertEqual(shown.first, "0,")
        XCTAssertEqual(shown.count, 13) // 200 ms of tokens
        XCTAssertEqual(shown.joined() + pacer.take(), (0..<100).map { "\($0)," }.joined())
        XCTAssertEqual(pacer.take(), "")
    }

    func testSamplerSettingsStayInTheEnginesRange() {
        typealias Spec = LlamaCppVLM.GGUFSamplerSpec
        let app = LiquidTextEngine.sampling(Spec(temperature: 0.1, topP: 0.9, topK: 50, repetitionPenalty: 1.1, seed: 7))
        XCTAssertEqual(app, .init(temperature: 0.1, topK: 50, topP: 0.9, repetitionPenalty: 1.1, seed: 7))
        let odd = LiquidTextEngine.sampling(Spec(temperature: -1, topP: 0, topK: 0, repetitionPenalty: 0, seed: 7))
        XCTAssertEqual(odd, .init(temperature: 0, topK: 64, topP: 0.01, repetitionPenalty: 1, seed: 7))
        XCTAssertEqual(LiquidTextEngine.sampling(Spec(topK: 500)).topK, 64)
    }
}
