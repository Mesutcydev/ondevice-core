import SwiftUI
import OnDeviceUI

// MARK: - VisualModelPickerView
// Camera-side picker: choose which vision model the camera tab uses.
//
// Default is FastVLM (Apple's built-in). The user can swap in any MLX-format
// VLM they've downloaded (Qwen2-VL, SmolVLM, Paligemma, Gemma 3 Vision, etc.).
// Selecting "match camera" reverts to FastVLM.

struct VisualModelPickerView: View {

    @ObservedObject private var center = ModelDownloadCenter.shared
    @ObservedObject private var loc = LocalizationService.shared
    // NB: deliberately NOT observing MLXVisionService.shared. While the
    // picker is open the live caption auto-loop in the lens behind it
    // keeps ticking vision.state between .ready and .generating, which
    // re-renders the picker every few seconds. Combined with the
    // `.id(downloadTick)` rebuild trick that subtree-tear-down made the
    // sheet feel locked-up — tapping a downloaded VLM row appeared to
    // freeze the whole sheet because SwiftUI was rebuilding it under
    // your finger. We read vision.state lazily from the statusCard
    // instead; if it shows a stale state for a beat, the next render
    // (triggered by selectedID changing or the user dismissing) picks
    // up the fresh value.
    private var vision: MLXVisionService { MLXVisionService.shared }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.koduTheme) private var T

    @State private var selectedID: String
    @State private var fastVLMStatus: FastVLMService.InstallStatus = .notInstalled
    @State private var showComparison = false
    @State private var isApplyingSelection = false
    /// VLM the user tapped to download from the "available" section. When its
    /// download finishes we auto-activate it — the one-tap "download & use"
    /// flow that matches the voice picker.
    @State private var pendingDownloadID: String?

    init() {
        _selectedID = State(initialValue: LocalModelRegistry.storedVisionSelectionID(
            AppSettings.shared.cameraVisualModelID
        ))
    }

    /// VLM-category downloaded models. Deduped by repoID. Uses the stricter
    /// per-backend runnability check (GGUF pair, MLX safetensors+config) on
    /// top of `isReady`, so a half-installed model can't be picked.
    private var downloadedVLMs: [DownloadableModel] {
        var seen = Set<String>()
        return center.models.filter { m in
            guard m.supportsCategory(.vlm) else { return false }
            // The FastVLM entry is required + handled by the default row.
            guard !m.isRequired else { return false }
            guard m.isReady,
                  m.platformCompatibility?.supportsCurrentPlatform ?? true,
                  m.downloader.flatMap({
                      LocalModelRegistry.unsupportedVisionRuntimeReason(in: $0.destination)
                  }) == nil else { return false }
            guard VisualModelInstallStatus.runStatus(for: m).isReady else { return false }
            return seen.insert(m.sourceRepoID).inserted
        }
    }

    /// True when a previous selection points to an MLX VLM no longer on disk
    /// (deleted in Models tab, reset, etc.). Used to surface a hint at the top
    /// so the user understands why the radio appears parked on FastVLM.
    private var hasStaleMLXSelection: Bool {
        !LocalModelRegistry.isDefaultVisionSelection(selectedID) &&
        !downloadedVLMs.contains(where: { $0.id == selectedID })
    }

    /// Catalog VLMs not yet on disk — listed so the user can download them
    /// right here instead of bouncing to the Model Center. Excludes the
    /// built-in FastVLM (its own row) and anything already runnable (those
    /// are in `downloadedVLMs`). Needs a downloader to be actionable.
    private var availableVLMs: [DownloadableModel] {
        var seen = Set<String>()
        return center.models.filter { m in
            guard m.supportsCategory(.vlm), !m.isRequired, m.downloader != nil,
                  m.platformCompatibility?.supportsCurrentPlatform ?? true else { return false }
            guard m.downloader.flatMap({
                LocalModelRegistry.unsupportedVisionRuntimeReason(in: $0.destination)
            }) == nil else { return false }
            guard !m.isReady || !VisualModelInstallStatus.runStatus(for: m).isReady else { return false }
            return seen.insert(m.sourceRepoID).inserted
        }
    }

    private var unavailableLensModels: [DownloadableModel] {
        center.models.filter { model in
            guard model.isReady else { return false }
            return model.runtime == .edge0MLX
                || model.platformCompatibility?.supportsCurrentPlatform == false
                || model.downloader.flatMap({
                    LocalModelRegistry.unsupportedVisionRuntimeReason(in: $0.destination)
                }) != nil
        }
    }

    var body: some View {
        NavigationStack {
            List {
                    if hasStaleMLXSelection { staleSelectionCard }
                    if !AppStoreModelPolicy.isPublicDistribution { defaultRow }
                    if !downloadedVLMs.isEmpty {
                        downloadedSection
                    }
                    if !availableVLMs.isEmpty {
                        availableSection
                    }
                    if !unavailableLensModels.isEmpty {
                        unavailableLensSection
                    }
                    exploreSection
                    statusCard

                // NB: previous shape was `.id(downloadTick)` on this VStack
                // to force a full subtree rebuild when a download finished.
                // That worked but tore the picker apart on every tick —
                // including mid-tap — which felt like the sheet was frozen
                // when a row was selected. center.models is already
                // @Published, so SwiftUI rebuilds the affected rows on its
                // own when a download completes; no manual id-bump needed.
            }
            .listStyle(.insetGrouped).scrollContentBackground(.hidden)
            .navigationTitle("Vision models")
            .background(StudioPageBackground())
            .navigationBarTitleDisplayMode(.inline)

            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(loc.t("Close")) { dismiss() }
                    .foregroundColor(T.ink)
                }
            }
            // Re-poll on-disk state and re-render whenever any HF download
            // finishes — without this the picker stayed empty even after a
            // VLM finished downloading while the sheet was open.
            .onReceive(NotificationCenter.default.publisher(
                for: .hfModelDownloadCompleted)
            ) { _ in
                center.refreshAllStates()
                fastVLMStatus = FastVLMService.installStatus()
                // One-tap "download & use": when the model the user tapped in
                // the available section finishes, activate it automatically.
                if let pending = pendingDownloadID,
                   let m = center.models.first(where: { $0.sourceRepoID == pending }),
                   VisualModelInstallStatus.runStatus(for: m).isReady {
                    pendingDownloadID = nil
                    Task { @MainActor in
                        if await Self.applySelection(pending) { selectedID = pending }
                    }
                }
            }
            .onAppear {
                fastVLMStatus = FastVLMService.installStatus()
            }
            .sheet(isPresented: $showComparison) {
                VisualModelComparisonView()
            }
        }
    }

    /// Keep the two follow-up actions together as ordinary list rows. The
    /// former three nested glass cards repeated download advice and made this
    /// part of the picker much taller than the actual model choices.
    private var exploreSection: some View {
        Section("Explore") {
            Button {
                HapticManager.impact(.light)
                showComparison = true
            } label: {
                exploreRow(symbol: "square.split.2x1", title: "Compare models",
                           subtitle: "Try two vision models with one image")
            }
            .accessibilityIdentifier("vision.compare")

            Button {
                dismiss()
                AppBridge.shared.requestTab(.models)
            } label: {
                exploreRow(symbol: "square.stack.3d.up", title: "Browse vision models",
                           subtitle: "Find and download more models")
            }
            .accessibilityIdentifier("vision.browseModels")
        }
        .buttonStyle(.plain)
    }

    private func exploreRow(symbol: String, title: String, subtitle: String) -> some View {
        HStack(spacing: StudioSpacing.m) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(T.accent)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(T.ink)
                Text(subtitle).font(.footnote).foregroundStyle(T.ink3)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(T.ink3)
                .accessibilityHidden(true)
        }
        .padding(.vertical, StudioSpacing.xs)
        .contentShape(Rectangle())
    }

    // MARK: - Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
            KCaption(text: loc.t("CAMERA"))
            KPageTitle(title: loc.t("vision model"), size: 28)
            KMono(text: loc.t("tap a row to switch instantly"),
                  size: 11, color: T.ink3)
                .padding(.top, StudioSpacing.xs)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, StudioSpacing.l)
        .padding(.top, StudioSpacing.xs)
    }

    private var defaultRow: some View {
        KSection(title: loc.t("default")) {
            Button {
                Task { await applySelectionAndDismiss(LocalModelRegistry.defaultVisionSelectionID) }
            } label: {
                HStack(alignment: .top, spacing: StudioSpacing.s) {
                    radio(selected: LocalModelRegistry.isDefaultVisionSelection(selectedID)).padding(.top, StudioSpacing.xs)
                    KVendorThumb(vendor: .apple, size: .row)
                    VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                        HStack(spacing: StudioSpacing.xs) {
                            Text(loc.t("FastVLM (built-in)"))
                                .font(T.mono(13, .semibold))
                                .foregroundColor(T.ink)
                            if LocalModelRegistry.isDefaultVisionSelection(selectedID) {
                                KActivePill(text: loc.t("active"))
                            }
                            if !fastVLMStatus.isFullyInstalled {
                                statusBadge(text: loc.t(fastVLMStatus.shortLabel), warning: true)
                            }
                        }
                        badgeRow(
                            formatLabel: "Core ML + MLX",
                            ramBytes: MemoryAdvisor.estimatedFootprint(for: FastVLMService.modelID),
                            verdict: fastVLMVerdict,
                            tokensPerSecond: ModelUsageTracker.shared.avgTPS(for: FastVLMService.modelID)
                        )
                        KMono(text: loc.t("Apple's encoder + MLX decoder — runs everywhere"),
                              size: 10, color: T.ink3)
                        if !fastVLMStatus.isFullyInstalled {
                            KMono(text: loc.t(fastVLMStatus.actionMessage),
                                  size: 10, color: T.bad)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, StudioSpacing.m)
                .padding(.vertical, StudioSpacing.m)
            }
            .buttonStyle(.plain)
            .disabled(isApplyingSelection)
        }
    }

    /// Standard badge stack shown under the model name on every row:
    /// format pill, vision-capability pill, RAM estimate, perf history,
    /// and a coloured dot reflecting the MemoryAdvisor verdict. Each
    /// piece collapses when it has nothing to show, so half-installed
    /// rows degrade gracefully.
    @ViewBuilder
    private func badgeRow(
        formatLabel: String,
        ramBytes: Int64,
        verdict: MemoryAdvisor.Verdict?,
        tokensPerSecond: Double?
    ) -> some View {
        HStack(spacing: StudioSpacing.xs) {
            formatPill(text: formatLabel)
            KCapabilityPill(capability: .vision, size: .compact)
            if ramBytes > 0, let verdict {
                ramPill(bytes: ramBytes, verdict: verdict)
            }
            if let tps = tokensPerSecond {
                perfPill(tokensPerSecond: tps)
            }
        }
    }

    /// Perf pill — average tokens/sec for this model across recorded
    /// runs. Hidden when there is no history yet (avoids a "0 tok/s"
    /// lie on a fresh download).
    @ViewBuilder
    private func perfPill(tokensPerSecond: Double) -> some View {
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

    /// Neutral pill used to label the inference backend (MLX / GGUF /
    /// Core ML + MLX). Visually parallel to KCapabilityPill but in the
    /// theme's ink color so it doesn't compete with semantic markers.
    @ViewBuilder
    private func formatPill(text: String) -> some View {
        Text(text.uppercased())
            .font(T.mono(8, .semibold))
            .tracking(0.6)
            .foregroundColor(T.ink2)
            .padding(.horizontal, StudioSpacing.xs)
            .padding(.vertical, StudioSpacing.xs)
            .background(
                RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).fill(T.ink2.opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).stroke(T.ink2.opacity(0.28), lineWidth: 0.5)
            )
            .fixedSize(horizontal: true, vertical: false)
    }

    /// RAM estimate pill with a verdict-coloured leading dot (green = fits
    /// comfortably, amber = marginal, red = won't fit on this device).
    @ViewBuilder
    private func ramPill(bytes: Int64, verdict: MemoryAdvisor.Verdict) -> some View {
        let color: Color = {
            switch verdict {
            case .fitsComfortably: return Color(red: 0.255, green: 0.722, blue: 0.392)
            case .marginal:        return Color(red: 0.961, green: 0.486, blue: 0.149)
            case .wontFit:         return T.bad
            }
        }()
        HStack(spacing: StudioSpacing.xs) {
            Rectangle().fill(color).frame(width: 6, height: 6)
            Text("~\(bytes.formattedBytes) RAM")
                .font(T.mono(8, .semibold))
                .tracking(0.4)
                .foregroundColor(T.ink2)
        }
        .padding(.horizontal, StudioSpacing.xs)
        .padding(.vertical, StudioSpacing.xs)
        .background(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).fill(color.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).stroke(color.opacity(0.32), lineWidth: 0.5))
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Estimated peak RAM \(bytes.formattedBytes)")
    }

    /// FastVLM verdict — kept as a computed property so callers don't have
    /// to know about the `verdictWithCurrentlyLoaded` MainActor requirement.
    private var fastVLMVerdict: MemoryAdvisor.Verdict {
        MemoryAdvisor.verdictWithCurrentlyLoaded(for: FastVLMService.modelID)
    }

    /// Small inline pill used for install-state badges. Mirrors KActivePill's
    /// look but tinted by whether the state is a warning vs neutral.
    @ViewBuilder
    private func statusBadge(text: String, warning: Bool) -> some View {
        Text(text)
            .font(T.mono(9, .semibold))
            .tracking(0.3)
            .foregroundColor(warning ? T.bad : T.ink2)
            .padding(.horizontal, StudioSpacing.xs)
            .padding(.vertical, StudioSpacing.xs)
            .background(
                RoundedRectangle(cornerRadius: StudioRadius.panel)
                    .fill((warning ? T.bad : T.ink2).opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: StudioRadius.panel)
                    .stroke((warning ? T.bad : T.ink2).opacity(0.25), lineWidth: 0.5)
            )
    }

    /// Shown when the previously selected MLX VLM is no longer on disk
    /// (e.g. deleted from Models tab). Explains why the picker appears parked
    /// on FastVLM and offers a one-tap clear.
    private var staleSelectionCard: some View {
        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
            Text(loc.t("previous selection unavailable"))
                .font(T.mono(9, .semibold))
                .tracking(0.5)
                .foregroundColor(T.bad)
            Text(loc.t("The VLM you previously picked was deleted or moved. Pick a model below, or re-download it from the Model Center."))
                .font(T.sans(11))
                .foregroundColor(T.ink2)
                .fixedSize(horizontal: false, vertical: true)
            KMono(text: selectedID, size: 9, color: T.ink3)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(StudioSpacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: StudioRadius.panel).fill(T.bad.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: StudioRadius.panel).stroke(T.bad.opacity(0.4), lineWidth: 1))
        .padding(.horizontal, StudioSpacing.l)
        .padding(.top, StudioSpacing.s)
    }

    private var downloadedSection: some View {
        KSection(title: loc.t("downloaded_vlms")) {
            ForEach(Array(downloadedVLMs.enumerated()), id: \.offset) { i, m in
                if i > 0 { Rectangle().fill(T.rule).frame(height: 1) }
                row(for: m)
            }
        }
    }

    private var unavailableLensSection: some View {
        Section("Stored, unavailable in Lens") {
            ForEach(unavailableLensModels, id: \.id) { model in
                VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                    Text(model.displayName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(T.ink)
                    Text(lensUnavailableReason(for: model))
                        .font(.footnote)
                        .foregroundStyle(T.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                    if let textWeights = LocalModelRegistry.publishedBonsai2TextWeightBytes(
                        for: model.sourceRepoID
                    ) {
                        Text("Text weights ~\(textWeights.formattedBytes) · runtime peak unmeasured")
                            .font(.caption)
                            .foregroundStyle(T.ink3)
                    }
                }
                .padding(.vertical, StudioSpacing.xs)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func lensUnavailableReason(for model: DownloadableModel) -> String {
        if model.runtime == .edge0MLX {
            return "The Edge0 native runtime currently handles text only. This model works in Assistant, but image input is not available in Lens yet."
        }
        if model.platformCompatibility?.supportsCurrentPlatform == false {
            return model.platformCompatibility?.detail ?? "This model is not supported on this device."
        }
        return model.downloader.flatMap {
            LocalModelRegistry.unsupportedVisionRuntimeReason(in: $0.destination)
        } ?? "This model needs a runtime that is not available in Lens."
    }

    // MARK: - Available to download (inline)

    private var availableSection: some View {
        KSection(title: loc.t("available")) {
            ForEach(Array(availableVLMs.enumerated()), id: \.element.id) { i, m in
                if i > 0 { Rectangle().fill(T.rule).frame(height: 1) }
                availableRow(for: m)
            }
        }
    }

    /// A not-yet-downloaded catalog VLM. Tapping starts the download in place
    /// and marks it pending; the `.hfModelDownloadCompleted` handler activates
    /// it when the files land. Mirrors the voice picker's one-tap flow.
    @ViewBuilder
    private func availableRow(for m: DownloadableModel) -> some View {
        let vendor = ModelVendor.infer(from: m.sourceRepoID)
        let ram = VisualModelInstallStatus.ramEstimate(for: m)
        let verdict = VisualModelInstallStatus.memoryVerdict(for: m)
        let downloading = m.state == .downloading || m.state == .enumerating

        Button {
            guard !downloading else { return }
            pendingDownloadID = m.sourceRepoID
            m.start()
            HapticManager.impact(.medium)
        } label: {
            HStack(alignment: .top, spacing: StudioSpacing.s) {
                // Download glyph in the radio's slot — nothing to select until
                // the files are on disk.
                Image(systemName: downloading ? "arrow.down.circle.fill" : "arrow.down.circle")
                    .font(.system(size: 16))
                    .foregroundColor(T.accent)
                    .frame(width: 16, height: 16)
                    .padding(.top, StudioSpacing.xs)
                KVendorThumb(vendor: vendor, name: m.displayName, identifier: m.sourceRepoID, size: .row)
                VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                    KModelName(m.displayName,
                               font: T.mono(13, .semibold),
                               color: T.ink)
                    badgeRow(
                        formatLabel: VisualModelInstallStatus.formatLabel(for: m),
                        ramBytes: ram,
                        verdict: verdict,
                        tokensPerSecond: nil
                    )
                    KMono(text: m.sourceRepoID, size: 9, color: T.ink3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if downloading {
                        HStack(spacing: StudioSpacing.xs) {
                            ProgressView().tint(T.accent).scaleEffect(0.6)
                            KMono(text: m.state == .enumerating
                                    ? loc.t("preparing…")
                                    : "\(loc.t("downloading")) \(Int(m.progress * 100))%",
                                  size: 10, color: T.ink2)
                        }
                    } else {
                        HStack(spacing: StudioSpacing.xs) {
                            KMono(text: "\(m.sizeLabel) · \(loc.t("tap to download & use"))",
                                  size: 10, color: T.accent)
                            if LFM3Catalog.drafter(forTarget: m.sourceRepoID) != nil
                                || Qwen4Catalog.drafter(forTarget: m.sourceRepoID) != nil {
                                Label("DFlash2", systemImage: "bolt.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.12), in: Capsule())
                            }
                        }
                    }
                }
                Spacer()
            }
            .padding(.horizontal, StudioSpacing.m)
            .padding(.vertical, StudioSpacing.m)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(downloading)
    }

    @ViewBuilder
    private func row(for m: DownloadableModel) -> some View {
        let isSelected = selectedID == m.sourceRepoID
        let vendor = ModelVendor.infer(from: m.sourceRepoID)
        let format = VisualModelInstallStatus.formatLabel(for: m)
        let ram = VisualModelInstallStatus.ramEstimate(for: m)
        let verdict = VisualModelInstallStatus.memoryVerdict(for: m)
        Button {
            Task { await applySelectionAndDismiss(m.sourceRepoID) }
        } label: {
            HStack(alignment: .top, spacing: StudioSpacing.s) {
                radio(selected: isSelected).padding(.top, StudioSpacing.xs)
                KVendorThumb(vendor: vendor, name: m.displayName, identifier: m.sourceRepoID, size: .row)
                VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: StudioSpacing.xs) {
                        // KModelName: soft-break + scale + 2-line wrap.
                        // VLM names tend to be the longest in the catalog
                        // (e.g. "ggml-org/SmolVLM2-500M-Video-Instruct-GGUF")
                        // so this picker was the worst offender for clipped
                        // suffixes before the upgrade.
                        KModelName(m.displayName,
                                   font: T.mono(13, .semibold),
                                   color: T.ink)
                        if isSelected {
                            KActivePill(text: loc.t("active"))
                        }
                    }
                    badgeRow(
                        formatLabel: format,
                        ramBytes: ram,
                        verdict: verdict,
                        tokensPerSecond: VisualModelInstallStatus.avgTokensPerSecond(for: m)
                    )
                    KMono(text: m.sourceRepoID, size: 9, color: T.ink3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if case .wontFit(let warning) = verdict {
                        KMono(text: warning, size: 9, color: T.bad)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if case .marginal(let warning) = verdict {
                        KMono(text: warning, size: 9, color: Color(red: 0.961, green: 0.486, blue: 0.149))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, StudioSpacing.m)
            .padding(.vertical, StudioSpacing.m)
        }
        .buttonStyle(.plain)
        .disabled(isApplyingSelection)
    }

    @ViewBuilder
    private func radio(selected: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: StudioRadius.glyph, style: .continuous)
                .stroke(selected ? T.accent : T.rule2, lineWidth: 1.5)
                .frame(width: 16, height: 16)
            if selected {
                Rectangle().fill(T.accent).frame(width: 9, height: 9)
            }
        }
    }

    // MARK: - Hint + status

    @ViewBuilder
    private var statusCard: some View {
        switch vision.state {
        case .loading(let msg):
            HStack(spacing: StudioSpacing.s) {
                ProgressView().tint(T.accent).scaleEffect(0.7)
                Text(msg).font(T.mono(11)).foregroundColor(T.ink2)
            }
            .padding(StudioSpacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: StudioRadius.panel).fill(T.accentSoft))
            .padding(.horizontal, StudioSpacing.l)
            .padding(.top, StudioSpacing.s)
        case .failed(let msg):
            Text(msg)
                .font(T.mono(11))
                .foregroundColor(T.bad)
                .padding(StudioSpacing.s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: StudioRadius.panel).fill(T.bad.opacity(0.10)))
                .padding(.horizontal, StudioSpacing.l)
                .padding(.top, StudioSpacing.s)
        default:
            EmptyView()
        }
    }

    // MARK: - Apply

    private func applySelectionAndDismiss(_ id: String) async {
        guard !isApplyingSelection else { return }
        isApplyingSelection = true
        selectedID = id
        HapticManager.impact(.light)
        let didApply = await Self.applySelection(id)
        isApplyingSelection = false
        if didApply {
            dismiss()
        }
    }

    /// Commit a camera-VLM selection. Shared with the lens top-bar menu
    /// in `CameraRootView` so picking from the menu and picking from this
    /// sheet have identical side-effects: AppSettings is updated, the
    /// non-matching backend is unloaded to free RAM, and the chosen
    /// backend is pre-warmed via its own `switchTo`. The picker rows and
    /// the lens top-strip menu both funnel through here so activation stays
    /// consistent no matter where the user switches models.
    @MainActor
    @discardableResult
    static func applySelection(_ selectedID: String) async -> Bool {
        let vision = MLXVisionService.shared
        if LocalModelRegistry.isDefaultVisionSelection(selectedID) {
            // Default = FastVLM. Re-check install state at apply time so a
            // delete between picker-open and tap can't drive the camera into
            // a half-loaded state. Always save the preference (the user's
            // intent), but only drop any loaded MLX VLM when FastVLM is
            // actually usable — otherwise we'd leave the app with no working
            // vision model at all.
            let status = FastVLMService.installStatus()
            if status.isFullyInstalled {
                // Free anything else currently resident. FastVLM owns its
                // own residency through FastVLMService, so we just drop
                // the MLX and GGUF VLM containers that the picker might
                // have started earlier in the session.
                vision.unload()
                await LlamaCppVLMService.shared.unloadAndWaitForCleanup()
                LocalModelRegistry.setVisionSelection(selectedID)
                // Persist only after a runnable backend is confirmed. Saving a
                // failed heavy model first made every later Lens entry retry it.
                AppSettings.shared.hasPickedCameraVisualModel = true
                ToastCenter.shared.info("FastVLM is now active")
                return true
            } else {
                ToastCenter.shared.error(
                    "FastVLM needs download",
                    detail: status.actionMessage
                )
                return false
            }
        } else {
            // Hot-swap to a downloaded VLM. Two checks guard the path:
            //   1. The model must still be in the catalog AND pass the
            //      stricter `runStatus` gate (covers GGUF half-pairs and
            //      mid-sheet deletes that the simple `isReady` flag misses).
            //   2. We pre-warm the CORRECT backend service. AnalysisService
            //      routes GGUF repoIDs to LlamaCppVLMService at analysis
            //      time, but pre-warming the wrong one (MLX for a GGUF
            //      repo) would just churn — and worse, leave a confused
            //      "loading…" state on screen until the user re-triggers.
            let center = ModelDownloadCenter.shared
            guard let model = center.models.first(where: {
                $0.id == selectedID || $0.sourceRepoID == selectedID
            }),
                  model.isReady,
                  model.supportsCategory(.vlm),
                  model.downloader.flatMap({
                      LocalModelRegistry.unsupportedVisionRuntimeReason(in: $0.destination)
                  }) == nil,
                  VisualModelInstallStatus.runStatus(for: model).isReady else {
                ToastCenter.shared.error(
                    "Model not installed",
                    detail: "Download \(selectedID) in the Model Center before using it."
                )
                return false
            }
            switch VisualModelInstallStatus.backend(for: model) {
            case .gguf:
                // GGUF VLMs run through llama.cpp + mtmd. Drop any MLX
                // residency so the GPU isn't holding two pipelines at once.
                vision.unload()
                await LlamaCppVLMService.shared.switchTo(repoID: selectedID)
                if case .ready = LlamaCppVLMService.shared.state,
                   LlamaCppVLMService.shared.activeRepoID == selectedID {
                    LocalModelRegistry.setVisionSelection(selectedID)
                    AppSettings.shared.hasPickedCameraVisualModel = true
                    ToastCenter.shared.info("Switched to \(model.displayName)")
                    return true
                }
                return false
            case .mlx:
                let required = LensInferenceLoop.requiredVisionLoadBytes(repoID: selectedID)
                let available = UInt64(max(0, MemoryAdvisor.availableMemoryForModel))
                guard LensInferenceLoop.canSafelyLoadVision(
                    repoID: selectedID,
                    availableBytes: available
                ) else {
                    Diagnostics.shared.notice(
                        "Lens rejected · \(selectedID) · required=\(Int64(required).formattedBytes) · available=\(Int64(available).formattedBytes) · text-only model cannot serve as Lens",
                        category: "lens"
                    )
                    // Revert to the currently valid Lens selection. Never
                    // retain a text-only model (Bonsai-27B) as the Lens
                    // preference — it was rejected by VLM preflight and
                    // must not appear as the active vision model.
                    // settings.cameraVisualModelID already holds the correct
                    // safe value (setVisionSelection was never called for the
                    // rejected model); the picker UI will re-read it.
                    ToastCenter.shared.info(
                        "Keep this model in Assistant",
                        detail: "Its text runtime fits, but image analysis needs more memory. Lens will keep using the current smaller visual model."
                    )
                    return false
                }
                // Drop any GGUF residency to free RAM before MLX takes
                // over. switchTo() short-circuits when already loaded.
                await LlamaCppVLMService.shared.unloadAndWaitForCleanup()
                // Selecting the same repository in both pickers does not prove
                // the runtime is shared. Lens must drain any independently
                // owned Assistant text container before loading vision.
                await vision.switchTo(repoID: selectedID)
                if case .ready = vision.state, vision.activeRepoID == selectedID {
                    LocalModelRegistry.setVisionSelection(selectedID)
                    AppSettings.shared.hasPickedCameraVisualModel = true
                    ToastCenter.shared.info("Switched to \(model.displayName)")
                    return true
                }
                return false
            case .fastVLM:
                // FastVLM is the "default" row; selectedID-non-empty
                // should never resolve to it, but be tolerant in case
                // catalog wiring changes.
                vision.unload()
                await LlamaCppVLMService.shared.unloadAndWaitForCleanup()
                LocalModelRegistry.setVisionSelection(selectedID)
                AppSettings.shared.hasPickedCameraVisualModel = true
                return true
            }
        }
    }
}
