import Foundation
import UIKit
import Darwin

// Top-level coordinator for the LocalCoderBridge server.
// Manages lifecycle (start/stop), nonce rotation, QR payload generation,
// and paired-client bookkeeping.
@MainActor
final class BridgeManager: ObservableObject {

    static let shared = BridgeManager()

    enum ServerState: Equatable {
        case stopped
        case starting
        case running(host: String, port: UInt16)
        case failed(String)
    }

    // State of the Mac-side QR scan + pairing handshake.
    enum PairingPhase: Equatable {
        case idle
        case scanning
        case pairing
        case paired(macName: String)
        case failed(String)
    }

    @Published private(set) var serverState: ServerState = .stopped
    @Published private(set) var pairedClients: [BridgePairingStore.Client] = []
    @Published           var pairingPhase: PairingPhase = .idle

    private let server  = BridgeServer()
    private let bonjour = BonjourPublisher()
    private var currentNonce = ""
    private var nonceIssuedAt: Date?

    /// Pairing QR nonces expire after this many seconds.
    private static let nonceTTL: TimeInterval = 120

    private init() {}

    // MARK: - Lifecycle

    func start() async {
        guard serverState == .stopped else { return }
        serverState = .starting

        do {
            try BridgeIdentity.shared.generateIfNeeded()
            guard let identity = BridgeIdentity.shared.identity else {
                serverState = .failed("No TLS identity"); return
            }
            try await server.start(identity: identity)

            guard let host = wifiIPAddress() else {
                serverState = .failed("No Wi-Fi connection")
                await server.stop(); return
            }

            let port = BridgeServer.port.rawValue
            serverState = .running(host: host, port: port)
            refreshNonce()

            let modelName = CodingAssistantService.shared.activeModel.displayName
            let deviceId  = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
            bonjour.publish(
                port:            port,
                deviceId:        deviceId,
                certFingerprint: BridgeIdentity.shared.fingerprint,
                modelName:       modelName
            )
            refreshPairedClients()
        } catch {
            serverState = .failed(error.localizedDescription)
        }
    }

    func stop() async {
        await server.stop()
        bonjour.stop()
        serverState = .stopped
    }

    /// Synchronously clears in-memory bridge pairing state and triggers server
    /// teardown during a full data wipe.
    func resetForWipe() {
        bonjour.stop()
        currentNonce = ""
        nonceIssuedAt = nil
        pairedClients = []
        pairingPhase = .idle
        serverState = .stopped
        Task { await self.stop() }
    }

    // MARK: - Nonce

    func refreshNonce() {
        currentNonce = UUID().uuidString
        nonceIssuedAt = Date()
        rebuildQRJSON()
    }

