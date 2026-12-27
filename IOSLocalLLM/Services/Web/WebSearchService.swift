import Foundation

// MARK: - WebSearchService
// Provider-aware search facade. Each provider implementation is a small
// `Sendable` struct + free function — no heavy abstractions. The orchestrator
// (WebToolService) calls `search(query:settings:)` and gets back a vetted
// list of `WebSearchResult`.

public actor WebSearchService {

    private let session: URLSession
    private let redirectGuard: SearchRedirectGuard
    private let validator: URLSafetyValidator
    private static let maxResponseBytes = 2 * 1024 * 1024 // 2 MiB ceiling

    public init(validator: URLSafetyValidator) {
        self.validator = validator
        self.redirectGuard = SearchRedirectGuard(validator: validator)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 20
        cfg.httpAdditionalHeaders = [
            "User-Agent": "ios-local-llm/1.0 (Web Tool; +on-device)"
        ]
        self.session = URLSession(configuration: cfg, delegate: redirectGuard, delegateQueue: nil)
    }

    private func fetchBoundedData(for request: URLRequest) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            data.append(byte)
            if data.count > Self.maxResponseBytes {
                throw WebToolError.searchParsingFailed
            }
        }
        return (data, response)
    }

    public func search(query: String, settings: WebToolSettings) async throws -> [WebSearchResult] {
        switch settings.provider {
        case .directURLOnly:
            return []
        case .duckduckgoHTML:
            return try await searchDuckDuckGoHTML(query: query, max: settings.maxSearchResults)
        case .brave:
            return try await searchBrave(query: query, max: settings.maxSearchResults)
        case .tavily:
            return try await searchTavily(query: query, max: settings.maxSearchResults)
        case .exa:
            return try await searchExa(query: query, max: settings.maxSearchResults)
        case .searxng:
            guard let endpoint = settings.searxngEndpoint else {
                throw WebToolError.providerEndpointMissing
            }
            return try await searchSearXNG(endpoint: endpoint, query: query, max: settings.maxSearchResults)
        case .custom:
            guard let endpoint = settings.customSearchEndpoint else {
                throw WebToolError.providerEndpointMissing
            }
            return try await searchCustom(endpoint: endpoint, query: query, max: settings.maxSearchResults)
        }
    }

    // MARK: - DuckDuckGo (HTML scrape — experimental)

    private func searchDuckDuckGoHTML(query: String, max: Int) async throws -> [WebSearchResult] {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "html.duckduckgo.com"
        comps.path = "/html/"
        comps.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = comps.url else {
            throw WebToolError.providerEndpointMissing
        }
        let (data, response) = try await fetchBoundedData(for: URLRequest(url: url))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else {
            throw WebToolError.searchParsingFailed
        }
        let out = Self.parseDuckDuckGoHTMLResults(html, max: max)
        if out.isEmpty { throw WebToolError.searchParsingFailed }
        return out
    }

    // MARK: - Brave

    private func searchBrave(query: String, max: Int) async throws -> [WebSearchResult] {
        guard let key = KeychainStore.get(account: "brave.apiKey") else {
            throw WebToolError.providerAuthFailed
        }
        var components = URLComponents(string: "https://api.search.brave.com/res/v1/web/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "count", value: String(max))]
        guard let url = components?.url else {
            throw WebToolError.providerEndpointMissing
        }
        var req = URLRequest(url: url)
        req.setValue(key, forHTTPHeaderField: "X-Subscription-Token")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await fetchBoundedData(for: req)
        guard let http = response as? HTTPURLResponse else { throw WebToolError.searchParsingFailed }
        if http.statusCode == 401 || http.statusCode == 403 { throw WebToolError.providerAuthFailed }
        guard http.statusCode == 200 else { throw WebToolError.searchParsingFailed }

        struct BraveResponse: Decodable {
            struct Web: Decodable {
                struct Result: Decodable {
                    let title: String
                    let url: String
                    let description: String?
                }
                let results: [Result]?
            }
            let web: Web?
        }
        guard let decoded = try? JSONDecoder().decode(BraveResponse.self, from: data),
              let results = decoded.web?.results else {
            throw WebToolError.searchParsingFailed
        }
        return results.prefix(max).compactMap { r in
            guard let u = URL(string: r.url) else { return nil }
            return WebSearchResult(title: r.title, url: u,
                                   snippet: r.description ?? "",
                                   provider: .brave)
        }
    }

    // MARK: - Tavily

    private func searchTavily(query: String, max: Int) async throws -> [WebSearchResult] {
        guard let key = KeychainStore.get(account: "tavily.apiKey") else {
            throw WebToolError.providerAuthFailed
        }
        guard let url = URL(string: "https://api.tavily.com/search") else {
            throw WebToolError.providerEndpointMissing
        }
        let body: [String: Any] = [
            "api_key": key,
            "query": query,
            "max_results": max,
            "include_raw_content": true
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await fetchBoundedData(for: req)
        guard let http = response as? HTTPURLResponse else { throw WebToolError.searchParsingFailed }
        if http.statusCode == 401 || http.statusCode == 403 { throw WebToolError.providerAuthFailed }
        guard http.statusCode == 200 else { throw WebToolError.searchParsingFailed }

        struct TavilyResponse: Decodable {
            struct Result: Decodable {
                let title: String
                let url: String
                let content: String?
                let raw_content: String?
            }
            let results: [Result]
        }
        guard let decoded = try? JSONDecoder().decode(TavilyResponse.self, from: data) else {
            throw WebToolError.searchParsingFailed
        }
        return decoded.results.prefix(max).compactMap { r in
            guard let u = URL(string: r.url) else { return nil }
            return WebSearchResult(
                title: r.title, url: u,
                snippet: r.content ?? "",
                provider: .tavily,
                rawContent: r.raw_content
            )
        }
    }

    // MARK: - Exa

    private func searchExa(query: String, max: Int) async throws -> [WebSearchResult] {
        guard let key = KeychainStore.get(account: "exa.apiKey") else {
            throw WebToolError.providerAuthFailed
        }
        guard let url = URL(string: "https://api.exa.ai/search") else {
            throw WebToolError.providerEndpointMissing
        }
        let body: [String: Any] = [
            "query": query,
            "numResults": max,
            "contents": ["text": true]
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await fetchBoundedData(for: req)
        guard let http = response as? HTTPURLResponse else { throw WebToolError.searchParsingFailed }
        if http.statusCode == 401 || http.statusCode == 403 { throw WebToolError.providerAuthFailed }
        guard http.statusCode == 200 else { throw WebToolError.searchParsingFailed }

        struct ExaResponse: Decodable {
            struct Result: Decodable {
                let title: String?
                let url: String
                let text: String?
            }
            let results: [Result]
        }
        guard let decoded = try? JSONDecoder().decode(ExaResponse.self, from: data) else {
            throw WebToolError.searchParsingFailed
        }
        return decoded.results.prefix(max).compactMap { r in
            guard let u = URL(string: r.url) else { return nil }
            return WebSearchResult(
                title: r.title ?? u.host ?? "",
                url: u,
                snippet: String((r.text ?? "").prefix(280)),
                provider: .exa,
                rawContent: r.text
            )
        }
    }

    // MARK: - SearXNG (user-hosted)

    private func searchSearXNG(endpoint: URL, query: String, max: Int) async throws -> [WebSearchResult] {
        let verdict = await validator.validateStable(endpoint)
        if !verdict.isSafe { throw WebToolError.blockedByURLValidator(reason: verdict.reason) }
        guard var comps = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw WebToolError.providerEndpointMissing
        }
        let existingPath = comps.path
        comps.path = existingPath.hasSuffix("/search") ? existingPath : (existingPath + "/search")
        comps.queryItems = [URLQueryItem(name: "q", value: query),
                            URLQueryItem(name: "format", value: "json")]
        guard let url = comps.url else { throw WebToolError.providerEndpointMissing }
        let (data, response) = try await fetchBoundedData(for: URLRequest(url: url))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw WebToolError.searchParsingFailed
        }
        struct SXResponse: Decodable {
            struct Result: Decodable { let title: String?; let url: String; let content: String? }
            let results: [Result]
        }
        guard let decoded = try? JSONDecoder().decode(SXResponse.self, from: data) else {
            throw WebToolError.searchParsingFailed
        }
        return decoded.results.prefix(max).compactMap { r in
            guard let u = URL(string: r.url) else { return nil }
            return WebSearchResult(title: r.title ?? u.host ?? "", url: u,
                                   snippet: r.content ?? "", provider: .searxng)
        }
    }

    // MARK: - Custom
    /// Expected JSON: `{ "results": [{ "title", "url", "snippet" }] }`.
    private func searchCustom(endpoint: URL, query: String, max: Int) async throws -> [WebSearchResult] {
        let verdict = await validator.validateStable(endpoint)
        if !verdict.isSafe { throw WebToolError.blockedByURLValidator(reason: verdict.reason) }
        var comps = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        var items = comps?.queryItems ?? []
        items.append(URLQueryItem(name: "q", value: query))
        comps?.queryItems = items
        guard let url = comps?.url else { throw WebToolError.providerEndpointMissing }
        let (data, response) = try await fetchBoundedData(for: URLRequest(url: url))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw WebToolError.searchParsingFailed
        }
        struct CustomResponse: Decodable {
            struct Result: Decodable { let title: String?; let url: String; let snippet: String? }
            let results: [Result]
        }
        guard let decoded = try? JSONDecoder().decode(CustomResponse.self, from: data) else {
            throw WebToolError.searchParsingFailed
        }
        return decoded.results.prefix(max).compactMap { r in
            guard let u = URL(string: r.url) else { return nil }
            return WebSearchResult(title: r.title ?? u.host ?? "", url: u,
                                   snippet: r.snippet ?? "", provider: .custom)
        }
    }

    // MARK: - Regex helpers

    static func parseDuckDuckGoHTMLResults(_ html: String, max: Int) -> [WebSearchResult] {
        // DDG HTML format: <a class="result__a" href="...">title</a>
        // followed by a result snippet. Attribute quote style and class
        // ordering vary, so match the class token instead of the exact attr.
        let titleHrefPat = #"<a\b(?=[^>]*class=["'][^"']*\bresult__a\b[^"']*["'])(?=[^>]*href=["']([^"']+)["'])[^>]*>([\s\S]*?)</a>"#
        let snippetPat = #"<a[^>]*class=["'][^"']*\bresult__snippet\b[^"']*["'][^>]*>([\s\S]*?)</a>"#

        let titles = matches(html, pattern: titleHrefPat)
        let snippets = matches(html, pattern: snippetPat)
        var out: [WebSearchResult] = []
        for (i, t) in titles.enumerated() where i < max {
            guard t.count >= 3,
                  let u = normalizedDuckDuckGoResultURL(t[1]) else { continue }
            let title = decodeEntities(stripTags(t[2]))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let snippet = i < snippets.count
                ? decodeEntities(stripTags(snippets[i][1]))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            out.append(WebSearchResult(title: title, url: u, snippet: snippet, provider: .duckduckgoHTML))
        }
        return out
    }

    private static func normalizedDuckDuckGoResultURL(_ hrefRaw: String) -> URL? {
        let decodedHref = decodeEntities(hrefRaw)
        let absolute: String
        if decodedHref.hasPrefix("//") {
            absolute = "https:" + decodedHref
        } else if decodedHref.hasPrefix("/") {
            absolute = "https://duckduckgo.com" + decodedHref
        } else {
            absolute = decodedHref
        }
        guard let url = URL(string: absolute) else { return nil }
        let path = url.path
        guard url.host?.lowercased().contains("duckduckgo.com") == true,
              (path == "/l" || path.hasPrefix("/l/")),
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let uddg = comps.queryItems?.first(where: { $0.name == "uddg" })?.value,
              let unwrapped = URL(string: uddg.removingPercentEncoding ?? uddg) else {
            return url
        }
        return unwrapped
    }

    private static func matches(_ s: String, pattern: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let ns = s as NSString
        let ms = re.matches(in: s, range: NSRange(location: 0, length: ns.length))
        return ms.map { m in
            (0..<m.numberOfRanges).map { i -> String in
                let r = m.range(at: i)
                return r.location == NSNotFound ? "" : ns.substring(with: r)
            }
        }
    }

    private static func stripTags(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
    }

    private static func decodeEntities(_ s: String) -> String {
        var out = s
        let map: [(String, String)] = [
            ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&nbsp;", " ")
        ]
        for (k, v) in map {
            out = out.replacingOccurrences(of: k, with: v)
        }
        return out
    }
}

