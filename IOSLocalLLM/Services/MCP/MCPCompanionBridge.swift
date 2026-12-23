import Combine
import Foundation
import UIKit
import Vision

// MARK: - Companion REST URL Resolution

nonisolated enum MCPCompanionURL {
    static func isUnencryptedLAN(_ endpointURL: String) -> Bool {
        guard let url = URL(string: endpointURL),
              url.scheme?.lowercased() == "http",
              let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) else {
            return false
        }
        return !["localhost", "127.0.0.1", "::1"].contains(host)
    }

    /// Resolves a companion REST route (`/api/v1/...`) relative to an MCP server endpoint URL.
    /// Maps legacy `vzrmcp` port `7741` → `7740`, strips trailing `/mcp` or `/mcp/`, and enforces
    /// `MCPValidation.validatedEndpoint` before adding query items.
    static func url(forEndpoint endpointURL: String,
                    path: String,
                    queryItems: [URLQueryItem] = []) throws -> URL {
        let base = try MCPValidation.validatedEndpoint(endpointURL)
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw MCPError.invalidEndpoint
        }
        if components.port == 7741 {
            components.port = 7740
        }
        var currentPath = components.path
        while currentPath.hasSuffix("/") {
            currentPath.removeLast()
        }
        if currentPath.hasSuffix("/mcp") {
            currentPath.removeLast(4)
        }
        let normalizedPath = path.hasPrefix("/") ? path : "/" + path
        components.path = currentPath + normalizedPath
        components.query = nil
        components.fragment = nil
        guard let validatedBase = components.url else {
            throw MCPError.invalidEndpoint
        }
        _ = try MCPValidation.validatedEndpoint(validatedBase.absoluteString)
        guard !queryItems.isEmpty else { return validatedBase }
        guard var withQuery = URLComponents(url: validatedBase, resolvingAgainstBaseURL: false) else {
            throw MCPError.invalidEndpoint
        }
        withQuery.queryItems = queryItems
        guard let finalURL = withQuery.url else {
            throw MCPError.invalidEndpoint
        }
        return finalURL
    }
}

// MARK: - Companion REST Results

nonisolated enum MCPScreenFetchResult: Equatable, Sendable {
    case image(Data, etag: String?)
    case notModified
    case unavailable
}

nonisolated enum MCPPhoneFrameResult: Equatable, Sendable {
    case frame(data: Data, etag: String?, device: String?, overlay: MCPBridgeOverlay?, redactions: [MCPBridgeRedaction])
    case notModified(device: String?, overlay: MCPBridgeOverlay?, redactions: [MCPBridgeRedaction])
    case secureScreen
    case unavailable
}

// MARK: - Companion REST Client

