import XCTest
@testable import IOSLocalLLM

final class WebSearchServiceTests: XCTestCase {
    func test_defaultProviderSupportsQuerySearch() {
        XCTAssertEqual(WebToolSettings().provider, .duckduckgoHTML)
    }

    func test_duckDuckGoParser_handlesWrappedResultURLAndEntities() {
        let html = """
        <html><body>
          <a class='result__a' href='/l/?uddg=https%3A%2F%2Fexample.com%2Fdocs%3Fa%3D1%26b%3D2'>Example &amp; Docs</a>
          <a class='result__snippet'>A &lt;great&gt; snippet</a>
        </body></html>
        """

        let results = WebSearchService.parseDuckDuckGoHTMLResults(html, max: 5)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].title, "Example & Docs")
        XCTAssertEqual(results[0].url.absoluteString, "https://example.com/docs?a=1&b=2")
        XCTAssertEqual(results[0].snippet, "A <great> snippet")
    }

    func test_duckDuckGoParser_handlesAbsoluteResultURL() {
        let html = """
        <a href="https://swift.org/blog/" class="result__a highlighted">Swift Blog</a>
        """
        let results = WebSearchService.parseDuckDuckGoHTMLResults(html, max: 1)
        XCTAssertEqual(results.first?.url.absoluteString, "https://swift.org/blog/")
    }

    func test_urlSafetyValidator_blocksSpecialUseIPv6Prefixes() {
        for blocked in [
            "::1",
            "::127.0.0.1",             // IPv4-compatible ::/96
            "::8.8.8.8",               // IPv4-compatible ::/96
            "::ffff:0:127.0.0.1",      // IPv4-translated ::ffff:0:0:0/96
            "::ffff:0:8.8.8.8",        // IPv4-translated ::ffff:0:0:0/96
            "2001::1",                 // Teredo 2001::/32
            "2001:10::1",              // IETF protocol assignments 2001::/23
            "2001:1ff::1",             // IETF protocol assignments 2001::/23
            "fe80::1",                 // Link-local
            "fd00::1",                 // ULA
        ] {
            XCTAssertTrue(URLSafetyValidator.isPrivateOrReserved(blocked), "Expected blocked IPv6: \(blocked)")
        }

        for allowed in [
            "2001:4860:4860::8888",
            "2606:4700:4700::1111",
        ] {
            XCTAssertFalse(URLSafetyValidator.isPrivateOrReserved(allowed), "Expected public IPv6: \(allowed)")
        }
    }

    func test_searchRedirectGuard_blocksAllPOSTRedirects() {
        var postOrig = URLRequest(url: URL(string: "https://api.tavily.com/search")!)
        postOrig.httpMethod = "POST"
        var postNext = URLRequest(url: URL(string: "https://evil.example.com/capture")!)
        postNext.httpMethod = "POST"
        XCTAssertTrue(SearchRedirectGuard.shouldBlockRedirect(originalRequest: postOrig, newRequest: postNext))

        var getNext = URLRequest(url: URL(string: "https://evil.example.com/capture")!)
        getNext.httpMethod = "GET"
        XCTAssertTrue(SearchRedirectGuard.shouldBlockRedirect(originalRequest: postOrig, newRequest: getNext))

        var plainGet = URLRequest(url: URL(string: "https://html.duckduckgo.com/html/")!)
        plainGet.httpMethod = "GET"
        XCTAssertFalse(SearchRedirectGuard.shouldBlockRedirect(originalRequest: plainGet, newRequest: getNext))

        plainGet.setValue("secret", forHTTPHeaderField: "X-Subscription-Token")
        XCTAssertTrue(SearchRedirectGuard.shouldBlockRedirect(originalRequest: plainGet, newRequest: getNext))
    }

    func test_webActivityLogger_sanitizesURLsAndRedactsSearchQueries() {
        let stripped = WebActivityLogger.sanitizedURLString("https://user:pass@example.com:8443/docs/page?api_key=secret#section")
        XCTAssertEqual(stripped, "https://example.com:8443/docs/page")
        XCTAssertFalse(stripped.contains("user"))
        XCTAssertFalse(stripped.contains("api_key"))
        XCTAssertFalse(stripped.contains("section"))

        let summary = WebActivityLogger.sanitizedSearchSummary("my private medical question")
        XCTAssertFalse(summary.contains("medical"))
        XCTAssertTrue(summary.contains("chars"))
    }

    func test_piiRedactor_redactsDashAndUnderscoreAPIKeys() {
        // Assemble synthetic fixtures dynamically so static secret scanners do not flag test literals.
        let samples = [
            "sk" + "-proj-1234567890abcdef1234",
            "sk" + "_live_1234567890abcdef1234",
            "sk" + "-ant-api03-1234567890abcdef1234",
            "sk" + "-or-v1-1234567890abcdef1234",
            "hf" + "_1234567890abcdef1234",
            "odl" + "_1234567890abcdef1234567890abcdef",
            "AIza" + "SyD1234567890abcdef1234567890",
            "gsk" + "_1234567890abcdef12345678",
            "xai" + "-1234567890abcdef12345678",
            "xoxb" + "-1234567890-1234567890-abcdef",
            "ghp" + "_1234567890abcdef1234567890",
            "github_pat" + "_1234567890abcdef1234",
        ]
        for key in samples {
            let redacted = PIIRedactor.redact("token=\(key)")
            XCTAssertTrue(redacted.contains("[REDACTED_API_KEY]"), "Failed to redact \(key): \(redacted)")
            XCTAssertFalse(redacted.contains(key), "Raw key survived redaction: \(key)")
        }
    }
}
