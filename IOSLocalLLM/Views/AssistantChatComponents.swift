import SwiftUI

struct AssistantRuntimeDetailsSheet: View {
    let model: AssistantModel
    let status: String
    let thermalStatus: String
    let liveMoECacheBytes: Int
    let liveMoECacheIsManual: Bool
    let liveAvailableBytes: Int64
    let liveUsesLESLayout: Bool
    let onSwitchModel: () -> Void
    let onToggleFastMode: () -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var appSettings = AppSettings.shared

    var body: some View {
        NavigationStack {
            List {
                Section("Current model") {
                    LabeledContent("Model", value: model.displayName)
                    LabeledContent("Family", value: modelFamily)
                    LabeledContent("Approx. memory", value: model.approxRAMBytes.formattedBytes)
                    LabeledContent("State", value: status)
                }
                Section("Runtime") {
                    LabeledContent("Engine", value: model.runtime.label)
                    LabeledContent("Quantization", value: quantization)
                    LabeledContent("Context window", value: model.contextWindowTokens.formatted() + " tokens")
                    LabeledContent("Thermal", value: thermalStatus)
                }
                Section {
                    if showsMoECacheControls {
                        LabeledContent("Expert cache", value: expertCacheSummary)
                    }
                    LabeledContent("Memory available", value: displayedAvailableBytes.formattedBytes)
                    // LES models page experts in from storage and always run
                    // with the cache off, so the size picker would do nothing.
                    if showsMoECacheControls && !isLESModel {
                        Picker("Expert cache size", selection: $appSettings.assistantExpertCacheOverrideMiB) {
                            Text("Auto").tag(0)
                            Text("256 MB").tag(256)
                            Text("512 MB").tag(512)
                            Text("1 GB").tag(1024)
                            Text("1.5 GB").tag(1536)
                            Text("2 GB").tag(2048)
                            Text("3 GB").tag(3072)
                            Text("3.5 GB").tag(3584)
                            Text("4 GB").tag(4096)
                        }
                        .accessibilityLabel("Expert cache size override")
                        Picker("Cache-biased routing", selection: $appSettings.assistantMoERoutingBiasLevel) {
                            Text("Off").tag(0)
                            Text("Gentle").tag(1)
                            Text("Balanced").tag(2)
                            Text("Fast").tag(3)
                        }
                        .accessibilityLabel("Cache-biased MoE routing level")
                    }
                } header: {
                    Text("Performance")
                } footer: {
                    if showsMoECacheControls {
                        if isLESModel {
                            Text("LES models page routed experts directly from storage on demand, so the Metal expert cache stays off.")
                        } else {
                            Text("Expert cache keeps hot MoE experts in Metal RAM so streamed experts load faster. Auto picks the largest Jetsam-safe budget; a manual size is clamped into the same safe envelope (reload to apply). Cache-biased routing adds a small selection-only residency bias toward cached experts; Off keeps exact routing.")
                        }
                    }
                }
                if showsFastModeToggle {
                    Section {
                        Toggle(isOn: Binding(
                            get: { model.id == Qwen4Catalog.udIQ1SPresetID },
                            set: { _ in onToggleFastMode() }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Label("Fast mode", systemImage: "hare")
                                Text("1.5-bit experts, faster but less exact — swaps between the Qwen4 35B quants")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section {
                    Button {
                        dismiss()
                        onSwitchModel()
                    } label: {
                        Label("Switch model", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
            }
            .navigationTitle("On-device runtime")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// Fast mode applies only to the Qwen4 35B quants; other models keep the
    /// runtime sheet clean.
    private var showsFastModeToggle: Bool {
        model.id == Qwen4Catalog.nvfp4Q8TPresetID || model.id == Qwen4Catalog.nvfp4Q8TLESPresetID
            || model.id == Qwen4Catalog.udIQ1SPresetID
    }

    private var isLESModel: Bool {
        liveUsesLESLayout || model.id == Qwen4Catalog.nvfp4Q8TLESPresetID
    }

    private var showsMoECacheControls: Bool {
        model.runtime == .llamaCpp && (
            liveMoECacheBytes > 0
                || liveUsesLESLayout
                || Qwen4Catalog.isFamily(model.id)
                || Qwen4Catalog.isFamily(model.repoID)
                || MiniCPM5Catalog.isFamily(model.id)
                || MiniCPM5Catalog.isFamily(model.repoID)
        )
    }

    private var displayedAvailableBytes: Int64 {
        liveAvailableBytes > 0 ? liveAvailableBytes : MemoryAdvisor.availableMemoryForModel
    }

    private var expertCacheSummary: String {
        if isLESModel { return "Off (LES paged)" }
        guard liveMoECacheBytes > 0 else { return "Not active" }
        // What the loaded model actually uses; a picker change applies on reload.
        let mode = liveMoECacheIsManual ? "Manual" : "Auto"
        return "\(mode) · \(liveMoECacheBytes / 1_048_576) MB"
    }

    private var modelFamily: String {
        model.displayName.split(separator: " ").first.map(String.init) ?? model.displayName
    }

    private var quantization: String {
        let subtitle = model.subtitle.lowercased()
        if subtitle.contains("1-bit") { return "1-bit" }
        if subtitle.contains("2-bit") { return "2-bit" }
        if subtitle.contains("3-bit") { return "3-bit" }
        if subtitle.contains("4-bit") { return "4-bit" }
        if subtitle.contains("8-bit") { return "8-bit" }
        return "Model default"
    }
}

struct SamplingSettingsSheet: View {
    @Binding var temperature: Double?
    @Binding var topP: Double?
    @Binding var topK: Int?
    @Binding var repetitionPenalty: Double?
    let defaults: AssistantModelGenerationSettings

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    optionalSlider(
                        "Temperature",
                        value: $temperature,
                        fallback: defaults.temperature,
                        range: 0...1.5,
                        step: 0.05
                    )
                    optionalSlider(
                        "Top-p",
                        value: $topP,
                        fallback: defaults.topP,
                        range: 0.5...1,
                        step: 0.01
                    )

                    VStack(alignment: .leading, spacing: AppSpacing.small) {
                        LabeledContent("Top-k", value: "\(topK ?? defaults.topK)")
                        Slider(
                            value: Binding(
                                get: { Double(topK ?? defaults.topK) },
                                set: { topK = Int($0.rounded()) }
                            ),
                            in: 1...100,
                            step: 1
                        )
                    }

                    optionalSlider(
                        "Repetition penalty",
                        value: $repetitionPenalty,
                        fallback: defaults.repetitionPenalty,
                        range: 1...1.3,
                        step: 0.01
                    )
                } footer: {
                    Text("These values apply only to the next message. Empty controls use the selected model’s saved profile or the app defaults.")
                }

                Section {
                    Button("Reset to model defaults", role: .destructive) {
                        temperature = nil
                        topP = nil
                        topK = nil
                        repetitionPenalty = nil
                        HapticManager.selection()
                    }
                }
            }
            .navigationTitle("Sampling")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func optionalSlider(
        _ title: String,
        value: Binding<Double?>,
        fallback: Double,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.small) {
            LabeledContent(title, value: String(format: "%.2f", value.wrappedValue ?? fallback))
            Slider(
                value: Binding(
                    get: { value.wrappedValue ?? fallback },
                    set: { value.wrappedValue = $0 }
                ),
                in: range,
                step: step
            )
        }
    }
}

// MARK: - Persistent per-model settings

struct AssistantModelSettingsTarget: Identifiable {
    let displayName: String
    let repositoryID: String
    let supportsThinking: Bool

    var id: String { repositoryID.lowercased() }

    init(model: AssistantModel) {
        displayName = model.displayName
        repositoryID = model.repoID
        supportsThinking = model.supportsThinking
    }

    init(
        displayName: String,
        repositoryID: String,
        supportsThinking: Bool
    ) {
        self.displayName = displayName
        self.repositoryID = repositoryID
        self.supportsThinking = supportsThinking
    }
}

struct AssistantModelSettingsView: View {
    let target: AssistantModelSettingsTarget

    @ObservedObject private var appSettings = AppSettings.shared
    @ObservedObject private var store = AssistantModelSettingsStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var draft = AssistantModelGenerationSettings.standard
    @State private var isCustomized = false
    @State private var hasLoaded = false

    var body: some View {
        NavigationStack {
            Form {
                AssistantModelSettingsIdentitySection(
                    displayName: target.displayName,
                    repositoryID: target.repositoryID,
                    isCustomized: isCustomized
                )

                Section {
                    Toggle("Customize this model", isOn: customizedBinding)
                } footer: {
                    Text(hasPublisherDefaults
                         ? "Off uses defaults for this model with your other Assistant settings. Turn it on to save an independent profile for this model."
                         : "Off uses the app-wide Assistant settings. Turn it on to save an independent profile for this model.")
                }

                AssistantModelSettingsSummarySection(
                    settings: displayedSettings,
                    sourceLabel: isCustomized ? "Custom profile" : (hasPublisherDefaults ? "Model defaults" : "App defaults")
                )

                if isCustomized {
                    AssistantModelBehaviorSettingsSection(
                        settings: $draft,
                        supportsThinking: target.supportsThinking
                    )
                    AssistantModelSamplingSettingsSection(settings: $draft)

                    Section {
                        Button(hasPublisherDefaults ? "Reset to model defaults" : "Reset to app defaults", role: .destructive) {
                            isCustomized = false
                            store.reset(repositoryID: target.repositoryID)
                            HapticManager.selection()
                        }
                    }
                }
            }
            .navigationTitle("Model settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task(id: target.id) {
            load()
        }
        .onChange(of: draft) { _, _ in
            guard hasLoaded, isCustomized else { return }
            saveDraft()
        }
    }

    private var customizedBinding: Binding<Bool> {
        Binding(
            get: { isCustomized },
            set: { customized in
                isCustomized = customized
                guard hasLoaded else { return }
                if customized {
                    draft = baseline
                    saveDraft()
                } else {
                    store.reset(repositoryID: target.repositoryID)
                }
            }
        )
    }

    private var displayedSettings: AssistantModelGenerationSettings {
        isCustomized ? draft : baseline
    }

    /// What generation uses without a saved profile: model-specific defaults
    /// when available, otherwise the app-wide settings.
    private var baseline: AssistantModelGenerationSettings {
        publisherDefaults ?? .appDefaults(from: appSettings, supportsThinking: target.supportsThinking)
    }

    private var publisherDefaults: AssistantModelGenerationSettings? {
        .publisherDefaults(for: target.repositoryID, from: appSettings, supportsThinking: target.supportsThinking)
    }

    private var hasPublisherDefaults: Bool { publisherDefaults != nil }

    private func load() {
        if let saved = store.settings(for: target.repositoryID) {
            draft = saved
            isCustomized = true
        } else {
            draft = baseline
            isCustomized = false
        }
        hasLoaded = true
    }

    private func saveDraft() {
        store.save(
            draft,
            for: target.repositoryID,
            supportsThinking: target.supportsThinking
        )
    }
}

private struct AssistantModelSettingsIdentitySection: View {
    let displayName: String
    let repositoryID: String
    let isCustomized: Bool

    var body: some View {
        Section {
            LabeledContent("Model", value: displayName)
            LabeledContent("Repository", value: repositoryID)
            LabeledContent("Settings", value: isCustomized ? "Custom" : "App defaults")
        }
    }
}

private struct AssistantModelSettingsSummarySection: View {
    let settings: AssistantModelGenerationSettings
    let sourceLabel: String

    var body: some View {
        Section("Effective settings") {
            LabeledContent("Source", value: sourceLabel)
            LabeledContent("Response length") {
                Text("\(settings.maxTokens) tokens")
            }
            LabeledContent("Temperature") {
                Text(
                    settings.temperature,
                    format: .number.precision(.fractionLength(2))
                )
            }
            LabeledContent("Top-p") {
                Text(
                    settings.topP,
                    format: .number.precision(.fractionLength(2))
                )
            }
        }
    }
}

private struct AssistantModelBehaviorSettingsSection: View {
    @Binding var settings: AssistantModelGenerationSettings
    let supportsThinking: Bool

    private let tokenOptions = [512, 1_024, 2_048, 4_096]

    var body: some View {
        Section {
            Picker("Response length", selection: $settings.maxTokens) {
                ForEach(tokenOptions, id: \.self) { tokens in
                    Text("\(tokens) tokens").tag(tokens)
                }
            }

            if supportsThinking {
                Toggle("Thinking mode", isOn: $settings.thinkingEnabled)
            }
        } header: {
            Text("Behavior")
        } footer: {
            Text("Device safety limits can still shorten a response when the phone is hot or memory is constrained.")
        }
    }
}

private struct AssistantModelSamplingSettingsSection: View {
    @Binding var settings: AssistantModelGenerationSettings

    var body: some View {
        Section {
            AssistantModelSettingsSliderRow(
                title: "Temperature",
                value: $settings.temperature,
                range: 0...1.5,
                step: 0.05
            )
            AssistantModelSettingsSliderRow(
                title: "Top-p",
                value: $settings.topP,
                range: 0.05...1,
                step: 0.01
            )

            Stepper(value: $settings.topK, in: 0...100, step: 5) {
                LabeledContent("Top-k", value: settings.topK.formatted())
            }

            AssistantModelSettingsSliderRow(
                title: "Min-p",
                value: $settings.minP,
                range: 0...0.5,
                step: 0.01
            )
            AssistantModelSettingsSliderRow(
                title: "Repetition penalty",
                value: $settings.repetitionPenalty,
                range: 1...1.3,
                step: 0.01
            )
        } header: {
            Text("Sampling")
        } footer: {
            Text("These values are restored automatically whenever this model becomes active.")
        }
    }
}

private struct AssistantModelSettingsSliderRow: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.small) {
            LabeledContent(title) {
                Text(value, format: .number.precision(.fractionLength(2)))
            }
            Slider(value: $value, in: range, step: step)
        }
    }
}
