import SwiftUI
import OnDeviceUI

/// New-chat guidance only. Conversation history and navigation live on the main page.
struct ChatThreadEmptyState: View {
    let isFiltering: Bool
    var attachedFilename: String? = nil
    var attachedFileCount: Int = 0
    let modelName: String
    let modelStatus: String
    let loadFailure: String?
    let failureCanRetry: Bool
    let canGenerate: Bool
    let onRetry: () -> Void
    let onSwitchModel: () -> Void
    let onTryAnyway: (() -> Void)?
    var compact: Bool = false
    var onSelectPrompt: ((String) -> Void)? = nil

    private static let starterPrompts: [(label: String, prompt: String, symbol: String)] = [
        ("Summarize notes", "Summarize these notes into three clear priorities:\n\n", "list.bullet.rectangle"),
        ("Review code", "Review this code for bugs, edge cases, and simpler ways to write it:\n\n", "chevron.left.forwardslash.chevron.right"),
        ("Explain simply", "Explain this concept simply with a concrete example: ", "sparkles")
    ]

    private var emptyHelper: String {
        if attachedFileCount > 1 { return "Ask about the attached files." }
        if let attachedFilename, !attachedFilename.isEmpty { return "Ask about \(attachedFilename)." }
        return "Write a message, or attach a file."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? StudioSpacing.m : StudioSpacing.l) {
            if isFiltering {
                ContentUnavailableView.search
            } else {
                ODBrandMark(height: compact ? 18 : 22, motion: .drawOn).foregroundStyle(ODPalette.text)
                Text("New chat").font(.title2.weight(.medium)).foregroundStyle(ODPalette.text)
                Text(emptyHelper).font(.body).foregroundStyle(.secondary)
                if let loadFailure {
                    VStack(alignment: .leading, spacing: StudioSpacing.m) {
                        Text(loadFailure).font(.body).foregroundStyle(.secondary)
                        if failureCanRetry { Button("Try again", action: onRetry).buttonStyle(.glass) }
                        Button("Choose a model", action: onSwitchModel).buttonStyle(.glass)
                        if let onTryAnyway { Button("Review capacity override", action: onTryAnyway).buttonStyle(.glass) }
                    }
                } else {
                    ODGuidanceTipCard(
                        tip: .chat,
                        symbol: "bubble.left.and.bubble.right",
                        title: "Quick tips for Chat",
                        message: "Tap the model name at the top to switch models. Tap + in the message bar to attach photos or files, turn on Thinking, or allow web lookups.",
                        guideTopic: "chat"
                    )
                    if let onSelectPrompt, attachedFileCount == 0 {
                        VStack(alignment: .leading, spacing: ODLayout.elementGap) {
                            Text("Try starting with")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ODPalette.secondary)
                            ForEach(Self.starterPrompts, id: \.label) { item in
                                Button {
                                    onSelectPrompt(String(localized: String.LocalizationValue(item.prompt)))
                                } label: {
                                    HStack(spacing: ODLayout.elementGap) {
                                        Image(systemName: item.symbol)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(ODPalette.secondary)
                                            .frame(width: 20)
                                            .accessibilityHidden(true)
                                        Text(odKey: item.label)
                                            .font(.subheadline)
                                            .foregroundStyle(ODPalette.text)
                                        Spacer(minLength: 0)
                                        Image(systemName: "arrow.up.left")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(ODPalette.secondary)
                                            .accessibilityHidden(true)
                                    }
                                    .padding(.horizontal, ODLayout.labelGap)
                                    .frame(minHeight: ODLayout.minimumHit)
                                    .background(
                                        Color(uiColor: .secondarySystemGroupedBackground),
                                        in: RoundedRectangle(cornerRadius: ODLayout.cornerLarge, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: ODLayout.cornerLarge, style: .continuous)
                                            .stroke(ODPalette.text.opacity(0.06), lineWidth: 0.5)
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("chat.starter.\(item.label)")
                            }
                        }
                    }
                }
                // No "not ready / choose a model" block here: model selection
                // lives in the composer (status strip above + notice in the
                // composer), and a third affordance in the thread read as
                // duplicated chrome (2026-09-21 device report).
            }
        }
        .padding(.horizontal, ODLayout.pageInset)
        .padding(.top, compact ? ODLayout.elementGap : ODLayout.groupGap)
        .padding(.bottom, ODLayout.groupGap)
        .frame(maxWidth: ODLayout.readableMaximumWidth, alignment: .leading)
        .frame(maxWidth: .infinity)
    }
}

/// One-tap resume under a reply that stopped at its token budget. The same
/// glass control as the retry notice, with the follow-up menu's label and
/// symbol, so the two ways to continue read as one command.
struct ChatReplyContinueButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text(odKey: QuickActionKind.continueReply.label)
            } icon: {
                Image(systemName: QuickActionKind.continueReply.systemImage)
            }
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .accessibilityIdentifier("chat.reply.continue")
    }
}

struct ChatReplyFailureNotice: View {
    let detail: String
    let canRetry: Bool
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: StudioSpacing.s) {
            Text("Couldn't finish the reply").font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("chat.reply.failure")
            Text(detail).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Retry response", systemImage: "arrow.clockwise", action: onRetry)
                .buttonStyle(.glass)
                .controlSize(.large)
                .disabled(!canRetry)
                .accessibilityIdentifier("chat.reply.retry")
        }
        .foregroundStyle(ODPalette.text)
    }
}
