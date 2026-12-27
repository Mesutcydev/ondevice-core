import Observation
import SwiftUI
import UIKit

/// Pure physics helpers for the leading drawer so swipe tracking, momentum
/// projection, velocity handoff and mid-flight interruption stay deterministic
/// and testable without a UI harness.
enum ODDrawerPhysics {
    /// Critically damped, responsive native drawer spring (Apple Fluid Interfaces
    /// range: ~0.32-0.35s, zero wobble).
    static let springDuration: TimeInterval = 0.34
    static let springBounce: Double = 0.0
    static let spring = Spring(duration: springDuration, bounce: springBounce)
    static let drawerSpring: Animation = .spring(duration: springDuration, bounce: springBounce)
    /// Leading-edge capture band when the drawer is closed (points).
    static let edgeActivationWidth: CGFloat = 36
    /// Exponential deceleration rate matching iOS sheet/drawer flick feel.
    static let decelerationRate: CGFloat = 0.992
    /// Maximum rubber-band overshoot past fully open, in normalized progress units.
    static let maxOvershootProgress: CGFloat = 0.08
    /// Clamped normalized velocity range passed to SwiftUI's interpolating spring.
    static let maxNormalizedVelocity: Double = 18

    /// Apple's progressive edge-resistance curve: asymptotically approaches `dimension`
    /// without ever hitting a hard stop.
    static func rubberband(_ overshoot: CGFloat, dimension: CGFloat, constant: CGFloat = 0.35) -> CGFloat {
        guard overshoot != 0, dimension > 0 else { return 0 }
        let magnitude = abs(overshoot)
        let damped = (magnitude * dimension * constant) / (dimension + constant * magnitude)
        return overshoot < 0 ? -damped : damped
    }

    /// Maps a drag translation (in physical screen points) from `startProgress` into
    /// clamped `[0, 1 + rubberband]` progress.
    static func dragProgress(startProgress: CGFloat, translation: CGFloat, width: CGFloat, direction: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        let raw = startProgress + (translation * direction) / width
        if raw <= 0 { return 0 }
        if raw <= 1 { return raw }
        let extraPoints = (raw - 1) * width
        let dampedPoints = rubberband(extraPoints, dimension: width * maxOvershootProgress)
        return 1 + dampedPoints / width
    }

    /// Projects resting offset from release velocity using Apple's exponential-decay
    /// deceleration formula (`(v / 1000) * d / (1 - d)`).
    static func projectedOffset(currentOffset: CGFloat, velocity: CGFloat) -> CGFloat {
        currentOffset + (velocity / 1000) * decelerationRate / (1 - decelerationRate)
    }

    /// Decides whether the drawer should settle open or closed on gesture release.
    static func shouldOpen(currentProgress: CGFloat, velocity: CGFloat, width: CGFloat, direction: CGFloat) -> Bool {
        guard width > 0 else { return false }
        let clampedOffset = min(width, max(0, currentProgress * width))
        let directedVelocity = velocity * direction
        return projectedOffset(currentOffset: clampedOffset, velocity: directedVelocity) > width * 0.5
    }

    /// Converts release velocity (points/sec) into SwiftUI `interpolatingSpring`
    /// normalized initial velocity (range-multiples/sec).
    static func normalizedInitialVelocity(velocity: CGFloat,
                                          currentProgress: CGFloat,
                                          targetProgress: CGFloat,
                                          width: CGFloat,
                                          direction: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        let remaining = targetProgress - currentProgress
        guard abs(remaining) > 0.01 else { return 0 }
        let progressVelocity = (velocity * direction) / width
        let normalized = Double(progressVelocity / remaining)
        return max(-maxNormalizedVelocity, min(maxNormalizedVelocity, normalized))
    }

