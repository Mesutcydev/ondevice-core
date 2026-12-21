import Foundation

/// The three block primitives used by Omarchy block-art lettering.
public enum BlockGlyph: UInt8, Sendable, Equatable, Hashable {
    case full       // █
    case upperHalf  // ▀
    case lowerHalf  // ▄

    public init?(character: Character) {
        switch character {
        case "█": self = .full
        case "▀": self = .upperHalf
        case "▄": self = .lowerHalf
        default: return nil
        }
    }

    public var character: Character {
        switch self {
        case .full: "█"
        case .upperHalf: "▀"
        case .lowerHalf: "▄"
        }
    }
}

/// A single visible cell inside a rendered block-art wordmark.
public struct BlockCell: Sendable, Equatable, Identifiable {
    public let id: Int
    public let row: Int
    public let col: Int
    public let glyph: BlockGlyph
    public let normalizedX: Double
    public let normalizedY: Double
    public let letterIndex: Int

    public init(
        id: Int,
        row: Int,
        col: Int,
        glyph: BlockGlyph,
        normalizedX: Double,
        normalizedY: Double,
        letterIndex: Int
    ) {
        self.id = id
        self.row = row
        self.col = col
        self.glyph = glyph
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.letterIndex = letterIndex
    }
}

/// Complete block-art coordinate grid plus raw text lines.
public struct BlockArtGrid: Sendable, Equatable {
    public let rows: Int
    public let columns: Int
    public let cells: [BlockCell]
    public let rawLines: [String]

    public init(rows: Int, columns: Int, cells: [BlockCell], rawLines: [String]) {
        self.rows = rows
        self.columns = columns
        self.cells = cells
        self.rawLines = rawLines
    }

    public var isEmpty: Bool {
        cells.isEmpty
    }
}

/// Converts arbitrary text into centered, optionally wrapped Omarchy 8-row block art.
public enum BlockArtRenderer {
    public static let defaultText = "OnDevice"
    private static let verticalGapRows = 2

    public static func renderLines(
        _ text: String,
        letterSpacing: Int = 2,
        maxColumnsPerLine: Int? = nil
    ) -> [String] {
        let layout = buildLayout(
            text,
            letterSpacing: letterSpacing,
            maxColumnsPerLine: maxColumnsPerLine
        )
        return layout.lines
    }

    public static func buildGrid(
        _ text: String,
        letterSpacing: Int = 2,
        maxColumnsPerLine: Int? = nil
    ) -> BlockArtGrid {
        let layout = buildLayout(
            text,
            letterSpacing: letterSpacing,
            maxColumnsPerLine: maxColumnsPerLine
        )
        let rows = layout.lines.count
        let cols = layout.totalColumns
        let denomX = max(1.0, Double(cols - 1))
        let denomY = max(1.0, Double(rows - 1))

        var cells: [BlockCell] = []
        cells.reserveCapacity(layout.rawCells.count)

        for (idx, item) in layout.rawCells.enumerated() {
            cells.append(
                BlockCell(
                    id: idx,
                    row: item.row,
                    col: item.col,
                    glyph: item.glyph,
                    normalizedX: Double(item.col) / denomX,
                    normalizedY: Double(item.row) / denomY,
                    letterIndex: item.letterIndex
                )
            )
        }

        return BlockArtGrid(
            rows: rows,
            columns: cols,
            cells: cells,
            rawLines: layout.lines
        )
    }

    private struct RawCell {
        let row: Int
        let col: Int
        let glyph: BlockGlyph
        let letterIndex: Int
    }

    private struct LayoutResult {
        let lines: [String]
        let totalColumns: Int
        let rawCells: [RawCell]
    }

