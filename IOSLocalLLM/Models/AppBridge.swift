import SwiftUI
import UIKit
import CoreImage
import ImageIO

// MARK: - AppBridge
// Connects the Camera tab to the Assistant tab, and routes inbound
// share-extension drops into the analysis pipeline.

@MainActor
final class AppBridge: ObservableObject {
    static let shared = AppBridge()

    /// App Group identifier — must match the share extension.
    #if targetEnvironment(macCatalyst)
    /// macOS App Sandbox requires the team-prefixed group identifier baked
    /// into the Catalyst entitlements (`$(TeamIdentifierPrefix)group.com.token.TokenAI`).
    nonisolated static var appGroupID: String {
        if let groups = EntitlementsProbe.current["com.apple.security.application-groups"] as? [String],
           let match = groups.first(where: { $0.hasSuffix("group.com.token.TokenAI") }) {
            return match
        }
        return "group.com.token.TokenAI"
    }
    #else
    static let appGroupID = "group.com.token.TokenAI"
    #endif

    private static let maxSharedImageBytes: Int64 = 20 * 1024 * 1024
    private static let maxSharedImagePixelSize = 2_048

    // Set by AnalysisPanelView; consumed once by CodingAssistantView
    @Published var pendingCode: PendingCode? = nil

    // Drives tab switch in ContentView. Use `requestTab(_:)` rather than
    // poking the int directly so call sites are self-documenting.
    //   0 = camera (lens), 1 = assistant, 2 = models, 3 = mac (bridge),
    //   4 = voice.
    @Published var requestedTab: Int? = nil

    /// Set by the voice App Intent; ContentView starts the session after switching tabs.
    @Published var pendingVoiceStart = false

    /// Type-safe tab navigation. Centralises the int mapping in one place
    /// so call sites can write `AppBridge.shared.requestTab(.models)`.
    enum Tab: Int { case camera = 0, assistant = 1, models = 2, mac = 3, voice = 4 }

    enum ModelsSection: String {
        case assistant, lens, voice, image
    }

    @Published var requestedDownloads = false

    @Published var requestedModelsSection: ModelsSection? = nil

    func requestTab(_ tab: Tab) {
        requestedTab = tab.rawValue
    }

    func requestModels(_ section: ModelsSection) {
        requestedModelsSection = section
        requestTab(.models)
    }

    /// Image dropped in from the share extension waiting to be analysed.
    @Published var pendingSharedImage: UIImage? = nil

    /// Text or URL dropped in from the share extension waiting to be sent
    /// to the assistant. Consumed by `CodingAssistantView` which prefills
    /// the composer and switches to the chat route. Lives as plain text
    /// so the assistant can decide how to frame it (raw question, URL
    /// summarisation prompt, etc.) rather than baking that policy here.
    @Published var pendingSharedText: SharedTextPayload? = nil

    struct SharedTextPayload: Equatable {
        enum Kind: String { case text, url }
        let kind: Kind
        let body: String
        /// When true the assistant view sends the prefilled prompt
        /// automatically instead of waiting for the user to tap send. Set by
        /// the "Ask Token AI" App Intent so a Siri/Shortcuts request actually
        /// produces an answer rather than just opening the composer.
        var autoSend: Bool = false
        var appendToDraft: Bool = false
    }

    /// Set by the "New Chat" App Intent; CodingAssistantView clears the
    /// current conversation when it drains this on appear / change.
    @Published var pendingNewChat: Bool = false

    /// Set when the user opens a `vzrmcp://pair` or `mcp://pair` deep link.
    /// In-memory only: never persisted and never auto-connects.
    @Published var pendingMCPPairing: MCPPairingReviewRequest? = nil

    /// Set when the user taps a conversation in Spotlight search;
    /// CodingAssistantView loads that conversation when it drains this.
    @Published var pendingOpenConversationID: UUID? = nil

    /// Open a specific stored conversation (from Spotlight) on the assistant tab.
    func openConversation(id: UUID) {
        pendingOpenConversationID = id
        requestTab(.assistant)
    }

    // MARK: - App Intent entry points
    //
    // These mirror the share-extension path (set a pending payload + flip
    // `requestedTab`) so Siri / Shortcuts reuse the exact navigation plumbing
    // the share sheet already proved out. All are @MainActor (the class is),
    // and App Intents call them inside `await MainActor.run { }`.