    /// Samples the live visual progress of an in-flight spring so grabbing a moving
    /// drawer starts seamlessly from its on-screen position with zero jump.
    static func sampledProgress(from: CGFloat,
                                to: CGFloat,
                                initialVelocity: Double,
                                elapsed: TimeInterval) -> CGFloat {
        guard elapsed > 0 else { return from }
        if elapsed >= 1.2 { return to }
        let delta = Double(to - from)
        guard abs(delta) > 0.0001 else { return to }
        let displacement = spring.value(target: delta, initialVelocity: initialVelocity * delta, time: elapsed)
        return min(1 + maxOvershootProgress, max(0, from + CGFloat(displacement)))
    }
}

/// Isolated per-frame drawer motion state. Only the two thin slide modifiers read
/// `progress`, so dragging at 120 Hz never re-evaluates `OnDeviceWorkbench`,
/// `ODConversationDrawer`, or any retained workspace.
@MainActor
@Observable
final class ODDrawerMotion {
    /// Visual slide progress (`0` = closed, `1` = open, slightly `> 1` while rubber-banding).
    var progress: CGFloat = 0
    /// True while a finger is actively dragging the drawer.
    var isDragging = false
    /// True while a settle animation is in flight (allows grabbing mid-animation).
    var isAnimating = false

    @ObservationIgnored private var dragStartProgress: CGFloat = 0
    @ObservationIgnored private var animStartTime: TimeInterval = 0
    @ObservationIgnored private var animFromProgress: CGFloat = 0
    @ObservationIgnored private var animToProgress: CGFloat = 0
    @ObservationIgnored private var animInitialVelocity: Double = 0
    @ObservationIgnored private var animGeneration: UInt64 = 0
    /// Prevents `.onChange(of: store.conversationsPresented)` from firing a second
    /// competing animation when a drag release already launched the velocity-aware spring.
    @ObservationIgnored private var pendingGestureTarget: Bool?

    var isVisuallyActive: Bool { isDragging || isAnimating || progress > 0.001 }

    func currentVisualProgress(now: TimeInterval = CACurrentMediaTime()) -> CGFloat {
        if isDragging || !isAnimating { return progress }
        return ODDrawerPhysics.sampledProgress(
            from: animFromProgress,
            to: animToProgress,
            initialVelocity: animInitialVelocity,
            elapsed: now - animStartTime
        )
    }

    /// Snap immediately (used for initial state sync and pinned-sidebar transitions).
    func snap(to open: Bool) {
        animGeneration &+= 1
        pendingGestureTarget = nil
        isDragging = false
        isAnimating = false
        let target: CGFloat = open ? 1 : 0
        animFromProgress = target
        animToProgress = target
        animInitialVelocity = 0
        if progress != target {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { progress = target }
        }
    }

    /// Programmatic open/close (hamburger tap, sidebar selection, backdrop tap).
    func syncExternalPresentation(_ open: Bool, reduceMotion: Bool, initial: Bool) {
        if initial {
            snap(to: open)
            return
        }
        if let pending = pendingGestureTarget {
            pendingGestureTarget = nil
            if pending == open { return }
        }
        animate(to: open, velocity: 0, width: 1, direction: 1, reduceMotion: reduceMotion)
    }

    func beginDrag() {
        let live = currentVisualProgress()
        animGeneration &+= 1
        pendingGestureTarget = nil
        isAnimating = false
        isDragging = true
        dragStartProgress = live
        if progress != live {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { progress = live }
        }
    }

    func updateDrag(translation: CGFloat, width: CGFloat, direction: CGFloat) {
        guard isDragging else { return }
        let next = ODDrawerPhysics.dragProgress(
            startProgress: dragStartProgress,
            translation: translation,
            width: width,
            direction: direction
        )
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { progress = next }
    }

    func endDrag(velocity: CGFloat,
                 width: CGFloat,
                 direction: CGFloat,
                 reduceMotion: Bool,
                 commitPresentation: (Bool) -> Void) {
        guard isDragging else { return }
        let current = progress
        let shouldOpen = ODDrawerPhysics.shouldOpen(
            currentProgress: current,
            velocity: velocity,
            width: width,
            direction: direction
        )
        isDragging = false
        pendingGestureTarget = shouldOpen
        animate(to: shouldOpen, velocity: velocity, width: width, direction: direction, reduceMotion: reduceMotion)
        commitPresentation(shouldOpen)
        // If store.conversationsPresented was already `shouldOpen`, `.onChange` will
        // not fire, so clear `pendingGestureTarget` on the next run-loop turn.
        Task { @MainActor [weak self] in
            self?.pendingGestureTarget = nil
        }
    }

