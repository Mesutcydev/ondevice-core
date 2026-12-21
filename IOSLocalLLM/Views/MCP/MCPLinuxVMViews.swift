import Combine
import OnDeviceUI
import SwiftUI
import UIKit

// MARK: - Live Stage Card (Linux VM Browser & Phone Bridge)

/// Compact live preview card shown above the chat composer while a `linux_vm`
/// or `phone` MCP capability is active. Masks preview pixels whenever
/// `scenePhase != .active` so the App Switcher snapshot never leaks remote screens.
struct MCPLinuxVMStageCard: View {
    @ObservedObject var stage: MCPBridgeStageController
    let onExpand: () -> Void
    let onControl: () -> Void

    @Environment(\.scenePhase) private var scenePhase

    private var isPhone: Bool { stage.surface == .phone }
    private var vmImage: UIImage? { stage.vmScreenThumb ?? stage.vmScreenFull }
    private var phoneImage: UIImage? {
        guard let data = stage.phoneFrameData else { return nil }
        return UIImage(data: data)
    }
    private var hasScreen: Bool {
        isPhone ? (phoneImage != nil && !stage.phoneSecure) : (vmImage != nil)
    }
    private var eyebrow: String {
        isPhone ? "PHONE BRIDGE" : "LINUX VM · MACHINE"
    }
    private var headline: String {
        if isPhone {
            return stage.phoneDevice ?? (stage.serverName.isEmpty ? "Connected phone" : stage.serverName)
        }
        if let host = stage.vmHost, vmImage != nil {
            let title = host.browserTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { return title }
            let url = host.browserURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !url.isEmpty && url != "about:blank" { return url }
        }
        return stage.vmHost?.name ?? "Linux VM"
    }
    private var stateText: String {
        if isPhone {
            if stage.phoneSecure { return "Protected" }
            if stage.phoneWaiting { return "Connecting…" }
            return "Live"
        }
        if let host = stage.vmHost { return host.stateLabel }
        return stage.vmLoading ? "Connecting…" : "Waiting"
    }
    private var isBusy: Bool {
        isPhone ? stage.phoneWaiting : (stage.vmLoading || stage.vmHost?.isBusy == true)
    }
    private var pageURL: String? {
        guard !isPhone, let host = stage.vmHost, vmImage != nil else { return nil }
        let url = host.browserURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return url.isEmpty || url == "about:blank" ? nil : url
    }
    private var specsLine: String {
        if isPhone {
            return stage.phoneSecure
                ? "Screen pixels hidden on a protected view."
                : "Live frames from \(stage.serverName.isEmpty ? "Mac bridge" : stage.serverName)"
        }
        return stage.vmHost?.compactSpecsText ?? MCPLinuxVMHostStatus.defaultQuickSpecs
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if stage.collapsed {
                collapsedRow
            } else if isPhone {
                phoneBody
            } else {
                linuxVMBody
            }
        }
        .background(ODPalette.surface, in: RoundedRectangle(cornerRadius: StudioRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: StudioRadius.card, style: .continuous)
                .strokeBorder(ODPalette.line, lineWidth: 1)
        )
        .padding(.horizontal, ODLayout.pageInset)
        .padding(.bottom, StudioSpacing.s)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mcp.stage.card")
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text(verbatim: eyebrow)
                .font(.caption2.monospaced().weight(.semibold))
                .tracking(0.8)
                .foregroundStyle(ODPalette.secondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            if !isPhone && vmImage != nil {
                iconButton("hand.tap", label: "Control VM browser", identifier: "mcp.stage.control", action: onControl)
                iconButton("arrow.up.left.and.arrow.down.right", label: "Expand Linux VM preview", identifier: "mcp.stage.expand", action: onExpand)
            }
            iconButton(
                stage.collapsed ? "chevron.up" : "chevron.down",
                label: stage.collapsed ? "Show preview" : "Collapse preview",
                identifier: "mcp.stage.collapse"
            ) {
                stage.collapsed.toggle()
            }
            iconButton("xmark", label: "Close preview", identifier: "mcp.stage.close") {
                stage.dismiss()
            }
        }
        .padding(.leading, StudioSpacing.m)
        .padding(.trailing, StudioSpacing.xs)
    }

    private func iconButton(_ symbol: String, label: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(ODPalette.secondary)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private var statusBadge: some View {
        HStack(spacing: 5) {
            if isBusy {
                ProgressView().controlSize(.mini).tint(ODPalette.text)
            } else {
                Circle()
                    .fill(stage.vmHost?.state == "error" || stage.phoneSecure ? ODPalette.red : ODPalette.text.opacity(0.65))
                    .frame(width: 6, height: 6)
            }
            Text(verbatim: stateText)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(stage.vmHost?.state == "error" ? ODPalette.red : ODPalette.secondary)
                .lineLimit(1)
        }
    }

    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: StudioSpacing.s) {
            Text(verbatim: headline)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ODPalette.text)
                .lineLimit(1)
            Spacer(minLength: 6)
            statusBadge
        }
    }

    private var linuxVMBody: some View {
        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
            titleRow
            if let pageURL {
                Text(verbatim: pageURL)
                    .font(.caption.monospaced())
                    .foregroundStyle(ODPalette.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let vmImage {
                Button(action: onExpand) {
                    previewFrame(image: vmImage, overlay: nil, redactions: [])
                        .aspectRatio(16.0 / 10.0, contentMode: .fit)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Linux VM preview")
                .accessibilityHint("Expand to full screen")
                .padding(.top, StudioSpacing.xs)
            } else if let detail = stage.vmHost?.detail, !detail.isEmpty {
                Text(verbatim: detail)
                    .font(.caption)
                    .foregroundStyle(stage.vmHost?.state == "error" ? ODPalette.red : ODPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: specsLine)
                .font(.caption2)
                .foregroundStyle(ODPalette.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.top, 2)
        }
        .padding(.horizontal, StudioSpacing.m)
        .padding(.bottom, StudioSpacing.m)
    }

    private var phoneBody: some View {
        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
            titleRow
            if stage.phoneSecure {
                HStack(spacing: StudioSpacing.s) {
                    Image(systemName: "lock.fill").foregroundStyle(ODPalette.secondary)
                    Text("Protected screen withheld for privacy.")
                        .font(.caption)
                        .foregroundStyle(ODPalette.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 80)
                .background(ODPalette.input, in: RoundedRectangle(cornerRadius: StudioRadius.small, style: .continuous))
            } else if let phoneImage {
                previewFrame(image: phoneImage, overlay: stage.phoneOverlay, redactions: stage.phoneRedactions)
                    .frame(maxHeight: 200)
            }
            Text(verbatim: specsLine)
                .font(.caption2)
                .foregroundStyle(ODPalette.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, StudioSpacing.m)
        .padding(.bottom, StudioSpacing.m)
    }

    private var collapsedRow: some View {
        HStack(spacing: StudioSpacing.s) {
            if hasScreen, scenePhase == .active, let img = isPhone ? phoneImage : vmImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 56, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: headline)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ODPalette.text)
                    .lineLimit(1)
                Text(verbatim: pageURL ?? specsLine)
                    .font(.caption2)
                    .foregroundStyle(ODPalette.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            statusBadge
        }
        .padding(.horizontal, StudioSpacing.m)
        .padding(.bottom, StudioSpacing.s)
    }

    @ViewBuilder
    private func previewFrame(image: UIImage,
                              overlay: MCPBridgeOverlay?,
                              redactions: [MCPBridgeRedaction]) -> some View {
        if scenePhase == .active {
            MCPBridgeFramedImage(image: image, overlay: overlay, redactions: redactions, cornerRadius: StudioRadius.small)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: StudioRadius.small, style: .continuous)
                    .fill(ODPalette.input)
                Image(systemName: "lock.fill")
                    .font(.title3)
                    .foregroundStyle(ODPalette.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 100)
            .accessibilityLabel("Preview hidden while app is inactive")
        }
    }
}

struct MCPBridgeFramedImage: View {
    let image: UIImage
    var overlay: MCPBridgeOverlay? = nil
    var redactions: [MCPBridgeRedaction] = []
    var cornerRadius: CGFloat = 10

    var body: some View {
        let ratio = max(image.size.width, 1) / max(image.size.height, 1)
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .overlay {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
            .overlay {
                if overlay != nil || !redactions.isEmpty {
                    MCPBridgeOverlayCanvas(overlay: overlay, redactions: redactions)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(ODPalette.line, lineWidth: 0.75)
            )
    }
}

private struct MCPBridgeOverlayCanvas: View {
    let overlay: MCPBridgeOverlay?
    let redactions: [MCPBridgeRedaction]

    var body: some View {
        GeometryReader { geometry in
            let w = max(geometry.size.width, 1)
            let h = max(geometry.size.height, 1)
            ZStack(alignment: .topLeading) {
                ForEach(Array(redactions.enumerated()), id: \.offset) { _, box in
                    let rect = CGRect(
                        x: (box.x1 / 1000) * w,
                        y: (box.y1 / 1000) * h,
                        width: max(((box.x2 - box.x1) / 1000) * w, 0),
                        height: max(((box.y2 - box.y1) / 1000) * h, 0)
                    )
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(ODPalette.background.opacity(0.92))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(ODPalette.line, lineWidth: 1)
                        )
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
                if let overlay {
                    switch overlay.kind {
                    case .tap(let nx, let ny):
                        Circle()
                            .strokeBorder(ODPalette.text, lineWidth: 2)
                            .background(Circle().fill(ODPalette.text.opacity(0.22)))
                            .frame(width: 24, height: 24)
                            .position(x: (nx / 1000) * w, y: (ny / 1000) * h)
                    case .box(let x1, let y1, let x2, let y2):
                        let rect = CGRect(
                            x: (x1 / 1000) * w,
                            y: (y1 / 1000) * h,
                            width: max(((x2 - x1) / 1000) * w, 2),
                            height: max(((y2 - y1) / 1000) * h, 2)
                        )
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(ODPalette.text, lineWidth: 2)
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                    case .swipe(let x1, let y1, let x2, let y2):
                        Path { path in
                            path.move(to: CGPoint(x: (x1 / 1000) * w, y: (y1 / 1000) * h))
                            path.addLine(to: CGPoint(x: (x2 / 1000) * w, y: (y2 / 1000) * h))
                        }
                        .stroke(ODPalette.text, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Full-Screen Linux VM Zoom & Time-Boxed Control Sheet

struct MCPLinuxVMZoomSheet: View {
    @ObservedObject var stage: MCPBridgeStageController
    var startControl: Bool = false
    var previewControlActive: Bool = false
    var previewControlRemaining: Int? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var controlOn = false
    @State private var confirmControl = false
    @State private var typed = ""
    @FocusState private var typing: Bool

    private var image: UIImage? { stage.vmScreenFull ?? stage.vmScreenThumb }
    private var host: MCPLinuxVMHostStatus? { stage.vmHost }

    private var pageTitle: String {
        if let title = host?.browserTitle.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        return host?.name ?? "Linux VM"
    }

    private var pageURL: String? {
        guard let url = host?.browserURL.trimmingCharacters(in: .whitespacesAndNewlines),
              !url.isEmpty, url != "about:blank" else { return nil }
        return url
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let pageURL {
                    Text(verbatim: pageURL)
                        .font(.caption.monospaced())
                        .foregroundStyle(ODPalette.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, ODLayout.pageInset)
                        .padding(.vertical, StudioSpacing.xs)
                    MCPRule()
                }

                if let image {
                    if controlOn {
                        controlStage(image)
                    } else {
                        zoomStage(image)
                    }
                } else {
                    VStack(spacing: StudioSpacing.s) {
                        ProgressView().tint(ODPalette.text)
                        Text("Waiting for Linux VM screen…")
                            .font(.subheadline)
                            .foregroundStyle(ODPalette.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if controlOn {
                    controlBar
                } else {
                    Text("Pinch to zoom · double-tap to reset")
                        .font(.caption)
                        .foregroundStyle(ODPalette.secondary)
                        .padding(.vertical, StudioSpacing.s)
                }
            }
            .background(ODPalette.background.ignoresSafeArea())
            .navigationTitle(pageTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("mcp.vm.zoom.close")
                }
                ToolbarItem(placement: .primaryAction) {
                    if controlOn {
                        HStack(spacing: 8) {
                            controlCountdown
                            Button("Done") {
                                endControl()
                            }
                            .accessibilityIdentifier("mcp.vm.control.done")
                        }
                    } else if image != nil {
                        Button("Control") {
                            confirmControl = true
                        }
                        .accessibilityIdentifier("mcp.vm.control.button")
                    }
                }
            }
            .confirmationDialog(
                "Take control of the VM browser?",
                isPresented: $confirmControl,
                titleVisibility: .visible
            ) {
                Button("Take control for 2 minutes") {
                    Task { @MainActor in
                        if await stage.armLinuxVMControl() {
                            resetZoom()
                            controlOn = true
                        }
                    }
                }
                .accessibilityIdentifier("mcp.vm.control.confirm")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your taps, drags, and typed text go to the Linux VM's Chromium for a short time. Never type passwords or payment details.")
            }
            .onAppear {
                stage.setFullScreenVisible(true)
                if previewControlActive, image != nil { controlOn = true }
                if startControl, image != nil, !controlOn { confirmControl = true }
            }
            .onDisappear {
                typing = false
                if controlOn { stage.disarmLinuxVMControl() }
                controlOn = false
                stage.setFullScreenVisible(false)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    typing = false
                    if controlOn { endControl() }
                }
            }
            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
                guard controlOn, previewControlRemaining == nil else { return }
                if !stage.isControlActive {
                    endControl()
                }
            }
        }
        .tint(ODPalette.text)
    }

    @ViewBuilder
    private var controlCountdown: some View {
        if let fixed = previewControlRemaining {
            Text(verbatim: fixed > 0 ? "\(fixed)s" : "Ended")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(ODPalette.secondary)
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let remaining = max(0, Int((stage.vmControlUntil ?? Date()).timeIntervalSinceNow.rounded(.up)))
                Text(verbatim: remaining > 0 ? "\(remaining)s" : "Ended")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(ODPalette.secondary)
            }
        }
    }

    private func zoomStage(_ image: UIImage) -> some View {
        GeometryReader { geometry in
            ZStack {
                if scenePhase == .active {
                    MCPBridgeFramedImage(image: image, cornerRadius: StudioRadius.small)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .scaleEffect(scale)
                        .offset(offset)
                        .contentShape(Rectangle())
                        .simultaneousGesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    scale = min(max(lastScale * value.magnification, 1), 5)
                                }
                                .onEnded { _ in lastScale = scale }
                        )
                        .simultaneousGesture(
                            DragGesture()
                                .onChanged { value in
                                    guard scale > 1 else { return }
                                    offset = CGSize(
                                        width: lastOffset.width + value.translation.width,
                                        height: lastOffset.height + value.translation.height
                                    )
                                }
                                .onEnded { _ in lastOffset = offset }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.easeOut(duration: 0.18)) {
                                if scale > 1 {
                                    resetZoom()
                                } else {
                                    scale = 2
                                    lastScale = 2
                                }
                            }
                        }
                        .accessibilityLabel("Linux VM browser preview")
                } else {
                    lockedPlaceholder
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .padding(.horizontal, StudioSpacing.m)
        .padding(.vertical, StudioSpacing.s)
    }

    private func controlStage(_ image: UIImage) -> some View {
        GeometryReader { geometry in
            let fitted = fittedRect(for: image, in: geometry.size)
            ZStack {
                if scenePhase == .active {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: fitted.width, height: fitted.height)
                        .position(x: fitted.midX, y: fitted.midY)
                        .allowsHitTesting(false)

                    RoundedRectangle(cornerRadius: StudioRadius.small, style: .continuous)
                        .strokeBorder(ODPalette.text.opacity(0.6), lineWidth: 1.5)
                        .frame(width: fitted.width, height: fitted.height)
                        .position(x: fitted.midX, y: fitted.midY)
                        .allowsHitTesting(false)

                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: fitted.width, height: fitted.height)
                        .position(x: fitted.midX, y: fitted.midY)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onEnded { value in
                                    let distance = hypot(value.translation.width, value.translation.height)
                                    if distance < 12 {
                                        let nx = min(max((value.location.x / max(fitted.width, 1)) * 1000, 0), 1000)
                                        let ny = min(max((value.location.y / max(fitted.height, 1)) * 1000, 0), 1000)
                                        sendControl("tap", ["x": .double(Double(nx)), "y": .double(Double(ny))])
                                    } else {
                                        let dy = Int(min(max(-value.translation.height * 3.0, -4000), 4000))
                                        if dy != 0 {
                                            sendControl("scroll", ["dy": .int(Int64(dy))])
                                        }
                                    }
                                }
                        )
                        .accessibilityLabel("Linux VM interactive page")
                        .accessibilityHint("Tap or drag to scroll in the VM browser")
                } else {
                    lockedPlaceholder
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .padding(.horizontal, StudioSpacing.m)
        .padding(.vertical, StudioSpacing.s)
    }

    private var lockedPlaceholder: some View {
        VStack(spacing: StudioSpacing.s) {
            Image(systemName: "lock.fill")
                .font(.title2)
                .foregroundStyle(ODPalette.secondary)
            Text("Hidden while app is inactive")
                .font(.footnote)
                .foregroundStyle(ODPalette.secondary)
        }
    }

    private var controlBar: some View {
        VStack(spacing: StudioSpacing.s) {
            HStack(spacing: StudioSpacing.s) {
                TextField("Type into the page…", text: $typed)
                    .focused($typing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .onSubmit { sendTyped() }
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(ODPalette.input, in: RoundedRectangle(cornerRadius: StudioRadius.small, style: .continuous))
                    .accessibilityIdentifier("mcp.vm.control.input")

                Button { sendTyped() } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .foregroundStyle(typed.isEmpty ? ODPalette.secondary : ODPalette.text)
                }
                .buttonStyle(.plain)
                .disabled(typed.isEmpty)
                .accessibilityLabel("Send text")

                controlKey("return", label: "Enter") { sendControl("key", ["key": .string("Enter")]) }
                controlKey("delete.left", label: "Backspace") { sendControl("key", ["key": .string("Backspace")]) }
            }
            HStack(spacing: StudioSpacing.s) {
                Button { sendControl("back") } label: {
                    Label("Back", systemImage: "chevron.left").font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)

                Button { sendControl("reload") } label: {
                    Label("Reload", systemImage: "arrow.clockwise").font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)

                Spacer(minLength: 4)
                Text("Never type passwords or payment details.")
                    .font(.caption2)
                    .foregroundStyle(ODPalette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .padding(.horizontal, ODLayout.pageInset)
        .padding(.vertical, StudioSpacing.s)
        .background(ODPalette.surface)
        .overlay(alignment: .top) { MCPRule() }
    }

    private func controlKey(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(ODPalette.text)
                .frame(width: 38, height: 38)
                .background(ODPalette.input, in: RoundedRectangle(cornerRadius: StudioRadius.small, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func sendTyped() {
        let text = typed
        guard !text.isEmpty else { return }
        typed = ""
        sendControl("type", ["text": .string(text)])
    }

    private func sendControl(_ action: String, _ args: [String: MCPJSONValue] = [:]) {
        Task { @MainActor in
            await stage.sendLinuxVMControl(action: action, args: args)
        }
    }

    private func endControl() {
        typing = false
        controlOn = false
        if previewControlRemaining == nil {
            stage.disarmLinuxVMControl()
        }
    }

    private func resetZoom() {
        scale = 1
        lastScale = 1
        offset = .zero
        lastOffset = .zero
    }

    private func fittedRect(for image: UIImage, in size: CGSize) -> CGRect {
        let iw = max(image.size.width, 1)
        let ih = max(image.size.height, 1)
        let ratio = min(size.width / iw, size.height / ih)
        let width = iw * ratio
        let height = ih * ratio
        return CGRect(
            x: (size.width - width) / 2,
            y: (size.height - height) / 2,
            width: width,
            height: height
        )
    }
}

// MARK: - Structured Inline Linux VM Result Card

struct MCPLinuxVMCardView: View {
    let card: MCPLinuxVMCard

    private var headerTitle: String {
        switch card.kind {
        case .machine: "LINUX VM · MACHINE"
        case .shell: "LINUX VM · SHELL"
        case .page: "LINUX VM · BROWSER"
        case .file: card.tool == "vm_write_file" ? "LINUX VM · WRITE FILE" : "LINUX VM · READ FILE"
        case .listing: "LINUX VM · WORKSPACE"
        case .plan: "LINUX VM · PLAN"
        case .notice: "LINUX VM"
        }
    }

    private var badgeText: String {
        if card.timedOut { return "Timed out" }
        if let code = card.exitCode { return "Exit \(code)" }
        if let state = card.state, !state.isEmpty { return state.replacingOccurrences(of: "_", with: " ").capitalized }
        if card.kind == .file, let bytes = card.bytes { return "\(bytes) B" }
        if card.kind == .listing { return "\(card.entries.count) items" }
        return card.failed ? "Failed" : "OK"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
            HStack(spacing: StudioSpacing.s) {
                Text(verbatim: headerTitle)
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(ODPalette.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                VMStatusPill(text: badgeText, isError: card.failed)
            }

            if !card.headline.isEmpty {
                Text(verbatim: card.headline)
                    .font(card.kind == .shell || card.kind == .file ? .caption.monospaced().weight(.semibold) : .subheadline.weight(.semibold))
                    .foregroundStyle(ODPalette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            if let url = card.url, !url.isEmpty {
                Text(verbatim: url)
                    .font(.caption2.monospaced())
                    .foregroundStyle(ODPalette.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let command = card.command, !command.isEmpty, command != card.headline {
                Text(verbatim: command)
                    .font(.caption.monospaced())
                    .foregroundStyle(ODPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !card.detail.isEmpty {
                Text(verbatim: card.detail)
                    .font(.caption)
                    .foregroundStyle(card.failed ? ODPalette.red : ODPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let specs = card.specs, !specs.isEmpty {
                Text(verbatim: specs)
                    .font(.caption2)
                    .foregroundStyle(ODPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let output = card.output, !output.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(verbatim: String(output.prefix(1_200)))
                        .font(.caption2.monospaced())
                        .foregroundStyle(ODPalette.text)
                        .textSelection(.enabled)
                }
                .padding(StudioSpacing.s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ODPalette.input, in: RoundedRectangle(cornerRadius: StudioRadius.small, style: .continuous))
            }

            if let stderr = card.stderr, !stderr.isEmpty {
                Text(verbatim: String(stderr.prefix(600)))
                    .font(.caption2.monospaced())
                    .foregroundStyle(ODPalette.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(StudioSpacing.s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ODPalette.input, in: RoundedRectangle(cornerRadius: StudioRadius.small, style: .continuous))
            }

            if !card.entries.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(card.entries.prefix(12).enumerated()), id: \.offset) { _, entry in
                        HStack(spacing: 6) {
                            Image(systemName: entry.isDirectory ? "folder" : "doc.text")
                                .font(.caption2)
                                .foregroundStyle(ODPalette.secondary)
                            Text(verbatim: entry.path)
                                .font(.caption2.monospaced())
                                .foregroundStyle(ODPalette.text)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if !entry.isDirectory {
                                Text(verbatim: "\(entry.bytes) B")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(ODPalette.secondary)
                            }
                        }
                    }
                }
                .padding(.top, 2)
            }

            if !card.steps.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(card.steps.enumerated()), id: \.offset) { _, step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: step.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(step.ok ? ODPalette.secondary : ODPalette.red)
                            Text(verbatim: "\(step.index). \(step.action)")
                                .font(.caption2.monospaced().weight(.semibold))
                                .foregroundStyle(ODPalette.text)
                            if !step.note.isEmpty {
                                Text(verbatim: step.note)
                                    .font(.caption2)
                                    .foregroundStyle(ODPalette.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .padding(.top, 2)
            }

            if let durationMs = card.durationMs {
                Text(verbatim: "\(durationMs) ms")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(ODPalette.secondary)
            }
        }
        .padding(StudioSpacing.m)
        .background(ODPalette.surface, in: RoundedRectangle(cornerRadius: StudioRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: StudioRadius.card, style: .continuous)
                .strokeBorder(card.failed ? ODPalette.red.opacity(0.45) : ODPalette.line, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mcp.vm.card.\(card.kind.rawValue)")
    }
}

// MARK: - Server Detail: Linux Sandbox VM Section

struct MCPServerLinuxVMSection: View {
    @ObservedObject var workspace: MCPWorkspaceService
    let serverID: UUID
    @State private var isBusy = false
    @State private var showZoom = false
    @State private var notice: String?

    private var state: MCPServerState { workspace.state(for: serverID) }
    private var host: MCPLinuxVMHostStatus? { state.linuxVMHost }

    var body: some View {
        ODSettingsSection(
            title: "Linux Sandbox VM",
            footer: "Apple container Debian arm64 micro-VM with Python 3.12, shared /workspace, and headless Chromium."
        ) {
            VStack(alignment: .leading, spacing: StudioSpacing.s) {
                HStack {
                    Text(host?.name ?? "Linux VM")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    VMStatusPill(
                        text: host?.stateLabel ?? (state.supportsLinuxVMAPI ? "Unknown" : "MCP only"),
                        isError: host?.state == "error"
                    )
                }
                Text(verbatim: host?.specsText ?? MCPLinuxVMHostStatus.defaultQuickSpecs)
                    .font(.caption)
                    .foregroundStyle(ODPalette.secondary)
                if let host, !host.workspacePath.isEmpty {
                    Text(verbatim: "Workspace: \(host.workspacePath)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(ODPalette.secondary)
                }
                if let host, !host.browserURL.isEmpty, host.browserURL != "about:blank" {
                    Text(verbatim: "Browser: \(host.browserTitle.isEmpty ? host.browserURL : host.browserTitle)")
                        .font(.caption2)
                        .foregroundStyle(ODPalette.secondary)
                        .lineLimit(1)
                }
                if let detail = host?.detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(host?.state == "error" ? ODPalette.red : ODPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let notice {
                    Text(verbatim: notice)
                        .font(.caption)
                        .foregroundStyle(ODPalette.secondary)
                }
            }
            .padding(ODLayout.settingsPageInset)

            if state.status.isConnected {
                if state.supportsLinuxVMAPI {
                    MCPRule()
                    MCPActionRow(title: isBusy ? "Refreshing…" : "Refresh VM status", symbol: "arrow.clockwise") {
                        Task { await refreshStatus() }
                    }
                    .disabled(isBusy)
                }
                if let startTool = findTool("vm_start") {
                    MCPRule()
                    MCPActionRow(title: "Start Linux VM", symbol: "play") {
                        runVMTool(startTool, label: "Requested VM start.")
                    }
                    .disabled(isBusy || host?.isRunning == true)
                }
                if let stopTool = findTool("vm_stop") {
                    MCPRule()
                    MCPActionRow(title: "Stop Linux VM", symbol: "stop", role: .destructive) {
                        runVMTool(stopTool, label: "Requested VM stop.")
                    }
                    .disabled(isBusy || host?.isRunning != true)
                }
                if state.supportsLinuxVMAPI && host?.hasScreen == true {
                    MCPRule()
                    MCPActionRow(title: "Open browser preview", symbol: "safari") {
                        workspace.openLinuxVMStage(serverID: serverID)
                        showZoom = true
                    }
                }
            }
        }
        .sheet(isPresented: $showZoom) {
            MCPLinuxVMZoomSheet(stage: workspace.bridgeStage)
        }
        .task(id: serverID) {
            await workspace.refreshLinuxVMHost(serverID: serverID)
        }
    }

    private func findTool(_ name: String) -> MCPTool? {
        state.tools.first { MCPCapabilityPack.strippedToolName($0.name) == name }
    }

    private func refreshStatus() async {
        isBusy = true
        defer { isBusy = false }
        await workspace.refreshLinuxVMHost(serverID: serverID)
    }

    private func runVMTool(_ tool: MCPTool, label: String) {
        isBusy = true
        notice = nil
        let binding = MCPToolBinding(
            alias: tool.name,
            serverID: serverID,
            serverName: workspace.store.server(serverID)?.name ?? "MCP",
            tool: tool
        )
        Task {
            defer { isBusy = false }
            _ = await workspace.executeTool(binding, arguments: [:])
            notice = label
            await workspace.refreshLinuxVMHost(serverID: serverID)
        }
    }
}

// MARK: - Server Detail: Linux Model VMs Section

struct MCPServerModelVMsSection: View {
    @ObservedObject var workspace: MCPWorkspaceService
    let serverID: UUID
    @State private var isBusy = false
    @State private var notice: String?
    @State private var errorMessage: String?

    private var state: MCPServerState { workspace.state(for: serverID) }
    private var modelStatus: MCPLinuxModelVMStatus? { state.modelVMStatus }

    var body: some View {
        ODSettingsSection(
            title: "Linux Model VMs",
            footer: "Adding as an API provider never sends chats automatically — review consent in the model picker first."
        ) {
            if let modelStatus {
                VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                    if !modelStatus.endpoint.isEmpty {
                        Text(verbatim: modelStatus.endpoint)
                            .font(.caption.monospaced())
                            .foregroundStyle(ODPalette.secondary)
                            .textSelection(.enabled)
                    }
                    Text(modelStatus.runtimeAvailable ? "Apple container runtime ready." : "Container runtime unavailable on Mac.")
                        .font(.caption)
                        .foregroundStyle(ODPalette.secondary)
                }
                .padding(ODLayout.settingsPageInset)

                ForEach(modelStatus.machines) { machine in
                    MCPRule()
                    VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                        HStack {
                            Text(verbatim: machine.name)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            VMStatusPill(text: machine.stateLabel, isError: machine.state == "error")
                        }
                        if !machine.specsLine.isEmpty {
                            Text(verbatim: machine.specsLine)
                                .font(.caption2)
                                .foregroundStyle(ODPalette.secondary)
                        }
                        if !machine.detail.isEmpty {
                            Text(verbatim: machine.detail)
                                .font(.caption)
                                .foregroundStyle(ODPalette.secondary)
                        }
                        if let fraction = machine.fraction {
                            ProgressView(value: fraction)
                                .tint(ODPalette.text)
                        }
                        if state.status.isConnected {
                            HStack(spacing: StudioSpacing.m) {
                                if let startTool = findTool("model_vm_start"), !machine.running {
                                    Button("Start") {
                                        runModelTool(startTool, args: ["id": .string(machine.id)])
                                    }
                                    .font(.caption.weight(.semibold))
                                    .disabled(isBusy || machine.isBusy)
                                }
                                if let stopTool = findTool("model_vm_stop"), machine.running {
                                    Button("Stop", role: .destructive) {
                                        runModelTool(stopTool, args: ["id": .string(machine.id)])
                                    }
                                    .font(.caption.weight(.semibold))
                                    .disabled(isBusy)
                                }
                            }
                        }
                    }
                    .padding(ODLayout.settingsPageInset)
                }

                if !modelStatus.endpoint.isEmpty {
                    MCPRule()
                    MCPActionRow(title: "Add as API provider", symbol: "plus.circle") {
                        addAsProvider(modelStatus)
                    }
                    .accessibilityIdentifier("mcp.modelvm.addProvider")
                }
            } else {
                Text(state.supportsModelVMAPI ? "No model VM status loaded yet." : "Host does not expose /api/v1/models.")
                    .font(.subheadline)
                    .foregroundStyle(ODPalette.secondary)
                    .padding(ODLayout.settingsPageInset)
            }

            if let notice {
                MCPRule()
                Text(verbatim: notice)
                    .font(.caption)
                    .foregroundStyle(ODPalette.secondary)
                    .padding(ODLayout.settingsPageInset)
            }
            if let errorMessage {
                MCPRule()
                Text(verbatim: errorMessage)
                    .font(.caption)
                    .foregroundStyle(ODPalette.red)
                    .padding(ODLayout.settingsPageInset)
            }

            if state.status.isConnected && state.supportsModelVMAPI {
                MCPRule()
                MCPActionRow(title: isBusy ? "Refreshing…" : "Refresh model VMs", symbol: "arrow.clockwise") {
                    Task {
                        isBusy = true
                        defer { isBusy = false }
                        await workspace.refreshModelVMs(serverID: serverID)
                    }
                }
                .disabled(isBusy)
            }
        }
        .task(id: serverID) {
            await workspace.refreshModelVMs(serverID: serverID)
        }
    }

    private func findTool(_ name: String) -> MCPTool? {
        state.tools.first { MCPCapabilityPack.strippedToolName($0.name) == name }
    }

    private func runModelTool(_ tool: MCPTool, args: [String: MCPJSONValue]) {
        isBusy = true
        notice = nil
        errorMessage = nil
        let binding = MCPToolBinding(
            alias: tool.name,
            serverID: serverID,
            serverName: workspace.store.server(serverID)?.name ?? "MCP",
            tool: tool
        )
        Task {
            defer { isBusy = false }
            _ = await workspace.executeTool(binding, arguments: args)
            await workspace.refreshModelVMs(serverID: serverID)
        }
    }

    private func addAsProvider(_ status: MCPLinuxModelVMStatus) {
        do {
            let saved = try workspace.registerModelVMProvider(
                serverID: serverID,
                endpointURL: status.endpoint,
                machines: status.machines
            )
            notice = "Added \(saved.name) with \(saved.models.count) models. Review privacy consent in the model picker before using it."
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            notice = nil
        }
    }
}

private struct VMStatusPill: View {
    let text: String
    var isError = false

    var body: some View {
        Text(verbatim: text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(isError ? ODPalette.red : ODPalette.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background((isError ? ODPalette.red : ODPalette.text).opacity(0.1), in: Capsule())
    }
}
