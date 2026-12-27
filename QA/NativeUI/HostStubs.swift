// Review-only services. These never ship with the app and never perform inference or networking.
import SwiftUI
import Combine
import OnDeviceUI

extension Notification.Name {
    static let onDeviceDataWiped = Notification.Name("onDeviceDataWiped")
}

final class Diagnostics { static let shared = Diagnostics(); func breadcrumb(_ message: String, category: String) {}
    func error(_ message: String, category: String) {} }
enum SpotlightIndexer {
    static func reindexAll(_ records: [StoredConversation],
                           isCurrent: @escaping @Sendable () -> Bool = { true }) {}
}
/// Stand-in for the production Documents scan: top-level folders holding config.json.
enum LocalModelImportService {
    static func documentsCandidates() -> [URL] {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return ((try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil)) ?? [])
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("config.json").path) }
    }
}
final class ToastCenter { static let shared = ToastCenter(); func error(_ title: String, detail: String) {}
    func success(_ title: String, detail: String? = nil) {}
    func info(_ title: String, detail: String? = nil) {} }

final class ImageGenerationService: ObservableObject {
    struct Model: Identifiable { let id: String; let displayName: String; let subtitle: String; let sizeLabel: String
        var supportsNegativePrompt: Bool { !ProcessInfo.processInfo.arguments.contains("-image-turbo") }
    }
    enum State { case idle, failed(String), generating }
    static let shared = ImageGenerationService()
    static let catalog = ProcessInfo.processInfo.arguments.contains("-image-catalog")
        ? [Model(id: "review/image-one", displayName: "Review image model", subtitle: "First fixture", sizeLabel: "~4 GB"),
           Model(id: "review/image-two", displayName: "Second image model", subtitle: "Second fixture", sizeLabel: "~5 GB")]
        : Bundle.main.object(forInfoDictionaryKey: "AppStoreScreenshotScene") != nil
        ? [Model(id: "stable-diffusion-v1-5/stable-diffusion-v1-5", displayName: "Stable Diffusion 1.5", subtitle: "512², classic, versatile", sizeLabel: "~4.3 GB")]
        : [Model(id: "fixture", displayName: "Local image model", subtitle: "Review fixture", sizeLabel: "Sample data")]
    @Published var image: UIImage? = UIImage(named: "studio-example")
    @Published var resultPrompt: String? = "A quiet house beside a mountain lake."
    @Published var resultURL = Bundle.main.url(forResource: "studio-example", withExtension: "png")
    let isCancelling = false
    @Published var state: State = .idle
    @Published var selectedModelID = ImageGenerationService.catalog[0].id
    var selectedModel: Model { Self.catalog.first { $0.id == selectedModelID } ?? Self.catalog[0] }
    var isWorking: Bool { if case .generating = state { return true }; return false }
    var statusMessage = "Review fixture"
    @Published var directDownloadProgress: [String: Double] = [:]
    @Published var directDownloadErrors: [String: String] = [:]
    func select(_ id: String) { selectedModelID = id }
    func isInstalled(_ model: Model) -> Bool {
        if ProcessInfo.processInfo.arguments.contains("-image-no-model") { return false }
        if ProcessInfo.processInfo.arguments.contains("-image-mixed") { return model.id == "review/image-one" }
        return true
    }
    func isDownloading(_ model: Model) -> Bool {
        directDownloadProgress[model.id] != nil || ProcessInfo.processInfo.arguments.contains("-image-downloading")
    }
    func downloadProgress(for model: Model) -> Double { directDownloadProgress[model.id] ?? 0.42 }
    func startDownload(_ model: Model) {
        directDownloadErrors[model.id] = nil
        directDownloadProgress[model.id] = 0.42
        ODBridge.shared.refresh()
    }
    func deleteModel(_ model: Model) {}
    func cancelDownload(_ model: Model) {
        directDownloadProgress[model.id] = nil
        directDownloadErrors[model.id] = nil
        ODBridge.shared.refresh()
    }
    func generate(prompt: String, negativePrompt: String, steps: Int?) {
        if let restriction = AIContentPolicy.imageRequestRestriction(prompt) {
            state = .failed(restriction)
            return
        }
        state = ProcessInfo.processInfo.arguments.contains("-image-failure") ? .failed("Review fixture: image model could not load.") : .generating
    }
    func discardResult() { image = nil; resultURL = nil; resultPrompt = nil }
    func cancel() { state = .idle }
}