    private func animate(to open: Bool,
                         velocity: CGFloat,
                         width: CGFloat,
                         direction: CGFloat,
                         reduceMotion: Bool) {
        let target: CGFloat = open ? 1 : 0
        let from = currentVisualProgress()
        let normalizedVelocity = reduceMotion ? 0 : ODDrawerPhysics.normalizedInitialVelocity(
            velocity: velocity,
            currentProgress: from,
            targetProgress: target,
            width: width,
            direction: direction
        )

        animGeneration &+= 1
        let generation = animGeneration
        animStartTime = CACurrentMediaTime()
        animFromProgress = from
        animToProgress = target
        animInitialVelocity = normalizedVelocity
        isAnimating = true

        let animation: Animation
        if reduceMotion {
            animation = ODMotion.fade
        } else if abs(normalizedVelocity) > 0.05 {
            animation = .interpolatingSpring(
                duration: ODDrawerPhysics.springDuration,
                bounce: ODDrawerPhysics.springBounce,
                initialVelocity: normalizedVelocity
            )
        } else {
            animation = ODDrawerPhysics.drawerSpring
        }

        withAnimation(animation) {
            progress = target
        } completion: { [weak self] in
            guard let self, self.animGeneration == generation else { return }
            self.isAnimating = false
        }
    }
}

/// A single workspace canvas with a leading sidebar and contextual secondary sheets.
/// The host owns inference, permissions, files, microphone and camera lifecycle.
@MainActor
public struct OnDeviceWorkbench: View {
    @AppStorage("uiLanguage") private var uiLanguage = "system"
    @ObservedObject private var store: ODStore
    private let cameraPreview: AnyView?
    private let lensResultContent: ((Binding<Bool>) -> AnyView)?
    private let chatContent: AnyView?
    private let codingContent: AnyView?
    private let settingsContent: AnyView?
    private let imageContent: AnyView?
    private let deviceContent: AnyView?
    private let apiServerContent: AnyView?
    private let classifierContent: AnyView?
    private let voiceContent: AnyView?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var visited: Set<ODTab> = []
    @State private var drawerMotion = ODDrawerMotion()
    @State private var hasSyncedDrawerPresentation = false

    /// Close to the iPhone display radius, so the card reads as the screen itself
    /// sliding aside (the reference drawer), not a panel with small corners.
    fileprivate static let cardCorner: CGFloat = 55

    public init(store: ODStore, cameraPreview: AnyView? = nil,
                chatContent: AnyView? = nil, settingsContent: AnyView? = nil,
                imageContent: AnyView? = nil, deviceContent: AnyView? = nil,
                voiceContent: AnyView? = nil, apiServerContent: AnyView? = nil,
                classifierContent: AnyView? = nil, codingContent: AnyView? = nil,
                lensResultContent: ((Binding<Bool>) -> AnyView)? = nil) {
        self.store = store
        self.cameraPreview = cameraPreview
        self.lensResultContent = lensResultContent
        self.chatContent = chatContent
        self.settingsContent = settingsContent
        self.imageContent = imageContent
        self.deviceContent = deviceContent
        self.apiServerContent = apiServerContent
        self.voiceContent = voiceContent
        self.classifierContent = classifierContent
        self.codingContent = codingContent
    }

    private var resolvedLanguage: ODAppLanguage {
        ODLocalization.resolvedLanguage(ODAppLanguage(rawValue: uiLanguage) ?? .system)
    }