/// Talks to `vzrmcp` companion REST APIs (`/api/v1/vm*`, `/api/v1/models`, `/api/v1/frame.jpg`).
/// Uses an ephemeral, non-redirecting `URLSession` and tracks activity in `NetworkActivityMonitor`.
/// Never logs tokens, payloads, or captured frames.
nonisolated enum MCPCompanionClient {
    private static let maxJSONBytes = 2 * 1_024 * 1_024
    private static let maxImageBytes = 8 * 1_024 * 1_024

    static func fetchLinuxVMStatus(endpointURL: String,
                                   bearerToken: String?,
                                   configuration: URLSessionConfiguration = .ephemeral) async throws -> MCPLinuxVMHostStatus {
        let url = try MCPCompanionURL.url(forEndpoint: endpointURL, path: "/api/v1/vm")
        let request = makeRequest(url: url, method: "GET", accept: "application/json", bearerToken: bearerToken, timeout: 6)
        let (data, http) = try await perform(request, maxBytes: maxJSONBytes, configuration: configuration)
        guard (200..<300).contains(http.statusCode) else {
            throw MCPError.http(http.statusCode)
        }
        guard let status = MCPLinuxVMHostStatus.parse(data) else {
            throw MCPError.invalidResponse
        }
        return status
    }

    static func fetchLinuxVMScreen(endpointURL: String,
                                   bearerToken: String?,
                                   width: Int = 480,
                                   format: String = "jpeg",
                                   ifNoneMatch: String? = nil,
                                   configuration: URLSessionConfiguration = .ephemeral) async throws -> MCPScreenFetchResult {
        let query = [
            URLQueryItem(name: "w", value: String(width)),
            URLQueryItem(name: "format", value: format),
        ]
        let url = try MCPCompanionURL.url(forEndpoint: endpointURL, path: "/api/v1/vm/screen", queryItems: query)
        let accept = format.lowercased() == "png" ? "image/png" : "image/jpeg"
        let request = makeRequest(
            url: url,
            method: "GET",
            accept: accept,
            bearerToken: bearerToken,
            ifNoneMatch: ifNoneMatch,
            timeout: 6
        )
        let (data, http) = try await perform(request, maxBytes: maxImageBytes, configuration: configuration)
        switch http.statusCode {
        case 200:
            guard !data.isEmpty else { return .unavailable }
            return .image(data, etag: http.value(forHTTPHeaderField: "ETag"))
        case 304:
            return .notModified
        default:
            return .unavailable
        }
    }

    static func requestLinuxVMControlToken(endpointURL: String,
                                           bearerToken: String?,
                                           configuration: URLSessionConfiguration = .ephemeral) async throws -> (token: String, expiresIn: TimeInterval) {
        let url = try MCPCompanionURL.url(forEndpoint: endpointURL, path: "/api/v1/vm/control")
        var request = makeRequest(url: url, method: "POST", accept: "application/json", bearerToken: bearerToken, timeout: 8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        let (data, http) = try await perform(request, maxBytes: maxJSONBytes, configuration: configuration)
        guard http.statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let token = json["token"] as? String,
              !token.isEmpty else {
            throw MCPError.http(http.statusCode)
        }
        let ttl = (json["expires_in"] as? NSNumber)?.doubleValue ?? 120
        return (token, min(max(ttl, 10), 600))
    }

    static func sendLinuxVMControlInput(endpointURL: String,
                                        bearerToken: String?,
                                        controlToken: String,
                                        action: String,
                                        args: [String: MCPJSONValue] = [:],
                                        configuration: URLSessionConfiguration = .ephemeral) async throws -> Bool {
        let url = try MCPCompanionURL.url(forEndpoint: endpointURL, path: "/api/v1/vm/input")
        var payload: [String: Any] = [
            "token": controlToken,
            "action": action,
        ]
        for (key, value) in args {
            payload[key] = value.toFoundation()
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        var request = makeRequest(url: url, method: "POST", accept: "application/json", bearerToken: bearerToken, timeout: 10)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, http) = try await perform(request, maxBytes: maxJSONBytes, configuration: configuration)
        if http.statusCode == 401 || http.statusCode == 403 {
            return false
        }
        guard http.statusCode == 200 else {
            throw MCPError.http(http.statusCode)
        }
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let err = json["error"] as? String,
           err.lowercased().contains("token") {
            return false
        }
        return true
    }

    static func fetchLinuxModelVMs(endpointURL: String,
                                   bearerToken: String?,
                                   configuration: URLSessionConfiguration = .ephemeral) async throws -> MCPLinuxModelVMStatus {
        let url = try MCPCompanionURL.url(forEndpoint: endpointURL, path: "/api/v1/models")
        let request = makeRequest(url: url, method: "GET", accept: "application/json", bearerToken: bearerToken, timeout: 6)
        let (data, http) = try await perform(request, maxBytes: maxJSONBytes, configuration: configuration)
        guard (200..<300).contains(http.statusCode) else {
            throw MCPError.http(http.statusCode)
        }
        guard let status = MCPLinuxModelVMStatus.parse(data) else {
            throw MCPError.invalidResponse
        }
        return status
    }

    static func fetchPhoneFrame(endpointURL: String,
                                bearerToken: String?,
                                ifNoneMatch: String? = nil,
                                configuration: URLSessionConfiguration = .ephemeral) async throws -> MCPPhoneFrameResult {
        let url = try MCPCompanionURL.url(forEndpoint: endpointURL, path: "/api/v1/frame.jpg")
        let request = makeRequest(
            url: url,
            method: "GET",
            accept: "image/jpeg",
            bearerToken: bearerToken,
            ifNoneMatch: ifNoneMatch,
            timeout: 4
        )
        let (data, http) = try await perform(request, maxBytes: maxImageBytes, configuration: configuration)
        func decodedHeader(_ name: String) -> String? {
            guard let raw = http.value(forHTTPHeaderField: name) else { return nil }
            return raw.removingPercentEncoding ?? raw
        }
        let device = decodedHeader("X-Vzrmcp-Device").flatMap { $0.isEmpty ? nil : $0 }
        let overlay = MCPBridgeOverlay(header: decodedHeader("X-Vzrmcp-Overlay"))
        let redactions = MCPBridgeRedaction.list(header: decodedHeader("X-Vzrmcp-Redactions"))
        switch http.statusCode {
        case 200:
            guard !data.isEmpty else { return .unavailable }
            return .frame(
                data: data,
                etag: http.value(forHTTPHeaderField: "ETag"),
                device: device,
                overlay: overlay,
                redactions: redactions
            )
        case 304:
            return .notModified(device: device, overlay: overlay, redactions: redactions)
        case 423:
            return .secureScreen
        default:
            return .unavailable
        }
    }

    private static func makeRequest(url: URL,
                                    method: String,
                                    accept: String,
                                    bearerToken: String?,
                                    ifNoneMatch: String? = nil,
                                    timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(MCPClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
        if let token = bearerToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let ifNoneMatch, !ifNoneMatch.isEmpty {
            request.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
        }
        return request
    }

    private static func perform(_ request: URLRequest,
                                maxBytes: Int,
                                configuration: URLSessionConfiguration) async throws -> (Data, HTTPURLResponse) {
        let config = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config, delegate: APIProviderRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        await MainActor.run { NetworkActivityMonitor.shared.begin(label: "MCP") }
        defer { Task { @MainActor in NetworkActivityMonitor.shared.end(label: "MCP") } }
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else {
            throw MCPError.invalidResponse
        }
        var data = Data()
        for try await chunk in bytes {
            try Task.checkCancellation()
            data.append(chunk)
            if data.count > maxBytes {
                throw MCPError.responseTooLarge
            }
        }
        return (data, http)
    }
}

// MARK: - Bounded Image Thumbnail & OCR Processor

nonisolated enum MCPImageProcessor {
    static let maxBase64Chars = 11 * 1_024 * 1_024
    static let maxDecodedBytes = 8 * 1_024 * 1_024
    static let maxThumbnailBytes = 48_000
    static let maxOCRChars = 2_000

    struct Output: Equatable, Sendable {
        let description: String
        let thumbnailJPEG: Data?
    }

    static func process(_ blocks: [MCPContentBlock]) async -> Output {
        var descriptions: [String] = []
        var thumbnail: Data?
        var processedCount = 0

        for block in blocks {
            guard case .image(let base64, let mimeType, _) = block else { continue }
            guard processedCount < 2 else { break }
            processedCount += 1

            guard base64.count <= maxBase64Chars,
                  let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
                  data.count <= maxDecodedBytes,
                  let image = UIImage(data: data) else {
                descriptions.append("[Image skipped: \(mimeType)]")
                continue
            }
            if thumbnail == nil {
                thumbnail = makeThumbnailJPEG(from: image)
            }
            let ocr = await recognizeText(in: image)
            let trimmed = ocr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let redacted = RepositorySecretScanner.scan(String(trimmed.prefix(maxOCRChars))).redacted
                descriptions.append("Visible text in image (\(mimeType), \(Int(image.size.width))×\(Int(image.size.height))):\n\(redacted)")
            } else {
                descriptions.append("[Image: \(mimeType), \(Int(image.size.width))×\(Int(image.size.height))]")
            }
        }

        return Output(description: descriptions.joined(separator: "\n\n"), thumbnailJPEG: thumbnail)
    }

    static func makeThumbnailJPEG(from image: UIImage) -> Data? {
        let maxSide: CGFloat = 520
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, maxSide / max(size.width, size.height))
        let target = CGSize(
            width: max(1, (size.width * scale).rounded()),
            height: max(1, (size.height * scale).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        for quality in [CGFloat(0.68), 0.5, 0.35] {
            if let data = resized.jpegData(compressionQuality: quality), data.count <= maxThumbnailBytes {
                return data
            }
        }
        return nil
    }

    private static func recognizeText(in image: UIImage) async -> String {
        guard let cgImage = image.cgImage else { return "" }
        return await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
                let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                return lines.joined(separator: "\n")
            } catch {
                return ""
            }
        }.value
    }
}

