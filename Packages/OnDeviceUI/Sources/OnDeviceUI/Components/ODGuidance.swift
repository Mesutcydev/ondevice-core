import SwiftUI

/// Identifiers for dismissible first-visit guidance cards across every workspace.
/// Dismissals persist in `UserDefaults` via `ODStore` and can be restored from Settings.
public enum ODTipID: String, CaseIterable, Identifiable, Sendable {
    case gettingStarted = "tip.getting_started"
    case chat = "tip.workspace.chat"
    case models = "tip.workspace.models"
    case lens = "tip.workspace.lens"
    case voice = "tip.workspace.voice"
    case imageStudio = "tip.workspace.image_studio"
    case code = "tip.workspace.code"
    case classifiers = "tip.workspace.classifiers"
    case apiServer = "tip.workspace.api_server"
    case device = "tip.workspace.device"

    public var id: String { rawValue }
}

/// A calm, flat, dismissible guidance card matching Token AI's native surface vocabulary.
/// Reading or dismissing guidance never starts a runtime, download, camera, or network call.
@MainActor
public struct ODGuidanceTipCard: View {
    @EnvironmentObject private var store: ODStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var symbolSide: CGFloat = 24

    private let tip: ODTipID
    private let symbol: String
    private let title: String
    private let message: String
    private let highlights: [String]
    private let guideTopic: String?
    private let primaryActionTitle: String?
    private let primaryAction: (() -> Void)?
    private let compact: Bool

    public init(
        tip: ODTipID,
        symbol: String = "lightbulb",
        title: String,
        message: String,
        highlights: [String] = [],
        guideTopic: String? = nil,
        primaryActionTitle: String? = nil,
        primaryAction: (() -> Void)? = nil,
        compact: Bool = false
    ) {
        self.tip = tip
        self.symbol = symbol
        self.title = title
        self.message = message
        self.highlights = highlights
        self.guideTopic = guideTopic
        self.primaryActionTitle = primaryActionTitle
        self.primaryAction = primaryAction
        self.compact = compact
    }

