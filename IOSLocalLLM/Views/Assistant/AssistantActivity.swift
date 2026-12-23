import Foundation

/// Pure helpers for in-chat activity cards. Kept off SwiftUI so the
/// transcript can render streaming / approval / tool-result chrome without
/// changing the generate or ToolRunner loops.
enum AssistantActivity {
    enum Status: Equatable {
        case generating
        case reasoning
        case preparingTool(String)
        case runningTool(String)
        case awaitingApproval(String)
    }

    struct ToolResultPayload: Equatable {
        let name: String
        let result: String
    }

    enum ToolStatus: Equatable { case success, failure, cancelled }

    struct TranscriptRow: Identifiable {
        let messages: [ChatMessage]
        let isToolGroup: Bool
        var id: UUID { messages[0].id }
    }

    /// Group only adjacent tool results, preserving transcript order and IDs.
    static func transcriptRows(_ messages: [ChatMessage]) -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        for message in messages {
            let isTool = (message.role == .user || message.role == .tool)
                && parseToolResult(message.content) != nil
            if isTool, rows.last?.isToolGroup == true {
                let last = rows.removeLast()
                rows.append(.init(messages: last.messages + [message], isToolGroup: true))
            } else {
                rows.append(.init(messages: [message], isToolGroup: isTool))
            }
        }
        return rows
    }

    /// Saved positions from before pill grouping still resolve to their visible row.
    static func transcriptRowID(for messageID: UUID, in messages: [ChatMessage]) -> UUID {
        transcriptRows(messages).first { row in
            row.messages.contains { $0.id == messageID }
        }?.id ?? messageID
    }

    static func toolStatus(result: String) -> ToolStatus {
        let text = result.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("the user cancelled") || text.hasPrefix("the user declined")
            || text.hasPrefix("the user did not choose a readable file.") {
            return .cancelled
        }
        if text.hasPrefix("error:") || text.hasPrefix("failed") || text.hasPrefix("couldn't")
            || text.hasPrefix("could not") || text.hasPrefix("[timed out")
            || text.hasPrefix("web search failed:") || text.hasPrefix("file read failed:") {
            return .failure
        }
        return .success
    }

    /// True once the user declined or cancelled a tool since their last
    /// message. The rest of that turn answers without tools: offered them
    /// again, small models asked for another one (a declined image, then a
    /// web search) instead of answering.
    static func userDeclinedToolThisTurn(_ messages: [ChatMessage]) -> Bool {
        toolResultsThisTurn(messages).contains { toolStatus(result: $0) == .cancelled }
    }

    /// Whether the turn may still call tools: nothing was declined and the
    /// step limit is not used up.
    static func toolsAllowedThisTurn(_ messages: [ChatMessage]) -> Bool {
        !toolResultsThisTurn(messages).contains {
            toolStatus(result: $0) == .cancelled || $0 == toolLimitResult
        }
    }

    /// Answers a call made after the last allowed step, so the model closes
    /// the turn in words instead of leaving the raw call as its reply.
    static let toolLimitResult =
        "Error: the tool step limit for this reply is reached. Answer now with the results you already have, without calling a tool."

    static let toolTurnEndedMessage =
        "I couldn’t finish this answer without another tool. Send a message to continue."

    private static func toolResultsThisTurn(_ messages: [ChatMessage]) -> [String] {
        var results: [String] = []
        for message in messages.reversed() where message.role == .user {
            guard let result = parseToolResult(message.content) else { break }
            results.append(result.result)
        }
        return results
    }

    static func toolPillTitle(name: String, result: String) -> String {
        if name.hasPrefix("mcp_"),
           let card = MCPLinuxVMCard.parse(tool: name, payload: result) {
            return card.pillTitle
        }
        switch toolStatus(result: result) {
        case .failure: return "\(name) failed"
        case .cancelled: return "\(displayName(forTool: name)) cancelled"
        case .success:
            if ["read_file", "read_file_range"].contains(name), result.hasPrefix("File: "), let line = result.split(separator: "\n").first {
                return "Read \(String(line.dropFirst(6).prefix(64)))"
            }
            if ["write_file", "replace_text", "delete_file", "upload_attachment", "redact_secrets", "move_file"].contains(name),
               result.hasPrefix("Staged ") {
                return String((result.components(separatedBy: ". ").first ?? result).prefix(80))
            }
            if toolResultKind(name: name) == .file {
                // FileAttachmentService puts metadata before the document payload.
                // Name the actual file rather than its reference-material header.
                if result.hasPrefix("ATTACHED FILES"), let file = result.split(separator: "\n")
                    .first(where: { $0.hasPrefix("File [1]: ") }) {
                    return "Read \(String(file.dropFirst("File [1]: ".count).prefix(64)))"
                }
                let firstLine = result.trimmingCharacters(in: .whitespacesAndNewlines)
                    .split(separator: "\n").first.map(String.init) ?? ""
                if firstLine.hasPrefix("Read ") { return String(firstLine.prefix(80)) }
                if !firstLine.isEmpty { return "Read \(String(firstLine.prefix(64)))" }
                return "Read a local file"
            }
            let summary = toolResultSummary(name: name, result: result)
            return "\(displayName(forTool: name)) · \(String(summary.prefix(64)))"
        }
    }

    /// Timing belongs to the message, so scrolling a row offscreen cannot restart it.
    static func updateReasoningTiming(_ message: inout ChatMessage,
                                      expectsImplicitThinking: Bool, now: Date = .now) {
        let content = message.content
        let closed = content.contains("</think>") || content.contains("</analysis>")
            || content.contains("<channel|>") || content.contains("[/THINK]")
        let open = content.contains("<think>") || content.contains("<analysis>")
            || content.contains("<|channel>") || content.contains("[THINK]")
            || (expectsImplicitThinking && !closed && !content.isEmpty)
        if message.reasoningStartedAt == nil, open || (expectsImplicitThinking && closed) {
            message.reasoningStartedAt = now
        }
        if closed, message.reasoningDuration == nil, let started = message.reasoningStartedAt {
            message.reasoningDuration = max(0, now.timeIntervalSince(started))
        }
    }

    static func finishReasoningTiming(_ message: inout ChatMessage, now: Date = .now) {
        guard message.reasoningDuration == nil, let started = message.reasoningStartedAt else { return }
        message.reasoningDuration = max(0, now.timeIntervalSince(started))
    }

    static func normalizeCompletedReply(_ message: inout ChatMessage, expectsImplicitThinking: Bool) {
        var content = AssistantOutputSanitizer.normalizeReasoningMarkup(message.content)
        if expectsImplicitThinking, message.reasoningStartedAt != nil, !content.contains("<think>"), !content.isEmpty {
            content = "<think>" + content
        }
        message.content = content
    }

    /// Returns false only when this protocol-only turn has no thoughts to keep.
    @discardableResult
    static func retainReasoningForTool(_ message: inout ChatMessage) -> Bool {
        let presentation = AssistantReplyPresentation(content: message.content, isStreaming: false)
        let hasReasoning = presentation.hasReasoning || message.reasoningStartedAt != nil
        // The model reads its own call again before the result; without it,
        // small models repeat a call they no longer know they made.
        message.modelContent = message.content
        message.content = hasReasoning ? "<think>" + presentation.reasoning + "</think>" : ""
        message.isStreaming = false
        return hasReasoning
    }

    static func streamingStatus(
        content: String,
        detectedToolName: String?
    ) -> Status {
        if let name = detectedToolName, !name.isEmpty {
            return .preparingTool(name)
        }
        if isOpenReasoning(content) {
            return .reasoning
        }
        return .generating
    }

    static func isOpenReasoning(_ content: String) -> Bool {
        let c = content
        if c.contains("<think>"), !c.contains("</think>") { return true }
        if !c.contains("<think>"), c.contains("</think>") { return false }
        return false
    }

    static func displayName(forTool name: String) -> String {
        if name.hasPrefix("mcp_") {
            if let friendly = MCPCapabilityPack.friendlyTitle(forToolName: name) {
                return friendly
            }
            let trimmed = name.dropFirst(4)
            let parts = trimmed.split(separator: "_", maxSplits: 1, omittingEmptySubsequences: true)
            if parts.count == 2 {
                return "\(parts[0]) · \(parts[1].replacingOccurrences(of: "_", with: " "))"
            }
            return trimmed.replacingOccurrences(of: "_", with: " ")
        }
        return name.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func symbol(forTool name: String) -> String {
        if name.hasPrefix("mcp_") {
            let stripped = MCPCapabilityPack.strippedToolName(name)
            if stripped.hasPrefix("browser_") { return "safari" }
            return MCPCapabilityPack.pack(forToolName: name)?.symbol ?? "puzzlepiece.extension"
        }
        if ["git_log", "git_diff", "create_branch", "open_pull_request", "revert_last_commit", "check_run_status", "request_user_approval"].contains(name) { return "arrow.triangle.branch" }
        let lower = name.lowercased()
        if lower.contains("web") || lower.contains("search") { return "globe" }
        if lower.contains("file") { return "doc.text" }
        if lower.contains("vision") || lower.contains("image") { return "eye" }
        if lower.contains("memory") || lower.contains("knowledge") { return "brain.head.profile" }
        if lower.contains("calc") { return "function" }
        if lower.contains("date") || lower.contains("time") { return "clock" }
        return "wrench.and.screwdriver"
    }

    static func parseToolResult(_ content: String) -> ToolResultPayload? {
        let t = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("```tool_result") else { return nil }
        // Remove only the envelope. Tool output can itself contain fenced
        // code; replacing every backtick fence silently corrupts that output.
        guard t.hasSuffix("```") else { return nil }
        let inner = String(t.dropFirst("```tool_result".count).dropLast(3))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = inner.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let name = (obj["name"] as? String) ?? "tool"
        let result: String = {
            if let s = obj["result"] as? String { return s }
            if let r = obj["result"] { return String(describing: r) }
            return ""
        }()
        return ToolResultPayload(name: name, result: result)
    }

    static func statusTitle(_ status: Status) -> String {
        switch status {
        case .generating: return "Generating"
        case .reasoning: return "Reasoning…"
        case .preparingTool(let name): return "Preparing \(displayName(forTool: name))"
        case .runningTool(let name): return "Running \(displayName(forTool: name))"
        case .awaitingApproval(let name): return "Needs approval · \(displayName(forTool: name))"
        }
    }

    /// Stop means the user cancelled the turn. A late tool result may still
    /// land, but it must not start another generate.
    static func shouldFollowUpAfterTool(aborted: Bool) -> Bool {
        !aborted
    }

    /// A started image evicts the chat model, so a follow-up reply would die
    /// mid-stream and leave an unanswered tool call the model repeats on the
    /// next turn. The chat closes that turn itself once the image lands.
    static func shouldFollowUpAfterTool(aborted: Bool, name: String, result: String) -> Bool {
        shouldFollowUpAfterTool(aborted: aborted)
            && !(name == "generate_image" && result.hasPrefix("Started generating"))
    }

    /// A finished image turn reaches the model as its caption alone. With the
    /// generate_image call and result left in, LFM3 1.7B answered the next
    /// request ("write a animation html") with another image in 10/10 runs;
    /// without them, 1/10, the same as a fresh chat. The latest result stays
    /// so a follow-up can still read it.
    static func collapsingFinishedImageTurns(_ dialog: [ChatMessage]) -> [ChatMessage] {
        var dropped = Set<UUID>()
        for (index, message) in dialog.enumerated().dropLast()
        where message.role == .user && parseToolResult(message.content)?.name == "generate_image" {
            dropped.insert(message.id)
            if let call = dialog[..<index].last(where: { $0.role == .assistant }),
               ToolRunner.extractCall(from: call.contentForModel)?.name == "generate_image" {
                dropped.insert(call.id)
            }
        }
        return dialog.filter { !dropped.contains($0.id) }
    }

    /// The model may start an image only when the user's own message asks for
    /// one. On the iPhone, LFM3 1.7B still called generate_image for "Need a
    /// animated background html code" after an image turn. An image word, or a
    /// generate/create verb with no code in sight, in the app's languages.
    /// ponytail: keyword heuristic; a miss only means the model answers in text.
    static func asksForImage(_ request: String) -> Bool {
        func fold(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
        let text = fold(request)
        let words = text.components(separatedBy: CharacterSet.letters.inverted)
        func matches(wordStarts: [String], anywhere: [String]) -> Bool {
            let starts = wordStarts.map(fold), inside = anywhere.map(fold)
            return words.contains { word in starts.contains { word.hasPrefix($0) } }
                || inside.contains { text.contains($0) }
        }
        let imageWord = matches(
            wordStarts: ["imag", "pict", "photo", "foto", "draw", "paint", "sketch", "illustr", "ilustr",
                         "wallpaper", "logo", "bild", "zeichn", "gemälde", "dibuj", "desen", "pint",
                         "poză", "poze", "resim", "resm", "görsel", "çiz", "изображ", "картин", "рисун",
                         "нарису", "фото", "иллюстр", "εικόν", "φωτογραφ", "ζωγραφ", "σχεδι"],
            anywhere: ["画像", "絵", "写真", "イラスト", "描", "तस्वीर", "चित्र", "फोटो", "इमेज", "छवि", "صور", "رسم"])
        if imageWord { return true }
        let generateVerb = matches(
            wordStarts: ["gener", "create", "erstell", "erzeug", "crea", "crie", "cria", "üret", "oluştur",
                         "сгенер", "генер", "созда", "δημιουργ"],
            anywhere: ["生成", "作成", "जनरेट", "أنشئ"])
        let code = matches(
            wordStarts: ["html", "css", "cod", "script", "json", "sql", "svg", "program", "web", "kod",
                         "код", "κώδικ"],
            anywhere: ["コード", "कोड", "كود"])
        return generateVerb && !code
    }

    static func canResumeTruncatedReply(
        hitTokenLimit: Bool?,
        isStreaming: Bool,
        wasInterrupted: Bool?
    ) -> Bool {
        hitTokenLimit == true && !isStreaming && wasInterrupted != true
    }

    static func continuationMessageIndex(in messages: [ChatMessage]) -> Int? {
        guard let idx = messages.lastIndex(where: { $0.role == .assistant }) else {
            return nil
        }
        let message = messages[idx]
        guard canResumeTruncatedReply(
            hitTokenLimit: message.hitTokenLimit,
            isStreaming: message.isStreaming,
            wasInterrupted: message.wasInterrupted
        ) else { return nil }
        return idx
    }

    enum ToolResultKind: Equatable {
        case web, file, calculator, image, datetime, knowledge, other
    }

    static func toolResultKind(name: String) -> ToolResultKind {
        let lower = name.lowercased()
        if lower.contains("web") || lower.contains("search") { return .web }
        if lower.contains("file") { return .file }
        if lower.contains("calc") { return .calculator }
        if lower.contains("image") || lower.contains("vision") { return .image }
        if lower.contains("date") || lower.contains("time") { return .datetime }
        if lower.contains("knowledge") || lower.contains("index") { return .knowledge }
        return .other
    }

    static func toolResultSummary(name: String, result: String) -> String {
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = trimmed.split(separator: "\n", omittingEmptySubsequences: true)
            .first.map(String.init) ?? trimmed
        switch toolResultKind(name: name) {
        case .calculator:
            return firstLine.isEmpty ? "Calculated on device" : firstLine
        case .file:
            if firstLine.isEmpty { return "Read a local file" }
            return "File · \(firstLine)"
        case .web:
            return firstLine.isEmpty ? "Web search finished" : String(firstLine.prefix(80))
        case .image:
            return trimmed.hasPrefix("Started generating") ? "Image generation started" : "Image tool finished"
        case .datetime:
            return firstLine.isEmpty ? "Current time" : firstLine
        case .knowledge:
            return firstLine.isEmpty ? "Knowledge Base result" : String(firstLine.prefix(80))
        case .other:
            return firstLine.isEmpty ? "Completed on device" : String(firstLine.prefix(80))
        }
    }

    static func citationTitle(visibleCount: Int) -> String {
        visibleCount == 1 ? "Used 1 web source" : "Used \(visibleCount) web sources"
    }

    enum ImageStatus: Equatable {
        case downloading(Double)
        case loading
        case generating(Double)
        case failed(String)
    }

    static func imageGenerationSubtitle(_ status: ImageStatus) -> String {
        switch status {
        case .downloading(let p):
            return "Downloading · \(Int((p * 100).rounded()))%"
        case .loading:
            return "Loading image model"
        case .generating(let p):
            return "Generating · \(Int((p * 100).rounded()))%"
        case .failed:
            return "Image generation failed"
        }
    }
}