// MARK: - Live Stage Controller (Linux VM & Phone Bridge)

@MainActor
final class MCPBridgeStageController: ObservableObject {
    enum Surface: Equatable {
        case none
        case linuxVM
        case phone
    }

    @Published private(set) var surface: Surface = .none
    @Published private(set) var serverID: UUID?
    @Published private(set) var serverName = ""
    @Published var collapsed = false

    @Published private(set) var vmHost: MCPLinuxVMHostStatus?
    @Published private(set) var vmLoading = false
    @Published private(set) var vmScreenThumb: UIImage?
    @Published private(set) var vmScreenFull: UIImage?
    @Published private(set) var vmControlUntil: Date?

    @Published private(set) var phoneFrameData: Data?
    @Published private(set) var phoneSecure = false
    @Published private(set) var phoneWaiting = false
    @Published private(set) var phoneDevice: String?
    @Published private(set) var phoneOverlay: MCPBridgeOverlay?
    @Published private(set) var phoneRedactions: [MCPBridgeRedaction] = []

    @Published private(set) var isBackgrounded = false

    private let sessionConfiguration: URLSessionConfiguration
    private var endpointURL: String?
    private var bearerToken: String?
    private var pollTask: Task<Void, Never>?
    private var vmStepRunning = false
    private var phoneStepRunning = false
    private var fullScreenVisible = false
    private var vmThumbEtag: String?
    private var vmFullEtag: String?
    private var phoneEtag: String?
    private var phoneUnchangedCount = 0
    /// In-memory only. Never persisted or logged.
    private var vmControlToken: String?