    public var body: some View {
        if store.isTipVisible(tip) {
            VStack(alignment: .leading, spacing: compact ? ODLayout.elementGap : ODLayout.labelGap) {
                HStack(alignment: .top, spacing: ODLayout.labelGap) {
                    // Decoration; the largest text needs the width more.
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: symbol)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ODPalette.text)
                            .frame(width: symbolSide, height: symbolSide)
                            .background(ODPalette.input, in: RoundedRectangle(cornerRadius: ODLayout.cornerSmall, style: .continuous))
                            .accessibilityHidden(true)
                    }

                    VStack(alignment: .leading, spacing: ODLayout.smallGap) {
                        Text(odKey: title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ODPalette.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(odKey: message)
                            .font(.footnote)
                            .foregroundStyle(ODPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        withAnimation(ODMotion.resolve(ODMotion.standard, reduceMotion: reduceMotion)) {
                            store.dismissTip(tip)
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ODPalette.secondary)
                            .frame(width: ODLayout.minimumHit, height: ODLayout.minimumHit)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ODPressButtonStyle())
                    .padding(.top, -ODLayout.elementGap)
                    .padding(.trailing, -ODLayout.elementGap)
                    .accessibilityLabel(Text("Dismiss tip", bundle: .module))
                    .accessibilityIdentifier("guidance.dismiss.\(tip.rawValue)")
                }

                if !highlights.isEmpty {
                    VStack(alignment: .leading, spacing: ODLayout.smallGap) {
                        ForEach(highlights, id: \.self) { item in
                            HStack(alignment: .firstTextBaseline, spacing: ODLayout.elementGap) {
                                // Numbered steps carry their own marker.
                                if item.first?.isNumber != true {
                                    Circle()
                                        .fill(ODPalette.secondary)
                                        .frame(width: 4, height: 4)
                                        .offset(y: -2)
                                        .accessibilityHidden(true)
                                }
                                Text(odKey: item)
                                    .font(.caption)
                                    .foregroundStyle(ODPalette.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                if (primaryActionTitle != nil && primaryAction != nil) || (guideTopic != nil && store.capabilities.canOpenUserGuide) {
                    let actionLayout = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: ODLayout.elementGap))
                        : AnyLayout(HStackLayout(spacing: ODLayout.labelGap))
                    actionLayout {
                        if let primaryActionTitle, let primaryAction {
                            Button(action: primaryAction) {
                                Text(odKey: primaryActionTitle)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(ODPalette.text)
                                    .padding(.horizontal, ODLayout.labelGap)
                                    .frame(minHeight: ODLayout.minimumHit)
                                    .background(ODPalette.input, in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(ODPressButtonStyle())
                            .accessibilityIdentifier("guidance.action.\(tip.rawValue)")
                        }
                        if let guideTopic, store.capabilities.canOpenUserGuide {
                            Button {
                                store.send(.openUserGuide(topic: guideTopic))
                            } label: {
                                HStack(spacing: ODLayout.smallGap) {
                                    Image(systemName: "book.closed")
                                        .font(.caption.weight(.medium))
                                        .accessibilityHidden(true)
                                    Text("Open guide", bundle: .module)
                                        .font(.caption.weight(.medium))
                                }
                                .foregroundStyle(ODPalette.secondary)
                                .frame(minHeight: ODLayout.minimumHit)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(ODPressButtonStyle())
                            .accessibilityIdentifier("guidance.guide.\(tip.rawValue)")
                        }
                        if !dynamicTypeSize.isAccessibilitySize {
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
            .padding(compact ? ODLayout.labelGap : ODLayout.pageInset)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: ODLayout.cornerLarge, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ODLayout.cornerLarge, style: .continuous)
                    .strokeBorder(ODPalette.line, lineWidth: ODLayout.hairline(displayScale: displayScale))
                    .allowsHitTesting(false)
            }
            .transition(.opacity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("guidance.card.\(tip.rawValue)")
        }
    }
}

/// On-demand toolbar help button that jumps directly to a workspace's User Guide chapter.
@MainActor
public struct ODWorkspaceHelpButton: View {
    @EnvironmentObject private var store: ODStore
    private let topic: String
    private let workspaceTitle: String

    public init(topic: String, workspaceTitle: String) {
        self.topic = topic
        self.workspaceTitle = workspaceTitle
    }

    public var body: some View {
        if store.capabilities.canOpenUserGuide {
            Button {
                store.send(.openUserGuide(topic: topic))
            } label: {
                Image(systemName: "questionmark.circle")
                    .frame(minWidth: ODLayout.minimumHit, minHeight: ODLayout.minimumHit)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(odKey: "\(workspaceTitle) guide"))
            .accessibilityIdentifier("guidance.help.\(topic)")
        }
    }
}

/// Live first-run setup checklist shown in Chats until completed and dismissed.
/// Every step reflects real host state from `ODStore` without starting any service.
@MainActor
public struct ODGettingStartedCard: View {
    @EnvironmentObject private var store: ODStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init() {}

    private var hasAssistantModel: Bool {
        store.models.contains { $0.isInstalled && $0.supportedKinds.contains(.language) }
    }

    private var hasLoadedModel: Bool {
        store.isReady || store.loadedModelID != nil
    }

    private var hasConversation: Bool {
        !store.recentConversations.isEmpty
    }

    private var completedCount: Int {
        [hasAssistantModel, hasLoadedModel, hasConversation].filter { $0 }.count
    }

    private var isComplete: Bool { completedCount == 3 }

    public var body: some View {
        if store.isTipVisible(.gettingStarted) {
            VStack(alignment: .leading, spacing: ODLayout.labelGap) {
                HStack(alignment: .top, spacing: ODLayout.elementGap) {
                    VStack(alignment: .leading, spacing: ODLayout.smallGap) {
                        let titleLayout = dynamicTypeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: ODLayout.smallGap))
                            : AnyLayout(HStackLayout(spacing: ODLayout.elementGap))
                        titleLayout {
                            Text(odKey: isComplete ? "You’re ready to go" : "Getting started")
                                .font(.headline)
                                .foregroundStyle(ODPalette.text)
                            Text("\(completedCount) of 3", bundle: .module)
                                .font(.caption.weight(.medium).monospacedDigit())
                                .foregroundStyle(ODPalette.secondary)
                                .padding(.horizontal, ODLayout.elementGap)
                                .padding(.vertical, 2)
                                .background(ODPalette.input, in: Capsule())
                        }
                        Text(odKey: isComplete
                             ? "Your local setup is ready. Open the menu anytime to explore Lens, Voice, Image studio, Code, and more."
                             : "Three quick steps to run your first private chat on this iPhone.")
                            .font(.footnote)
                            .foregroundStyle(ODPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        withAnimation(ODMotion.resolve(ODMotion.standard, reduceMotion: reduceMotion)) {
                            store.dismissTip(.gettingStarted)
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ODPalette.secondary)
                            .frame(width: ODLayout.minimumHit, height: ODLayout.minimumHit)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ODPressButtonStyle())
                    .padding(.top, -ODLayout.elementGap)
                    .padding(.trailing, -ODLayout.elementGap)
                    .accessibilityLabel(Text("Dismiss getting started", bundle: .module))
                    .accessibilityIdentifier("guidance.dismiss.gettingStarted")
                }

                if !isComplete {
                    VStack(spacing: 0) {
                        stepRow(
                            number: 1,
                            title: "Download an Assistant model",
                            detail: hasAssistantModel ? "Installed on this iPhone" : "Browse Discover in Models and pick a size for your device",
                            done: hasAssistantModel,
                            id: "download"
                        ) {
                            store.modelsDiscoverRequested = !hasAssistantModel
                            store.selectedTab = .models
                        }
                        ODHairline().padding(.leading, 36)
                        stepRow(
                            number: 2,
                            title: "Load a model into memory",
                            detail: hasLoadedModel ? "Active and ready to reply" : "Open Models → On device, or pick a model at the top of Chat",
                            done: hasLoadedModel,
                            id: "load"
                        ) {
                            if hasAssistantModel && store.canPerformActions {
                                store.send(.openModelPicker)
                            } else {
                                store.selectedTab = .models
                            }
                        }
                        ODHairline().padding(.leading, 36)
                        stepRow(
                            number: 3,
                            title: "Send your first message",
                            detail: hasConversation ? "Conversation saved locally" : "Start a New chat, type a question, or tap + to attach a file",
                            done: hasConversation,
                            id: "chat"
                        ) {
                            store.selectedTab = .chat
                            store.send(.newConversation)
                        }
                    }
                }

                let footerLayout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: ODLayout.elementGap))
                    : AnyLayout(HStackLayout(spacing: ODLayout.labelGap))
                footerLayout {
                    if store.capabilities.canOpenUserGuide {
                        Button {
                            store.send(.openUserGuide(topic: "first-chat"))
                        } label: {
                            HStack(spacing: ODLayout.smallGap) {
                                Image(systemName: "book.closed")
                                    .font(.caption.weight(.medium))
                                    .accessibilityHidden(true)
                                Text("Read quick-start guide", bundle: .module)
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(ODPalette.text)
                            .padding(.horizontal, ODLayout.labelGap)
                            .frame(minHeight: ODLayout.minimumHit)
                            .background(ODPalette.input, in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(ODPressButtonStyle())
                        .accessibilityIdentifier("guidance.gettingStarted.guide")
                    }
                    if isComplete {
                        Button {
                            withAnimation(ODMotion.resolve(ODMotion.standard, reduceMotion: reduceMotion)) {
                                store.dismissTip(.gettingStarted)
                            }
                        } label: {
                            Text("Hide checklist", bundle: .module)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(ODPalette.secondary)
                                .frame(minHeight: ODLayout.minimumHit)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(ODPressButtonStyle())
                    }
                    if !dynamicTypeSize.isAccessibilitySize {
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(ODLayout.pageInset)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: ODLayout.cornerLarge, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ODLayout.cornerLarge, style: .continuous)
                    .strokeBorder(ODPalette.line, lineWidth: ODLayout.hairline(displayScale: displayScale))
                    .allowsHitTesting(false)
            }
            .transition(.opacity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("guidance.gettingStarted")
        }
    }

    private func stepRow(
        number: Int,
        title: String,
        detail: String,
        done: Bool,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: ODLayout.labelGap) {
                Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle")
                    .font(.body.weight(.medium))
                    .foregroundStyle(done ? ODPalette.text : ODPalette.secondary)
                    .frame(width: 24)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(odKey: title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(done ? ODPalette.secondary : ODPalette.text)
                        .strikethrough(done, color: ODPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(odKey: detail)
                        .font(.caption)
                        .foregroundStyle(ODPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !done {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ODPalette.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, ODLayout.elementGap)
            .frame(minHeight: ODLayout.minimumHit)
            .contentShape(Rectangle())
        }
        .buttonStyle(ODPressButtonStyle())
        .accessibilityAddTraits(done ? .isSelected : [])
        .accessibilityIdentifier("guidance.step.\(id)")
    }
}
