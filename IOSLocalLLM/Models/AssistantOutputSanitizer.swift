import Foundation

// MARK: - Assistant output cleanup

/// Removes small prompt-boundary artifacts emitted by some converted local
/// models. Keep this deliberately narrow: normal answer text must pass through
/// unchanged.
enum AssistantOutputSanitizer {
    /// End-of-turn markers a model can print when it misses its stop token.
    static let endOfTurnMarkers = [
        "<|im_end|>", "<|endoftext|>", "<end_of_turn>", "<|eot_id|>",
        "<|end_of_text|>", "<|end|>", "</s>", "<turn|>", "<|return|>",
    ]

    /// Brings every family's reasoning delimiters to `<think>…</think>`:
    /// Gemma 4 uses `<|channel>thought … <channel|>`, Magistral `[THINK]`.
    /// When the template opened `<think>` in the prompt (Qwen 3.5, DeepSeek-R1,
    /// Qwen3 Thinking) the reply starts mid-reasoning, so a lone `</think>`
    /// gets its opener back. Empty reasoning blocks and trailing end-of-turn
    /// markers are dropped.
    /// Cached regexes for `repairingRunTogetherBoundaries`.
    private static let sentenceBoundaryRegex = try! NSRegularExpression(pattern: #"(?<![A-Z])([.!?])([A-Z])"#)
    private static let dashBoundaryRegex = try! NSRegularExpression(pattern: #"([.!?])([—–]{1,3})([A-Z])"#)
    private static let colonBoundaryRegex = try! NSRegularExpression(pattern: #"(?<!:):([A-Z])"#)
    private static let parenBoundaryRegex = try! NSRegularExpression(pattern: #"\)([A-Z])"#)
    private static let labelBoundaryRegex = try! NSRegularExpression(
        pattern: #"([a-z0-9])((?:Any|Approximate|Based|Calculations|Chip|City|Current|Description|Document|Draft|Elements|Email|Find|Help|Important|Instagram|It|Just|Keep|Key|Let|Memory|Model|Navigation|North|Note|Once|Or|Original|Please|Pricing|Product|Prompt|Provide|Purpose|Removals|Searching|Set|Something|Step|Stock|Storage|Submit|Temperature|The|This|Uses|Visible|Website|West|What|Working|Works|Would|You|Your)\b)"#
    )
    private static let acronymLabelBoundaryRegex = try! NSRegularExpression(
        pattern: #"([A-Z]{2,})(?=(?:Chip|Description|Elements|Memory|Model|Navigation|Note|Pricing|Product|Stock|Storage|Visible|Website)\b)"#
    )
    private static let protectedSpanRegex = try! NSRegularExpression(
        pattern: #"`[^`\n]+`|https?://[^\s)]+|www\.[^\s)]+"#
    )
    private static let knownExtensions: Set<String> = [
        "txt", "json", "yaml", "yml", "xml", "csv", "pdf", "png", "jpg", "jpeg",
        "gif", "svg", "webp", "html", "htm", "css", "js", "ts", "tsx", "jsx",
        "mjs", "swift", "md", "toml", "ini", "env", "log", "zip", "tar", "gz",
        "sql", "sh", "py", "rb", "go", "rs", "kt", "cpp", "hpp", "doc", "docx",
        "xls", "xlsx", "ppt", "pptx", "mp3", "mp4", "wav", "mov", "ipa", "dmg",
        "pkg", "bin", "exe", "dll"
    ]
    private static let camelCasePrefixes: Set<String> = [
        "is", "has", "can", "did", "was", "are", "get", "set", "use", "my", "on",
        "in", "to", "re", "un", "no", "do", "be", "by", "at", "as", "of", "or",
        "so", "up", "we", "if", "it", "sub", "off", "bit", "api", "app", "old",
        "new", "foo", "bar", "baz", "min", "max", "end", "cur", "all", "any",
        "raw", "map", "row", "col", "key", "tag", "url", "src", "dst", "err",
        "res", "req", "ctx", "cfg", "env", "log", "tmp", "nav", "btn", "img",
        "txt", "lbl", "num", "val", "str", "arr", "obj", "ptr", "len", "cnt",
        "idx", "pos", "dir", "ext", "pkg", "mod", "lib", "bin", "out", "var",
        "let", "run", "add", "del", "rem", "upd", "put", "pop", "view", "data",
        "user", "item", "list", "card", "task", "file", "text", "hash", "char",
        "auto", "lazy", "weak"
    ]

    /// Finds the first occurrence of `needle` outside fenced and inline backtick code spans.
    nonisolated static func rangeOutsideCode(_ needle: String, in text: String, options: String.CompareOptions = []) -> Range<String.Index>? {
        let codeSpans = codeRanges(in: text)
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let found = text.range(of: needle, options: options, range: searchStart..<text.endIndex) {
            if !codeSpans.contains(where: { $0.overlaps(found) }) {
                return found
            }
            searchStart = found.upperBound
        }
        return nil
    }

    nonisolated private static func codeRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var index = text.startIndex
        var atLineStart = true
        while index < text.endIndex {
            let ch = text[index]
            if ch == "`" || ch == "~" {
                let runStart = index
                var runEnd = index
                while runEnd < text.endIndex, text[runEnd] == ch {
                    runEnd = text.index(after: runEnd)
                }
                let count = text.distance(from: runStart, to: runEnd)
                if atLineStart, count >= 3 {
                    // Fenced block: scan until closing fence on its own line.
                    var cursor = runEnd
                    var blockEnd = text.endIndex
                    while let newline = text[cursor...].firstIndex(of: "\n") {
                        let lineStart = text.index(after: newline)
                        var p = lineStart
                        var spaces = 0
                        while p < text.endIndex, text[p] == " ", spaces < 3 {
                            p = text.index(after: p); spaces += 1
                        }
                        var fenceEnd = p
                        while fenceEnd < text.endIndex, text[fenceEnd] == ch {
                            fenceEnd = text.index(after: fenceEnd)
                        }
                        let closeLen = text.distance(from: p, to: fenceEnd)
                        if closeLen >= count {
                            let lineEnd = text[fenceEnd...].firstIndex(of: "\n") ?? text.endIndex
                            if text[fenceEnd..<lineEnd].allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" }) {
                                blockEnd = lineEnd
                                break
                            }
                        }
                        cursor = lineStart
                    }
                    ranges.append(runStart..<blockEnd)
                    index = blockEnd
                    atLineStart = false
                    continue
                } else if ch == "`" {
                    // Inline backtick span with matching run length.
                    let delim = String(repeating: "`", count: count)
                    var search = runEnd
                    var foundClose: Range<String.Index>?
                    while search < text.endIndex,
                          let close = text.range(of: delim, range: search..<text.endIndex) {
                        // Ensure exact delimiter length (not part of a longer run).
                        let beforeOK = close.lowerBound == runEnd || text[text.index(before: close.lowerBound)] != "`"
                        let afterOK = close.upperBound == text.endIndex || text[close.upperBound] != "`"
                        if beforeOK && afterOK {
                            foundClose = close
                            break
                        }
                        search = close.upperBound
                    }
                    if let close = foundClose {
                        ranges.append(runStart..<close.upperBound)
                        index = close.upperBound
                        atLineStart = false
                        continue
                    }
                }
                index = runEnd
                atLineStart = false
                continue
            }
            if ch == "\n" { atLineStart = true }
            else if ch != " " && ch != "\t" { atLineStart = false }
            index = text.index(after: index)
        }
        return ranges
    }

    static func normalizeReasoningMarkup(_ output: String) -> String {
        var text = output
            .replacingOccurrences(of: "<|channel>thought", with: "<think>")
            .replacingOccurrences(of: "<|channel>", with: "<think>")
            .replacingOccurrences(of: "<channel|>", with: "</think>")
            .replacingOccurrences(of: "[THINK]", with: "<think>")
            .replacingOccurrences(of: "[/THINK]", with: "</think>")
        if rangeOutsideCode("<think>", in: text) == nil,
           rangeOutsideCode("</think>", in: text) != nil {
            text = "<think>" + text
        }
        while let open = rangeOutsideCode("<think>", in: text),
              let close = text.range(of: "</think>", range: open.upperBound..<text.endIndex),
              text[open.upperBound..<close.lowerBound].allSatisfy(\.isWhitespace) {
            let tail = text[close.upperBound...].drop(while: \.isWhitespace)
            text = String(text[..<open.lowerBound]) + tail
        }
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var removed = false
        while let marker = endOfTurnMarkers.first(where: { body.hasSuffix($0) }) {
            body = String(body.dropLast(marker.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            removed = true
        }
        return removed ? body : text
    }

    static func clean(_ output: String) -> String {
        // Strip stray chat-control tokens emitted inline by converted local
        // models (never thinking-block delimiters, which downstream parsers
        // split on).
        var normalized = normalizeReasoningMarkup(output)
        let inlineControlTokens = [
            ["<|", "im_end", "|>"].joined(),
            ["<|", "im_start", "|>"].joined(),
            ["<|", "end", "|>"].joined(),
            ["<|", "eot_id", "|>"].joined(),
        ]
        for token in inlineControlTokens {
            normalized = normalized.replacingOccurrences(of: token, with: "")
        }

        var lines = normalized
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")

        lines.removeAll { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let lowered = trimmed.lowercased()
            return lowered == "assistant: off."
                || lowered == "assistant: off"
        }

        // Some small models leak chat-template role boundaries as bare lines
        // ("user", "assistant", "system") and then answer their own next turn.
        // Cut at that boundary outside fenced code blocks so code examples
        // stay intact.
        func isFenceMarker(_ line: String) -> (marker: Character, length: Int)? {
            let indent = line.prefix(while: { $0 == " " }).count
            guard indent <= 3 else { return nil }
            let trimmed = line.dropFirst(indent)
            guard let marker = trimmed.first, marker == "`" || marker == "~" else { return nil }
            let length = trimmed.prefix(while: { $0 == marker }).count
            return length >= 3 ? (marker, length) : nil
        }
        func isStrongRoleBoundary(_ trimmed: String) -> Bool {
            let lowered = trimmed.lowercased()
            return lowered == "user:" || lowered == "assistant:" || lowered == "system:"
                || lowered == "<|user|>" || lowered == "<|assistant|>" || lowered == "<|system|>"
        }
        func isLowercaseBareRole(_ trimmed: String) -> Bool {
            trimmed == "user" || trimmed == "assistant" || trimmed == "system"
        }
        var cutAt: Array<String>.Index? = nil
        var fenceMarker: Character? = nil
        var fenceLength = 0
        var roleLineIndices: [(offset: Int, isStrong: Bool)] = []
        for (offset, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let marker = fenceMarker {
                if let close = isFenceMarker(line),
                   close.marker == marker, close.length >= fenceLength,
                   trimmed.count == close.length {
                    fenceMarker = nil
                    fenceLength = 0
                }
                continue
            }
            if let open = isFenceMarker(line) {
                fenceMarker = open.marker
                fenceLength = open.length
                continue
            }
            if isStrongRoleBoundary(trimmed) {
                roleLineIndices.append((offset, true))
            } else if isLowercaseBareRole(trimmed) {
                roleLineIndices.append((offset, false))
            }
        }
        for (idx, candidate) in roleLineIndices.enumerated() {
            if candidate.isStrong {
                cutAt = lines.index(lines.startIndex, offsetBy: candidate.offset)
                break
            }
            // Only cut on a bare lowercase role word when preceded by a blank line
            // AND followed by another leaked role turn marker outside code fences.
            let prevIsBlank = candidate.offset > 0 && lines[candidate.offset - 1].trimmingCharacters(in: .whitespaces).isEmpty
            let hasSubsequentRole = idx + 1 < roleLineIndices.count
            if prevIsBlank && hasSubsequentRole {
                cutAt = lines.index(lines.startIndex, offsetBy: candidate.offset)
                break
            }
        }
        if let cutIndex = cutAt {
            lines.removeSubrange(cutIndex...)
            while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                lines.removeLast()
            }
        }

        while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            lines.removeFirst()
        }
        if lines.first?.trimmingCharacters(in: .whitespaces) == "." {
            lines.removeFirst()
            while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                lines.removeFirst()
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Foundation's full Markdown parser treats a single newline as a soft
    /// break and may collapse it without leaving visible separation. Local
    /// models frequently use single newlines for compact lists, so promote
    /// those boundaries to Markdown hard breaks while leaving blank-line
    /// paragraph boundaries unchanged.
    static func preservingLineBreaksForMarkdown(_ output: String) -> String {
        let repaired = repairingRunTogetherBoundaries(in: output)
        let lines = repaired
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        guard lines.count > 1 else { return repaired }

        var result = ""
        for index in lines.indices {
            let line = lines[index]
            result += line
            guard index < lines.index(before: lines.endIndex) else { continue }

            let next = lines[lines.index(after: index)]
            if !line.isEmpty, !next.isEmpty, !line.hasSuffix("  ") {
                result += "  "
            }
            result += "\n"
        }
        return result
    }

    /// Some small converted models omit whitespace at semantic boundaries
    /// even though their token stream looked acceptable while arriving.
    /// Repair only strong prose signals here; fenced code is separated before
    /// this formatter is called, so identifiers and source code stay intact.
    private static func repairingRunTogetherBoundaries(in output: String) -> String {
        let fullRange = NSRange(output.startIndex..., in: output)
        let protected = protectedSpanRegex.matches(in: output, range: fullRange).map(\.range)
        if protected.isEmpty {
            return applyBoundaryRepairs(to: output)
        }
        let nsOutput = output as NSString
        var result = ""
        var cursor = 0
        for range in protected {
            if range.location > cursor {
                let plain = nsOutput.substring(with: NSRange(location: cursor, length: range.location - cursor))
                result += applyBoundaryRepairs(to: plain)
            }
            result += nsOutput.substring(with: range)
            cursor = NSMaxRange(range)
        }
        if cursor < nsOutput.length {
            result += applyBoundaryRepairs(to: nsOutput.substring(from: cursor))
        }
        return result
    }

    private static func applyBoundaryRepairs(to segment: String) -> String {
        var repaired = segment

        // 1. Sentence punctuation glued to capitalized prose, skipping filenames like file.Txt.
        repaired = replaceMatches(of: sentenceBoundaryRegex, in: repaired) { text, match in
            let full = Range(match.range, in: text)!
            if text[full].first == ".",
               match.range.location > 0 {
                let afterStart = text.index(text.startIndex, offsetBy: match.range.location + 1)
                var wordEnd = afterStart
                while wordEnd < text.endIndex, text[wordEnd].isLetter || text[wordEnd].isNumber {
                    wordEnd = text.index(after: wordEnd)
                }
                let ext = text[afterStart..<wordEnd].lowercased()
                let beforeIdx = text.index(before: full.lowerBound)
                if (text[beforeIdx].isLetter || text[beforeIdx].isNumber),
                   knownExtensions.contains(ext) {
                    return nil
                }
            }
            return sentenceBoundaryRegex.replacementString(for: match, in: text, offset: 0, template: "$1\n\n$2")
        }

        // 2. Punctuation + em/en dash + capital letter.
        repaired = dashBoundaryRegex.stringByReplacingMatches(
            in: repaired,
            range: NSRange(repaired.startIndex..., in: repaired),
            withTemplate: "$1\n\n—$3"
        )

        // 3. Colon glued to capital letter (skipping `::`).
        repaired = colonBoundaryRegex.stringByReplacingMatches(
            in: repaired,
            range: NSRange(repaired.startIndex..., in: repaired),
            withTemplate: ":\n$1"
        )

        // 4. Closing parenthesis glued to capital letter.
        repaired = parenBoundaryRegex.stringByReplacingMatches(
            in: repaired,
            range: NSRange(repaired.startIndex..., in: repaired),
            withTemplate: ")\n$1"
        )

        // 5. Run-together capitalized label words, preserving camelCase identifiers like viewModel / isSet.
        repaired = replaceMatches(of: labelBoundaryRegex, in: repaired) { text, match in
            guard let charRange = Range(match.range(at: 1), in: text),
                  let wordRange = Range(match.range(at: 2), in: text) else { return nil }
            var wordStart = charRange.lowerBound
            while wordStart > text.startIndex {
                let prev = text.index(before: wordStart)
                if text[prev].isLetter || text[prev].isNumber || text[prev] == "_" {
                    wordStart = prev
                } else {
                    break
                }
            }
            let prefix = String(text[wordStart...charRange.lowerBound])
            if camelCasePrefixes.contains(prefix) {
                return nil
            }
            return "\(text[charRange])\n\(text[wordRange])"
        }

        // 6. Acronyms glued to label words.
        repaired = acronymLabelBoundaryRegex.stringByReplacingMatches(
            in: repaired,
            range: NSRange(repaired.startIndex..., in: repaired),
            withTemplate: "$1\n"
        )
        return repaired
    }

    private static func replaceMatches(
        of regex: NSRegularExpression,
        in text: String,
        transform: (String, NSTextCheckingResult) -> String?
    ) -> String {
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            guard let replacement = transform(text, match) else { continue }
            mutable.replaceCharacters(in: match.range, with: replacement)
        }
        return String(mutable)
    }
}

// MARK: - Image grounding handoff cleanup