    public var body: some View {
        GeometryReader { geometry in
            // Space, not device: a regular-width window with room for a phone-width
            // workspace (iPhone Duo inner display) keeps the sidebar beside it. The
            // same views stay mounted, so drafts survive opening or closing the device.
            let pinned = horizontalSizeClass == .regular
                && geometry.size.width >= ODLayout.pinnedSidebarWidth + ODLayout.pinnedWorkspaceMinimumWidth
            let width = pinned ? ODLayout.pinnedSidebarWidth
                : dynamicTypeSize.isAccessibilitySize
                ? min(480, max(0, geometry.size.width - 24))
                : ODLayout.drawerWidth(availableWidth: geometry.size.width)
            let direction: CGFloat = resolvedLanguage.isRightToLeft ? -1 : 1
            ZStack(alignment: .leading) {
                // Keep the drawer pre-mounted (opacity 0 and accessibility-hidden when closed)
                // so the very first swipe or hamburger tap never hitches on cold view/glass creation.
                ODConversationDrawer()
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .environment(\.odWorkspaceVisible, !pinned && store.conversationsPresented)
                    .modifier(ODSidebarSlideModifier(
                        motion: drawerMotion,
                        width: width,
                        pinned: pinned,
                        reduceMotion: reduceMotion,
                        isOpen: store.conversationsPresented
                    ))
                    .accessibilityHidden(!pinned && !store.conversationsPresented)
                    .allowsHitTesting(pinned || store.conversationsPresented)
                    .accessibilityAction(.escape) { store.conversationsPresented = false }

                ODPrimaryWorkspace(
                    store: store,
                    visited: visited,
                    reduceMotion: reduceMotion,
                    cameraPreview: cameraPreview,
                    lensResultContent: lensResultContent,
                    chatContent: chatContent,
                    codingContent: codingContent,
                    imageContent: imageContent,
                    deviceContent: deviceContent,
                    apiServerContent: apiServerContent,
                    classifierContent: classifierContent
                )
                    .background { ODPageBackground().ignoresSafeArea() }
                    .overlay {
                        // No dimming: the card keeps full brightness, as in the
                        // reference. Tapping anywhere on it closes the drawer.
                        if store.conversationsPresented {
                            Button { store.conversationsPresented = false } label: {
                                Color.clear.contentShape(Rectangle())
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text("Close app menu", bundle: .module))
                                .accessibilityIdentifier("navigation.dismissMenu")
                        }
                    }
                    .modifier(ODWorkspaceSlideModifier(
                        motion: drawerMotion,
                        width: width,
                        pinned: pinned,
                        reduceMotion: reduceMotion,
                        isOpen: store.conversationsPresented,
                        isOLED: store.appearance == .oled,
                        isRTL: resolvedLanguage.isRightToLeft,
                        safeAreaInsets: geometry.safeAreaInsets
                    ))
                    .overlay(alignment: .leading) { if pinned { HStack { Divider() }.ignoresSafeArea() } }
                    .padding(.leading, pinned ? width : 0)
                    .zIndex(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .gesture(
                ODDrawerPanGesture(
                    motion: drawerMotion,
                    width: width,
                    direction: direction,
                    pinned: pinned,
                    reduceMotion: reduceMotion,
                    isPresented: store.conversationsPresented,
                    commitPresentation: { presented in
                        if store.conversationsPresented != presented {
                            store.conversationsPresented = presented
                        }
                    }
                )
            )
            .environment(\.odSidebarPinned, pinned)
            // A pinned sidebar is never an open drawer; an open one would hide the workspace.
            .onChange(of: pinned && store.conversationsPresented, initial: true) { _, conflict in
                if conflict { store.conversationsPresented = false }
            }
            .onChange(of: pinned) { _, isPinned in
                if isPinned { drawerMotion.snap(to: false) }
            }
        }
        // The drawer's backdrop sits behind the card, so its rounded corners
        // cut out to the drawer color instead of vanishing into the page color.
        .background { Color(uiColor: .systemGroupedBackground).ignoresSafeArea() }
        .environmentObject(store)
        .environment(\.locale, ODLocalization.locale(for: resolvedLanguage))
        .environment(\.layoutDirection, resolvedLanguage.isRightToLeft ? .rightToLeft : .leftToRight)
        .preferredColorScheme(store.appearance.colorScheme)
        .environment(\.odAppearance, store.appearance)
        .onChange(of: store.conversationsPresented, initial: true) { _, presented in
            let isInitialSync = !hasSyncedDrawerPresentation
            hasSyncedDrawerPresentation = true
            drawerMotion.syncExternalPresentation(
                presented,
                reduceMotion: reduceMotion,
                initial: isInitialSync
            )
        }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.55), trigger: store.conversationsPresented)
        .onChange(of: store.selectedTab, initial: true) { _, destination in
            visited.insert(destination)
            // Chat owns the conversation draft shared by the repository editor.
            if destination == .code { visited.insert(.chat) }
        }
        .onChange(of: store.secondaryRoute, initial: true) { _, route in
            if route == .imageStudio || route == .device {
                store.selectedTab = route == .imageStudio ? .imageStudio : .device
                store.secondaryRoute = nil
            }
        }
        .sheet(item: Binding(get: { store.secondaryRoute == .settings ? store.secondaryRoute : nil },
                             set: { store.secondaryRoute = $0 }),
               onDismiss: { store.completeVoiceReturnAfterSheetDismissal() }) { route in
            secondaryWorkspace(route)
                .environmentObject(store)
                .environment(\.locale, ODLocalization.locale(for: resolvedLanguage))
                .environment(\.layoutDirection, resolvedLanguage.isRightToLeft ? .rightToLeft : .leftToRight)
                .preferredColorScheme(store.appearance.colorScheme)
                .environment(\.odAppearance, store.appearance)
        }
        .confirmationDialog(ODLocalizedString("End voice conversation?"), isPresented: $store.interruptionConfirmationPresented, titleVisibility: .visible) {
            Button(ODLocalizedString("End voice and continue"), role: .destructive) { store.confirmInterruption() }
            Button(ODLocalizedString("Keep voice conversation"), role: .cancel) { store.cancelInterruption() }
        } message: {
            Text("\(Text(odKey: store.interruptionReason)) needs the shared model or microphone. Your voice conversation will end before continuing.", bundle: .module)
        }
        .confirmationDialog(ODLocalizedString("Stop the current reply?"), isPresented: $store.replyStopConfirmationPresented, titleVisibility: .visible) {
            Button(ODLocalizedString("Stop and continue"), role: .destructive) { store.confirmReplyStop() }
        } message: {
            Text("The answer so far is kept in its chat.", bundle: .module)
        }
        .alert(ODLocalizedString("Rename chat"), isPresented: Binding(
            get: { store.renameTarget != nil }, set: { if !$0 { store.renameTarget = nil } })) {
            TextField(ODLocalizedString("Chat name"), text: $store.renameText)
                .accessibilityIdentifier("conversation.rename.field")
            Button(ODLocalizedString("Save")) { store.commitRename() }
            Button(ODLocalizedString("Cancel"), role: .cancel) { store.renameTarget = nil }
        }
        .fullScreenCover(isPresented: $store.voiceSessionPresented) {
            voiceWorkspace
                .environmentObject(store)
                .environment(\.locale, ODLocalization.locale(for: resolvedLanguage))
                .environment(\.layoutDirection, resolvedLanguage.isRightToLeft ? .rightToLeft : .leftToRight)
                .preferredColorScheme(store.appearance.colorScheme)
                .environment(\.odAppearance, store.appearance)
                .interactiveDismissDisabled(store.voiceSessionActive)
        }
    }

