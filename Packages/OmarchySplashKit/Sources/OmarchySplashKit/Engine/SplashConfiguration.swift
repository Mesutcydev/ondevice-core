import Foundation

/// Full configuration for rendering and animating a customizable Omarchy block-art splash.
public struct SplashConfiguration: Sendable, Equatable {
    public var text: String
    public var subtitle: String
    public var effect: SplashEffect
    public var theme: SplashTheme
    public var duration: Double
    public var holdDuration: Double
    public var letterSpacing: Int
    public var maxColumnsPerLine: Int?
    public var cellGapRatio: Double
    public var glowIntensity: Double
    public var looping: Bool
    public var seed: UInt64
    public var hapticsEnabled: Bool

    public init(
        text: String = "OnDevice",
        subtitle: String = "",
        effect: SplashEffect = .beams,
        theme: SplashTheme = .vantablack,
        duration: Double = 2.1,
        holdDuration: Double = 0.7,
        letterSpacing: Int = 2,
        maxColumnsPerLine: Int? = 96,
        cellGapRatio: Double = 0.0,
        glowIntensity: Double = 0.42,
        looping: Bool = false,
        seed: UInt64 = 42,
        hapticsEnabled: Bool = true
    ) {
        self.text = text
        self.subtitle = subtitle
        self.effect = effect
        self.theme = theme
        self.duration = min(max(duration, 0.6), 5.0)
        self.holdDuration = min(max(holdDuration, 0.0), 3.0)
        self.letterSpacing = min(max(letterSpacing, 1), 4)
        self.maxColumnsPerLine = maxColumnsPerLine
        self.cellGapRatio = min(max(cellGapRatio, 0.0), 0.22)
        self.glowIntensity = min(max(glowIntensity, 0.0), 1.0)
        self.looping = looping
        self.seed = seed
        self.hapticsEnabled = hapticsEnabled
    }

    /// Generates a copy-ready SwiftUI drop-in snippet reflecting the active configuration.
    public func swiftUISnippet() -> String {
        let escapedText = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let escapedSubtitle = subtitle
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let durationStr = String(format: "%.1f", duration)
        let holdStr = String(format: "%.1f", holdDuration)
        let gapStr = String(format: "%.2f", cellGapRatio)
        let glowStr = String(format: "%.2f", glowIntensity)

        var lines: [String] = [
            "import OmarchySplashKit",
            "",
            "// Drop-in splash overlay on your root view",
            "ContentView()",
            "    .omarchySplashOverlay(",
            "        isPresented: $showSplash,",
            "        configuration: SplashConfiguration(",
            "            text: \"\(escapedText)\",",
        ]
        if !escapedSubtitle.isEmpty {
            lines.append("            subtitle: \"\(escapedSubtitle)\",")
        }
        lines.append("            effect: .\(effect.rawValue),")
        lines.append("            theme: .\(theme.rawValue),")
        lines.append("            duration: \(durationStr),")
        lines.append("            holdDuration: \(holdStr),")
        if cellGapRatio > 0.005 {
            lines.append("            cellGapRatio: \(gapStr),")
        }
        lines.append("            glowIntensity: \(glowStr)")
        if looping {
            lines.append("            // looping: true (disable for cold-launch overlays)")
        }
        lines.append("        )")
        lines.append("    )")
        return lines.joined(separator: "\n")
    }
}
