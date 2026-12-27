import Foundation
import Network

// MARK: - WebPageFetchService
// Fetches a single public URL safely. Hard ceilings:
//   • 2 MB body (8 MB absolute hard cap)
//   • 5 redirects, every hop validated for SSRF
//   • 15 s request timeout / 20 s resource timeout
//   • Accept allowlist: html / text / json / markdown / xhtml
//
// Uses `URLSessionConfiguration.ephemeral` so no cookies persist across runs.

public actor WebPageFetchService {

    private let validator: URLSafetyValidator
    private let limiter: WebRateLimiter
    private let extractor: WebContentExtractor
    private let session: URLSession
    private let delegate: RedirectGuard

    public init(validator: URLSafetyValidator, limiter: WebRateLimiter, extractor: WebContentExtractor) {
        self.validator = validator
        self.limiter = limiter
        self.extractor = extractor

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 20
        cfg.httpAdditionalHeaders = [
            "User-Agent": "ios-local-llm/1.0 (Web Tool; +on-device)",
            "Accept": "text/html, text/plain, application/json, text/markdown, application/xhtml+xml"
        ]
        cfg.httpMaximumConnectionsPerHost = 2
        cfg.waitsForConnectivity = false

        let guardDelegate = RedirectGuard(validator: validator)
        self.delegate = guardDelegate
        self.session = URLSession(configuration: cfg, delegate: guardDelegate, delegateQueue: nil)
    }

    /// Fetches and extracts `url`. Direct-URL fetches skip robots.txt (per spec).
    public func fetch(_ url: URL, isDirectUserURL: Bool = false) async throws -> WebFetchedPage {
        // 1. SSRF / scheme / host gate — double-checked to narrow DNS TOCTOU.
        let verdict = await validator.validateStable(url)
        if !verdict.isSafe {
            throw WebToolError.blockedByURLValidator(reason: verdict.reason)
        }

        // 2. Rate-limit per host.
        let host = url.host ?? ""
        let allowed = await limiter.consumeBudgetAndWait(forHost: host)
        if !allowed { throw WebToolError.rateLimited(retryAfter: nil) }

        // 3. Issue the request.
        var req = URLRequest(url: url)
        req.httpMethod = "GET"

        let started = Date()
        let (bytes, response) = try await session.bytes(for: req)
        defer { bytes.task.cancel() }

        if let blockedReason = delegate.consumeBlockedReason(for: bytes.task.taskIdentifier) {
            throw WebToolError.blockedByURLValidator(reason: blockedReason)
        }

        guard let http = response as? HTTPURLResponse else {
            throw WebToolError.parsingFailed(reason: "non-HTTP response")
        }

        // Re-validate the final URL's host/IPs BEFORE reading the response body
        // to reject any redirect target or DNS rebinding immediately.
        let finalURL = http.url ?? url
        let preBodyFinalVerdict = await validator.validateStable(finalURL)
        if !preBodyFinalVerdict.isSafe {
            throw WebToolError.blockedByURLValidator(reason: "final URL blocked: \(preBodyFinalVerdict.reason)")
        }

        // 4. Status / content-type gating.
        if http.statusCode == 429 {
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0) }
            throw WebToolError.rateLimited(retryAfter: retry)
        }
        if !(200...299).contains(http.statusCode) {
            throw WebToolError.parsingFailed(reason: "status \(http.statusCode)")
        }
        let ctRaw = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        let ct = ctRaw.lowercased()
        let allowed_ct = ["text/html", "text/plain", "application/json",
                          "text/markdown", "application/xhtml+xml", "text/xml"]
        if !allowed_ct.contains(where: { ct.hasPrefix($0) }) {
            throw WebToolError.unsupportedContentType(ctRaw.isEmpty ? "unknown" : ctRaw)
        }

        // 5. Size cap, enforced while reading so an oversized body is never
        // buffered whole next to a loaded model.
        let limit = 2 * 1024 * 1024
        if http.expectedContentLength > Int64(limit) {
            throw WebToolError.tooLarge(bytes: Int(http.expectedContentLength))
        }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            if data.count >= limit { throw WebToolError.tooLarge(bytes: data.count + 1) }
            data.append(byte)
        }

        let finalVerdict = await validator.validateStable(finalURL)
        if !finalVerdict.isSafe {
            throw WebToolError.blockedByURLValidator(reason: "final URL blocked: \(finalVerdict.reason)")
        }
        let _ = Int(Date().timeIntervalSince(started) * 1000)

        // 6. Extract.
        let extracted = await extractor.extract(
            data: data, contentType: ct,
            requestURL: url, finalURL: finalURL,
            statusCode: http.statusCode
        )
        return extracted
    }
}

// MARK: - RedirectGuard
// Intercepts EVERY 3xx hop so a malicious server can't 302 us into a private
// network. Implements `URLSessionTaskDelegate.willPerformHTTPRedirection`.

private final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {

    private let validator: URLSafetyValidator
    private let lock = NSLock()
    private var hopsByTask: [Int: Int] = [:]
    private var blockedReasonByTask: [Int: String] = [:]
    private static let maxRedirects = 5

    init(validator: URLSafetyValidator) {
        self.validator = validator
    }

    func consumeBlockedReason(for taskIdentifier: Int) -> String? {
        lock.withLock { blockedReasonByTask.removeValue(forKey: taskIdentifier) }
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let nextURL = request.url else {
            lock.withLock { blockedReasonByTask[task.taskIdentifier] = "redirect missing URL" }
            completionHandler(nil)
            return
        }
        let hops: Int = lock.withLock {
            let next = (hopsByTask[task.taskIdentifier] ?? 0) + 1
            hopsByTask[task.taskIdentifier] = next
            return next
        }
        guard hops <= Self.maxRedirects else {
            lock.withLock { blockedReasonByTask[task.taskIdentifier] = "too many redirects" }
            completionHandler(nil)
            return
        }
        Task {
            let verdict = await validator.validateStable(nextURL)
            if !verdict.isSafe {
                lock.withLock { blockedReasonByTask[task.taskIdentifier] = "redirect blocked: \(verdict.reason)" }
            }
            completionHandler(verdict.isSafe ? request : nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.withLock {
            _ = hopsByTask.removeValue(forKey: task.taskIdentifier)
            if error != nil {
                _ = blockedReasonByTask.removeValue(forKey: task.taskIdentifier)
            }
        }
    }
}