    @ViewBuilder private var voiceWorkspace: some View {
        if let voiceContent { voiceContent } else { ODVoiceSessionView() }
    }

    @ViewBuilder private func secondaryWorkspace(_ route: ODSecondaryRoute) -> some View {
        switch route {
        case .imageStudio:
            if let imageContent { imageContent } else { ODImageStudioView() }
        case .device:
            if let deviceContent { deviceContent } else { ODSystemView() }
        case .settings:
            Group {
                if let settingsContent { settingsContent } else { ODSettingsView() }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { ODWorkspaceBottomBar { EmptyView() } }
        }
    }
}

/// Extracted workspace container so per-frame drawer slide updates never invalidate
/// the retained screen stack.
@MainActor
private struct ODPrimaryWorkspace: View {
    @ObservedObject var store: ODStore
    let visited: Set<ODTab>
    let reduceMotion: Bool
    let cameraPreview: AnyView?
    let lensResultContent: ((Binding<Bool>) -> AnyView)?
    let chatContent: AnyView?
    let codingContent: AnyView?
    let imageContent: AnyView?
    let deviceContent: AnyView?
    let apiServerContent: AnyView?
    let classifierContent: AnyView?

    var body: some View {
        // Keep visited screens mounted. The host transcript owns unsent attachments,
        // request lifetime and reading position in @State; a switch would destroy them.
        // The same selection publisher still drives all host camera/audio cleanup.
        ZStack {
            retained(.home) { ODConversationsHome() }
            retained(.chat) {
                if let chatContent { chatContent } else { ODChatView() }
            }
            retained(.code) {
                if let codingContent { codingContent }
            }
            retained(.lens) {
                ODLensView(preview: cameraPreview ?? AnyView(ODCameraPlaceholder()), resultContent: lensResultContent)
            }
            retained(.voice) { ODVoiceLibraryView() }
            retained(.models) { ODModelsView() }
            retained(.classifiers) {
                if let classifierContent { classifierContent }
            }
            retained(.imageStudio) {
                if let imageContent { imageContent } else { ODImageStudioView() }
            }
            retained(.apiServer) {
                if let apiServerContent { apiServerContent }
            }
            retained(.device) {
                if let deviceContent { deviceContent } else { ODSystemView() }
            }
        }
        .accessibilityHidden(store.conversationsPresented)
        .allowsHitTesting(!store.conversationsPresented)
    }

