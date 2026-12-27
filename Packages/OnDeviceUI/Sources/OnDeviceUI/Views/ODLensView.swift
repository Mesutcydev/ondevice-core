import SwiftUI

/// The host supplies the preview and owns authorization, capture, photo import,
/// camera switching, and inference. Native iOS controls provide the chrome.
@MainActor
struct ODLensView: View {
    @EnvironmentObject private var store: ODStore
    @Environment(\.odSidebarPinned) private var sidebarPinned
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.locale) private var locale
    @FocusState private var questionFocused: Bool
    @State private var panelContentHeight: CGFloat = 74 * ODLayout.unit
    @State private var accessoryHeight: CGFloat = 0
    @ScaledMetric(relativeTo: .title2) private var captureIconSize: CGFloat = 7 * ODLayout.unit
    @ScaledMetric(relativeTo: .title3) private var auxiliaryIconSide: CGFloat = 6 * ODLayout.unit
    private let preview: AnyView
    private let resultContent: ((Binding<Bool>) -> AnyView)?

    init(preview: AnyView, resultContent: ((Binding<Bool>) -> AnyView)? = nil) {
        self.preview = preview
        self.resultContent = resultContent
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                preview
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
                    .clipped()
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        fittedCapturePanel(availableHeight: geometry.size.height, availableWidth: geometry.size.width)
                    }
            }
            .background { ODPageBackground().ignoresSafeArea() }
            .sheet(isPresented: $store.lensResultPresented) {
                if let resultContent { resultContent($store.lensResultPresented) }
                else { NavigationStack {
                    ScrollView {
                        Text(verbatim: store.lensResultText ?? "")
                            .font(.body).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(ODLayout.pageInset)
                    }
                    .background { ODPageBackground().ignoresSafeArea() }
                    .odNavigationTitle(store.cameraMode.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button(ODLocalizedString("Done")) { store.lensResultPresented = false } }
                        ToolbarItem(placement: .topBarTrailing) {
                            ShareLink(item: store.lensResultText ?? "") { Label(ODLocalizedString("Share result"), systemImage: "square.and.arrow.up") }
                        }
                    }
                }
            }
            }
            .onChange(of: store.conversationsPresented) { _, open in
                if open { questionFocused = false }
            }
            .onChange(of: store.selectedTab) { _, destination in
                if destination != .lens { questionFocused = false }
            }
            // Record/Live disappear when the Omni model goes; don't keep a hidden mode.
            .onChange(of: store.capabilities.canRecordLensClips, initial: true) { _, _ in
                if !visibleModes.contains(store.cameraMode) { store.cameraMode = .ask }
            }
            .odNavigationTitle("Lens")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !sidebarPinned {
                    ToolbarItem(placement: .topBarLeading) {
                        ODAppMenuButton {
                            questionFocused = false
                            store.conversationsPresented = true
                        }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("navigation.menu")
                    }
                }
                if store.capabilities.canConfigureLens {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu(ODLocalizedString("Lens options"), systemImage: "ellipsis") {
                            Button(ODLocalizedString("Prompt and capture options"), systemImage: "slider.horizontal.3") { store.send(.showLensOptions) }
                            if store.capabilities.canViewLensHistory {
                                Button(ODLocalizedString("Capture history"), systemImage: "clock") { store.send(.showLensHistory) }
                            }
                            if store.capabilities.canOpenUserGuide {
                                Section {
                                    Button(ODLocalizedString("Lens guide"), systemImage: "book.closed") {
                                        store.send(.openUserGuide(topic: "lens"))
                                    }
                                    .accessibilityIdentifier("guidance.help.lens")
                                }
                            }
                        }
                        .labelStyle(.iconOnly)
                        .disabled(!store.canPerformActions)
                    }
                } else if store.capabilities.canOpenUserGuide {
                    ToolbarItem(placement: .topBarTrailing) {
                        ODWorkspaceHelpButton(topic: "lens", workspaceTitle: "Lens")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    ODKeyboardDismissKey(focus: $questionFocused)
                    Spacer(minLength: 0)
                }
            }
        }
        .tint(ODPalette.text)
    }

    private var modelSelector: some View {
        Button {
            store.send(.selectLensModel)
        } label: {
            HStack(spacing: ODLayout.labelGap) {
                if store.lensModelInstalled {
                    ODModelBrandLogo(
                        name: store.lensModelName,
                        size: 20,
                        fallbackSymbol: "cube",
                        fallbackStyle: ODPalette.secondary
                    )
                } else {
                    Image(systemName: "cube")
                        .font(.body)
                        .foregroundStyle(Color.orange)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: ODLayout.unit) {
                    // Eligibility decides the headline: a requirement never
                    // appears under a named, selectable model.
                    (store.lensModelInstalled
                         ? Text(verbatim: ODPresentation.modelName(store.lensModelName, compact: true))
                         : Text("Vision model required", bundle: .module))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ODPalette.text)
                        .fixedSize(horizontal: false, vertical: true)
                    (store.lensModelInstalled ? Text(odKey: store.lensModelStatus) : Text("Choose a model to analyze images", bundle: .module))
                        .font(.caption)
                        .foregroundStyle(ODPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if store.capabilities.canSelectLensModel {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ODPalette.secondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: ODLayout.minimumHit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!store.canPerformActions || !store.capabilities.canSelectLensModel || store.lensIsAnalyzing)
        .accessibilityLabel(Text(store.lensModelInstalled ? ODLocalizedString("Vision model, \(store.lensModelName)") : ODLocalizedString("Vision model required")))
        .accessibilityHint(Text(odKey: store.capabilities.canSelectLensModel ? "Choose a vision model" : "Current vision model"))
    }

    /// The panel keeps its intrinsic height, then scrolls if the keyboard,
    /// a short viewport, or accessibility text needs more room.
    private func fittedCapturePanel(availableHeight: CGFloat, availableWidth: CGFloat) -> some View {
        let reserve: CGFloat = questionFocused || dynamicTypeSize.isAccessibilitySize ? 0 : 120
        let maximumHeight = max(0, availableHeight - reserve)
        return VStack(spacing: 0) {
            ODVoiceSessionAccessory()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { accessoryHeight = $0 }
            ScrollView {
                capturePanel(availableWidth: ODLayout.contentWidth(availableWidth: availableWidth))
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: ODLensPanelHeightKey.self, value: geometry.size.height)
                        }
                    }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(panelContentHeight, max(0, maximumHeight - accessoryHeight)))
            .onPreferenceChange(ODLensPanelHeightKey.self) { height in
                // Sub-pixel oscillation between the measured content and the
                // clamped frame height loops the layout forever (the app never
                // idles). Ignore changes below half a point.
                if height > 0, abs(height - panelContentHeight) > 0.5 { panelContentHeight = height }
            }
        }
        .background(ODPalette.surface)
    }

    private func capturePanel(availableWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: ODLayout.elementGap) {
            if !store.lensIsAnalyzing && (store.lensResultText?.isEmpty ?? true) {
                ODGuidanceTipCard(
                    tip: .lens,
                    symbol: "camera",
                    title: "How Lens works",
                    message: "Select a vision model below, choose a mode, then capture a photo or import one from Photos.",
                    guideTopic: "lens",
                    compact: true
                )
            }
            modelSelector
            VStack(alignment: .leading, spacing: ODLayout.smallGap) {
                modeSelector(availableWidth: availableWidth).disabled(store.lensIsAnalyzing)
                Text(odKey: store.cameraMode.instruction)
                    .font(.caption)
                    .foregroundStyle(ODPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lens.mode.instruction")
            }

            TextField(
                store.cameraMode == .ask ? "Ask about this image…" : "Add instructions (optional)…",
                text: $store.lensQuestion,
                prompt: Text(odKey: store.cameraMode == .ask ? "Ask about this image…" : "Add instructions (optional)…")
                    .foregroundStyle(ODPalette.secondary),
                axis: .vertical
            )
            .font(.body)
            .foregroundStyle(ODPalette.text)
            .textFieldStyle(.plain)
            .lineLimit(1...3)
            .focused($questionFocused)
            .submitLabel(.done)
            .onSubmit { questionFocused = false }
            .accessibilityIdentifier("lens.instructions")
            .padding(ODLayout.labelGap)
            .frame(minHeight: ODLayout.minimumHit)
            .background(ODPalette.input, in: RoundedRectangle(cornerRadius: ODLayout.corner))
            .overlay {
                RoundedRectangle(cornerRadius: ODLayout.corner)
                    .strokeBorder(ODPalette.line, lineWidth: 1 / displayScale)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: ODLayout.corner))
            .onTapGesture { questionFocused = true }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lens.instructions.container")
            .accessibilityLabel(Text(odKey: store.cameraMode == .ask ? "Question about this image" : "Optional image instructions"))
            .accessibilityHint(Text(odKey: store.cameraMode.instruction))

            if let message = store.lensStatusMessage, !message.isEmpty {
                Text(odKey: message)
                    .font(.subheadline)
                    .foregroundStyle(ODPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !store.capabilities.canCapture {
                Text("Camera capture is unavailable.", bundle: .module)
                    .font(.subheadline)
                    .foregroundStyle(ODPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if store.cameraNeedsSettings {
                Button(ODLocalizedString("Open camera settings"), systemImage: "gearshape") { store.send(.openCameraSettings) }
                    .buttonStyle(.glass)
            }
            if store.lensIsAnalyzing {
                ODLensAnalysisProgress(stage: store.lensAnalysisStage,
                    startedAt: store.lensAnalysisStartedAt, usesLargeModel: store.lensUsesLargeModel,
                    canStop: store.capabilities.canCancelLensAnalysis) {
                    store.send(.cancelLensAnalysis)
                }
            }
            if let result = store.lensResultText, !result.isEmpty {
                Button { store.lensResultPresented = true } label: {
                    HStack(alignment: .top) {
                        // Live shows one whole comment; others preview the start of the answer.
                        Text(result).font(.body).lineLimit(store.cameraMode == .live ? 4...8 : 1...3).multilineTextAlignment(.leading)
                        Spacer(minLength: ODLayout.elementGap)
                        Image(systemName: "arrow.up.right")
                    }
                    .foregroundStyle(ODPalette.text)
                    .frame(minHeight: ODLayout.minimumHit)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Read analysis result", bundle: .module))
            }
            HStack(alignment: .top, spacing: 5 * ODLayout.unit) {
                auxiliaryControl(
                    symbol: "photo.on.rectangle", title: store.lensHasSelectedImage ? "Change" : "Photos", label: "Choose a photo",
                    enabled: store.capabilities.canChoosePhoto
                ) {
                    questionFocused = false
                    store.send(.openPhotoLibrary)
                }

                VStack(spacing: ODLayout.elementGap) {
                    Button {
                        questionFocused = false
                        if store.lensHasSelectedImage { store.send(store.lensModelInstalled ? .analyzeLens : .selectLensModel) }
                        else { store.send(.capture(mode: store.cameraMode, question: store.lensQuestion)) }
                    } label: {
                        Image(systemName: store.lensHasSelectedImage ? "arrow.up" : primaryCapture.symbol)
                            .font(.system(size: captureIconSize, weight: .medium))
                            .frame(width: captureIconSize + ODLayout.elementGap,
                                   height: captureIconSize + ODLayout.elementGap)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .odInkProminent()
                    .frame(minWidth: 15 * ODLayout.unit, minHeight: 15 * ODLayout.unit)
                    .disabled(!store.canPerformActions || store.lensIsAnalyzing || (!store.lensHasSelectedImage && !store.capabilities.canCapture))
                    .accessibilityLabel(Text(odKey: store.lensHasSelectedImage ? (store.lensModelInstalled ? "Analyze selected image" : "Choose vision model") : primaryCapture.label))
                    .accessibilityIdentifier("lens.primary")
                    .accessibilityHint(Text(odKey: store.lensHasSelectedImage ? "Uses this reviewed image and your editable instructions" : primaryCapture.hint))
                    Text(odKey: store.lensHasSelectedImage ? (store.lensModelInstalled ? "Analyze" : "Choose model") : primaryCapture.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ODPalette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity)

                if store.lensHasSelectedImage {
                    auxiliaryControl(symbol: "arrow.counterclockwise", title: "Retake", label: "Retake image", enabled: !store.lensIsAnalyzing) {
                        store.send(.retakeLens)
                    }
                } else if store.capabilities.canSwitchCamera {
                auxiliaryControl(
                    symbol: "arrow.triangle.2.circlepath.camera", title: "Switch", label: "Switch camera",
                    enabled: store.capabilities.canSwitchCamera
                ) {
                    questionFocused = false
                    store.send(.switchCamera)
                }
                } else if !dynamicTypeSize.isAccessibilitySize {
                    Color.clear.frame(maxWidth: .infinity).accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, ODLayout.gutter)
        .padding(.top, ODLayout.labelGap)
        .padding(.bottom, 4 * ODLayout.unit)
    }

    @ViewBuilder
    private func modeSelector(availableWidth: CGFloat) -> some View {
        if dynamicTypeSize >= .xxLarge || availableWidth < 76 * ODLayout.unit
            || !segmentsFit(width: availableWidth) {
            modePicker
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, minHeight: ODLayout.minimumHit, alignment: .leading)
        } else {
            modePicker
                .pickerStyle(.segmented)
                .frame(minHeight: ODLayout.minimumHit)
        }
    }

    /// The shutter's look for the current mode when no photo is selected.
    private var primaryCapture: (symbol: String, title: String, label: String, hint: String) {
        switch store.cameraMode {
        case .clip: return ("record.circle", "Record", "Record clip", ODLensMode.clip.instruction)
        case .live: return ("eye", "Start live", "Start live commentary", ODLensMode.live.instruction)
        default: return ("camera.fill", "Capture", "Capture image", "Takes a still image for review before analysis")
        }
    }

    private var visibleModes: [ODLensMode] {
        ODLensMode.allCases.filter { !$0.needsOmni || store.capabilities.canRecordLensClips }
    }

    /// Segments split the width equally and UIKit truncates a title that does
    /// not fit its share ("Übersetzen" among the six Omni modes); the menu fits.
    private func segmentsFit(width: CGFloat) -> Bool {
        let font = UIFontMetrics.default.scaledFont(for: .systemFont(ofSize: 13, weight: .semibold))
        let widest = visibleModes.map { mode -> CGFloat in
            var title = ODLocalizedString(key: mode.title)
            title.locale = locale
            return (String(localized: title) as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        return widest + 4 <= width / CGFloat(max(1, visibleModes.count))
    }

    private var modePicker: some View {
        Picker(ODLocalizedString("Lens mode"), selection: $store.cameraMode) {
            ForEach(visibleModes) { mode in
                Text(odKey: mode.title).tag(mode)
            }
        }
    }

    private func auxiliaryControl(
        symbol: String, title: String, label: String, enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: ODLayout.elementGap) {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.title3)
                    .frame(width: auxiliaryIconSide, height: auxiliaryIconSide)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .frame(minWidth: 15 * ODLayout.unit, minHeight: 15 * ODLayout.unit)
            .disabled(!store.canPerformActions || !enabled)
            .accessibilityLabel(Text(odKey: label))
            Text(odKey: title)
                .font(.caption)
                .foregroundStyle(ODPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Runtime stages and elapsed time make a long local prefill visibly alive.
private struct ODLensAnalysisProgress: View {
    let stage: ODLensAnalysisStage
    let startedAt: Date?
    let usesLargeModel: Bool
    let canStop: Bool
    let onStop: () -> Void

    var body: some View {
        TimelineView(.periodic(from: startedAt ?? .now, by: 1)) { timeline in
            VStack(alignment: .leading, spacing: ODLayout.elementGap) {
                HStack(spacing: ODLayout.elementGap) {
                    ODBrandMark(height: ODLayout.liveMarkHeight, motion: .live)
                    VStack(alignment: .leading, spacing: ODLayout.unit) {
                        Text(stage.title).font(.subheadline.weight(.medium))
                            .accessibilityIdentifier("lens.analysis.stage")
                        if let startedAt {
                            Text("\(Int(max(0, timeline.date.timeIntervalSince(startedAt)))) sec elapsed", bundle: .module)
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .accessibilityIdentifier("lens.analysis.elapsed")
                        }
                    }
                    Spacer(minLength: 0)
                    if canStop {
                        Button(ODLocalizedString("Stop"), systemImage: "stop.fill", action: onStop)
                            .buttonStyle(.glass).frame(minHeight: ODLayout.minimumHit)
                            .accessibilityLabel(Text("Stop image analysis", bundle: .module))
                    }
                }
                if usesLargeModel {
                    Text("Large models take longer to read an image and prepare a reply. Everything is running on your device.", bundle: .module)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if canStop, let startedAt, timeline.date.timeIntervalSince(startedAt) >= 15 {
                    Text("Still working on your device. You can stop at any time.", bundle: .module)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(ODLayout.cardInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: ODLayout.cornerLarge))
        }
    }
}

private struct ODLensPanelHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