    init(sessionConfiguration: URLSessionConfiguration = .ephemeral) {
        self.sessionConfiguration = sessionConfiguration
    }

    var isControlActive: Bool {
        guard vmControlToken != nil, let until = vmControlUntil else { return false }
        return until > Date()
    }

    func activateLinuxVM(serverID: UUID,
                         serverName: String,
                         endpointURL: String,
                         bearerToken: String?,
                         stepRunning: Bool = false) {
        pollTask?.cancel()
        disarmLinuxVMControl()
        let sameServer = self.serverID == serverID && surface == .linuxVM
        self.serverID = serverID
        self.serverName = serverName
        self.endpointURL = endpointURL
        self.bearerToken = bearerToken
        self.surface = .linuxVM
        self.vmStepRunning = stepRunning
        self.phoneFrameData = nil
        self.phoneOverlay = nil
        self.phoneRedactions = []
        self.phoneSecure = false
        self.phoneWaiting = false
        if !sameServer {
            self.vmHost = nil
            self.vmScreenThumb = nil
            self.vmScreenFull = nil
            self.vmThumbEtag = nil
            self.vmFullEtag = nil
            self.collapsed = false
        }
        self.vmLoading = self.vmHost == nil
        let config = sessionConfiguration

        pollTask = Task { @MainActor [weak self] in
            var tick = 0
            var offSince: Date?
            while !Task.isCancelled {
                guard let self, self.surface == .linuxVM else { return }
                if self.isBackgrounded {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    continue
                }
                tick += 1
                let settled = !self.vmStepRunning
                let wantFull = self.fullScreenVisible || self.isControlActive
                let pollStatus = !settled || tick % 2 == 1 || self.vmHost == nil

                if pollStatus {
                    if let status = try? await MCPCompanionClient.fetchLinuxVMStatus(
                        endpointURL: endpointURL,
                        bearerToken: bearerToken,
                        configuration: config
                    ) {
                        guard !Task.isCancelled, self.surface == .linuxVM else { return }
                        self.vmHost = status
                        self.vmLoading = false
                        if !status.isRunning && !status.isBusy {
                            self.vmScreenThumb = nil
                            self.vmScreenFull = nil
                            self.vmThumbEtag = nil
                            self.vmFullEtag = nil
                        } else if status.hasScreen {
                            let etag = wantFull ? self.vmFullEtag : self.vmThumbEtag
                            let width = wantFull ? 1280 : 480
                            let format = wantFull ? "png" : "jpeg"
                            if let result = try? await MCPCompanionClient.fetchLinuxVMScreen(
                                endpointURL: endpointURL,
                                bearerToken: bearerToken,
                                width: width,
                                format: format,
                                ifNoneMatch: etag,
                                configuration: config
                            ) {
                                guard !Task.isCancelled, self.surface == .linuxVM else { return }
                                if case .image(let data, let newEtag) = result, let image = UIImage(data: data) {
                                    if wantFull {
                                        self.vmScreenFull = image
                                        self.vmFullEtag = newEtag
                                    } else {
                                        self.vmScreenThumb = image
                                        self.vmThumbEtag = newEtag
                                    }
                                }
                            }
                        }
                    } else {
                        self.vmLoading = false
                    }
                }

                if self.vmStepRunning || self.vmHost?.isBusy == true || self.vmHost?.isRunning == true {
                    offSince = nil
                } else if self.vmHost != nil {
                    let since = offSince ?? Date()
                    offSince = since
                    if Date().timeIntervalSince(since) >= 4 {
                        self.dismiss()
                        return
                    }
                }

                let delay: UInt64 = self.isControlActive
                    ? 300_000_000
                    : (self.vmStepRunning ? 450_000_000 : 1_100_000_000)
                try? await Task.sleep(nanoseconds: delay)
            }
        }
    }

