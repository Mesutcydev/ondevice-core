import Foundation
import Security
import CryptoKit

// MARK: - BridgePinningDelegate
//
// URLSession delegate that pins the Mac's self-signed TLS leaf
// certificate by SHA-256 fingerprint. Mirror of the Mac side's
// InferenceClient pinning (which pins the iPhone the same way) — so the
// iPhone↔Mac agent channel is mutually fingerprint-pinned rather than
// plaintext.
//
// The expected fingerprint arrives out-of-band in the Mac's QR code
// ("sha256:<hex>"), so a man-in-the-middle on the LAN can't present a
// substitute cert: anything whose leaf doesn't hash to the pinned value
// is rejected before any request bytes are sent.
final class BridgePinningDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {

    private let expectedFingerprint: String
    private let lock = NSLock()
    private var _pinFailed = false

    /// Set when a handshake was rejected for a pin mismatch, so the
    /// caller can surface a truthful "certificate changed — re-pair"
    /// error instead of URLSession's generic "cancelled".
    var pinFailed: Bool {
        lock.withLock { _pinFailed }
    }

    init(expectedFingerprint: String) {
        self.expectedFingerprint = expectedFingerprint
    }

    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }

        let leaf: Data?
        if #available(iOS 15, *) {
            let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate]
            leaf = chain?.first.map { SecCertificateCopyData($0) as Data }
        } else {
            leaf = SecTrustGetCertificateAtIndex(trust, 0).map { SecCertificateCopyData($0) as Data }
        }
        guard let data = leaf else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }

        let hash = SHA256.hash(data: data)
        let computed = "sha256:" + hash.map { String(format: "%02x", $0) }.joined()

        if Self.constantTimeEqual(computed, expectedFingerprint) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            lock.withLock { _pinFailed = true }
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    /// Refuse all HTTP redirects so bearer tokens and pairing secrets cannot be
    /// forwarded off the pinned LAN host.
    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8), bb = Array(b.utf8)
        guard ab.count == bb.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<ab.count { diff |= ab[i] ^ bb[i] }
        return diff == 0
    }
}

/// Non-redirecting delegate used for legacy plaintext (insecure opt-in) bridge
/// calls so pairing and agent sessions never fall back to `URLSession.shared`
/// or follow redirects.
final class BridgeNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum BridgeBoundedHTTP {
    enum ReadError: Error {
        case responseTooLarge
    }

    static func makeEphemeralSession(delegate: URLSessionTaskDelegate) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    static func send(_ request: URLRequest,
                     using session: URLSession,
                     maxBytes: Int) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        if let http = response as? HTTPURLResponse,
           http.expectedContentLength > Int64(maxBytes) {
            throw ReadError.responseTooLarge
        }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            data.append(byte)
            if data.count > maxBytes {
                throw ReadError.responseTooLarge
            }
        }
        return (data, response)
    }
}