/// Validates every 3xx hop for search requests, blocks redirects on POST or
/// API-keyed requests (so JSON-body keys like Tavily's `api_key` and header
/// tokens cannot leak cross-host), and enforces a hop ceiling.
final class SearchRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let validator: URLSafetyValidator
    private let lock = NSLock()
    private var hopsByTask: [Int: Int] = [:]
    private static let maxRedirects = 3

    init(validator: URLSafetyValidator) {
        self.validator = validator
    }

    static func shouldBlockRedirect(originalRequest: URLRequest?, newRequest: URLRequest) -> Bool {
        // Block all redirects on POST requests so credentials in JSON bodies
        // (e.g. Tavily's `api_key`) can never leak on 307/308 redirects.
        if originalRequest?.httpMethod?.uppercased() == "POST"
            || newRequest.httpMethod?.uppercased() == "POST" {
            return true
        }
        // Never follow redirects for requests carrying API credentials in headers.
        if let headers = originalRequest?.allHTTPHeaderFields {
            let sensitive = Set(["authorization", "x-api-key", "x-subscription-token"])
            if headers.keys.contains(where: { sensitive.contains($0.lowercased()) }) {
                return true
            }
        }
        return false
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        if Self.shouldBlockRedirect(originalRequest: task.originalRequest, newRequest: request) {
            completionHandler(nil)
            return
        }
        guard let nextURL = request.url else {
            completionHandler(nil)
            return
        }
        let hops: Int = lock.withLock {
            let next = (hopsByTask[task.taskIdentifier] ?? 0) + 1
            hopsByTask[task.taskIdentifier] = next
            return next
        }
        guard hops <= Self.maxRedirects else {
            completionHandler(nil)
            return
        }
        Task {
            let verdict = await validator.validateStable(nextURL)
            completionHandler(verdict.isSafe ? request : nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.withLock { _ = hopsByTask.removeValue(forKey: task.taskIdentifier) }
    }
}