    func activatePhonePreview(serverID: UUID,
                              serverName: String,
                              endpointURL: String,
                              bearerToken: String?) {
        pollTask?.cancel()
        disarmLinuxVMControl()
        self.serverID = serverID
        self.serverName = serverName
        self.endpointURL = endpointURL
        self.bearerToken = bearerToken
        self.surface = .phone
        self.phoneStepRunning = true
        self.phoneFrameData = nil
        self.phoneSecure = false
        self.phoneWaiting = true
        self.phoneDevice = nil
        self.phoneOverlay = nil
        self.phoneRedactions = []
        self.phoneEtag = nil
        self.phoneUnchangedCount = 0
        self.collapsed = false
        let config = sessionConfiguration

        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.surface == .phone else { return }
                if self.isBackgrounded {
                    try? await Task.sleep(nanoseconds: 900_000_000)
                    continue
                }
                if let result = try? await MCPCompanionClient.fetchPhoneFrame(
                    endpointURL: endpointURL,
                    bearerToken: bearerToken,
                    ifNoneMatch: self.phoneEtag,
                    configuration: config
                ) {
                    guard !Task.isCancelled, self.surface == .phone else { return }
                    switch result {
                    case .frame(let data, let etag, let device, let overlay, let redactions):
                        self.phoneFrameData = data
                        self.phoneEtag = etag
                        self.phoneSecure = false
                        self.phoneWaiting = false
                        if let device { self.phoneDevice = device }
                        self.phoneOverlay = overlay
                        self.phoneRedactions = redactions
                        self.phoneUnchangedCount = 0
                    case .notModified(let device, let overlay, let redactions):
                        if self.phoneFrameData != nil {
                            if let device { self.phoneDevice = device }
                            self.phoneOverlay = overlay
                            self.phoneRedactions = redactions
                        }
                        self.phoneUnchangedCount += 1
                    case .secureScreen:
                        self.clearPhonePixels()
                        self.phoneSecure = true
                        self.phoneWaiting = false
                        self.phoneUnchangedCount = 0
                    case .unavailable:
                        break
                    }
                }
                if !self.phoneStepRunning {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    guard !Task.isCancelled, self.surface == .phone, !self.phoneStepRunning else { continue }
                    self.dismiss()
                    return
                }
                let base: Double = self.collapsed ? 1.05 : 0.35
                let delay = self.phoneUnchangedCount >= 4 ? min(base * 2.0, 1.9) : base
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }

