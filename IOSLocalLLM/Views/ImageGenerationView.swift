import SwiftUI
import OnDeviceUI

/// Current native Image studio composition over the existing generation service.
struct ImageGenerationView: View {
    var onOpenMenu: (() -> Void)? = nil
    @ObservedObject private var service = ImageGenerationService.shared
    @ObservedObject private var parentalControls: ParentalControlManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.odSidebarPinned) private var sidebarPinned
    @Environment(\.dynamicTypeSize) private var dynamicType
    @FocusState private var promptFocused: Bool
    @State private var prompt = ""
    @State private var negativePrompt = ""
    @State private var steps: Double = 0
    @State private var showsModels = false
    @State private var modelScope: ImageModelScope = .discover
    @State private var showsOptions = false
    @State private var showsContentConcern = false
    @State private var confirmsImageDeletion = false
    @State private var deletingModel: ImageGenerationService.Model?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @MainActor
    init(onOpenMenu: (() -> Void)? = nil, parentalControls: ParentalControlManager? = nil) {
        self.onOpenMenu = onOpenMenu
        self.parentalControls = parentalControls ?? .shared
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: ODLayout.groupGap) {
                    if service.selectedModel.id == "stabilityai/sd-turbo" || service.selectedModel.id == "stabilityai/sdxl-turbo" {
                        Text("Powered by Stability AI")
                            .font(.subheadline)
                            .accessibilityIdentifier("image.model.attribution")
                    }
                    if let restriction = parentalControls.imageGenerationRestriction {
                        Label(restriction, systemImage: "lock.shield")
                            .font(.body)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("image.parental-restriction")
                        NavigationLink("Parental controls") { ParentalControlsView(controls: parentalControls) }
                    }
                    if let image = service.image {
                        Image(uiImage: image)
                            .resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: ODLayout.corner))
                            .accessibilityLabel("Generated image")
                            // Each finished image is its own view, so it fades in
                            // rather than snapping over the previous result.
                            .id(service.resultURL)
                            .transition(.opacity.combined(with: .scale(0.98)))
                        if let resultPrompt = service.resultPrompt {
                            Text(resultPrompt).font(.body).textSelection(.enabled)
                                .accessibilityIdentifier("image.result.prompt")
                        }
                    } else {
                        if !service.isWorking {
                            ODGuidanceTipCard(
                                tip: .imageStudio,
                                symbol: "photo",
                                title: "Create images locally",
                                message: "Choose or download an image model in the bottom bar, describe what you want to see, then tap Create.",
                                highlights: [
                                    "Start with Model default steps for faster results; increase steps for extra detail."
                                ],
                                guideTopic: "image"
                            )
                        }
                        emptyCanvas
                        ODImagePromptSuggestions(prompt: $prompt) { promptFocused = true }
                            .disabled(service.isWorking)
                    }
                    if service.isWorking {
                        Text(service.statusMessage.isEmpty ? "Preparing image" : service.statusMessage)
                            .font(.footnote).foregroundStyle(.secondary)
                            .odShimmer()
                            .transition(.opacity)
                    }
                    if case .failed(let message) = service.state {
                        Label(message, systemImage: "exclamationmark.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .animation(ODMotion.resolve(ODMotion.fade, reduceMotion: reduceMotion), value: service.isWorking)
                .animation(ODMotion.resolve(ODMotion.standard, reduceMotion: reduceMotion), value: service.resultURL)
                .padding(ODLayout.pageInset)
            }
            .background { ODPageBackground().ignoresSafeArea() }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) { ODWorkspaceBottomBar { nextImageDock } }
            .odNavigationTitle("Image studio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onOpenMenu {
                    if !sidebarPinned {
                        ToolbarItem(placement: .topBarLeading) {
                            ODAppMenuButton(action: onOpenMenu).accessibilityIdentifier("navigation.menu")
                        }
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ODWorkspaceHelpButton(topic: "image", workspaceTitle: "Image studio")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if let image = service.image, let url = service.resultURL {
                        ShareLink(item: url, preview: SharePreview("Generated image", image: Image(uiImage: image))) {
                            Label("Share image", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if service.image != nil {
                        Menu {
                            Button("Report content concern", systemImage: "flag") {
                                showsContentConcern = true
                            }
                            .accessibilityIdentifier("image.report-content")
                            Button("Delete image", systemImage: "trash", role: .destructive) {
                                confirmsImageDeletion = true
                            }
                            .disabled(service.isWorking)
                            .accessibilityIdentifier("image.delete-result")
                        } label: {
                            Label("Image actions", systemImage: "ellipsis")
                        }
                        .accessibilityIdentifier("image.result-actions")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    ODKeyboardDismissKey(focus: $promptFocused)
                    Spacer(minLength: 0)
                }
            }
            .sheet(isPresented: $showsModels) { modelPicker }
            .sheet(isPresented: $showsOptions) { options }
            .sheet(isPresented: $showsContentConcern) { ContentConcernView() }
            .alert("Delete this generated image?", isPresented: $confirmsImageDeletion) {
                Button("Delete image", role: .destructive) { service.discardResult() }
                    .accessibilityIdentifier("image.delete-result.confirm")
                Button("Cancel", role: .cancel) {}
                    .accessibilityIdentifier("image.delete-result.cancel")
            } message: {
                Text("This removes the image from Token AI. Copies you exported to Photos or another app remain there.")
            }
        }
    }

    /// A compact marker for the result slot before the first generation. It
    /// pre-teaches where output lands without dominating the writing area.
    private var emptyCanvas: some View {
        HStack(spacing: ODLayout.labelGap) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.title3.weight(.light))
            Text("Your image will appear here")
                .font(.subheadline)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .frame(height: 96)
        .background(
            RoundedRectangle(cornerRadius: ODLayout.corner, style: .continuous)
                .fill(ODPalette.text.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ODLayout.corner, style: .continuous)
                .strokeBorder(ODPalette.text.opacity(0.10), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("No image yet. Your image will appear here.")
    }

    private var nextImageDock: some View {
        VStack(alignment: .leading, spacing: ODLayout.elementGap) {
            TextField("Describe an image", text: $prompt, axis: .vertical)
                .font(.body).lineLimit(1...6).submitLabel(.return)
                .focused($promptFocused)
                .padding(.vertical, StudioSpacing.xs)
                .accessibilityIdentifier("image.draft.prompt")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: ODLayout.elementGap) { modelMenu; Spacer(minLength: 8); createButton }
                VStack(alignment: .leading, spacing: ODLayout.elementGap) { modelMenu; createButton }
            }
            if !service.isWorking && !service.isInstalled(service.selectedModel) { modelDownloadStatus }
        }
        .padding(ODLayout.panelHorizontalInset)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: ODLayout.panelCorner))
        .padding(.horizontal, ODLayout.pageInset)
        .padding(.vertical, ODLayout.elementGap)
        .background { ODPageBackground().ignoresSafeArea() }
    }

    /// The download is its own step: it never waits for a prompt, and the
    /// prompt can be written while it runs.
    @ViewBuilder private var modelDownloadStatus: some View {
        let model = service.selectedModel
        if service.isDownloading(model) {
            ProgressView(value: service.downloadProgress(for: model)) {
                Text("Downloading \(model.displayName)")
            } currentValueLabel: {
                Text(service.downloadProgress(for: model), format: .percent.precision(.fractionLength(0)))
            }
            .font(.footnote).tint(ODPalette.text)
            .accessibilityIdentifier("image.model.download-progress")
        } else if let error = service.directDownloadErrors[model.id] {
            Label(error, systemImage: "exclamationmark.circle")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            Text("\(model.displayName) needs a one-time \(model.sizeLabel) download. You can write your prompt meanwhile.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var modelMenu: some View {
        Menu {
            Button { showsModels = true } label: {
                Label("Image model", systemImage: "cube")
                Text(service.selectedModel.displayName)
            }
            Button { showsOptions = true } label: {
                Label("Generation options", systemImage: "slider.horizontal.3")
                Text(steps < 1 ? "Model default steps" : "\(Int(steps)) steps")
            }
        } label: {
            ODModelMenuLabel(displayName: service.selectedModel.displayName,
                             modelIdentifier: service.selectedModel.id)
                .frame(minHeight: ODLayout.minimumHit)
        }
        .menuOrder(.fixed)
        .disabled(service.isWorking)
        .accessibilityIdentifier("image.model")
    }

    private var generationFailed: Bool { if case .failed = service.state { return true }; return false }

    private var createButton: some View {
        let model = service.selectedModel
        let installed = service.isInstalled(model)
        let needsDownload = !installed && !service.isDownloading(model)
        return Button(service.isCancelling ? "Stopping" : service.isWorking ? "Cancel" : needsDownload ? "Download" : generationFailed ? "Retry" : "Create", systemImage: service.isWorking ? "stop.fill" : needsDownload ? "arrow.down.circle" : generationFailed ? "arrow.clockwise" : "arrow.up") {
            if service.isWorking { service.cancel() }
            else if needsDownload { service.startDownload(model) }
            else {
                // The service snapshots model, prompt and options before any asynchronous work.
                ODBridge.shared.store.requestExclusiveOperation("Creating an image") {
                    service.generate(prompt: prompt, negativePrompt: negativePrompt, steps: steps < 1 ? nil : Int(steps))
                }
                promptFocused = false
            }
        }
        .disabled(parentalControls.blocksImageGeneration && !service.isWorking)
        .buttonStyle(.glassProminent).odInkProminent()
        .accessibilityIdentifier("image.create")
        .controlSize(.large)
        .disabled(service.isCancelling || (!service.isWorking && !needsDownload && (!installed || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)))
    }

    private var modelPicker: some View {
        NavigationStack {
            List {
                Picker("Image models", selection: $modelScope) {
                    Text("On device").tag(ImageModelScope.installed)
                        .accessibilityIdentifier("image.models.scope.installed")
                    Text("Discover").tag(ImageModelScope.discover)
                        .accessibilityIdentifier("image.models.scope.discover")
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("image.models.scope")

                let models = ImageGenerationService.catalog.filter {
                    service.isInstalled($0) == (modelScope == .installed)
                }
                if models.isEmpty {
                    ContentUnavailableView {
                        Label {
                            if modelScope == .installed { Text("No downloaded models") }
                            else { Text("Nothing new to download") }
                        } icon: { Image(systemName: "cube") }
                    } actions: {
                        if modelScope == .installed {
                            Button("Find a model") { modelScope = .discover }
                        } else {
                            Button("On device") { modelScope = .installed }
                        }
                    }
                }
                ForEach(models) { model in
                    Section {
                        Button {
                            service.select(model.id)
                            showsModels = false
                        } label: {
                            HStack(alignment: .top, spacing: ODLayout.labelGap) {
                                ODModelBrandTile(
                                    name: model.displayName,
                                    identifier: model.id,
                                    fallbackSymbol: "photo",
                                    size: 36
                                )
                                VStack(alignment: .leading, spacing: ODLayout.unit) {
                                    Text(model.displayName).font(.body).foregroundStyle(ODPalette.text)
                                    Text(model.subtitle).font(.footnote).foregroundStyle(.secondary)
                                    Text(model.sizeLabel).font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                if model.id == service.selectedModelID { Image(systemName: "checkmark").foregroundStyle(ODPalette.text) }
                            }
                        }
                        .accessibilityIdentifier("image.models.select.\(model.id)")
                        if service.isInstalled(model) {
                            Button("Delete model", role: .destructive) { deletingModel = model }
                        } else if service.isDownloading(model) {
                            ProgressView(value: service.downloadProgress(for: model))
                                .accessibilityLabel("Model download progress")
                                .accessibilityIdentifier("image.models.progress.\(model.id)")
                            Button("Cancel download", role: .destructive) { service.cancelDownload(model) }
                                .accessibilityIdentifier("image.models.cancel.\(model.id)")
                        } else {
                            Button("Download model", systemImage: "arrow.down.circle") { service.startDownload(model) }
                                .accessibilityIdentifier("image.models.download.\(model.id)")
                        }
                        if let error = service.directDownloadErrors[model.id] {
                            Text(error).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .odNavigationTitle("Image models")
            .onAppear {
                modelScope = ImageGenerationService.catalog.contains(where: service.isInstalled) ? .installed : .discover
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showsModels = false } } }
            .confirmationDialog("Delete image model?", item: $deletingModel) { model in
                Button("Delete", role: .destructive) {
                    service.deleteModel(model)
                }
            }
        }
    }

    private enum ImageModelScope {
        case installed, discover
    }

    private var options: some View {
        NavigationStack {
            Form {
                if service.selectedModel.supportsNegativePrompt {
                    Section("Avoid in the image") {
                        TextField("Negative prompt", text: $negativePrompt, axis: .vertical).lineLimit(1...6)
                    }
                }
                Section("Generation steps") {
                    LabeledContent("Steps", value: steps < 1 ? "Model default" : String(Int(steps)))
                    Slider(value: $steps, in: 0...50, step: 1)
                    Text("More steps take longer. Turbo models usually need only a few.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .odNavigationTitle("Generation options")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showsOptions = false } } }
        }
    }
}