    @ViewBuilder private func retained<Content: View>(_ destination: ODTab, @ViewBuilder content: () -> Content) -> some View {
        if visited.contains(destination) || store.selectedTab == destination {
            content()
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if [.models, .device, .apiServer].contains(destination) {
                        ODWorkspaceBottomBar { EmptyView() }
                    }
                }
                .environment(\.odWorkspaceVisible, store.selectedTab == destination && !store.conversationsPresented && !store.voiceSessionPresented && !store.lensResultPresented && store.secondaryRoute == nil && !store.voiceSessionReturnPending)
                .animation(ODMotion.resolve(ODMotion.fade, reduceMotion: reduceMotion)) { $0.opacity(store.selectedTab == destination ? 1 : 0) }
                .allowsHitTesting(store.selectedTab == destination)
                .accessibilityHidden(store.selectedTab != destination)
                .zIndex(store.selectedTab == destination ? 1 : 0)
        }
    }
}

/// Applies parallax translation and subtle depth reveal to the leading drawer.
/// Reads `motion.progress` inside a leaf `ViewModifier` so `ODConversationDrawer`'s
/// body is never re-evaluated during 120 Hz drags.
/// `offset(x:)` already mirrors in right-to-left layouts, so these offsets are
/// always written as if the drawer were on the left.
private struct ODSidebarSlideModifier: ViewModifier {
    let motion: ODDrawerMotion
    let width: CGFloat
    let pinned: Bool
    let reduceMotion: Bool
    let isOpen: Bool

    func body(content: Content) -> some View {
        let progress = pinned ? 1 : motion.progress
        let clamped = min(1, max(0, progress))
        let visible = pinned || motion.isVisuallyActive || isOpen
        let offsetX: CGFloat = (reduceMotion || pinned) ? 0 : -(1 - clamped) * width * 0.22
        let opacity: Double = pinned ? 1 : reduceMotion ? (isOpen ? 1 : 0) : (visible ? 0.45 + 0.55 * clamped : 0)
        content
            .offset(x: offsetX)
            .opacity(opacity)
    }
}

/// Applies the sliding card offset, continuous edge rounding, OLED hairline and
/// zero-blur edge shadow to the workspace without triggering offscreen shadow
/// passes or invalidating workspace view bodies during drags.
private struct ODWorkspaceSlideModifier: ViewModifier {
    let motion: ODDrawerMotion
    let width: CGFloat
    let pinned: Bool
    let reduceMotion: Bool
    let isOpen: Bool
    let isOLED: Bool
    let isRTL: Bool
    let safeAreaInsets: EdgeInsets

