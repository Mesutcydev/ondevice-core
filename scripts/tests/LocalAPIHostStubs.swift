import Foundation

// Stands in for the app around LocalAPIServer.swift and BridgeServer.swift, so
// scripts/test_local_api_server.sh can drive both over real sockets on a Mac.
// Only the model is fake: `CodingAssistantService.script` says what it does.

struct AssistantModel: Sendable {
    enum Runtime { case llamaCpp; var apiFormat: String { "gguf" } }
    let id = "test-model"
    let repoID = "org/test-model"
    let runtime = Runtime.llamaCpp
    let supportsTools = true
    let contextWindowTokens = 8_192
    let downloadSizeBytes: Int64? = 1
}

@MainActor
final class CodingAssistantService {
    enum State: Equatable { case unloaded, loading(String), ready, generating, failed(String) }
    struct Script {
        var tokens: [String] = ["Hello", " there"]
        var hitTokenLimit = false
        var failure: String?
        /// Keeps the model busy after the last token until it is stopped.
        var hangs = false
    }

    static let shared = CodingAssistantService()
    nonisolated static let systemPrompt = "system"
    static func preStagedDirectory(for model: AssistantModel) -> URL? { nil }

    var script = Script()
    private(set) var stopCount = 0
    private(set) var requestedMaxTokens: Int?
    private(set) var receivedMessages: [ChatMessage] = []
    private var task: Task<Void, Never>?

    let activeModel = AssistantModel()
    var state = State.ready
    var activeExecutionLocation = ModelExecutionLocation.localDownloaded
    var isVisionChatCapable = false
    var isModelLoaded = true
    var estimatedInputTokens = 0
    var lastPromptTokens = 0
    var lastOutputTokens = 0
    var lastGenerationHitTokenLimit = false
    var effectiveOutputTokenCap = 4_096
    var currentInputBudget = 4_096

    func load(allowStorageFallback: Bool, reselectFromSettings: Bool, allowUnsafeMemoryLoad: Bool) async {}

    func reset(_ script: Script) {
        self.script = script
        stopCount = 0
        requestedMaxTokens = nil
        receivedMessages = []
    }

    func generate(messages: [ChatMessage], maxTokensOverride: Int? = nil, temperatureOverride: Double? = nil,
                  topPOverride: Double? = nil, forceNoThinking: Bool = false,
                  onToken: @escaping @Sendable (String) -> Void,
                  onComplete: @escaping @Sendable (Double) -> Void,
                  onError: (@Sendable (String) -> Void)? = nil) {
        requestedMaxTokens = maxTokensOverride
        receivedMessages = messages
        estimatedInputTokens = 11
        lastPromptTokens = 0
        lastOutputTokens = 0
        lastGenerationHitTokenLimit = false
        let script = script
        task = Task {
            for token in script.tokens {
                onToken(token)
                try? await Task.sleep(for: .milliseconds(2))
            }
            while script.hangs, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            if Task.isCancelled { onComplete(0); return }
            if let failure = script.failure { onError?(failure); onComplete(0); return }
            lastPromptTokens = 12
            lastOutputTokens = script.tokens.count
            lastGenerationHitTokenLimit = script.hitTokenLimit
            onComplete(1)
        }
    }

    func stopGeneration() { stopCount += 1; task?.cancel() }
    func cancelBackendGeneration() { task?.cancel() }
}

final class AppSettings: @unchecked Sendable {
    static let shared = AppSettings()
    var localAPIEnabled = true
    var localAPIPort = 11434
    var localAPICORSOrigins = ""
    var localAPIIncludePeerToPeer = false
    var localAPIKeepScreenAwake = false
    var localAPIAutoLoadModel = false
    var localAPIToolCallingEnabled = true
    var localAPIParallelToolCallsEnabled = true
    var localAPIStrictToolSchemasEnabled = false
    var localAPIReasoningEnabled = true
    var localAPIMaxOutputTokens = 4_096
}

enum KeychainStore {
    nonisolated(unsafe) private static var values = ["localAPI.bearerKey": "test-key"]
    static func get(account: String) -> String? { values[account] }
    static func set(_ value: String, account: String) { values[account] = value }
}

final class Diagnostics: @unchecked Sendable {
    static let shared = Diagnostics()
    func breadcrumb(_ message: String, category: String) {}
    func error(_ message: String, category: String) {}
}

public struct LogprobSummary: Codable, Hashable, Sendable {}

@MainActor final class BridgeManager {
    static let shared = BridgeManager()
    func verifyAndConsumeNonce(_ nonce: String) -> Bool { false }
    func onPaired(clientName: String) {}
    func deviceInfoResponse() -> DeviceInfoResponseDTO {
        DeviceInfoResponseDTO(deviceId: "", deviceName: "", modelId: "", modelDisplayName: "", modelName: "",
                              modelLoaded: true, busy: false, version: "", contextWindow: 0)
    }
}
final class BridgePairingStore: @unchecked Sendable {
    static let shared = BridgePairingStore()
    func save(token: String, clientName: String) throws {}
    func isValid(token: String) -> Bool { token == "test-key" }
}

// MARK: - Classifier endpoints (not exercised here)

struct ClassifierRequest: Codable, Sendable { let model: String }
enum LocalClassifierAPI {
    static func decodeActivation(_ data: Data) throws -> String { throw CoreAIClassifierError.invalidQuestion }
    static func decodeRequest(_ data: Data) throws -> ClassifierRequest { throw CoreAIClassifierError.invalidQuestion }
}
enum CoreAIInferenceError: Error { case modelMissing }
enum CoreAIClassifierError: Error { case invalidQuestion, busy }
enum ClassifierResultExport { static func object(_ value: String) -> [String: Any] { [:] } }
@MainActor final class CoreAIInferenceService {
    static let shared = CoreAIInferenceService()
    var loadedClassifierID: String?
    func cancelClassifier() {}
}
@MainActor final class CoreAIClassifierHost {
    struct Model { let id = "", name = ""; let window = 0
        let isImage = false, supportsCalibration = false, hasDirectAnswerHead = false }
    static let models: [Model] = []
    static let workbench = CoreAIClassifierHost()
    var activeModel: Model?
    func activate(id: String) async throws {}
    func run(_ request: ClassifierRequest) async throws -> String { "" }
}
@MainActor final class CoreAIModelStore {
    static let shared = CoreAIModelStore()
    func installedModel(id: String) -> String? { nil }
}
enum LocalModelFileValidator { static func ggufLLM(in directory: URL) -> URL? { nil } }
enum EntitlementsProbe { static let isPrivateCloudUsable = false }