// Runtime snapshots for the real Device view. No production work is performed.
final class ODBridge: ObservableObject {
    static let shared = ODBridge()
    var store = ODStore.demo()
    func refresh() {
        guard ProcessInfo.processInfo.arguments.contains("-image-catalog") else { return }
        let service = ImageGenerationService.shared
        let ids = Set(ImageGenerationService.catalog.map(\.id))
        store.models.removeAll { ids.contains($0.id) }
        store.models += ImageGenerationService.catalog.map { model in
            ODImageModelLibrary.entry(id: model.id, name: model.displayName, subtitle: model.subtitle,
                sizeLabel: model.sizeLabel, estimatedMemoryBytes: nil, isInstalled: service.isInstalled(model),
                downloadProgress: service.directDownloadProgress[model.id], downloadError: service.directDownloadErrors[model.id])
        }
    }
}
final class ModelDownloadCenter: ObservableObject {
    static let shared = ModelDownloadCenter()
    var totalStorageUsed: Int64 = 7_350_000_000
}
final class BackgroundDownloadCoordinator {
    struct Job {
        enum State { case transferring, verifying, idle }
        let id: String
        let state: State
    }
    static let shared = BackgroundDownloadCoordinator()
    var jobs: [String: Job] = [:]
}
final class CodingAssistantService: ObservableObject {
    enum State { case unloaded, loading(String), ready, generating, failed(String) }
    static let shared = CodingAssistantService()
    @Published var state: State = .ready
    @Published var tokenRate: Double = 0
    var activeExecutionLocation: ModelExecutionLocation = .localDownloaded
    var selectedModelIsInstalled = true
    var isModelLoaded: Bool {
        guard !activeExecutionLocation.isCloud else { return false }
        switch state { case .ready, .generating: return true; default: return false }
    }
    func load(allowStorageFallback: Bool = true, reselectFromSettings: Bool = true) async { state = .ready }
    func unload() { state = .unloaded }
    var activeDisplayName = "local_Ornith-1.5-9B-Q5_K_M"
    var activeSelectionID = "local/local_Ornith-1.5-9B-Q5_K_M"
}
struct SystemStatusView: View { var body: some View { Text("Review destination: SystemStatusView") } }
struct DiagnosticsView: View { var body: some View { Text("Review destination: DiagnosticsView") } }
struct ModelStorageCleanupView: View { var body: some View { Text("Review destination: ModelStorageCleanupView") } }
struct ModelDownloadCenterView: View { var body: some View { Text("Review destination: ModelDownloadCenterView") } }
struct BenchmarkView: View { var body: some View { Text("Review destination: BenchmarkView") } }
struct QualityEvalView: View { var body: some View { Text("Review destination: QualityEvalView") } }
struct CompareView: View { var body: some View { Text("Review destination: CompareView") } }
struct KnowledgeBaseView: View { var body: some View { Text("Review destination: KnowledgeBaseView") } }
struct BridgePairingView: View { var body: some View { Text("Review destination: BridgePairingView") } }

// Explicit review fixtures for the production API-server view. No sockets or real keys.
final class AppSettings: ObservableObject {
    var hapticsEnabled = false
    var appearance = "system"
    var resolvedColorScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark", "oled": return .dark
        default: return nil
        }
    }
    static let shared = AppSettings()
    @Published var localAPIEnabled = false
    @Published var localAPIPort = 11434
    @Published var localAPIKeepScreenAwake = false
    @Published var localAPIIncludePeerToPeer = false
}
final class LocalAPIManager: ObservableObject {
    enum State { case stopped, starting, running(UInt16), failed(String) }
    static let shared = LocalAPIManager()
    @Published var state: State = .stopped
    @Published var addresses = ["192.0.2.1"]
    @Published var apiKey = "review-fixture-key"
    func start() async { state = .running(UInt16(AppSettings.shared.localAPIPort)) }
    func stop() async { state = .stopped }
    func restart() async { await start() }
    func autoLoadModelIfEnabled() async {}
    func refreshAddresses() {}
    func refreshIdleTimerPolicy() {}
    func rotateKey() { apiKey = "review-fixture-rotated-key" }
}
enum LocalAPIValidation {
    static func validPort(_ value: Int) -> UInt16? { (1024...65535).contains(value) ? UInt16(value) : nil }
}
struct AssistantModelPickerView: View {
    var downloadedOnly = false
    var allowsAPIProviders = true
    var allowsApplePrivateCloud = true
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        // Mirror the production picker's dismissal affordance: a navigation
        // bar Done button plus the platform's interactive drag.
        NavigationStack {
            Text("Review fixture: downloaded model picker")
                .navigationTitle("Models")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }
                            .accessibilityIdentifier("picker.done")
                    }
                }
        }
    }
}

/// Review-only square toggle stand-in (production type lives in the full
/// KoduComponents file, which pulls in dependencies the review host stubs).
struct KToggle: View {
    @Binding var isOn: Bool
    init(isOn: Binding<Bool>) { self._isOn = isOn }
    var body: some View { Toggle("", isOn: $isOn).labelsHidden() }
}

/// Review-only catalog family predicates for the hand-written chat template.
/// The full model catalogs depend on the production catalog types the review
/// host intentionally stubs out.
enum MiniCPM5Catalog {
    static func isFamily(_ identity: String) -> Bool {
        let lower = identity.lowercased()
        return lower.contains("minicpm5")
            || lower.contains("minicpm-5")
            || lower.contains("minicpm_5")
    }
}
enum Qwen4Catalog {
    static func isFamily(_ identity: String) -> Bool {
        let lower = identity.lowercased()
        return lower.contains("qwen4")
            || lower.contains("qwen-4")
            || lower.contains("qwen_4")
            || lower.contains("pack-of-pups")
            || lower.contains("pack_of_pups")
            || lower.contains("pack of pups")
    }
}

/// AssistantActivity reads tool calls through ToolRunner; the real runner also
/// pulls in every tool service, so the review host gets only its parser entry.
enum ToolRunner {
    static func extractCall(from reply: String, extraToolNames: Set<String> = []) -> ToolCall? {
        AssistantToolCallParser.extractCall(
            from: AssistantOutputSanitizer.normalizeReasoningMarkup(reply),
            extraToolNames: extraToolNames
        )
    }
}