    func setBackgrounded(_ backgrounded: Bool) {
        isBackgrounded = backgrounded
        if backgrounded {
            disarmLinuxVMControl()
        }
    }

    func setStepRunning(_ running: Bool) {
        if surface == .linuxVM {
            vmStepRunning = running
        } else if surface == .phone {
            phoneStepRunning = running
        }
    }

    func setFullScreenVisible(_ visible: Bool) {
        fullScreenVisible = visible
    }

    func armLinuxVMControl() async -> Bool {
        guard let endpointURL else { return false }
        do {
            let result = try await MCPCompanionClient.requestLinuxVMControlToken(
                endpointURL: endpointURL,
                bearerToken: bearerToken,
                configuration: sessionConfiguration
            )
            vmControlToken = result.token
            vmControlUntil = Date().addingTimeInterval(result.expiresIn)
            return true
        } catch {
            disarmLinuxVMControl()
            return false
        }
    }

    func disarmLinuxVMControl() {
        vmControlToken = nil
        vmControlUntil = nil
    }

    func sendLinuxVMControl(action: String, args: [String: MCPJSONValue] = [:]) async {
        guard let token = vmControlToken,
              let until = vmControlUntil,
              until > Date(),
              let endpointURL else {
            disarmLinuxVMControl()
            return
        }
        do {
            let ok = try await MCPCompanionClient.sendLinuxVMControlInput(
                endpointURL: endpointURL,
                bearerToken: bearerToken,
                controlToken: token,
                action: action,
                args: args,
                configuration: sessionConfiguration
            )
            if !ok {
                disarmLinuxVMControl()
            }
        } catch {
            // Keep control alive on transient timeout; explicit 401/403 or token error disarms above.
        }
    }

    func dismiss() {
        pollTask?.cancel()
        pollTask = nil
        disarmLinuxVMControl()
        surface = .none
        serverID = nil
        serverName = ""
        endpointURL = nil
        bearerToken = nil
        vmHost = nil
        vmLoading = false
        vmScreenThumb = nil
        vmScreenFull = nil
        vmThumbEtag = nil
        vmFullEtag = nil
        vmStepRunning = false
        phoneStepRunning = false
        fullScreenVisible = false
        clearPhonePixels()
        phoneSecure = false
        phoneWaiting = false
        phoneDevice = nil
        phoneUnchangedCount = 0
    }

    /// Test-only state injection helper so SwiftUI preview sheets can show deterministic frames.
    func loadPreviewLinuxVM(host: MCPLinuxVMHostStatus, image: UIImage?) {
        surface = .linuxVM
        serverName = "Preview Mac"
        vmHost = host
        vmLoading = false
        vmScreenThumb = image
        vmScreenFull = image
    }

    private func clearPhonePixels() {
        phoneFrameData = nil
        phoneOverlay = nil
        phoneRedactions = []
        phoneEtag = nil
    }
}
