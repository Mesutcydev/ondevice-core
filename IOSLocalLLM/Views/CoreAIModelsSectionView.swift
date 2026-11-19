import SwiftUI

/// Core AI's own pack lifecycle embedded inside the existing Models → Assistant
/// page. It deliberately does not register `.aimodel` packs with
/// ModelDownloadCenter: that service validates MLX/GGUF layouts and would
/// misclassify Core AI's metadata/tokenizer/resource tree.
struct CoreAIModelsSectionView: View {
    let showsCatalog: Bool
    let query: String

    @ObservedObject private var store = CoreAIModelStore.shared
    @ObservedObject private var downloads = CoreAIDownloadCenter.shared
    @ObservedObject private var assistant = CodingAssistantService.shared
    @Environment(\.koduTheme) private var T

    @State private var expanded = true
    @State private var pendingRemovalID: String?

    init(showsCatalog: Bool = true, query: String = "") {
        self.showsCatalog = showsCatalog
        self.query = query
    }

    private var catalogPacks: [CoreAIZooModel] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return CoreAIModelLibrary.catalog.filter {
            trimmed.isEmpty || "\($0.displayName) \($0.hfRepo) \($0.category.rawValue)".localizedCaseInsensitiveContains(trimmed)
        }.sorted {
            if ($0.category == .classifier) != ($1.category == .classifier) { return $0.category == .classifier }
            return $0.category.rawValue < $1.category.rawValue
        }
    }

    private var filteredInstallations: [CoreAIInstalledModel] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return store.installations }
        return store.installations.filter {
            $0.manifest.displayName.localizedCaseInsensitiveContains(trimmed)
                || $0.manifest.id.localizedCaseInsensitiveContains(trimmed)
                || $0.manifest.modelFamily.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: StudioSpacing.s) {
            HStack(spacing: StudioSpacing.s) {
                Image(systemName: "cpu")
                    .foregroundStyle(T.accent)
                KCaption(text: "APPLE CORE AI · iOS 27")
                Spacer()
                Text("\(store.installations.count) installed")
                    .font(T.mono(9, .semibold))
                    .foregroundStyle(T.ink3)
            }

            Text("Keep multiple Core AI packs on device and choose which one to run. Only one heavy runtime is specialized in memory at a time.")
                .font(T.sans(12))
                .foregroundStyle(T.ink2)
                .fixedSize(horizontal: false, vertical: true)

            installedCard

            if showsCatalog {
                DisclosureGroup(isExpanded: $expanded) {
                    LazyVStack(spacing: StudioSpacing.s) {
                        ForEach(catalogPacks) { model in
                            packCard(model)
                        }
                    }
                    .padding(.top, StudioSpacing.s)
                } label: {
                    Label(
                        expanded ? "Hide ready-to-run packs" : "Browse ready-to-run packs",
                        systemImage: "shippingbox"
                    )
                    .font(T.sans(14, .semibold))
                    .foregroundStyle(T.ink)
                }
            }
        }
        .padding(StudioSpacing.l)
        .kGlass(cornerRadius: StudioRadius.sheet, fallbackFill: T.surface)
        .confirmationDialog(
            "Remove this Core AI pack?",
            isPresented: Binding(
                get: { pendingRemovalID != nil },
                set: { if !$0 { pendingRemovalID = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove pack", role: .destructive) {
                if let id = pendingRemovalID { removeInstalledPack(id: id) }
                pendingRemovalID = nil
            }
        } message: {
            Text("MLX and GGUF downloads are not affected.")
        }
        .onAppear {
            store.refresh()
            downloads.removeFinished()
        }
        .onChange(of: store.installations.map(\.id)) { _, _ in
            // A completed manager describes the transfer, not current install
            // state. Drop it after the store publishes the selected pack so a
            // previously-replaced card becomes downloadable again.
            downloads.removeFinished()
        }
    }

    @ViewBuilder
    private var installedCard: some View {
        if !filteredInstallations.isEmpty {
            VStack(alignment: .leading, spacing: StudioSpacing.s) {
                ForEach(filteredInstallations) { installed in
                    installedRow(installed)
                }
            }
        } else {
            switch store.state {
            case .validating:
                statusRow("Validating Core AI pack…", symbol: "checkmark.shield")
            case .downloading:
                statusRow("Downloading Core AI pack…", symbol: "arrow.down.circle")
            case .failed(let message):
                VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                    Label("Core AI pack error", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(T.bad)
                    Text(message)
                        .font(T.sans(11))
                        .foregroundStyle(T.ink2)
                }
            case .unavailable(let message):
                statusRow(message, symbol: "nosign")
            case .missing, .ready:
                statusRow(
                    query.isEmpty
                        ? "No Core AI pack installed. Your MLX/GGUF library is unchanged."
                        : "No installed Core AI packs match this search.",
                    symbol: query.isEmpty ? "internaldrive" : "magnifyingglass"
                )
            }
        }
    }

    private func installedRow(_ installed: CoreAIInstalledModel) -> some View {
        VStack(alignment: .leading, spacing: StudioSpacing.s) {
            HStack(alignment: .top, spacing: StudioSpacing.s) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(T.good)
                VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                    Text(installed.manifest.displayName)
                        .font(T.sans(14, .semibold))
                        .foregroundStyle(T.ink)
                    Text("Installed · \(installed.manifest.totalDownloadBytes.formattedBytes) · Core AI")
                        .font(T.mono(9))
                        .foregroundStyle(T.ink3)
                }
                Spacer()
            }
            HStack(spacing: StudioSpacing.s) {
                if let model = installed.assistantModel {
                    let isActive = assistant.activeModel.id == model.id
                        && assistant.state == .ready
                    Button {
                        Task { await assistant.switchTo(model) }
                    } label: {
                        Label(
                            isActive ? "Active in Assistant" : "Use in Assistant",
                            systemImage: isActive ? "checkmark.circle.fill" : "brain"
                        )
                        .font(T.sans(13, .medium))
                        .foregroundStyle(isActive ? T.ink2 : T.bg)
                        .padding(.horizontal, StudioSpacing.m)
                        .frame(minHeight: 36)
                        .background(
                            RoundedRectangle(cornerRadius: StudioRadius.action, style: .continuous)
                                .fill(isActive ? T.surface2 : T.ink)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: StudioRadius.action, style: .continuous))
                    }
                    .buttonStyle(StudioPressStyle())
                    .disabled(isActive)
                }
                if installed.manifest.capabilities.classification == true || CoreAIZooCatalog.model(forSelectionID: installed.assistantSelectionID)?.category == .classifier {
                    Button("Use classifier") {
                        ODBridge.shared.store.send(.loadModelInWorkspace(installed.assistantSelectionID, .classifier))
                    }.accessibilityIdentifier("coreai.useClassifier.\(installed.id)")
                }
                Button {
                    pendingRemovalID = installed.id
                } label: {
                    Text("Remove")
                        .font(T.sans(13, .medium))
                        .foregroundStyle(T.bad)
                        .padding(.horizontal, StudioSpacing.m)
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(StudioPressStyle())
                .accessibilityLabel("Remove Core AI pack")
            }
        }
        .padding(StudioSpacing.m)
        // Installed is a condition, so the surface is a hairline-ruled band
        // rather than a tinted card — colour on this screen is reserved for
        // `warn`/`bad`, and a green-tinted box would be decoration.
        .overlay(alignment: .top) { Rectangle().fill(T.rule).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(T.rule).frame(height: 1) }
    }

    /// Informational status area. Was a 4%-ink gray slab that read as
    /// unfinished placeholder UI; now a quiet left-ruled line, which states
    /// a fact without claiming to be a surface the user should inspect.
    private func statusRow(_ text: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: StudioSpacing.s) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(T.ink3)
                .frame(width: 14)
            Text(text)
                .font(T.sans(12))
                .foregroundStyle(T.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, StudioSpacing.s)
        .padding(.leading, StudioSpacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) {
            Rectangle().fill(T.rule2).frame(width: 2)
        }
        .accessibilityElement(children: .combine)
    }

    private func packCard(_ model: CoreAIZooModel) -> some View {
        let manager = downloads.existing(id: model.id)
        let isInstalled = store.installedModel(id: model.id) != nil
        return VStack(alignment: .leading, spacing: StudioSpacing.s) {
            HStack(alignment: .top, spacing: StudioSpacing.s) {
                VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                    Text(model.displayName)
                        .font(T.sans(13, .semibold))
                        .foregroundStyle(T.ink)
                    Text(model.subtitle)
                        .font(T.sans(10))
                        .foregroundStyle(T.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Link(destination: model.treeURL) {
                    Image(systemName: "arrow.up.right.square")
                }
                .accessibilityLabel("Open exact Hugging Face files")
            }

            HStack(spacing: StudioSpacing.xs) {
                badge(model.category == .classifier ? "Classifier" : model.category.title)
                badge(model.approxDownloadBytes.formattedBytes)
                badge(model.pathPrefix ?? "repo")
                if model.supportsThinking { badge("thinking") }
                if model.supportsTools { badge("tools") }
            }

            Text(model.licenseNotice)
                .font(T.sans(9))
                .foregroundStyle(T.ink3)
                .fixedSize(horizontal: false, vertical: true)

            if isInstalled {
                Label("Installed", systemImage: "checkmark.circle.fill")
                    .font(T.sans(11, .semibold))
                    .foregroundStyle(T.good)
            } else if CoreAIZooCatalog.macOnlyClassifierModels.contains(where: { $0.id == model.id }) {
                Label("Mac Core AI pack · unavailable for iPhone download", systemImage: "desktopcomputer")
                    .font(T.sans(11)).foregroundStyle(T.ink2)
            } else if let manager {
                CoreAIDownloadControlsView(manager: manager)
            } else {
                StudioCompactPrimaryButton(title: "Download", symbol: "arrow.down.circle") {
                    downloads.start(model: model)
                    ToastCenter.shared.info(
                        "Starting \(model.displayName)",
                        detail: "Listing the verified Hugging Face files…"
                    )
                }
            }
        }
        .padding(StudioSpacing.m)
        .background(T.ink.opacity(0.035), in: RoundedRectangle(cornerRadius: StudioRadius.panel))
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(T.mono(8, .semibold))
            .foregroundStyle(T.ink2)
            .padding(.horizontal, StudioSpacing.xs)
            .padding(.vertical, StudioSpacing.xs)
            .background(T.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous))
    }

    private func removeInstalledPack(id: String) {
        CoreAIDownloadCenter.shared.handleDeletion(id: id)
    }
}
