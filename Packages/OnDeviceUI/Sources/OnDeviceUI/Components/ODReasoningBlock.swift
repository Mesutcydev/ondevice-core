import SwiftUI

/// Keeps the transcript's live reasoning tail and ruled disclosure while adding elapsed time.
public struct ODReasoningBlock: View {
    public let content: String
    public let isOpen: Bool
    public let seconds: Int?
    public let startedAt: Date?
    @State private var userExpanded: Bool? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Live reasoning streams open automatically once text arrives, then
    /// collapses into the timed disclosure when the answer starts unless the
    /// user explicitly chose otherwise.
    private var isExpanded: Bool {
        userExpanded ?? (isOpen && !content.isEmpty)
    }

    public init(content: String, isOpen: Bool, seconds: Int? = nil, startedAt: Date? = nil) {
        self.content = content
        self.isOpen = isOpen
        self.seconds = seconds
        self.startedAt = startedAt
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    userExpanded = !isExpanded
                }
            } label: {
                HStack(spacing: ODLayout.elementGap) {
                    if isOpen {
                        if let startedAt {
                            ODTimedActivityLabel(title: "Reasoning…", startedAt: startedAt)
                        } else {
                            HStack(spacing: ODLayout.elementGap) {
                                ODActivityDots()
                                Text("Reasoning…", bundle: .module)
                                    .font(.caption).foregroundStyle(ODPalette.secondary)
                            }
                        }
                    } else {
                        Group {
                            if let seconds { Text("Thought for \(seconds)s", bundle: .module) }
                            else { Text("Thought", bundle: .module) }
                        }
                        .font(.system(.caption, design: .monospaced, weight: .medium))
                        .foregroundStyle(ODPalette.secondary)
                    }
                    if isOpen && !isExpanded {
                        ODStreamingText(content: "", font: .caption, color: ODPalette.secondary)
                            .fixedSize()
                    }
                    Rectangle().fill(ODPalette.line).frame(height: 1).accessibilityHidden(true)
                    Text(isExpanded ? "Hide" : "Show", bundle: .module)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(ODPalette.secondary)
                }
                .padding(.vertical, ODLayout.unit)
                .frame(minHeight: ODLayout.minimumHit)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(odKey: isExpanded ? "Expanded" : "Collapsed"))
            .accessibilityIdentifier("chat.reasoning")

            if isExpanded && isOpen {
                ODStreamingText(content: content, font: .subheadline,
                                color: ODPalette.secondary, lineSpacing: 5)
                    .padding(.leading, ODLayout.labelGap)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(ODPalette.line).frame(width: 2)
                    }
                    .padding(.top, ODLayout.unit)
                    .padding(.bottom, ODLayout.elementGap)
            } else if isExpanded {
                Rectangle().fill(ODPalette.line).frame(height: 1)
                    .padding(.vertical, ODLayout.unit).accessibilityHidden(true)
                reasoningText.textSelection(.enabled)
            }
        }
        .onChange(of: isOpen) { wasOpen, nowOpen in
            if wasOpen && !nowOpen && userExpanded == false {
                userExpanded = nil
            }
        }
    }

    private var reasoningText: some View {
        Text(content)
            .font(.subheadline)
            .foregroundStyle(ODPalette.secondary)
            .lineSpacing(5)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, ODLayout.elementGap)
            .transition(.opacity.combined(with: .move(edge: .top)))
    }
}
