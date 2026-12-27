import SwiftUI
import OnDeviceUI

// MARK: - AssistantModelPickerView
// Bottom-sheet picker that lets the user swap which model the chat tab uses.
// Reachable from the Assistant tab's model name pill in the status bar.

struct AssistantModelPickerView: View {

    let downloadedOnly: Bool
    let allowsAPIProviders: Bool
    let allowsApplePrivateCloud: Bool

    @ObservedObject private var assistant = CodingAssistantService.shared
    @ObservedObject private var center = ModelDownloadCenter.shared
    @ObservedObject private var registry = InstalledModelRegistry.shared
    @ObservedObject private var safety = DeviceSafetyMonitor.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var coreAIStore = CoreAIModelStore.shared
    @ObservedObject private var apiProviders = APIProviderStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.koduTheme) private var T

    @State private var selectedID: String = AssistantModelCatalog.currentSelection().id
    @State private var customRepoID: String = ""
    @State private var showLocalImport = false
    @State private var showApplePrivateCloudDisclosure = false
    @State private var isImporting = false
    @State private var isScanningFiles = false
    @State private var importError: String?
    @State private var isActivating = false

    init(downloadedOnly: Bool = false, allowsAPIProviders: Bool = true, allowsApplePrivateCloud: Bool = true) {
        self.downloadedOnly = downloadedOnly
        self.allowsAPIProviders = allowsAPIProviders
        self.allowsApplePrivateCloud = allowsApplePrivateCloud
    }

    private var recommendedAssistant: AssistantModel? {
        AssistantModelCatalog.model(forID: DeviceTierAdvisor.recommendedModelID)
    }

    private var installedCoreAIAssistants: [AssistantModel] {
        coreAIStore.installedAssistantModels().sorted {
            let lhsActive = $0.id == assistant.activeModel.id
            let rhsActive = $1.id == assistant.activeModel.id
            if lhsActive != rhsActive { return lhsActive }
            return $0.displayName.localizedCaseInsensitiveCompare($1.displayName)
                == .orderedAscending
        }
    }

    /// Models that have actually been pulled onto the device — catalog-pipeline
    /// downloads (center.models) AND community/imported models from the installed
    /// registry. Built-in catalog presets are excluded so the section doesn't
    /// double up. Uses explicit engine/capability/validation checks instead of
    /// fragile name-based heuristics like `.contains("4bit")`.
    private var downloadedModels: [DownloadableModel] {
        // 1. Catalog-pipeline downloads (already center.models)
        let catalogReady = center.models.filter { m in
            guard m.isReady else { return false }
            guard !m.isRequired else { return false }
            guard m.supportsCategory(.assistant) else { return false }
            guard m.downloader.flatMap({
                LocalModelRegistry.unsupportedTextRuntimeReason(in: $0.destination)
            }) == nil else { return false }
            return !AssistantModelCatalog.presets.contains {
                $0.repoID.caseInsensitiveCompare(m.sourceRepoID) == .orderedSame
            }
        }

        var seen = Set<String>()
        var result = catalogReady.filter { seen.insert($0.id).inserted }

        // 2. Registry-only models not in the catalog pipeline. These are
        //    HF Search results, local imports, or community repos that
        //    `buildCatalog()` doesn't have a preset for. Without this merge,
        //    a successfully-downloaded community model with valid files
        //    would be invisible in the picker.
        for rec in registry.records {
            guard seen.insert(rec.repoID).inserted else { continue }
            guard rec.validationState.isActivatable else { continue }
            guard rec.engine == .mlx || rec.engine == .llamaCpp else { continue }
            guard center.models.first(where: {
                $0.sourceRepoID.caseInsensitiveCompare(rec.repoID) == .orderedSame
            })?.supportsCategory(.assistant)
                ?? LocalModelRegistry.supportsAssistant(in: rec.localURL)
            else { continue }
            guard !AssistantModelCatalog.presets.contains(where: {
                $0.repoID.caseInsensitiveCompare(rec.repoID) == .orderedSame
            }) else { continue }

            let downloader = center.existingDownloader(forRepoID: rec.repoID)
                ?? HFModelDownloadManager(repoID: rec.repoID, destination: rec.localURL)
            downloader.checkIfReady()
            let wrapper = DownloadableModel(
                id: rec.repoID,
                // The catalog row carries the metadata-derived import name.
                displayName: center.models.first(where: {
                    $0.sourceRepoID.caseInsensitiveCompare(rec.repoID) == .orderedSame
                })?.displayName ?? rec.displayName,
                subtitle: String("\(rec.engine) · \(rec.quantization ?? "unknown") · \(rec.downloadBytes > 0 ? rec.downloadBytes.formattedBytes : "on disk")"),
                sizeLabel: rec.downloadBytes > 0 ? rec.downloadBytes.formattedBytes : "—",
                category: .assistant,
                isRequired: false,
                docURL: "https://huggingface.co/\(rec.repoID)",
                downloader: downloader,
                capabilities: rec.capabilities,
                runtime: rec.engine
            )
            result.append(wrapper)
        }

        return result
    }

    /// Complete downloaded-only list used by API/server surfaces. Unlike the
    /// regular picker section, this includes downloaded catalog presets too.
    /// The installed registry is authoritative: a valid on-disk preset can
    /// exist even when its catalog downloader has not republished `.ready`
    /// yet (the source of valid Bonsai/Nanbeige/Ornith installs disappearing
    /// from the in-conversation picker).
    private var downloadedOnlyAssistantModels: [AssistantModel] {
        var seen = Set<String>()
        var result: [AssistantModel] = []

        for record in registry.records {
            guard record.validationState.isActivatable else { continue }
            guard record.engine == .mlx || record.engine == .llamaCpp
                || (record.engine == .edge0MLX
                    && Edge0ModelFamily.resolve(repoID: record.repoID) != nil)
            else { continue }
            guard center.models.first(where: {
                $0.sourceRepoID.caseInsensitiveCompare(record.repoID) == .orderedSame
            })?.supportsCategory(.assistant)
                ?? LocalModelRegistry.supportsAssistant(in: record.localURL)
            else { continue }

            let preset = AssistantModelCatalog.preset(repoID: record.repoID, directory: record.localURL)
            guard seen.insert(preset?.id ?? record.repoID.lowercased()).inserted else { continue }
            if let preset {
                result.append(preset)
            } else {
                let downloader = center.existingDownloader(forRepoID: record.repoID)
                    ?? HFModelDownloadManager(
                        repoID: record.repoID,
                        destination: record.localURL
                    )
                downloader.checkIfReady()
                let wrapper = DownloadableModel(
                    id: record.repoID,
                    displayName: center.models.first(where: {
                        $0.sourceRepoID.caseInsensitiveCompare(record.repoID) == .orderedSame
                    })?.displayName ?? record.displayName,
                    subtitle: "\(record.engine) · \(record.quantization ?? "unknown") · \(record.downloadBytes > 0 ? record.downloadBytes.formattedBytes : "on disk")",
                    sizeLabel: record.downloadBytes > 0
                        ? record.downloadBytes.formattedBytes
                        : "—",
                    category: .assistant,
                    isRequired: false,
                    docURL: "https://huggingface.co/\(record.repoID)",
                    downloader: downloader,
                    capabilities: record.capabilities,
                    runtime: record.engine
                )
                result.append(assistantModel(from: wrapper))
            }
        }

        // Catalog state still contributes ready models that have not reached
        // the registry yet during a just-finished download.
        for downloadable in center.models
        where downloadable.isReady && downloadable.supportsCategory(.assistant) {
            let preset = AssistantModelCatalog.preset(id: downloadable.id, repoID: downloadable.sourceRepoID)
            guard seen.insert(preset?.id ?? downloadable.sourceRepoID.lowercased()).inserted else { continue }
            if let preset {
                result.append(preset)
            } else {
                result.append(assistantModel(from: downloadable))
            }
        }
        return result.sorted {
            let lhsActive = $0.id == assistant.activeModel.id
            let rhsActive = $1.id == assistant.activeModel.id
            if lhsActive != rhsActive { return lhsActive }
            return $0.displayName.localizedCaseInsensitiveCompare($1.displayName)
                == .orderedAscending
        }
    }

    private var availableLocalModels: [AssistantModel] {
        var seen = Set<String>()
        return (installedCoreAIAssistants + downloadedOnlyAssistantModels)
            .filter { seen.insert($0.id.lowercased()).inserted }
            .sorted {
                let lhsActive = $0.id == assistant.activeModel.id
                let rhsActive = $1.id == assistant.activeModel.id
                if lhsActive != rhsActive { return lhsActive }
                return $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
    }

    /// Keep fully transferred packs visible when their architecture needs a
    /// loader the app does not have. A disabled explanation is safer than
    /// silently dropping a user's multi-GB download from the picker.
    private var unavailableDownloadedModels: [DownloadableModel] {
        center.models.filter { model in
            guard model.isReady, let destination = model.downloader?.destination
            else { return false }
            return LocalModelRegistry.unsupportedTextRuntimeReason(in: destination) != nil
        }
    }

    private var unavailableDownloadedSection: some View {
        Section("Downloaded · unavailable") {
            ForEach(unavailableDownloadedModels) { model in
                VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                    Text(model.displayName)
                        .font(.body.weight(.semibold))
                    if let destination = model.downloader?.destination,
                       let reason = LocalModelRegistry.unsupportedTextRuntimeReason(in: destination) {
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let textWeights = LocalModelRegistry.publishedBonsai2TextWeightBytes(
                        for: model.sourceRepoID
                    ) {
                        Text("Text weights ~\(textWeights.formattedBytes) · runtime peak unmeasured")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if downloadedOnly {
                    availablePickerContent
                } else {
                    Text("New conversations start with your default model.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if allowsApplePrivateCloud && ApplePrivateCloud.isSupportedOnCurrentOS {
                        ApplePrivateCloudPickerSection(
                            status: assistant.applePrivateCloudStatus,
                            isActive: assistant.activeExecutionLocation == .applePrivateCloud,
                            isDefault: settings.assistantModelID == ApplePrivateCloud.modelID,
                            isActivating: isActivating,
                            showsSetDefault: downloadedOnly,
                            reasoningLevel: settings.applePCCReasoningLevel,
                            onSelect: chooseApplePrivateCloud,
                            onSetDefault: setApplePrivateCloudAsDefault,
                            onReasoningChange: {
                                settings.applePCCReasoningLevel = $0
                            },
                            onShowLimitOptions: ApplePrivateCloud.showLimitIncreaseOptions
                        )
                    }
                    if !installedCoreAIAssistants.isEmpty {
                        modelSection(title: "Core AI · Installed") {
                            LazyVStack(spacing: StudioSpacing.m) {
                                ForEach(installedCoreAIAssistants) { model in
                                    row(for: model)
                                }
                            }
                        }
                    } else if !downloadedOnly {
                        coreAIEmptySection
                    }
                        if let warning = safety.statusLabel,
                           safety.thermalState != .nominal || safety.lowPowerMode {
                            thermalBanner(text: warning)
                        }
                        if let recommendedAssistant {
                            recommendedSection(model: recommendedAssistant)
                        }
                        // Models the user has already pulled onto the device sit
                        // directly under "recommended" — surfacing what's ready to
                        // switch to instantly, above the full preset catalog.
                        if !downloadedModels.isEmpty {
                            downloadedSection
                        }
                        if !unavailableDownloadedModels.isEmpty {
                            unavailableDownloadedSection
                        }
                        presetsSection
                        importSection
                        customSection
                    }
                if allowsAPIProviders {
                    APIProviderModelSection(store: apiProviders, selectedID: assistant.activeSelectionID) { id in
                        guard !isActivating else { return }
                        isActivating = true
                        Task {
                            if await assistant.selectAPIModel(id, persistAsDefault: true) { dismiss() }
                            isActivating = false
                        }
                    }
                }
            }
            .listStyle(.insetGrouped).scrollContentBackground(.hidden)
            .navigationTitle(downloadedOnly ? (allowsApplePrivateCloud ? "Chat model" : "Local model") : "Default model")
            .localModelImportFlow(isPresented: $showLocalImport) { urls in
                Task { await importLocal(urls) }
            }
            .alert("Import failed", item: $importError) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
            .sheet(isPresented: $showApplePrivateCloudDisclosure) {
                ApplePrivateCloudPrivacyDisclosureView {
                    settings.applePCCPrivacyConsentVersion =
                        ApplePrivateCloud.privacyDisclosureVersion
                    activateApplePrivateCloud()
                }
            }
            .background(StudioPageBackground())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.foregroundColor(T.ink)
                }
            }
            .onAppear {
                coreAIStore.refresh()
                selectedID = assistant.activeSelectionID
                if allowsApplePrivateCloud && ApplePrivateCloud.isSupportedOnCurrentOS {
                    Task { await assistant.refreshApplePrivateCloudStatus() }
                }
            }
        }
    }

    @ViewBuilder
    private var availablePickerContent: some View {
        if availableLocalModels.isEmpty && unavailableDownloadedModels.isEmpty
            && (!allowsApplePrivateCloud || !assistant.applePrivateCloudStatus.canSend)
            && (!allowsAPIProviders || !apiProviders.providers.contains(where: { !$0.models.isEmpty && apiProviders.canUse($0) })) {
            ContentUnavailableView(
                "No chat models installed",
                systemImage: "internaldrive",
                description: Text("Download a chat model from Models to use it here.")
            )
            Button("Browse Models", systemImage: "cube.box") {
                dismiss()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    AppBridge.shared.requestTab(.models)
                }
            }
        } else {
            if !availableLocalModels.isEmpty {
                Section {
                    ForEach(availableLocalModels) { model in
                        availableRow(for: model)
                    }
                } header: {
                    Text("Available on this device")
                } footer: {
                    Text("Tap to use a model and remember it for new chats. The star saves a default without loading it.")
                }
            }
            if allowsApplePrivateCloud && ApplePrivateCloud.isSupportedOnCurrentOS && assistant.applePrivateCloudStatus.canSend {
                Section("Apple Private Cloud") {
                    Button(action: chooseApplePrivateCloud) {
                        HStack(spacing: StudioSpacing.m) {
                            Image(systemName: "apple.intelligence")
                                .font(.title3)
                                .frame(width: 34, height: 34)
                            VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                                Text(ApplePrivateCloud.displayName).font(.body.weight(.semibold))
                                Text("Uses a network connection")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            if isActivating { ProgressView().controlSize(.small) }
                            else if assistant.activeExecutionLocation == .applePrivateCloud {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(T.accent)
                            }
                        }
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isActivating)
                }
            }
        }
        if !unavailableDownloadedModels.isEmpty {
            unavailableDownloadedSection
        }
    }

    private func availableRow(for model: AssistantModel) -> some View {
        let isActive = assistant.activeModel.id == model.id && !assistant.activeExecutionLocation.isCloud
        let isDefault = settings.assistantModelID == model.id
        let runsHere = model.platformCompatibility?.supportsCurrentPlatform ?? true
        return HStack(spacing: StudioSpacing.s) {
            Button {
                guard !isActivating else { return }
                selectedID = model.id
                HapticManager.impact(.light)
                isActivating = true
                Task {
                    await assistant.switchTo(model, persistAsDefault: true)
                    isActivating = false
                    dismiss()
                }
            } label: {
                HStack(spacing: StudioSpacing.m) {
                    ODModelBrandTile(
                        vendor: ModelVendor.infer(from: model.repoID).rawValue,
                        name: model.displayName,
                        identifier: model.repoID,
                        fallbackSymbol: model.runtime == .coreAI ? "cpu" : "internaldrive",
                        size: 34,
                        cornerRadius: StudioRadius.small
                    )
                    VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                        Text(model.displayName)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(T.ink)
                            .lineLimit(1)
                        Text(model.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(T.accent)
                            .accessibilityLabel("Active")
                    }
                }
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isActivating || !runsHere)
            .accessibilityIdentifier("chat.availableModel.\(model.id)")
            .accessibilityHint(runsHere ? "" : (model.platformCompatibility?.detail ?? "Unavailable on this device"))

            Button {
                settings.assistantModelID = model.id
                settings.hasPickedAssistantModel = true
                HapticManager.impact(.medium)
                ToastCenter.shared.success("Default model updated",
                                           detail: L("%@ will be used for new chats.", model.displayName))
            } label: {
                Image(systemName: isDefault ? "star.fill" : "star")
                    .foregroundStyle(isDefault ? T.accent : T.ink2)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isDefault || !runsHere)
            .accessibilityLabel(isDefault ? "Default model" : "Set \(model.displayName) as default")
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 8))
    }

    private var coreAIEmptySection: some View {
        modelSection(title: "Core AI · iOS 27") {
            VStack(alignment: .leading, spacing: StudioSpacing.s) {
                Label("No Core AI pack installed", systemImage: "cpu")
                    .font(T.sans(14, .semibold))
                    .foregroundColor(T.ink)
                Text("Install a ready-to-run .aimodel pack from Models. MLX and GGUF models remain available and unchanged.")
                    .font(T.sans(12))
                    .foregroundColor(T.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    dismiss()
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        AppBridge.shared.requestTab(.models)
                    }
                } label: {
                    Label("Browse Core AI packs", systemImage: "arrow.down.circle")
                        .font(T.sans(13, .semibold))
                }
                .buttonStyle(StudioPressStyle())
                .foregroundStyle(T.studio.paper)
                .padding(.horizontal, StudioSpacing.m)
                .frame(minHeight: 36)
                .background(T.studio.ink,
                            in: RoundedRectangle(cornerRadius: StudioRadius.action, style: .continuous))
            }
            .padding(StudioSpacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .kGlass(cornerRadius: StudioRadius.sheet, fallbackFill: T.surface)
        }
    }

    private func chooseApplePrivateCloud() {
        guard !isActivating else { return }
        HapticManager.impact(.light)
        if settings.hasCurrentApplePCCPrivacyConsent {
            activateApplePrivateCloud()
        } else {
            showApplePrivateCloudDisclosure = true
        }
    }

    private func activateApplePrivateCloud() {
        selectedID = ApplePrivateCloud.modelID
        isActivating = true
        Task {
            let selected = await assistant.selectApplePrivateCloud(
                persistAsDefault: true
            )
            isActivating = false
            if selected { dismiss() }
        }
    }

    private func setApplePrivateCloudAsDefault() {
        if settings.hasCurrentApplePCCPrivacyConsent {
            settings.assistantModelID = ApplePrivateCloud.modelID
            settings.hasPickedAssistantModel = true
            ToastCenter.shared.success(
                "Default model updated",
                detail: L("%@ will be used for new chats.", ApplePrivateCloud.displayName)
            )
        } else {
            showApplePrivateCloudDisclosure = true
        }
    }

    // MARK: - Thermal banner

    @ViewBuilder
    private func thermalBanner(text: String) -> some View {
        let color: Color = {
            switch safety.statusColor {
            case "red":    return T.bad
            case "orange": return T.warn
            default:       return T.ink2
            }
        }()
        HStack(spacing: StudioSpacing.s) {
            Image(systemName: "thermometer.medium")
                .font(.system(.subheadline, weight: .semibold))
                .foregroundColor(color)
            VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                Text(text)
                    .font(T.mono(11, .semibold))
                    .foregroundColor(color)
                KMono(
                    text: "loading a model right now may worsen the state. consider waiting.",
                    size: 9, color: T.ink3
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(StudioSpacing.s)
        .background(RoundedRectangle(cornerRadius: StudioRadius.panel).fill(color.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: StudioRadius.panel).stroke(color.opacity(0.4), lineWidth: 1))
        .padding(.horizontal, StudioSpacing.l)
        .padding(.top, StudioSpacing.s)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
            KCaption(text: "ASSISTANT")
            KPageTitle(
                title: L(downloadedOnly ? "Switch model" : "Choose default model"),
                size: 30
            )
            Text(
                downloadedOnly
                    ? "Your selection is remembered for new chats. The star saves a default without loading it."
                    : "New conversations and future launches will start with this model."
            )
                .font(T.sans(13))
                .foregroundColor(T.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, StudioSpacing.xs)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, StudioSpacing.l)
        .padding(.top, StudioSpacing.s)
    }

    private func recommendedSection(model: AssistantModel) -> some View {
        modelSection(title: "Recommended") {
            Button {
                selectedID = model.id
                HapticManager.impact(.light)
                Task {
                    await assistant.switchTo(
                        model,
                        persistAsDefault: true
                    )
                    dismiss()
                }
            } label: {
                HStack(alignment: .top, spacing: StudioSpacing.s) {
                    ODModelBrandTile(
                        vendor: ModelVendor.infer(from: model.repoID).rawValue,
                        name: model.displayName,
                        identifier: model.repoID,
                        fallbackSymbol: "sparkles",
                        size: 48,
                        cornerRadius: StudioRadius.panel
                    )

                    VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                        HStack(alignment: .center, spacing: StudioSpacing.xs) {
                            KModelName(model.displayName,
                                       font: T.sans(17, .semibold),
                                       color: T.ink)
                            if model.id == assistant.activeModel.id,
                               assistant.state == .ready {
                                KActivePill(text: "active")
                            } else {
                                KActivePill(text: "recommended")
                            }
                        }
                        KFlowLayout(horizontalSpacing: 6, verticalSpacing: 5) {
                            assistantFormatPill(text: DeviceTierAdvisor.current.label)
                            if model.approxRAMBytes > 0 {
                                assistantRamPill(
                                    bytes: model.approxRAMBytes,
                                    verdict: MemoryAdvisor.verdictWithCurrentlyLoaded(for: model.id)
                                )
                            }
                        }
                        Text(DeviceTierAdvisor.rationale)
                            .font(T.sans(12))
                            .foregroundColor(T.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.system(.caption, weight: .semibold))
                        .foregroundColor(T.accent)
                }
                .padding(StudioSpacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .kGlass(cornerRadius: StudioRadius.sheet, fallbackFill: T.surface)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Presets

    private var presetsSection: some View {
        let visiblePresets = AssistantModelCatalog.presets.filter { model in
            guard model.platformCompatibility?.supportsCurrentPlatform ?? true else {
                return false
            }
            switch MemoryAdvisor.fit(forFootprint: MemoryAdvisor.estimatedFootprint(for: model.id)) {
            case .fits:  return true
            case .tight: return settings.showEdgeModels
            case .over:
                // Storage-backed runtimes (Edge0) admit dynamically at load
                // time and refuse safely, so they stay visible rather than
                // vanishing from the picker when live memory is tight.
                return model.runtime == .edge0MLX
            }
        }
        let recommendedID = recommendedAssistant?.id
        let remainingPresets = visiblePresets.filter { $0.id != recommendedID }
        return modelSection(title: "Models") {
            LazyVStack(spacing: StudioSpacing.m) {
                ForEach(remainingPresets) { model in
                    row(for: model)
                }
            }
        }
    }

    private func modelSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Section(title) { content() }
    }

    @ViewBuilder
    private func row(for model: AssistantModel) -> some View {
        let isSelected = selectedID == model.id
        let verdict = MemoryAdvisor.verdictWithCurrentlyLoaded(for: model.id)
        let vendor = ModelVendor.infer(from: model.repoID)
        let footprint = MemoryAdvisor.estimatedFootprint(for: model.id)
        let avgTPS = ModelUsageTracker.shared.avgTPS(for: model.id)
        let isDefault = settings.assistantModelID == model.id

        VStack(alignment: .trailing, spacing: StudioSpacing.s) {
            Button {
                guard !isActivating else { return }
                selectedID = model.id
                HapticManager.impact(.light)
                isActivating = true
                Task {
                    Diagnostics.shared.breadcrumb(
                        "set active tapped · preset · id=\(model.id) · repoID=\(model.repoID)",
                        category: "picker"
                    )
                    await assistant.switchTo(
                        model,
                        persistAsDefault: true
                    )
                    isActivating = false
                    dismiss()
                }
            } label: {
                VStack(alignment: .leading, spacing: StudioSpacing.m) {
                    HStack(alignment: .top, spacing: StudioSpacing.m) {
                        KVendorThumb(vendor: vendor, name: model.displayName, identifier: model.repoID, size: .card)

                        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                            HStack(alignment: .center, spacing: StudioSpacing.xs) {
                                KModelName(model.displayName,
                                           font: T.sans(17, .semibold),
                                           color: T.ink)
                                if model.id == assistant.activeModel.id,
                                   assistant.state == .ready {
                                    KActivePill(text: "active")
                                }
                                if isDefault {
                                    KActivePill(text: "default")
                                }
                            }
                            Text(model.subtitle)
                                .font(T.sans(12))
                                .foregroundColor(T.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(model.repoID)
                                .font(T.mono(9))
                                .foregroundColor(T.ink3)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer(minLength: 4)

                        ZStack {
                            RoundedRectangle(cornerRadius: StudioRadius.glyph, style: .continuous)
                                .stroke(isSelected ? T.accent : T.rule2, lineWidth: 2)
                                .frame(width: 22, height: 22)
                            if isSelected {
                                RoundedRectangle(cornerRadius: StudioRadius.glyph, style: .continuous)
                                    .fill(T.accent)
                                    .frame(width: 12, height: 12)
                            }
                        }
                        .padding(.top, StudioSpacing.xs)
                    }

                    KFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        assistantFormatPill(text: model.runtime.label)
                        ForEach(model.displayCapabilities, id: \.rawValue) { cap in
                            KCapabilityPill(capability: cap, size: .compact)
                        }
                        if footprint > 0 {
                            assistantRamPill(bytes: footprint, verdict: verdict)
                        }
                        if let compatibility = model.platformCompatibility {
                            assistantCompatibilityPill(compatibility)
                        }
                        if let tps = avgTPS, tps > 0 {
                            assistantPerfPill(tokensPerSecond: tps)
                        }
                        ForEach(model.tags.filter { tag in
                            !model.displayCapabilities.contains { capability in
                                capability.label.caseInsensitiveCompare(tag) == .orderedSame
                            }
                        }, id: \.self) { tag in
                            KTag(text: tag, size: 9)
                        }
                    }
                }
                .padding(StudioSpacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .kGlass(cornerRadius: StudioRadius.sheet, fallbackFill: T.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous)
                        .stroke(isSelected ? T.accent.opacity(0.35) : Color.clear,
                                lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous))
            }
            .buttonStyle(.plain)

            if downloadedOnly {
                Button {
                    settings.assistantModelID = model.id
                    settings.hasPickedAssistantModel = true
                    HapticManager.impact(.medium)
                    ToastCenter.shared.success(
                        "Default model updated",
                        detail: L("%@ will be used for new chats.", model.displayName)
                    )
                } label: {
                    Label(
                        isDefault ? "Default model" : "Set as default",
                        systemImage: isDefault ? "star.fill" : "star"
                    )
                    .font(T.sans(12, .semibold))
                    .foregroundColor(isDefault ? T.accent : T.ink2)
                }
                .buttonStyle(.plain)
                .disabled(isDefault)
                .accessibilityHint("Use this model automatically for new conversations")
            }
        }
    }

    // MARK: - Badge helpers (parallel to VisualModelPickerView's)

    @ViewBuilder
    private func assistantFormatPill(text: String) -> some View {
        Text(text.uppercased())
            .font(T.mono(8, .semibold))
            .tracking(0.6)
            .foregroundColor(T.ink2)
            .padding(.horizontal, StudioSpacing.xs)
            .padding(.vertical, StudioSpacing.xs)
            .background(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).fill(T.ink2.opacity(0.10)))
            .overlay(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).stroke(T.ink2.opacity(0.28), lineWidth: 0.5))
            .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func assistantRamPill(bytes: Int64, verdict: MemoryAdvisor.Verdict) -> some View {
        let color: Color = {
            switch verdict {
            case .fitsComfortably: return Color(red: 0.255, green: 0.722, blue: 0.392)
            case .marginal:        return Color(red: 0.961, green: 0.486, blue: 0.149)
            case .wontFit:         return T.bad
            }
        }()
        HStack(spacing: StudioSpacing.xs) {
            Rectangle().fill(color).frame(width: 6, height: 6)
            Text(bytes.formattedBytes)
                .font(T.mono(8, .semibold))
                .tracking(0.4)
                .foregroundColor(T.ink2)
        }
        .padding(.horizontal, StudioSpacing.xs)
        .padding(.vertical, StudioSpacing.xs)
        .background(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).fill(color.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).stroke(color.opacity(0.32), lineWidth: 0.5))
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func assistantPerfPill(tokensPerSecond: Double) -> some View {
        let label = String(format: "%.0f tok/s", tokensPerSecond)
        HStack(spacing: StudioSpacing.xs) {
            Image(systemName: "bolt.fill")
                .font(.system(.caption2, weight: .bold))
            Text(label)
                .font(T.mono(8, .semibold))
                .tracking(0.4)
        }
        .foregroundColor(T.accent)
        .padding(.horizontal, StudioSpacing.xs)
        .padding(.vertical, StudioSpacing.xs)
        .background(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).fill(T.accent.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).stroke(T.accent.opacity(0.32), lineWidth: 0.5))
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func assistantCompatibilityPill(_ compatibility: ModelPlatformCompatibility) -> some View {
        HStack(spacing: StudioSpacing.xs) {
            Image(systemName: compatibility.symbol)
                .font(.system(.caption2, weight: .semibold))
            Text(compatibility.label)
                .font(T.mono(8, .semibold))
                .tracking(0.2)
        }
        .foregroundColor(T.ink2)
        .padding(.horizontal, StudioSpacing.xs)
        .padding(.vertical, StudioSpacing.xs)
        .background(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).fill(T.ink2.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).stroke(T.ink2.opacity(0.24), lineWidth: 0.5))
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityHint(compatibility.detail)
    }

    // MARK: - Downloaded (HF Search + custom repos + local imports)

    private var downloadedSection: some View {
        modelSection(title: "Downloaded") {
            LazyVStack(spacing: StudioSpacing.m) {
                ForEach(downloadedModels) { model in
                    row(for: assistantModel(from: model))
                }
            }
        }
    }

    /// Wraps a DownloadableModel into the AssistantModel shape the picker
    /// row expects. id prefix distinguishes downloaded entries from preset /
    /// custom-typed / imported ones so MemoryAdvisor and selection bookkeeping
    /// stay consistent.
    private func assistantModel(from m: DownloadableModel) -> AssistantModel {
        LocalModelRegistry
            .descriptor(for: m, forcedRole: .assistant)
            .assistantModel
            ?? LocalModelRegistry.customAssistantDescriptor(repoID: m.id,
                                                            origin: LocalModelRegistry.origin(for: m))
                .assistantModel!
    }

    // MARK: - Import from Files

    private var importSection: some View {
        KSection(title: "from_files") {
            VStack(spacing: 0) {
                Button {
                    showLocalImport = true
                    HapticManager.impact(.light)
                } label: {
                    HStack(spacing: StudioSpacing.m) {
                        Image(systemName: "tray.and.arrow.down")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(T.good)
                            .frame(width: 32, height: 32)
                            .background(RoundedRectangle(cornerRadius: StudioRadius.panel)
                                .fill(T.good.opacity(0.12)))
                        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                            Text("import from files")
                                .font(T.mono(13, .semibold))
                                .foregroundColor(T.ink)
                            KMono(text: "load an mlx or core ai folder, or a gguf file",
                                   size: 10, color: T.ink3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if isImporting {
                            ProgressView().tint(T.good).scaleEffect(0.7)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.system(.caption2))
                                .foregroundColor(T.ink3)
                        }
                    }
                    .padding(.horizontal, StudioSpacing.m)
                    .padding(.vertical, StudioSpacing.m)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isImporting || isScanningFiles)

                Divider()
                    .padding(.horizontal, StudioSpacing.m)

                Button {
                    HapticManager.impact(.light)
                    Task { await scanFilesFolder() }
                } label: {
                    HStack(spacing: StudioSpacing.m) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(T.good)
                            .frame(width: 32, height: 32)
                            .background(RoundedRectangle(cornerRadius: StudioRadius.panel)
                                .fill(T.good.opacity(0.12)))
                        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                            Text(isScanningFiles ? "scanning files…" : "scan files folder")
                                .font(T.mono(13, .semibold))
                                .foregroundColor(T.ink)
                            KMono(text: isScanningFiles
                                  ? "checking copied models on this device"
                                  : "detect models copied into files",
                                   size: 10, color: T.ink3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if isScanningFiles {
                            ProgressView().tint(T.good).scaleEffect(0.7)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.system(.caption2))
                                .foregroundColor(T.ink3)
                        }
                    }
                    .padding(.horizontal, StudioSpacing.m)
                    .padding(.vertical, StudioSpacing.m)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isImporting || isScanningFiles)
            }
        }
    }

    private func scanFilesFolder() async {
        guard !isScanningFiles && !isImporting else { return }
        isScanningFiles = true
        defer { isScanningFiles = false }
        let result = await LocalModelImportService.shared.scanFilesFolder()
        ODBridge.shared.refresh()
        if result.totalAdded == 1 {
            ToastCenter.shared.success("Found \(result.allAddedNames[0])",
                                       detail: "Available under On device.")
            HapticManager.impact(.medium)
        } else if result.totalAdded > 1 {
            let preview = result.allAddedNames.prefix(3).joined(separator: ", ")
            ToastCenter.shared.success("Found \(result.totalAdded) models",
                                       detail: preview)
            HapticManager.impact(.medium)
        }
        if !result.failures.isEmpty {
            importError = result.failures.count == 1
                ? result.failures[0].reason
                : result.failures.map { "• \($0.name): \($0.reason)" }.joined(separator: "\n")
        } else if result.totalAdded == 0 {
            let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Token AI"
            ToastCenter.shared.info(
                "No new models found",
                detail: "Copy a model folder or .gguf file to Files › On My iPhone › \(appName), then scan again."
            )
        }
    }

    private func importLocal(_ urls: [URL]) async {
        isImporting = true
        defer { isImporting = false }
        do {
            let repoID = try await LocalModelImportService.shared.importModel(from: urls)
            // Switch the assistant to the imported model automatically
            // Resolve through the newly registered catalog entry so its
            // on-disk runtime (.llamaCpp for GGUF) is preserved. Synthesizing
            // only from the opaque local/ id defaulted imported GGUFs to MLX.
            let model: AssistantModel
            if let installed = CoreAIModelStore.shared.installedModel(id: repoID) {
                // Core AI vision/utility packs have no chat model to switch to.
                guard let chat = installed.assistantModel else { dismiss(); return }
                model = chat
            } else if let preset = AssistantModelCatalog.model(forID: repoID) {
                model = preset
            } else if let entry = center.models.first(where: { $0.id == repoID }),
               let resolved = LocalModelRegistry
                    .descriptor(for: entry, forcedRole: .assistant, forcedOrigin: .imported)
                    .assistantModel {
                model = resolved
            } else {
                model = LocalModelRegistry
                    .customAssistantDescriptor(repoID: repoID, origin: .imported)
                    .assistantModel!
            }
            await assistant.switchTo(
                model,
                persistAsDefault: true
            )
            dismiss()
        } catch {
            ToastCenter.shared.error("Import failed",
                                      detail: error.localizedDescription)
        }
    }

    // MARK: - Custom

    private var customSection: some View {
        KSection(title: "custom_repo") {
            VStack(alignment: .leading, spacing: StudioSpacing.s) {
                KMono(text: "load any mlx-compatible model directly from huggingface.",
                       size: 10, color: T.ink3)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("author/repo (e.g. mlx-community/...)",
                          text: $customRepoID)
                    .font(T.mono(11))
                    .foregroundColor(T.ink)
                    .padding(StudioSpacing.s)
                    .background(RoundedRectangle(cornerRadius: StudioRadius.panel).fill(T.surface2))
                    .overlay(RoundedRectangle(cornerRadius: StudioRadius.panel).stroke(T.rule, lineWidth: 1))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button {
                    let trimmed = customRepoID.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, trimmed.contains("/") else {
                        ToastCenter.shared.error("Invalid repo ID",
                                                  detail: "Format: author/repo-name")
                        return
                    }
                    let custom = LocalModelRegistry
                        .customAssistantDescriptor(repoID: trimmed, origin: .custom)
                        .assistantModel!
                    HapticManager.impact(.medium)
                    Task {
                        await assistant.switchTo(
                            custom,
                            persistAsDefault: true
                        )
                        dismiss()
                    }
                } label: {
                    HStack(spacing: StudioSpacing.xs) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(.caption2, weight: .medium))
                        Text("load this repo")
                            .font(T.mono(11, .semibold))
                    }
                    .foregroundColor(T.bg)
                    .padding(.horizontal, StudioSpacing.m).padding(.vertical, StudioSpacing.xs)
                    .background(RoundedRectangle(cornerRadius: StudioRadius.panel).fill(T.ink))
                }
                .buttonStyle(.plain)
            }
            .padding(StudioSpacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ApplePrivateCloudPickerSection: View {
    let status: ApplePCCStatus
    let isActive: Bool
    let isDefault: Bool
    let isActivating: Bool
    let showsSetDefault: Bool
    let reasoningLevel: ApplePCCReasoningLevel
    let onSelect: () -> Void
    let onSetDefault: () -> Void
    let onReasoningChange: (ApplePCCReasoningLevel) -> Void
    let onShowLimitOptions: () -> Void

    @Environment(\.koduTheme) private var T

    var body: some View {
        VStack(alignment: .leading, spacing: StudioSpacing.s) {
            HStack(spacing: StudioSpacing.s) {
                KCaption(text: "APPLE PRIVATE CLOUD")
                Rectangle().fill(T.rule).frame(height: 1)
            }

            VStack(alignment: .trailing, spacing: StudioSpacing.s) {
                Button(action: onSelect) {
                    HStack(alignment: .top, spacing: StudioSpacing.m) {
                        Image(systemName: "apple.intelligence")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(T.accent)
                            .frame(width: 48, height: 48)
                            .background(
                                RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous)
                                    .fill(T.accentSoft)
                            )

                        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                            HStack(spacing: StudioSpacing.xs) {
                                KModelName(
                                    ApplePrivateCloud.displayName,
                                    font: T.sans(17, .semibold),
                                    color: T.ink
                                )
                                if isActive { KActivePill(text: "active") }
                                if isDefault { KActivePill(text: "default") }
                            }
                            Text(ApplePrivateCloud.subtitle)
                                .font(T.sans(12))
                                .foregroundStyle(T.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                            Label(statusTitle, systemImage: statusSymbol)
                                .font(T.mono(10, .semibold))
                                .foregroundStyle(statusColor)
                            Text(statusDetail)
                                .font(T.sans(11))
                                .foregroundStyle(T.ink3)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 4)

                        if isActivating {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.system(.caption, weight: .semibold))
                                .foregroundStyle(T.accent)
                        }
                    }
                    .padding(StudioSpacing.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .kGlass(cornerRadius: StudioRadius.sheet, fallbackFill: T.surface)
                    .contentShape(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isActivating)
                .accessibilityHint("Reviews privacy disclosure before first use")

                if status == .limitReached {
                    Button("Show Options", action: onShowLimitOptions)
                        .font(T.sans(12, .semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(T.accent)
                }

                Picker(
                    "Reasoning",
                    selection: Binding(
                        get: { reasoningLevel },
                        set: onReasoningChange
                    )
                ) {
                    ForEach(ApplePCCReasoningLevel.allCases, id: \.rawValue) { level in
                        Text(reasoningLabel(level)).tag(level)
                    }
                }
                .pickerStyle(.menu)
                .font(T.sans(12, .semibold))

                if showsSetDefault {
                    Button(action: onSetDefault) {
                        Label(
                            isDefault ? "Default model" : "Set as default",
                            systemImage: isDefault ? "star.fill" : "star"
                        )
                        .font(T.sans(12, .semibold))
                        .foregroundStyle(isDefault ? T.accent : T.ink2)
                    }
                    .buttonStyle(.plain)
                    // Never let a build that cannot run PCC write it into the
                    // default slot: that would strand every new conversation on
                    // a model that can only refuse.
                    .disabled(isDefault || isActivating || status == .entitlementUnavailable)
                }
            }
        }
        .padding(.horizontal, StudioSpacing.l)
        .padding(.top, StudioSpacing.xxl)
    }

    private var statusTitle: String {
        switch status {
        case .ready: return L("Available")
        case .approachingLimit: return L("Available · nearing daily limit")
        case .limitReached: return L("Daily limit reached")
        case .unsupportedOS: return L("Requires iOS 27")
        case .unsupportedDevice: return L("Device not eligible")
        case .appleIntelligenceUnavailable: return L("Apple Intelligence unavailable")
        case .offline: return L("Offline")
        case .temporarilyUnavailable: return L("Temporarily unavailable")
        case .entitlementUnavailable: return L("Not enabled for this build")
        case .unknown: return L("Availability unknown")
        }
    }

    private func reasoningLabel(_ level: ApplePCCReasoningLevel) -> String {
        switch level {
        case .automatic: return L("Automatic reasoning")
        case .light: return L("Light reasoning")
        case .moderate: return L("Moderate reasoning")
        case .deep: return L("Deep reasoning")
        }
    }

    private var statusDetail: String {
        switch status {
        case .ready, .approachingLimit:
            return L("Uses a network connection. No model download or local memory load.")
        case .limitReached:
            return L("Choose Show Options or continue with any downloaded local model.")
        case .offline:
            return L("Connect to the internet, then reopen this picker to refresh.")
        case .entitlementUnavailable:
            return L("This build was signed without Apple's Private Cloud Compute entitlement, so Apple Private Cloud can't run here. Downloaded local models are unaffected.")
        default:
            return L("Downloaded local models remain available.")
        }
    }

    private var statusSymbol: String {
        switch status {
        case .ready: return "checkmark.circle.fill"
        case .approachingLimit: return "exclamationmark.circle.fill"
        case .limitReached: return "hourglass.circle.fill"
        case .offline: return "wifi.slash"
        default: return "info.circle.fill"
        }
    }

    private var statusColor: Color {
        switch status {
        case .ready: return T.good
        case .approachingLimit: return T.warn
        case .limitReached: return T.bad
        default: return T.ink3
        }
    }
}

private struct ApplePrivateCloudPrivacyDisclosureView: View {
    let onAccept: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.koduTheme) private var T

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: StudioSpacing.l) {
                    Image(systemName: "lock.icloud.fill")
                        .font(.system(size: 38, weight: .semibold))
                        .foregroundStyle(T.accent)

                    Text("Use Apple Private Cloud")
                        .font(T.sans(22, .medium))
                        .foregroundStyle(T.ink)

                    Text(
                        "When selected, the conversation content needed for your request is sent to Apple Private Cloud Compute for processing."
                    )
                    .font(T.sans(15))
                    .foregroundStyle(T.ink2)

                    VStack(alignment: .leading, spacing: StudioSpacing.m) {
                        disclosureRow(
                            symbol: "text.bubble",
                            text: "This can include recent messages, system instructions, and text extracted from files, web pages, or images."
                        )
                        disclosureRow(
                            symbol: "network",
                            text: "A network connection is required. Requests do not run entirely on this device."
                        )
                        disclosureRow(
                            symbol: "arrow.triangle.2.circlepath",
                            text: "You can switch back to a downloaded local model at any time."
                        )
                    }

                    Button {
                        onAccept()
                        dismiss()
                    } label: {
                        Text("Agree and Continue")
                            .font(T.sans(15, .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, StudioSpacing.m)
                    }
                    .buttonStyle(StudioPressStyle())
                    .foregroundStyle(T.studio.paper)
                    .background(T.studio.ink,
                                in: RoundedRectangle(cornerRadius: StudioRadius.action, style: .continuous))
                }
                .padding(StudioSpacing.xxl)
            }
            .background(StudioPageBackground())
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func disclosureRow(symbol: String, text: String) -> some View {
        Label {
            Text(text)
                .font(T.sans(13))
                .foregroundStyle(T.ink2)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(T.accent)
        }
    }
}