    func body(content: Content) -> some View {
        let progress = pinned ? 0 : motion.progress
        let clamped = min(1, max(0, progress))
        let active = !pinned && !reduceMotion && (motion.isVisuallyActive || isOpen)
        let offsetX: CGFloat = pinned
            ? 0
            : reduceMotion
                ? (isOpen ? width : 0)
                : progress * width
        // Use a constant display corner radius while active so Core Animation never
        // re-tessellates the continuous squircle path on every drag frame; at rest
        // (`!active`) cornerRadius is 0 so the workspace pays zero clipping cost.
        let corner: CGFloat = active ? OnDeviceWorkbench.cardCorner : 0

        content
            .clipShape(ODScreenCardClipShape(cornerRadius: corner, insets: safeAreaInsets, isRTL: isRTL))
            .overlay {
                // Hairline edge only in OLED, where card and drawer are both black.
                if isOLED && active {
                    RoundedRectangle(cornerRadius: OnDeviceWorkbench.cardCorner, style: .continuous)
                        .strokeBorder(ODPalette.line, lineWidth: 1)
                        .ignoresSafeArea(.container)
                        .opacity(clamped)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .leading) {
                // Zero-blur GPU gradient shadow along the leading edge of the sliding
                // card — replaces `.shadow(radius: 30)` which forced a full-screen
                // offscreen render + Gaussian blur pass on every single drag frame.
                if active {
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.16), location: 0),
                            .init(color: .black.opacity(0.05), location: 0.45),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .trailing,
                        endPoint: .leading
                    )
                    .flipsForRightToLeftLayoutDirection(true)
                    .frame(width: 24)
                    .ignoresSafeArea(.container)
                    .offset(x: -24)
                    .opacity(clamped)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .offset(x: offsetX)
    }
}

/// Full-screen continuous rounded rect extending into every safe area so the card's
/// corners sit at the display bezel and never clip a vertical bar (iPhone Duo).
private struct ODScreenCardClipShape: Shape {
    let cornerRadius: CGFloat
    let insets: EdgeInsets
    let isRTL: Bool

    /// The path below is already written for the actual side.
    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }

    func path(in rect: CGRect) -> Path {
        let leftInset = isRTL ? insets.trailing : insets.leading
        let rightInset = isRTL ? insets.leading : insets.trailing
        let expanded = CGRect(
            x: rect.minX - leftInset,
            y: rect.minY - insets.top,
            width: rect.width + leftInset + rightInset,
            height: rect.height + insets.top + insets.bottom
        )
        guard cornerRadius > 0.5 else { return Path(expanded) }
        return Path(roundedRect: expanded, cornerRadius: cornerRadius, style: .continuous)
    }
}

/// Stationary UIKit pan recognizer bridging directly into SwiftUI via iOS 18+'s
/// `UIGestureRecognizerRepresentable`:
/// - Reads translation & velocity in the stationary container's coordinate space
///   (completely eliminating the `.local` offset feedback oscillation).
/// - Rejects non-edge touches at touch-down when closed (0 ms overhead on content).
/// - Arbitrates cleanly against vertical `ScrollView` pans in the open sidebar.
private struct ODDrawerPanGesture: UIGestureRecognizerRepresentable {
    let motion: ODDrawerMotion
    let width: CGFloat
    let direction: CGFloat
    let pinned: Bool
    let reduceMotion: Bool
    let isPresented: Bool
    let commitPresentation: (Bool) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var motion: ODDrawerMotion
        var width: CGFloat
        var direction: CGFloat
        var pinned: Bool
        var reduceMotion: Bool
        var isPresented: Bool
        var commitPresentation: (Bool) -> Void

