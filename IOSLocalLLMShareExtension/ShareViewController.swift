import UIKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - ShareViewController
// Entry point for the iOS share sheet. Accepts images, plain text, URLs, and
// Safari web pages (NSExtensionJavaScriptPreprocessingResultsKey payload) from
// any host app, stages the content into the App Group container, and opens
// the main app's inbox. The user opens Token AI to receive the content;
// Share extensions cannot use UIApplication to force a containing-app launch.
//
// Hand-off URLs:
//   tokenai://share?file=<jpg-name>          → image (lens tab)
//   tokenai://share?text=<percent-encoded>   → text snippet (assistant tab)
//   tokenai://share?url=<percent-encoded>    → URL (assistant tab)
//
// Long text shares (>1500 chars) go through the file-staging path instead of
// the URL — iOS truncates open URLs around 2KB and Safari/Mail share
// selections often exceed that. The query becomes ?textfile=<txt-name>.

final class ShareViewController: UIViewController {

    // App Group identifier — must match the main app's entitlements.
    private static let appGroupID = "group.com.token.TokenAI"
    private static let urlScheme  = "tokenai"

    /// Threshold above which we stash text in a file and hand the
    /// filename to the main app instead of inlining via URL query.
    /// 1500 keeps us safely below the 2048-char open-URL cap iOS
    /// enforces even after percent-encoding overhead.
    private static let inlineTextLimit = 1500
    /// Bound decoded image memory inside the extension. A 2,048² BGRA
    /// thumbnail is ~16 MB versus ~190 MB for a decoded 48 MP source.
    private static let sharedImageMaxPixelSize = 2_048
    /// Cap staged text shares to match `AppBridge.handleIncomingTextFile`.
    private static let maxSharedTextBytes = 512 * 1024
    /// Failed/abandoned hand-offs should not leave private content in the
    /// shared container indefinitely.
    private static let stagedFileMaxAge: TimeInterval = 24 * 60 * 60

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black.withAlphaComponent(0.4)
        Task { await processSharedItem() }
    }

    // MARK: - Pipeline

    private func processSharedItem() async {
        guard let extensionItem = extensionContext?.inputItems.first as? NSExtensionItem,
              let attachments = extensionItem.attachments else {
            await dismiss(success: false, error: "No content to share")
            return
        }

        // Prefer a URL when present so Safari "Share page" reaches Assistant
        // instead of Lens analyzing the preview thumbnail. Image-only shares
        // still take the image path.
        let hasURL = attachments.contains {
            $0.hasItemConformingToTypeIdentifier(UTType.url.identifier)
        }
        if !hasURL {
            for attachment in attachments {
                if attachment.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    do {
                        let imageData = try await loadImageData(from: attachment)
                        let stagedURL = try writeToAppGroup(imageData,
                                                           subdir: "SharedImages",
                                                           ext: "jpg")
                        do {
                            let openURL = try imageOpenURL(for: stagedURL)
                            let saved = await saveForMainApp(with: openURL)
                            if !saved {
                                try? FileManager.default.removeItem(at: stagedURL)
                            }
                        } catch {
                            try? FileManager.default.removeItem(at: stagedURL)
                            throw error
                        }
                        return
                    } catch {
                        let ns = error as NSError
                        print("[ShareExtension] image load failed: \(ns.domain) (\(ns.code))")
                    }
                }
            }
        }

        for attachment in attachments {
            // Plain text (Notes selection, Messages copy, etc.)
            if attachment.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                if let text = try? await loadText(from: attachment), !text.isEmpty {
                    await handOffText(text)
                    return
                }
            }
            // URLs (Safari link, Mail link, etc.)
            if attachment.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                if let url = try? await loadURL(from: attachment) {
                    await handOffURL(url)
                    return
                }
            }
        }

        await dismiss(success: false, error: "Unsupported content type")
    }

    // MARK: - Loaders

    private func loadImageData(from attachment: NSItemProvider) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            // Use `loadFileRepresentation` + `CGImageSourceCreateWithURL` so
            // large ProRAW/TIFF/HEIC/GIF images are downsampled from disk
            // instead of buffering the entire encoded file into the ~120 MB
            // extension heap.
            attachment.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { fileURL, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let fileURL else {
                    continuation.resume(throwing: Self.shareError(
                        code: -2,
                        description: "Couldn't read image"
                    ))
                    return
                }
                do {
                    // Process synchronously before this handler returns; the OS
                    // may delete `fileURL` immediately afterward.
                    continuation.resume(returning: try Self.downsampledJPEG(from: fileURL))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func downsampledJPEG(from fileURL: URL) throws -> Data {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(
            fileURL as CFURL,
            sourceOptions as CFDictionary
        ) else {
            throw shareError(code: -2, description: "Couldn't decode image")
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: sharedImageMaxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary
        ) else {
            throw shareError(code: -2, description: "Couldn't resize image")
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw shareError(code: -2, description: "Couldn't prepare image")
        }
        CGImageDestinationAddImage(
            destination,
            thumbnail,
            [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw shareError(code: -2, description: "Couldn't encode image")
        }
        return output as Data
    }

    private func loadText(from attachment: NSItemProvider) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            // NSString's item-provider reading decodes every plain-text
            // representation the old String/Data branches handled.
            _ = attachment.loadObject(ofClass: String.self) { text, error in
                if let text { continuation.resume(returning: text); return }
                continuation.resume(throwing: error ?? NSError(
                    domain: "ShareExtension", code: -4,
                    userInfo: [NSLocalizedDescriptionKey: "Couldn't read text"]))
            }
        }
    }

    private func loadURL(from attachment: NSItemProvider) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            _ = attachment.loadObject(ofClass: URL.self) { url, error in
                if let url { continuation.resume(returning: url); return }
                continuation.resume(throwing: error ?? NSError(
                    domain: "ShareExtension", code: -5,
                    userInfo: [NSLocalizedDescriptionKey: "Couldn't read URL"]))
            }
        }
    }

    // MARK: - Hand-off helpers

    private func handOffText(_ text: String) async {
        // Trim and collapse so we don't blow the URL budget on whitespace.
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            await dismiss(success: false, error: "Empty text")
            return
        }

        do {
            if trimmed.count <= Self.inlineTextLimit {
                let url = try handOffURL(queryName: "text", value: trimmed)
                _ = await saveForMainApp(with: url)
                return
            }
            // Long text stays in the protected App Group staging directory,
            // capped to match AppBridge.handleIncomingTextFile's read limit.
            let data = Self.cappedUTF8Data(from: trimmed)
            let stagedURL = try writeToAppGroup(data,
                                                subdir: "SharedText",
                                                ext: "txt")
            do {
                let openURL = try handOffURL(
                    queryName: "textfile",
                    value: stagedURL.lastPathComponent
                )
                let saved = await saveForMainApp(with: openURL)
                if !saved {
                    try? FileManager.default.removeItem(at: stagedURL)
                }
            } catch {
                try? FileManager.default.removeItem(at: stagedURL)
                throw error
            }
        } catch {
            await dismiss(success: false, error: error.localizedDescription)
        }
    }

    private static func cappedUTF8Data(from text: String, maxBytes: Int = maxSharedTextBytes) -> Data {
        let utf8 = text.utf8
        guard utf8.count > maxBytes else { return Data(utf8) }
        // Walk back to a valid Unicode scalar boundary so a multi-byte
        // character isn't split at the byte cap.
        var endIndex = utf8.index(utf8.startIndex, offsetBy: maxBytes)
        while endIndex > utf8.startIndex && endIndex.samePosition(in: text.unicodeScalars) == nil {
            endIndex = utf8.index(before: endIndex)
        }
        return Data(utf8[..<endIndex])
    }

    private func handOffURL(_ url: URL) async {
        do {
            let openURL = try handOffURL(queryName: "url", value: url.absoluteString)
            _ = await saveForMainApp(with: openURL)
        } catch {
            await dismiss(success: false, error: "Couldn't save this link.")
        }
    }

    private func imageOpenURL(for stagedURL: URL) throws -> URL {
        try handOffURL(queryName: "file", value: stagedURL.lastPathComponent)
    }

    private func handOffURL(queryName: String, value: String) throws -> URL {
        var components = URLComponents()
        components.scheme = Self.urlScheme
        components.host = "share"
        components.queryItems = [URLQueryItem(name: queryName, value: value)]
        guard let url = components.url else {
            throw Self.shareError(code: -6, description: "Couldn't create hand-off URL")
        }
        return url
    }

    // MARK: - Storage

    private func writeToAppGroup(_ data: Data,
                                  subdir: String,
                                  ext: String) throws -> URL {
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Self.appGroupID
        ) else {
            throw NSError(domain: "ShareExtension", code: -3, userInfo: [
                NSLocalizedDescriptionKey: "App Group container missing. Configure entitlements."
            ])
        }
        let stagingDir = containerURL.appendingPathComponent(subdir, isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        removeExpiredStagedFiles(in: stagingDir)
        let fileURL = stagingDir.appendingPathComponent("share-\(UUID().uuidString).\(ext)")
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        return fileURL
    }

    private func removeExpiredStagedFiles(in directory: URL) {
        let cutoff = Date().addingTimeInterval(-Self.stagedFileMaxAge)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return }

        for file in files {
            guard let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  modified < cutoff else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func shareError(code: Int, description: String) -> NSError {
        NSError(
            domain: "ShareExtension",
            code: code,
            userInfo: [NSLocalizedDescriptionKey: description]
        )
    }

    @MainActor
    @discardableResult
    private func saveForMainApp(with url: URL) async -> Bool {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Self.appGroupID
        ) else {
            await dismiss(success: false, error: "Couldn't access Token AI's shared storage.")
            return false
        }
        do {
            try ShareInbox.enqueue(url, in: container)
            await dismiss(success: true, error: nil)
            return true
        } catch {
            await dismiss(success: false, error: "Couldn't save this item to Token AI.")
            return false
        }
    }

    @MainActor
    private func dismiss(success: Bool, error: String?) async {
        let alert = Self.receiptAlert(success: success, error: error) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        }
        present(alert, animated: true)
    }

    /// The review host uses this actual production receipt, including system
    /// Dynamic Type and accessibility, without pretending to perform a share.
    @MainActor
    static func receiptAlert(success: Bool, error: String?, onDone: @escaping () -> Void) -> UIAlertController {
        let alert = UIAlertController(
            title: success ? String(localized: "Saved to Token AI") : String(localized: "Couldn't share"),
            message: success ? String(localized: "Open Token AI to continue with your shared content.") : error,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "Done"), style: .default) { _ in
            onDone()
        })
        return alert
    }
}
