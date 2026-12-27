import Foundation

// MARK: - WebActivityLogger
// User-visible log of every outbound web request and every redaction. Stored
// on-device only in an encrypted Application Support file excluded from backup
// (never in unencrypted UserDefaults). URLs are stripped to scheme://host[:port]/path
// and raw user search queries are never persisted. Rotated at 500 entries / 1 MB.

@MainActor
public final class WebActivityLogger: ObservableObject {

    public static let shared = WebActivityLogger()

    @Published public private(set) var entries: [WebActivityLogEntry] = []

    private let maxEntries = 500
    static let legacyUserDefaultsKey = "ioslocalllm.webtool.activity.v1"

    static var storageDirectoryURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WebActivity", isDirectory: true)
    }

    static var storageFileURL: URL {
        storageDirectoryURL.appendingPathComponent("activity.json")
    }

    private init() { load() }

    public func record(_ entry: WebActivityLogEntry) {
        let sanitized = Self.sanitize(entry)
        entries.insert(sanitized, at: 0)
        if entries.count > maxEntries { entries = Array(entries.prefix(maxEntries)) }
        save()
    }

    public func clear() {
        entries = []
        UserDefaults.standard.removeObject(forKey: Self.legacyUserDefaultsKey)
        try? FileManager.default.removeItem(at: Self.storageFileURL)
        try? FileManager.default.removeItem(at: Self.storageDirectoryURL)
    }

    // MARK: - Sanitization

    /// Strips userinfo, query parameters, and fragments from URLs, leaving only
    /// `scheme://host[:port]/path`.
    public nonisolated static func sanitizedURLString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = components.host, !host.isEmpty else {
            return sanitizedSearchSummary(trimmed)
        }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return components.url?.absoluteString ?? "\(scheme)://\(host)"
    }

    /// Replaces raw user search queries (derived from prompts) with redacted
    /// metadata so prompt text is never written to persistent storage.
    public nonisolated static func sanitizedSearchSummary(_ query: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("Web search (") && trimmed.hasSuffix(" chars)") {
            return trimmed
        }
        return "Web search (\(trimmed.count) chars)"
    }

    public nonisolated static func sanitize(_ entry: WebActivityLogEntry) -> WebActivityLogEntry {
        let sanitizedTarget: String
        switch entry.kind {
        case .search:
            sanitizedTarget = sanitizedSearchSummary(entry.queryOrURL)
        case .fetch, .injectionFlagged, .rateLimited:
            sanitizedTarget = sanitizedURLString(entry.queryOrURL)
        case .error:
            let trimmed = entry.queryOrURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if let components = URLComponents(string: trimmed),
               let scheme = components.scheme?.lowercased(),
               (scheme == "http" || scheme == "https"),
               components.host?.isEmpty == false {
                sanitizedTarget = sanitizedURLString(trimmed)
            } else {
                sanitizedTarget = sanitizedSearchSummary(trimmed)
            }
        }
        let sanitizedNote = entry.note.map { PIIRedactor.redact($0) }
        return WebActivityLogEntry(
            id: entry.id,
            timestamp: entry.timestamp,
            kind: entry.kind,
            provider: entry.provider,
            queryOrURL: sanitizedTarget,
            statusCode: entry.statusCode,
            bytesIn: entry.bytesIn,
            durationMs: entry.durationMs,
            fromCache: entry.fromCache,
            note: sanitizedNote
        )
    }

    // MARK: - Persistence

    private func load() {
        // Purge any legacy unencrypted UserDefaults activity log immediately.
        if UserDefaults.standard.object(forKey: Self.legacyUserDefaultsKey) != nil {
            UserDefaults.standard.removeObject(forKey: Self.legacyUserDefaultsKey)
        }
        guard let data = try? Data(contentsOf: Self.storageFileURL),
              let decoded = try? JSONDecoder().decode([Stored].self, from: data)
        else { return }
        entries = decoded.map { Self.sanitize($0.entry) }
    }

    private func save() {
        let stored = entries.prefix(maxEntries).map(Stored.init)
        guard let data = try? JSONEncoder().encode(Array(stored)) else { return }
        // Soft-cap on byte size: drop oldest until under 1 MB.
        if data.count > 1_000_000 {
            entries = Array(entries.prefix(entries.count / 2))
            save()
            return
        }
        let fm = FileManager.default
        var dirURL = Self.storageDirectoryURL
        try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
        var dirValues = URLResourceValues()
        dirValues.isExcludedFromBackup = true
        try? dirURL.setResourceValues(dirValues)

        var fileURL = Self.storageFileURL
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        var fileValues = URLResourceValues()
        fileValues.isExcludedFromBackup = true
        try? fileURL.setResourceValues(fileValues)
    }

    /// `WebActivityLogEntry` carries an `Error`-shaped enum field which we
    /// don't actually persist — we serialize a simplified shape instead.
    private struct Stored: Codable {
        var id: UUID
        var ts: Date
        var kindRaw: String
        var providerRaw: String?
        var queryOrURL: String
        var statusCode: Int?
        var bytesIn: Int?
        var durationMs: Int?
        var fromCache: Bool
        var note: String?

        init(_ e: WebActivityLogEntry) {
            self.id = e.id
            self.ts = e.timestamp
            self.kindRaw = e.kind.rawValue
            self.providerRaw = e.provider?.rawValue
            self.queryOrURL = e.queryOrURL
            self.statusCode = e.statusCode
            self.bytesIn = e.bytesIn
            self.durationMs = e.durationMs
            self.fromCache = e.fromCache
            self.note = e.note
        }

        var entry: WebActivityLogEntry {
            WebActivityLogEntry(
                id: id, timestamp: ts,
                kind: WebActivityLogEntry.Kind(rawValue: kindRaw) ?? .error,
                provider: providerRaw.flatMap { WebSearchProvider(rawValue: $0) },
                queryOrURL: queryOrURL,
                statusCode: statusCode, bytesIn: bytesIn,
                durationMs: durationMs, fromCache: fromCache, note: note
            )
        }
    }
}