    /// Prefill the assistant composer with `prompt`; when `autoSend` is true
    /// the view fires it immediately once the app is foreground.
    func askAssistant(_ prompt: String, autoSend: Bool, appendToDraft: Bool = false) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { requestTab(.assistant); return }
        pendingSharedText = SharedTextPayload(kind: .text, body: trimmed, autoSend: autoSend, appendToDraft: appendToDraft)
        requestTab(.assistant)
    }

    /// Start a fresh conversation on the assistant tab.
    func startNewChat() {
        pendingNewChat = true
        requestTab(.assistant)
    }

    /// Jump to the live-caption camera tab.
    func startLiveCaption() { requestTab(.camera) }

    /// Jump to the hands-free voice tab.
    func startVoiceChat() {
        pendingVoiceStart = true
        requestTab(.voice)
    }

    struct PendingCode: Equatable {
        let code: String
        let source: String
        let prefillPrompt: String
    }

    func sendToAssistant(code: String, source: String = "Camera OCR", image: UIImage? = nil) {
        if let image {
            ToolBridge.shared.lastImage = image
        }
        let prompt = """
        I captured the following code via \(source). Please review it:

        ```
        \(code)
        ```
        """
        pendingCode = PendingCode(code: code, source: source, prefillPrompt: prompt)
        requestedTab = 1
    }

    func consume() -> PendingCode? {
        defer { pendingCode = nil }
        return pendingCode
    }

    // MARK: - Share-extension inbound

    /// Drain one share per app opening without replacing an in-flight payload.
    /// Additional queued shares remain available for the next foreground visit.
    func receiveQueuedShare() {
        guard !LegalAcceptanceManager.shared.needsAnyAcceptance,
              pendingSharedText == nil, pendingSharedImage == nil, pendingCode == nil,
              let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: Self.appGroupID
              ) else { return }
        do {
            if let url = try ShareInbox.consumeNext(in: container) {
                handleIncomingURL(url)
            }
        } catch {
            ToastCenter.shared.error("Couldn't receive shared content",
                                     detail: "Open Token AI again to retry.")
        }
    }

    /// Handles both `tokenai://...` custom URLs and `https://mesut.uk/apps/token/...`
    /// Universal Links (`com.apple.developer.associated-domains`).
    /// For `tokenai://share?...` URLs from the share extension, supports four payload shapes:
    ///   • `file=<jpg>`     — staged image, routes to camera/lens tab
    ///   • `textfile=<txt>` — long text staged to a file, routes to assistant
    ///   • `text=<...>`     — short text inlined in the query
    ///   • `url=<...>`      — URL inlined in the query, routes to assistant
    /// The text/URL paths land in `pendingSharedText` and switch to the
    /// assistant tab so CodingAssistantView can prefill the composer.
    func handleIncomingURL(_ url: URL) {
        let scheme = url.scheme?.lowercased()
        if scheme == "https",
           let host = url.host?.lowercased(),
           host == "mesut.uk" || host == "www.mesut.uk" {
            handleUniversalLink(url)
            return
        }
        if scheme == "vzrmcp" || scheme == "mcp" {
            guard !LegalAcceptanceManager.shared.needsAnyAcceptance else {
                ToastCenter.shared.info("Finish setup first",
                                        detail: "Accept the terms before pairing an MCP server.")
                return
            }
            if let parsed = LocalMCPKitBridge.parsePairing(url.absoluteString) {
                pendingMCPPairing = MCPPairingReviewRequest(payload: parsed.payload, validatedURL: parsed.validatedURL)
            }
            return
        }
        guard scheme == "tokenai" else { return }
        let host = url.host?.lowercased()
        if host == "downloads" {
            requestTab(.models); requestedDownloads = true
            return
        }
        if host == "mcp-oauth" {
            // Handled by ASWebAuthenticationSession; ignore stray launches cleanly.
            return
        }
        guard host == "share" else { return }
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = comps.queryItems
        else { return }
        let lookup = Dictionary(items.compactMap { item -> (String, String)? in
            guard let v = item.value else { return nil }
            return (item.name, v)
        }, uniquingKeysWith: { first, _ in first })

        if let file = lookup["file"] {
            if LegalAcceptanceManager.shared.needsAnyAcceptance {
                deferShareUntilAfterLegalAcceptance(comps)
                return
            }
            handleIncomingImage(filename: file)
            return
        }
        if let textfile = lookup["textfile"] {
            if LegalAcceptanceManager.shared.needsAnyAcceptance {
                deferShareUntilAfterLegalAcceptance(comps)
                return
            }
            handleIncomingTextFile(filename: textfile)
            return
        }
        if let text = lookup["text"] {
            handleIncomingText(text, kind: .text)
            return
        }
        if let urlString = lookup["url"] {
            handleIncomingText(urlString, kind: .url)
            return
        }
    }

    /// Re-queues a staged share URL without touching or deleting the underlying
    /// staged file so `ContentView` can drain it after legal acceptance.
    private func deferShareUntilAfterLegalAcceptance(_ components: URLComponents) {
        var normalized = components
        normalized.scheme = "tokenai"
        normalized.host = "share"
        guard let normalizedURL = normalized.url,
              let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: Self.appGroupID
              ) else { return }
        try? ShareInbox.enqueue(normalizedURL, in: container)
    }

    private func handleUniversalLink(_ url: URL) {
        let components = url.pathComponents.filter { $0 != "/" }
        let route: String?
        if components.count >= 3, components[0] == "apps", components[1] == "token" {
            route = components[2].lowercased()
        } else if components.count >= 2, components[0] == "token" {
            route = components[1].lowercased()
        } else {
            route = nil
        }

        switch route {
        case "downloads":
            requestTab(.models)
            requestedDownloads = true
        case "voice":
            startVoiceChat()
        case "camera":
            startLiveCaption()
        case "ask":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "q" || $0.name == "prompt" })?.value
            if let query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                askAssistant(query, autoSend: false)
            } else {
                requestTab(.assistant)
            }
        case "open":
            requestTab(.assistant)
        default:
            break
        }
    }

    /// `tokenai://share?file=…` is a PUBLIC custom URL scheme — any app or web
    /// page can invoke it. The filename must be a single safe path component so
    /// a value like "../../Documents/conversations.json" can't escape the
    /// staging dir and give an out-of-app caller arbitrary read/delete in our
    /// container. `nonisolated` — pure string check with no actor state.
    nonisolated static func isSafeShareFilename(_ name: String) -> Bool {
        !name.isEmpty
            && !name.contains("\0")
            && !name.contains("/")
            && !name.contains("\\")
            && !name.contains("..")
            && !name.hasPrefix(".")
            && (name as NSString).pathComponents.count == 1
    }

    /// Defense-in-depth check ensuring `candidate` still resides inside
    /// `directory` after resolving symlinks and standardizing both paths.
    nonisolated static func isResolvedPathInside(directory: URL, candidate: URL) -> Bool {
        let resolvedDir = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL.path
        return resolvedCandidate.hasPrefix(resolvedDir + "/")
    }

    /// Bounded ImageIO decode that checks file type/size and downsamples via
    /// thumbnail generation instead of buffering an entire image into memory.
    nonisolated static func loadBoundedImage(
        from url: URL,
        maxBytes: Int64 = maxSharedImageBytes,
        maxPixelSize: Int = maxSharedImagePixelSize
    ) -> UIImage? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileType = attrs[.type] as? FileAttributeType,
              fileType == .typeRegular,
              let fileSize = attrs[.size] as? Int64,
              fileSize > 0,
              fileSize <= maxBytes else {
            return nil
        }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary
        ) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    /// Resolves `filename` inside `subdir` of the App Group container, rejecting
    /// traversal and symlink escapes. Returns nil (and toasts) on misconfig or an unsafe name.
    private func stagedShareURL(subdir: String, filename: String) -> URL? {
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Self.appGroupID
        ) else {
            ToastCenter.shared.error("Share extension misconfigured",
                                      detail: "App Group container not found.")
            return nil
        }
        guard Self.isSafeShareFilename(filename) else {
            ToastCenter.shared.error("Invalid shared file")
            return nil
        }
        let dir = containerURL.appendingPathComponent(subdir, isDirectory: true)
        let url = dir.appendingPathComponent(filename)
        // Defense in depth: the resolved path (including symlinks) must still live inside `dir`.
        guard Self.isResolvedPathInside(directory: dir, candidate: url) else {
            ToastCenter.shared.error("Invalid shared file")
            return nil
        }
        return url
    }

    private func handleIncomingImage(filename: String) {
        guard let stagedURL = stagedShareURL(subdir: "SharedImages", filename: filename) else { return }
        // Single-use: remove the staged file on EVERY exit path (incl. decode
        // failure) so corrupt/oversized shares don't leak files into the
        // container (a disk + privacy residue).
        defer { try? FileManager.default.removeItem(at: stagedURL) }

        guard let image = Self.loadBoundedImage(from: stagedURL) else {
            ToastCenter.shared.error("Couldn't open shared image")
            return
        }
        pendingSharedImage = image
        ToolBridge.shared.lastImage = image
        requestedTab = Tab.camera.rawValue
        ToastCenter.shared.info("Shared image received")
    }

    private func handleIncomingTextFile(filename: String) {
        guard let stagedURL = stagedShareURL(subdir: "SharedText", filename: filename) else { return }
        defer { try? FileManager.default.removeItem(at: stagedURL) }

        // Cap the read so a malicious/huge shared .txt can't be slurped whole
        // into memory and dumped into the composer. Read up to the cap via a
        // FileHandle, not Data(contentsOf:) of the entire file. String(decoding:)
        // is lossy so a UTF-8 sequence split by the byte cap degrades to U+FFFD
        // rather than failing the whole import.
        let maxBytes = 512 * 1024
        guard let fh = try? FileHandle(forReadingFrom: stagedURL) else {
            ToastCenter.shared.error("Couldn't open shared text")
            return
        }
        defer { try? fh.close() }
        let data = (try? fh.read(upToCount: maxBytes + 1)) ?? Data()
        let truncated = data.count > maxBytes
        let text = String(decoding: data.prefix(maxBytes), as: UTF8.self)
        if truncated {
            ToastCenter.shared.info("Shared text was long",
                                    detail: "Only the first part was added to the composer.")
        }
        handleIncomingText(text, kind: .text)
    }

    private func handleIncomingText(_ raw: String, kind: SharedTextPayload.Kind) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pendingSharedText = SharedTextPayload(kind: kind, body: trimmed)
        requestedTab = Tab.assistant.rawValue
        let detail = trimmed.count > 60
            ? String(trimmed.prefix(60)) + "…"
            : trimmed
        ToastCenter.shared.info(
            kind == .url ? "Shared link received" : "Shared text received",
            detail: detail
        )
    }
}
