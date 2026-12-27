import Foundation

nonisolated struct ToolCall: Equatable {
    let name: String
    let args: [String: Any]

    static func == (lhs: ToolCall, rhs: ToolCall) -> Bool {
        lhs.name == rhs.name
    }
}

/// Shared text-tool parser. The host normalizes model-specific reasoning markers first.
nonisolated enum AssistantToolCallParser {
    private static let toolFenceRegex = try! NSRegularExpression(pattern: #"```tool(?![A-Za-z0-9_])\s*([\s\S]*?)\s*```"#)
    private static let nativeCallSpanRegex = try! NSRegularExpression(pattern: #"<tool_call>[\s\S]*?</tool_call>|<function=[\s\S]*?</function>"#)

    static func extractCall(from reply: String, extraToolNames: Set<String> = []) -> ToolCall? {
        let allowedToolNames = knownToolNames.union(extraToolNames)
        // Reasoning may draft or weigh a call; only the answer after it acts.
        // Ignore `<think>` / `</think>` appearing inside code fences or inline backticks.
        let normalized = reply
        let text: String
        if let close = AssistantOutputSanitizer.rangeOutsideCode("</think>", in: normalized, options: .backwards) {
            text = String(normalized[close.upperBound...])
        } else if AssistantOutputSanitizer.rangeOutsideCode("<think>", in: normalized) != nil {
            return nil
        } else {
            text = normalized
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var fallbackText = text
        if trimmed.contains("<function=") {
            if let call = LFM3ToolProtocol.parse(trimmed, allowedNames: allowedToolNames) {
                return ToolCall(name: call.name, args: call.arguments)
            }
            // Strip native `<tool_call>`/`<function=>` blocks before falling through
            // so JSON inside native arguments is never executed as a second call,
            // while a prose mention of `<function=` does not block real JSON/tool fences.
            let nsText = text as NSString
            fallbackText = nativeCallSpanRegex.stringByReplacingMatches(
                in: text,
                range: NSRange(location: 0, length: nsText.length),
                withTemplate: ""
            )
        }
        // Tolerate the closing fence on the same line as the JSON, and the JSON
        // on the same line as the opener — small models routinely emit
        // ```tool\n{json}``` or ```tool {json}``` without the newlines the old
        // pattern required, which silently dropped the call and left a raw
        // ```tool block in the chat. `\s*` around the capture absorbs either.
        //
        // The `(?![A-Za-z0-9_])` guard anchors the keyword so ```tool does NOT
        // match the prefix of a ```tool_result fence. Without it, a model that
        // echoes a tool_result block before emitting its next tool call had the
        // tool_result matched first (capturing "_result\n{…}", which fails JSON
        // parse) and the real chained call was silently dropped.
        let range = NSRange(fallbackText.startIndex..., in: fallbackText)
        if let match = toolFenceRegex.firstMatch(in: fallbackText, range: range),
           match.numberOfRanges >= 2,
           let r = Range(match.range(at: 1), in: fallbackText),
           let call = parseCallJSON(String(fallbackText[r]), allowedToolNames: allowedToolNames) {
            return call
        }

        // Balanced-object scanning avoids greedy regex failures with nested
        // argument dictionaries and tolerates reasoning text around the JSON.
        for data in candidateJSONObjects(in: fallbackText) {
            if let call = parseCallJSON(data, allowedToolNames: allowedToolNames) { return call }
        }
        return nil
    }

    private static let knownToolNames: Set<String> = Set([
        "calculator", "datetime", "unit_convert", "web_search", "file_read",
        "describe_image", "knowledge_base", "index_document", "generate_image"
    ]).union(GitHubWorkspaceService.toolNames)

    private static func parseCallJSON(_ string: String, allowedToolNames: Set<String>) -> ToolCall? {
        guard let data = string.trimmingCharacters(in: .whitespacesAndNewlines)
            .data(using: .utf8) else { return nil }
        return parseCallJSON(data, allowedToolNames: allowedToolNames)
    }

    private static func parseCallJSON(_ data: Data, allowedToolNames: Set<String>) -> ToolCall? {
        guard let object = try? JSONSerialization.jsonObject(with: data)
            as? [String: Any] else { return nil }
        let raw: [String: Any]
        if let calls = object["tool_calls"] as? [[String: Any]],
           let first = calls.first {
            raw = first
        } else {
            raw = object
        }
        let function = raw["function"] as? [String: Any] ?? raw
        guard let name = function["name"] as? String,
              allowedToolNames.contains(name) else { return nil }
        let value = function["args"]
            ?? function["arguments"]
            ?? function["parameters"]
        let args: [String: Any]
        if let dictionary = value as? [String: Any] {
            args = dictionary
        } else if let encoded = value as? String,
                  let data = encoded.data(using: .utf8),
                  let dictionary = try? JSONSerialization.jsonObject(with: data)
                    as? [String: Any] {
            args = dictionary
        } else if value == nil {
            args = [:]
        } else {
            return nil
        }
        return ToolCall(name: name, args: args)
    }

    private static func candidateJSONObjects(in text: String, proseQuotes: Bool = true) -> [Data] {
        let bytes = Array(text.utf8)
        var candidates: [Data] = []
        var start: Int?
        var depth = 0
        var inString = false
        var escaped = false
        for (index, byte) in bytes.enumerated() {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == 0x5C {
                    escaped = true
                } else if byte == 0x22 {
                    inString = false
                }
                continue
            }
            if byte == 0x22 {
                inString = proseQuotes || depth > 0
            } else if byte == 0x7B {
                if depth == 0 { start = index }
                depth += 1
            } else if byte == 0x7D, depth > 0 {
                depth -= 1
                if depth == 0, let start {
                    candidates.append(Data(bytes[start...index]))
                }
            }
        }
        // Ending inside a string means the prose had an unpaired quote
        // (12" panel), which swallowed every object after it. Rescan with
        // quotes counted only inside an object.
        if inString, proseQuotes {
            return candidates + candidateJSONObjects(in: text, proseQuotes: false)
        }
        return candidates
    }
}
