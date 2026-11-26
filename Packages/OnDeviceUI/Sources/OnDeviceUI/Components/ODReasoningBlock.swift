import SwiftUI

/// Keeps the transcript's live reasoning tail and ruled disclosure while adding elapsed time.
public struct ODReasoningBlock: View {
    public let content: String
    public let isOpen: Bool
    public let seconds: Int?
    public let startedAt: Date?
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(content: String, isOpen: Bool, seconds: Int? = nil, startedAt: Date? = nil) {
        self.content = content
        self.isOpen = isOpen
        self.seconds = seconds
        self.startedAt = startedAt
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { expanded.toggle() }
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
                    if isOpen && !expanded {
                        ODStreamingText(content: "", font: .caption, color: ODPalette.secondary)
                            .fixedSize()
                    }
                    Rectangle().fill(ODPalette.line).frame(height: 1).accessibilityHidden(true)
                    Text(expanded ? "Hide" : "Show", bundle: .module)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(ODPalette.secondary)
                }
                .padding(.vertical, ODLayout.unit)
                .frame(minHeight: ODLayout.minimumHit)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(odKey: expanded ? "Expanded" : "Collapsed"))
            .accessibilityIdentifier("chat.reasoning")

            if expanded && isOpen {
                ODStreamingText(content: content, font: .subheadline,
                                color: ODPalette.secondary, lineSpacing: 5)
                    .padding(.top, ODLayout.unit)
                    .padding(.bottom, ODLayout.elementGap)
            } else if expanded {
                Rectangle().fill(ODPalette.line).frame(height: 1)
                    .padding(.vertical, ODLayout.unit).accessibilityHidden(true)
                reasoningText.textSelection(.enabled)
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