        init(motion: ODDrawerMotion,
             width: CGFloat,
             direction: CGFloat,
             pinned: Bool,
             reduceMotion: Bool,
             isPresented: Bool,
             commitPresentation: @escaping (Bool) -> Void) {
            self.motion = motion
            self.width = width
            self.direction = direction
            self.pinned = pinned
            self.reduceMotion = reduceMotion
            self.isPresented = isPresented
            self.commitPresentation = commitPresentation
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard !pinned, width > 0, let view = gestureRecognizer.view else { return false }
            // Open or mid-flight drawer: accept drags anywhere on screen so the user
            // can slide left/right smoothly from either the sidebar or the card.
            if isPresented || motion.isVisuallyActive { return true }
            // Closed drawer: only listen inside the leading edge band so taps and
            // horizontal scroll views in the main canvas pay zero latency.
            let x = touch.location(in: view).x
            let edge = ODDrawerPhysics.edgeActivationWidth
            return direction > 0 ? x <= edge : x >= view.bounds.width - edge
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard !pinned, let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else {
                return false
            }
            let velocity = pan.velocity(in: view)
            let horizontal = abs(velocity.x)
            let vertical = abs(velocity.y)
            // Require clearly horizontal intent so vertical scrolling never twitches the drawer.
            guard horizontal > vertical * 1.15, horizontal > 10 else { return false }
            // When fully closed, only begin on an opening swipe.
            if !isPresented && !motion.isVisuallyActive {
                return velocity.x * direction > 0
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Let a pushed NavigationStack's interactive pop edge gesture win when closed.
            !isPresented && !motion.isVisuallyActive && otherGestureRecognizer is UIScreenEdgePanGestureRecognizer
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Arbitrate cleanly against vertical ScrollViews so horizontal drawer swipes
            // on the open sidebar (or from the leading edge when closed) never get stolen
            // by a ScrollView's lower pan hysteresis, while vertical scrolls still begin
            // immediately once `gestureRecognizerShouldBegin` rejects vertical velocity.
            guard let scrollView = otherGestureRecognizer.view as? UIScrollView,
                  otherGestureRecognizer === scrollView.panGestureRecognizer else {
                return false
            }
            let canScrollHorizontally = scrollView.contentSize.width > scrollView.bounds.width + 1
            return !canScrollHorizontally
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(
            motion: motion,
            width: width,
            direction: direction,
            pinned: pinned,
            reduceMotion: reduceMotion,
            isPresented: isPresented,
            commitPresentation: commitPresentation
        )
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let coordinator = context.coordinator
        coordinator.motion = motion
        coordinator.width = width
        coordinator.direction = direction
        coordinator.pinned = pinned
        coordinator.reduceMotion = reduceMotion
        coordinator.isPresented = isPresented
        coordinator.commitPresentation = commitPresentation
        recognizer.isEnabled = !pinned
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        guard let view = recognizer.view else { return }
        let coordinator = context.coordinator
        switch recognizer.state {
        case .began:
            // Zero the initial threshold offset so the drawer never pops 10-12 pt on grab.
            recognizer.setTranslation(.zero, in: view)
            coordinator.motion.beginDrag()
        case .changed:
            let translation = recognizer.translation(in: view).x
            coordinator.motion.updateDrag(
                translation: translation,
                width: coordinator.width,
                direction: coordinator.direction
            )
        case .ended, .cancelled, .failed:
            let velocity = recognizer.state == .ended ? recognizer.velocity(in: view).x : 0
            coordinator.motion.endDrag(
                velocity: velocity,
                width: coordinator.width,
                direction: coordinator.direction,
                reduceMotion: coordinator.reduceMotion,
                commitPresentation: coordinator.commitPresentation
            )
        default:
            break
        }
    }
}

/// The fallback communicates the absent host camera. It never opens a device camera.
private struct ODCameraPlaceholder: View {
    var body: some View {
        ZStack {
            ODPalette.graphite
            VStack(spacing: ODLayout.labelGap) {
                Image(systemName: "camera")
                    .font(.largeTitle.weight(.light))
                Text("Camera preview unavailable", bundle: .module)
                    .font(.headline)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(ODPalette.ivory.opacity(0.7))
            .padding(ODLayout.groupGap)
        }
        .accessibilityElement(children: .combine)
    }
}
