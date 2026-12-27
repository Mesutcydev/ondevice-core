import SwiftUI

private struct ODWorkspaceVisibleKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    public var odWorkspaceVisible: Bool {
        get { self[ODWorkspaceVisibleKey.self] }
        set { self[ODWorkspaceVisibleKey.self] = newValue }
    }
}

private struct ODSidebarPinnedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// True when the sidebar stays beside the workspace, so menu buttons hide.
    public var odSidebarPinned: Bool {
        get { self[ODSidebarPinnedKey.self] }
        set { self[ODSidebarPinnedKey.self] = newValue }
    }
}

/// One bottom-space owner per workspace. The session always precedes that page's
/// composer/action, so keyboard and scroll insets account for the combined height.
public struct ODWorkspaceBottomBar<Content: View>: View {
    @EnvironmentObject private var store: ODStore
    private let backgroundColor: Color?
    private let content: Content
    public init(backgroundColor: Color? = nil, @ViewBuilder content: () -> Content) {
        self.backgroundColor = backgroundColor
        self.content = content()
    }
    public var body: some View {
        VStack(spacing: 0) {
            ODVoiceSessionAccessory()
            content
        }
        .background {
            if let backgroundColor {
                backgroundColor.ignoresSafeArea(edges: .bottom)
            } else {
                ODPageBackground()
            }
        }
    }
}

public struct ODVoiceSessionAccessory: View {
    @EnvironmentObject private var store: ODStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.odWorkspaceVisible) private var workspaceVisible
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var endConfirmationPresented = false
    public init() {}
    /// Animate on the session itself, not on workspace visibility, so switching
    /// workspaces does not replay the entrance.
    private var sessionMinimized: Bool { store.voiceSessionActive && !store.voiceSessionPresented }
    private var micState: String { !store.microphoneEnabled ? "Mic off" : store.microphoneCapturing ? "Mic on" : "Mic paused" }
    public var body: some View {
        VStack(spacing: 0) {
            if workspaceVisible && sessionMinimized { accessory.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(reduceMotion ? ODMotion.fade : ODMotion.standard, value: sessionMinimized)
        .onChange(of: workspaceVisible) { _, visible in
            if !visible { endConfirmationPresented = false }
        }
    }

    @ViewBuilder private var accessory: some View {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: ODLayout.unit))
                : AnyLayout(HStackLayout(spacing: ODLayout.labelGap))
            layout {
                Button {
                    store.returnToVoiceSession()
                } label: {
                    HStack(spacing: ODLayout.labelGap) {
                        Image(systemName: "waveform").accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: ODLayout.unit) {
                            Text("\(Text(verbatim: store.selectedVoice?.name ?? "Voice")) · \(Text(odKey: store.voicePhase.title))", bundle: .module)
                                .font(.subheadline.weight(.semibold))
                            Text("\(Text(odKey: micState)) · \(Text(odKey: store.speakerEnabled ? "Audio on" : "Audio muted"))", bundle: .module)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: ODLayout.minimumHit).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Return to voice conversation", bundle: .module))
                .accessibilityValue(Text("\(store.selectedVoice?.name ?? "Voice"), \(store.voicePhase.title), \(micState), \(store.speakerEnabled ? "Audio on" : "Audio muted")", bundle: .module))
                .accessibilityIdentifier("session.return")
                Button(ODLocalizedString("End"), role: .destructive) { endConfirmationPresented = true }
                    .frame(minWidth: ODLayout.minimumHit, minHeight: ODLayout.minimumHit)
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("End voice conversation", bundle: .module))
                    .accessibilityIdentifier("session.end")
                    .confirmationDialog(ODLocalizedString("End voice conversation?"), isPresented: $endConfirmationPresented, titleVisibility: .visible) {
                        Button(ODLocalizedString("End"), role: .destructive) { store.send(.endVoiceSession) }
                        Button(ODLocalizedString("Keep voice conversation"), role: .cancel) {}
                    }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, ODLayout.pageInset).padding(.vertical, ODLayout.elementGap)
            .background(reduceTransparency ? AnyShapeStyle(ODPalette.surface) : AnyShapeStyle(.regularMaterial), in: RoundedRectangle(cornerRadius: ODLayout.cornerLarge))
            .padding(.horizontal, ODLayout.pageInset).padding(.vertical, ODLayout.elementGap)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("session.accessory")
    }
}
