import Foundation

// MARK: - SecurityScopedBookmarkStore
//
// Persists user-selected folder/file URLs as security-scoped bookmarks across
// launches — primarily for Mac Catalyst (`com.apple.security.files.bookmarks.app-scope`),
// where sandboxed apps otherwise lose read/write access to imported local
// model directories or Code workspace folders after restarting.

final class SecurityScopedBookmarkStore: @unchecked Sendable {

    static let shared = SecurityScopedBookmarkStore()

    private let defaults: UserDefaults
    private let keyPrefix: String

    init(defaults: UserDefaults = .standard, keyPrefix: String = "tokenai.securityBookmark.") {
        self.defaults = defaults
        self.keyPrefix = keyPrefix
    }

    /// True when app-scoped security bookmarks are supported on the current
    /// build (always usable on iOS via minimal bookmarks; requires
    /// `com.apple.security.files.bookmarks.app-scope` on sandboxed Mac Catalyst).
    static var supportsPersistentBookmarks: Bool {
        #if targetEnvironment(macCatalyst)
        return EntitlementsProbe.isAppScopeBookmarksUsable
        #else
        return true
        #endif
    }

    /// Save a security-scoped bookmark for a user-selected file or folder URL.
    @discardableResult
    func save(url: URL, forKey key: String) -> Bool {
        guard Self.supportsPersistentBookmarks else { return false }
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }

        #if targetEnvironment(macCatalyst)
        let options: URL.BookmarkCreationOptions = [.withSecurityScope]
        #else
        let options: URL.BookmarkCreationOptions = [.minimalBookmark]
        #endif

        guard let data = try? url.bookmarkData(
            options: options,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else {
            return false
        }
        defaults.set(data, forKey: storageKey(key))
        return true
    }

    /// Resolve a previously persisted bookmark, refreshing stale bookmark data
    /// automatically when possible.
    func resolve(forKey key: String) -> URL? {
        guard let data = defaults.data(forKey: storageKey(key)) else { return nil }
        var isStale = false

        #if targetEnvironment(macCatalyst)
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope]
        #else
        let options: URL.BookmarkResolutionOptions = []
        #endif

        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: options,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }

        if isStale {
            _ = save(url: url, forKey: key)
        }
        return url
    }

    func remove(forKey key: String) {
        defaults.removeObject(forKey: storageKey(key))
    }

    func removeAll() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(keyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    private func storageKey(_ key: String) -> String {
        keyPrefix + key
    }
}
