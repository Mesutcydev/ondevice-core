import SwiftUI
import OnDeviceUI

// MARK: - Shared chrome

private struct ActivityCardChrome<Content: View>: View {
    @Environment(\.koduTheme) private var T
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(StudioSpacing.m)
            .frame(maxWidth: 520, alignment: .leading)
            .glassSurface(.card, cornerRadius: StudioRadius.panel)
            .overlay {
                RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous)
                    .stroke(T.rule, lineWidth: 1)
            }
            .padding(.horizontal, StudioSpacing.l)
            .padding(.vertical, StudioSpacing.xs)
            .accessibilityElement(children: .contain)
    }
}

private struct ActivityCardHeader: View {
    @Environment(\.koduTheme) private var T
    let symbol: String
    let title: String
    let subtitle: String
    var pulsing: Bool = false

    var body: some View {
        HStack(spacing: StudioSpacing.s) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(T.accent)
                .frame(width: 28, height: 28)
                .background(T.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: StudioRadius.glyph, style: .continuous))
                .symbolEffect(.pulse, isActive: pulsing)
            VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(T.ink)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(T.ink3)
            }
            Spacer(minLength: 8)
        }
    }
}

// MARK: - Live status (blends with bubble meta)

struct AssistantLiveStatusRow: View {
    let title: String
    var symbol: String? = nil

    @Environment(\.koduTheme) private var T
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: StudioSpacing.xs) {
            RoundedRectangle(cornerRadius: StudioRadius.glyph, style: .continuous)
                .fill(T.accent)
                .frame(width: 6, height: 6)
                .opacity(reduceMotion ? 0.7 : 0.9)
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(title)
                .font(T.sans(11, .medium))
                .odShimmer()
            Spacer(minLength: 0)
        }
        .foregroundStyle(T.ink3)
        .padding(.horizontal, StudioSpacing.l)
        .padding(.vertical, StudioSpacing.xs)
        .accessibilityLabel(title)
    }
}

// MARK: - Streaming status (kept for call sites that still pass content)

struct AssistantStreamingStatusCard: View {
    let content: String
    let detectedToolName: String?

    private var status: AssistantActivity.Status {
        AssistantActivity.streamingStatus(content: content, detectedToolName: detectedToolName)
    }

    var body: some View {
        AssistantLiveStatusRow(
            title: AssistantActivity.statusTitle(status),
            symbol: {
                switch status {
                case .preparingTool(let name), .runningTool(let name), .awaitingApproval(let name):
                    return AssistantActivity.symbol(forTool: name)
                default:
                    return nil
                }
            }()
        )
    }
}

// MARK: - Running tool

struct AssistantRunningToolCard: View {
    let name: String
    @State private var eventID = UUID()

    var body: some View {
        ODToolPillStrip(events: [.init(id: eventID,
            title: AssistantActivity.statusTitle(.runningTool(name)), status: .running)])
        .padding(.horizontal, ODLayout.pageInset)
        .accessibilityLabel(AssistantActivity.statusTitle(.runningTool(name)))
    }
}

// MARK: - Web / generic approval

struct AssistantApprovalCard: View {
    let toolName: String
    let reason: String
    let detail: String
    let onAllowOnce: () -> Void
    let onAlwaysAllow: (() -> Void)?
    let onDecline: () -> Void

    @Environment(\.koduTheme) private var T

