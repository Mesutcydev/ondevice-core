import XCTest
import UIKit
@testable import IOSLocalLLM

@MainActor
final class PageAwarePDFTests: XCTestCase {
    func testQuerySelectsLatePageWithinPromptBudget() {
        let pages = [
            FileAttachmentService.PDFPageText(number: 1, text: "General introduction and overview."),
            FileAttachmentService.PDFPageText(number: 27, text: "The lunar permit expires on 14 October."),
            FileAttachmentService.PDFPageText(number: 28, text: "Appendix and references.")
        ]
        let result = FileAttachmentService.selectedPDFPageText(
            pages, query: "When does the lunar permit expire?", byteBudget: 240
        )
        XCTAssertTrue(result.contains("Page 27:"))
        XCTAssertTrue(result.contains("14 October"))
        XCTAssertLessThanOrEqual(result.utf8.count, 240)
    }

    func testSummaryQueryCoversWholeDocument() {
        let pages = (1...20).map {
            FileAttachmentService.PDFPageText(
                number: $0, text: "Bölüm \($0)\n" + String(repeating: "acil durum hazırlığı ", count: 60)
            )
        }
        let result = FileAttachmentService.selectedPDFPageText(
            pages, query: "Summarize document for me", byteBudget: 4_096
        )
        XCTAssertTrue(result.hasPrefix("Bölüm 1 "))
        XCTAssertTrue(result.contains("Bölüm 20 "))
        XCTAssertFalse(result.contains("Page "))
        XCTAssertFalse(result.contains("[…truncated…]"))
        XCTAssertLessThanOrEqual(result.utf8.count, 4_096)
    }

    func testPDFImportKeepsPagesAfterLegacyPreviewCap() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("page-aware-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        let repeated = String(repeating: "A long report contains many ordinary facts. ", count: 25)
        try renderer.writePDF(to: url) { context in
            for page in 1...80 {
                context.beginPage()
                let text = page == 80
                    ? "The secret lunar permit expires on 14 October."
                    : "Page \(page). \(repeated)"
                (text as NSString).draw(
                    in: CGRect(x: 24, y: 24, width: 564, height: 744),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 10)]
                )
            }
        }

        let attachment = try await FileAttachmentService.read(url)
        XCTAssertLessThanOrEqual(attachment.extractedText.utf8.count,
                                 FileAttachmentService.perFileByteCap)
        XCTAssertEqual(attachment.pdfPages?.last?.number, 80)
        let prompt = FileAttachmentService.renderForPrompt(
            [attachment], byteBudget: 2_000,
            relevanceQuery: "When does the secret lunar permit expire?"
        )
        XCTAssertTrue(prompt.contains("Page 80:"))
        XCTAssertTrue(prompt.contains("14 October"))
    }

    func testPageLexicalScoreRewardsMatchingEvidence() {
        let terms: Set<String> = ["lunar", "permit", "expires"]
        XCTAssertGreaterThan(
            KnowledgeBaseService.pageLexicalScore(terms, text: "The lunar permit expires tomorrow."),
            KnowledgeBaseService.pageLexicalScore(terms, text: "A report about rain.")
        )
    }

    func testTrimTrailingIncompleteUTF8() {
        let emoji = Array("😀".utf8) // 4-byte UTF-8 sequence
        let prefix = Array("abc".utf8)
        XCTAssertEqual(
            FileAttachmentService.trimTrailingIncompleteUTF8(Data(prefix + emoji.prefix(1))),
            Data(prefix)
        )
        XCTAssertEqual(
            FileAttachmentService.trimTrailingIncompleteUTF8(Data(prefix + emoji.prefix(2))),
            Data(prefix)
        )
        XCTAssertEqual(
            FileAttachmentService.trimTrailingIncompleteUTF8(Data(prefix + emoji.prefix(3))),
            Data(prefix)
        )
        XCTAssertEqual(
            FileAttachmentService.trimTrailingIncompleteUTF8(Data(prefix + emoji)),
            Data(prefix + emoji)
        )
    }

    func testReadTextHandlesMultiByteCharacterAtReadLimit() async throws {
        let limit = FileAttachmentService.perFileByteCap + 16 * 1024
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("utf8-boundary-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        // Place a 4-byte emoji straddling the exact 81,920-byte read boundary.
        let body = String(repeating: "a", count: limit - 2) + "😀" + "tail"
        try Data(body.utf8).write(to: url)

        let attachment = try await FileAttachmentService.read(url)
        XCTAssertFalse(attachment.extractedText.contains("Ã"))
        XCTAssertTrue(attachment.extractedText.hasPrefix("aaaa"))
        XCTAssertNotNil(attachment.warning)
    }

    func testChunkerMakesForwardProgressOnPunctuationFreeText() {
        let text = "a." + String(repeating: "b", count: 5_000)
        let chunks = KnowledgeBaseService.chunk(text, chunkChars: 1_000, overlapChars: 100, maxChunks: 20)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertLessThan(chunks.count, 12)
        XCTAssertTrue(chunks.last?.hasSuffix("bbb") == true)
    }

    func testKnowledgeBaseReadTextFileAllowsMoreThan64KBAndFlagsTruncation() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kb-large-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        let content = String(repeating: "knowledge ", count: 12_000) // ~120 KB
        try Data(content.utf8).write(to: url)

        let read = try await KnowledgeBaseService.readTextFile(at: url, maxChars: 100_000)
        XCTAssertEqual(read.text.count, 100_000)
        XCTAssertTrue(read.truncated)
    }
}