    private static func buildLayout(
        _ text: String,
        letterSpacing: Int,
        maxColumnsPerLine: Int?
    ) -> LayoutResult {
        let spacing = max(0, letterSpacing)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveText = trimmed.isEmpty ? defaultText : text

        let explicitLines = effectiveText
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0) }

        var wrappedLines: [String] = []
        for rawLine in explicitLines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                continue
            }
            if let limit = maxColumnsPerLine, limit > 0, line.contains(" ") {
                wrappedLines.append(contentsOf: wrapWords(line, letterSpacing: spacing, maxColumns: limit))
            } else {
                wrappedLines.append(line)
            }
        }

        if wrappedLines.isEmpty {
            wrappedLines = [defaultText]
        }

        // Measure each wrapped block line
        let blocks = wrappedLines.map { renderBlockLine($0, letterSpacing: spacing) }
        let maxCols = blocks.map(\.width).max() ?? 0

        var allLines: [String] = []
        var rawCells: [RawCell] = []
        var rowOffset = 0
        var letterOffset = 0

        for (blockIndex, block) in blocks.enumerated() {
            if blockIndex > 0 {
                for _ in 0..<verticalGapRows {
                    allLines.append("")
                }
                rowOffset += verticalGapRows
            }

            let leftPad = blocks.count > 1 ? max(0, (maxCols - block.width) / 2) : 0
            let padString = String(repeating: " ", count: leftPad)

            for row in 0..<BlockArtGlyphs.glyphHeight {
                let composed = leftPad > 0 ? (padString + block.rows[row]) : block.rows[row]
                allLines.append(trimTrailingSpaces(composed))
            }

            for cell in block.cells {
                rawCells.append(
                    RawCell(
                        row: rowOffset + cell.row,
                        col: leftPad + cell.col,
                        glyph: cell.glyph,
                        letterIndex: letterOffset + cell.letterIndex
                    )
                )
            }

            rowOffset += BlockArtGlyphs.glyphHeight
            letterOffset += block.letterCount
        }

        let trimmedMaxCols = allLines.map(\.count).max() ?? maxCols
        return LayoutResult(lines: allLines, totalColumns: trimmedMaxCols, rawCells: rawCells)
    }

    private static func wrapWords(_ line: String, letterSpacing: Int, maxColumns: Int) -> [String] {
        let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first else { return [] }

        var result: [String] = []
        var current = first

        for word in words.dropFirst() {
            let candidate = "\(current) \(word)"
            if measureLineWidth(candidate, letterSpacing: letterSpacing) <= maxColumns {
                current = candidate
            } else {
                result.append(current)
                current = word
            }
        }
        result.append(current)
        return result
    }

    private static func measureLineWidth(_ text: String, letterSpacing: Int) -> Int {
        let chars = Array(text)
        guard !chars.isEmpty else { return 0 }
        var total = 0
        for (i, ch) in chars.enumerated() {
            if i > 0 { total += letterSpacing }
            total += BlockArtGlyphs.rows(for: ch).first?.count ?? 0
        }
        return total
    }

    private struct BlockLine {
        let rows: [String]
        let width: Int
        let cells: [RawCell]
        let letterCount: Int
    }

    private static func renderBlockLine(_ text: String, letterSpacing: Int) -> BlockLine {
        let chars = Array(text)
        let sep = String(repeating: " ", count: letterSpacing)
        var rowBuffers = Array(repeating: "", count: BlockArtGlyphs.glyphHeight)
        var cells: [RawCell] = []
        var colCursor = 0

        for (letterIndex, ch) in chars.enumerated() {
            if letterIndex > 0 {
                for r in 0..<BlockArtGlyphs.glyphHeight {
                    rowBuffers[r].append(sep)
                }
                colCursor += letterSpacing
            }

            let glyphRows = BlockArtGlyphs.rows(for: ch)
            let glyphWidth = glyphRows.first?.count ?? 0

            for r in 0..<BlockArtGlyphs.glyphHeight {
                let rowStr = glyphRows[r]
                rowBuffers[r].append(rowStr)
                for (dx, cellChar) in rowStr.enumerated() {
                    if let blockGlyph = BlockGlyph(character: cellChar) {
                        cells.append(
                            RawCell(
                                row: r,
                                col: colCursor + dx,
                                glyph: blockGlyph,
                                letterIndex: letterIndex
                            )
                        )
                    }
                }
            }

            colCursor += glyphWidth
        }

        return BlockLine(rows: rowBuffers, width: colCursor, cells: cells, letterCount: chars.count)
    }

    private static func trimTrailingSpaces(_ s: String) -> String {
        var end = s.endIndex
        while end > s.startIndex {
            let prev = s.index(before: end)
            if s[prev] == " " {
                end = prev
            } else {
                break
            }
        }
        return String(s[..<end])
    }
}