    var body: some View {
        ActivityCardChrome {
            VStack(alignment: .leading, spacing: StudioSpacing.m) {
                ActivityCardHeader(
                    symbol: AssistantActivity.symbol(forTool: toolName),
                    title: AssistantActivity.statusTitle(.awaitingApproval(toolName)),
                    subtitle: "Nothing is sent until you choose"
                )
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(T.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.custom("OpenMono-Regular", size: 13, relativeTo: .footnote))
                    .foregroundStyle(T.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(StudioSpacing.s)
                    .background(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).fill(T.surface))
                    .overlay(
                        RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous)
                            .stroke(T.rule, lineWidth: 0.5)
                    )
                VStack(spacing: StudioSpacing.s) {
                    Button(action: {
                        HapticManager.impact(.medium)
                        onAllowOnce()
                    }) {
                        Text("Allow once")
                            .font(T.mono(13, .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, StudioSpacing.m)
                            .foregroundStyle(T.bg)
                            .background(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).fill(T.ink))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Allow this \(AssistantActivity.displayName(forTool: toolName)) once")

                    if let onAlwaysAllow {
                        Button(action: {
                            HapticManager.impact(.light)
                            onAlwaysAllow()
                        }) {
                            Text("Always allow")
                                .font(T.mono(13, .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, StudioSpacing.m)
                                .foregroundStyle(T.ink)
                                .kGlass(cornerRadius: StudioRadius.tile, fallbackFill: T.surface)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Always allow \(AssistantActivity.displayName(forTool: toolName))")
                    }

                    Button(action: {
                        HapticManager.impact(.light)
                        onDecline()
                    }) {
                        Text("Not now")
                            .font(T.mono(13))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, StudioSpacing.s)
                            .foregroundStyle(T.ink3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Decline and continue offline")
                }
            }
        }
    }
}

// MARK: - File approval

struct AssistantFileApprovalCard: View {
    let prompt: String
    let onChoose: () -> Void
    let onDecline: () -> Void

    @Environment(\.koduTheme) private var T

    var body: some View {
        ActivityCardChrome {
            VStack(alignment: .leading, spacing: StudioSpacing.m) {
                ActivityCardHeader(
                    symbol: "doc.text",
                    title: AssistantActivity.statusTitle(.awaitingApproval("file_read")),
                    subtitle: "The file stays on this device"
                )
                Text(prompt)
                    .font(.footnote)
                    .foregroundStyle(T.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: {
                    HapticManager.impact(.medium)
                    onChoose()
                }) {
                    Text("Choose file")
                        .font(T.mono(13, .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, StudioSpacing.m)
                        .foregroundStyle(T.bg)
                        .background(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).fill(T.ink))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Choose a file for the assistant")

                Button(action: {
                    HapticManager.impact(.light)
                    onDecline()
                }) {
                    Text("Not now")
                        .font(T.mono(13))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, StudioSpacing.s)
                        .foregroundStyle(T.ink3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Decline file access")
            }
        }
    }
}

// MARK: - Image generation

struct AssistantImageGenerationCard: View {
    let status: AssistantActivity.ImageStatus
    let detail: String

    var body: some View {
        ActivityCardChrome {
            VStack(alignment: .leading, spacing: StudioSpacing.s) {
                ActivityCardHeader(
                    symbol: "photo.on.rectangle.angled",
                    title: "Image generation",
                    subtitle: AssistantActivity.imageGenerationSubtitle(status),
                    pulsing: true
                )
                if case .failed = status {
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    // The Image tab's live status: its animated mark and step text.
                    HStack(spacing: ODLayout.elementGap) {
                        ODBrandMark(height: 9, motion: .live)
                        Text(detail.isEmpty ? "Generating…" : detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .accessibilityLabel(AssistantActivity.imageGenerationSubtitle(status))
    }
}

// MARK: - Citations

struct AssistantCitationCard: View {
    let citations: [WebSourceCitation]
    let citedIndices: Set<Int>

    var body: some View {
        let visible = citations.filter { citedIndices.contains($0.index) }
        if !visible.isEmpty {
            ActivityCardChrome {
                VStack(alignment: .leading, spacing: StudioSpacing.s) {
                    ActivityCardHeader(
                        symbol: "quote.opening",
                        title: AssistantActivity.citationTitle(visibleCount: visible.count),
                        subtitle: "Quoted from this turn's web results"
                    )
                    ForEach(visible) { citation in
                        WebSourceRowView(citation: citation)
                    }
                }
            }
            .accessibilityLabel(AssistantActivity.citationTitle(visibleCount: visible.count))
        }
    }
}