    /// Called by BridgeServer on the main actor during /v1/pair.
    func verifyAndConsumeNonce(_ nonce: String) -> Bool {
        guard !currentNonce.isEmpty, Self.constantTimeEqual(nonce, currentNonce) else { return false }
        if let issued = nonceIssuedAt,
           Date().timeIntervalSince(issued) > Self.nonceTTL {
            currentNonce = ""
            nonceIssuedAt = nil
            return false
        }
        currentNonce = ""   // one-time use
        nonceIssuedAt = nil
        return true
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8), bb = Array(b.utf8)
        guard ab.count == bb.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<ab.count { diff |= ab[i] ^ bb[i] }
        return diff == 0
    }

    /// Strictly validates a Mac Bridge host as a local-network target:
    ///   (a) a parsed IPv4 or IPv6 literal (`inet_pton`) in RFC1918, loopback,
    ///       link-local, CGNAT (`100.64.0.0/10`), `::1`, `fc00::/7`, or `fe80::/10`;
    ///   (b) `"localhost"`; or
    ///   (c) a safe mDNS `.local` hostname with valid DNS labels only.
    nonisolated static func isLocalBridgeHost(_ host: String) -> Bool {
        guard !host.isEmpty else { return false }
        // Reject whitespace, control characters, and URL authority/path delimiters up front.
        if host.unicodeScalars.contains(where: {
            CharacterSet.whitespacesAndNewlines.contains($0)
                || CharacterSet.controlCharacters.contains($0)
                || $0 == "/" || $0 == "?" || $0 == "#" || $0 == "@"
        }) {
            return false
        }

        let lower = host.lowercased()
        if lower == "localhost" { return true }

        // (a) IPv4 literal via inet_pton
        if !lower.contains(":") {
            var ipv4 = in_addr()
            if lower.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
                let bytes = withUnsafeBytes(of: &ipv4) { Array($0) }
                guard bytes.count == 4 else { return false }
                let a = bytes[0], b = bytes[1]
                return a == 10                                  // 10.0.0.0/8 (RFC1918)
                    || (a == 172 && (16...31).contains(b))      // 172.16.0.0/12 (RFC1918)
                    || (a == 192 && b == 168)                   // 192.168.0.0/16 (RFC1918)
                    || a == 127                                 // 127.0.0.0/8 (loopback)
                    || (a == 169 && b == 254)                   // 169.254.0.0/16 (link-local)
                    || (a == 100 && (64...127).contains(b))     // 100.64.0.0/10 (CGNAT)
            }
        }

        // (a) IPv6 literal via inet_pton (optional matching outer brackets)
        if lower.contains(":") {
            let unbracketed: String
            if lower.hasPrefix("[") || lower.hasSuffix("]") {
                guard lower.hasPrefix("[") && lower.hasSuffix("]") else { return false }
                unbracketed = String(lower.dropFirst().dropLast())
            } else {
                unbracketed = lower
            }
            guard !unbracketed.isEmpty,
                  !unbracketed.contains("["),
                  !unbracketed.contains("]") else { return false }
            var ipv6 = in6_addr()
            guard unbracketed.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 else {
                return false
            }
            let bytes = withUnsafeBytes(of: &ipv6) { Array($0) }
            guard bytes.count == 16 else { return false }
            let isLoopback = bytes[0..<15].allSatisfy { $0 == 0 } && bytes[15] == 1       // ::1
            let isULA = (bytes[0] & 0xfe) == 0xfc                                         // fc00::/7
            let isLinkLocal = bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80               // fe80::/10
            return isLoopback || isULA || isLinkLocal
        }

        // (c) Safe mDNS .local hostname: strictly [a-z0-9-.], ending in .local, no '..'
        guard lower.hasSuffix(".local"),
              lower.count <= 253,
              !lower.contains(".."),
              !lower.hasPrefix(".") else {
            return false
        }
        let labels = lower.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.last == "local" else { return false }
        for label in labels {
            guard (1...63).contains(label.count),
                  let first = label.unicodeScalars.first,
                  let last = label.unicodeScalars.last,
                  isASCIILowerAlnum(first),
                  isASCIILowerAlnum(last),
                  label.unicodeScalars.allSatisfy({ isASCIILowerAlnum($0) || $0 == "-" }) else {
                return false
            }
        }
        return true
    }

    private nonisolated static func isASCIILowerAlnum(_ scalar: UnicodeScalar) -> Bool {
        (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57)
    }

    /// Safely constructs a local-network bridge URL via `URLComponents` after
    /// strictly validating `host` with `isLocalBridgeHost(_:)`.
    nonisolated static func localBridgeURL(
        scheme: String,
        host: String,
        port: UInt16,
        path: String
    ) -> URL? {
        guard (scheme == "https" || scheme == "http"),
              port > 0,
              isLocalBridgeHost(host) else {
            return nil
        }
        var components = URLComponents()
        components.scheme = scheme
        if host.contains(":") {
            let stripped = host.hasPrefix("[") && host.hasSuffix("]")
                ? String(host.dropFirst().dropLast())
                : host
            components.host = "[\(stripped)]"
        } else {
            components.host = host
        }
        components.port = Int(port)
        components.path = path.hasPrefix("/") ? path : "/\(path)"
        return components.url
    }

    // MARK: - Pairing Callback

    func onPaired(clientName: String) {
        refreshNonce()           // new nonce for next pairing
        refreshPairedClients()
        ToastCenter.shared.success("\(clientName) paired", detail: "Mac can now send inference requests.")
    }

    // MARK: - Info Response

    func deviceInfoResponse() -> DeviceInfoResponseDTO {
        let model = CodingAssistantService.shared.activeModel
        return DeviceInfoResponseDTO(
            deviceId:         UIDevice.current.identifierForVendor?.uuidString ?? "",
            deviceName:       UIDevice.current.name,
            modelId:          model.id,
            modelDisplayName: model.displayName,
            modelName:        model.displayName,
            modelLoaded:      CodingAssistantService.shared.isModelLoaded,
            busy:             CodingAssistantService.shared.state == .generating,
            version:          Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0",
            contextWindow:    4096
        )
    }

    // MARK: - Paired Clients

    func refreshPairedClients() {
        // Heals keychain state from older builds that could persist
        // multiple rows per Mac. New pairs save deduped already, but
        // any pre-existing dupes get collapsed here on the next UI
        // refresh — keeping the row with a valid Mac bearer so the
        // agent channel stops 401'ing.
        BridgePairingStore.shared.dedupeByClientName()
        pairedClients = BridgePairingStore.shared.clients()
    }

    func forgetAllClients() {
        BridgePairingStore.shared.deleteAll()
        refreshPairedClients()
        ToastCenter.shared.info("All Macs forgotten")
    }

    // MARK: - QR JSON

    private func rebuildQRJSON() {
        guard case .running(let host, let port) = serverState else { return }
        let payload: [String: Any] = [
            "v":               1,
            "deviceId":        UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString,
            "deviceName":      UIDevice.current.name,
            "host":            host,
            "port":            port,
            "certFingerprint": BridgeIdentity.shared.fingerprint,
            "pairingNonce":    currentNonce
        ]
        _ = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    // MARK: - Scan-and-pair (iPhone scans Mac's QR)

    /// Parse the JSON from the Mac's QR code and push this iPhone's server
    /// details to the Mac's pairing endpoint so the Mac can send inference
    /// requests here without any manual IP entry.
    func pairWithMac(qrJSON: String) async {
        guard let data = qrJSON.data(using: .utf8),
              let payload = try? JSONDecoder().decode(MacQRPayload.self, from: data),
              payload.v == 1 else {
            pairingPhase = .failed("Unrecognised QR — scan an OnDevice Mac QR.")
            return
        }

        // Refuse to send the nonce + bearer in cleartext to a Mac that didn't
        // advertise a TLS cert fingerprint, unless the user explicitly opted
        // into insecure pairing. Without TLS + cert pinning a LAN attacker
        // could sniff the bearer mid-handshake and impersonate the Mac.
        if payload.macCertFingerprint == nil && !AppSettings.shared.allowInsecureBridgePairing {
            pairingPhase = .failed("This Mac doesn't support encrypted pairing. Update the OnDevice Mac app, or enable “Allow insecure pairing” in Settings → Mac to continue over your local network.")
            return
        }

        // Validate host and construct URL BEFORE starting the local server,
        // generating a bearer token, or issuing any network request.
        guard Self.isLocalBridgeHost(payload.macHost) else {
            pairingPhase = .failed("Mac pairing is only allowed on your local network.")
            return
        }
        let scheme = payload.macCertFingerprint != nil ? "https" : "http"
        guard let url = Self.localBridgeURL(
            scheme: scheme,
            host: payload.macHost,
            port: payload.pairingPort,
            path: "/v1/pair"
        ) else {
            pairingPhase = .failed("Invalid Mac address in QR.")
            return
        }

        pairingPhase = .pairing

        // Make sure the iPhone server is running so the Mac has something to call.
        if serverState == .stopped { await start() }
        guard case .running(let iphoneHost, let iphonePort) = serverState else {
            pairingPhase = .failed("Could not start the local server. Check Wi-Fi.")
            return
        }

        // Generate a bearer token the Mac will include on every /v1/infer call.
        let token = UUID().uuidString + UUID().uuidString

        // POST the iPhone's reachability details to the Mac's pairing endpoint.
        let body: [String: Any] = [
            "nonce":                payload.nonce,
            "iphoneHost":           iphoneHost,
            "iphonePort":           iphonePort,
            "iphoneName":           UIDevice.current.name,
            "iphoneCertFingerprint": BridgeIdentity.shared.fingerprint,
            "bearerToken":          token
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else {
            pairingPhase = .failed("Invalid Mac address in QR.")
            return
        }

        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.httpBody   = bodyData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        // Always use an ephemeral, non-redirecting URLSession (pinned when TLS
        // fingerprint is present; no-redirect delegate for legacy http opt-in).
        let pinDelegate = payload.macCertFingerprint.map { BridgePinningDelegate(expectedFingerprint: $0) }
        let delegate: URLSessionTaskDelegate = pinDelegate ?? BridgeNoRedirectDelegate()
        let session = BridgeBoundedHTTP.makeEphemeralSession(delegate: delegate)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, resp) = try await BridgeBoundedHTTP.send(req, using: session, maxBytes: 1_048_576)
            let ok = (resp as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } ?? false
            if ok {
                // Parse the Mac's response to pick up the agent bearer
                // it minted for us. Falls back to nil for legacy Macs
                // that still return bare `{"ok":true}` — pairing still
                // succeeds, the iPhone just can't initiate /v1/agent
                // calls until that Mac updates.
                let resp = (try? JSONDecoder().decode(MacPairResponse.self, from: data))
                let validatedAgentPort = resp?.agentPort.flatMap { UInt16(exactly: $0) } ?? payload.pairingPort
                do {
                    try BridgePairingStore.shared.save(
                        token:          token,
                        clientName:     payload.macName,
                        macBearerToken: resp?.macBearerToken,
                        macHost:        payload.macHost,
                        macAgentPort:   validatedAgentPort,
                        macCertFingerprint: payload.macCertFingerprint
                    )
                } catch {
                    pairingPhase = .failed("Could not store pairing credentials in Keychain.")
                    return
                }
                refreshPairedClients()
                onPaired(clientName: payload.macName)
                pairingPhase = .paired(macName: payload.macName)
            } else {
                pairingPhase = .failed("Mac rejected the pairing request.")
            }
        } catch {
            pairingPhase = .failed("Could not reach Mac: \(error.localizedDescription)")
        }
    }

    // MARK: - Wi-Fi IP

    private func wifiIPAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0 else { return nil }
        defer { freeifaddrs(ifaddr) }
        var ptr = ifaddr
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            let iface = current.pointee
            guard iface.ifa_addr.pointee.sa_family == UInt8(AF_INET),
                  let namePtr = iface.ifa_name,
                  String(cString: namePtr) == "en0" else { continue }
            var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(iface.ifa_addr, socklen_t(iface.ifa_addr.pointee.sa_len),
                        &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST)
            return String(cString: buf)
        }
        return nil
    }
}

// MARK: - Mac QR Payload DTO

/// JSON structure encoded in the QR code displayed by the Mac app.
private struct MacQRPayload: Decodable {
    let v: Int
    let macHost: String
    let pairingPort: UInt16
    let nonce: String
    let macName: String
    /// SHA-256 of the Mac's self-signed TLS leaf cert. Present on Macs
    /// that serve the pairing/agent channel over TLS; absent on legacy
    /// plaintext Macs (we fall back to http for those).
    let macCertFingerprint: String?
}

/// Mac's pair-response body. All non-`ok` fields are optional so the
/// legacy `{"ok":true}` response from older Mac builds still decodes
/// cleanly — pairing succeeds, the iPhone just won't gain agent
/// capabilities against that Mac.
private struct MacPairResponse: Decodable {
    let ok:             Bool
    let macBearerToken: String?
    let macName:        String?
    let agentPort:      Int?
}
