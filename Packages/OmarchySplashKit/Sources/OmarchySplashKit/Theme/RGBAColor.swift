import SwiftUI

/// Lightweight value-type RGBA color for deterministic, Sendable effect simulation.
public struct RGBAColor: Sendable, Equatable, Hashable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public init(hex: UInt32, alpha: Double = 1.0) {
        let red = Double((hex >> 16) & 0xFF) / 255.0
        let green = Double((hex >> 8) & 0xFF) / 255.0
        let blue = Double(hex & 0xFF) / 255.0
        self.init(r: red, g: green, b: blue, a: alpha)
    }

    public func withAlpha(_ alpha: Double) -> RGBAColor {
        RGBAColor(r: r, g: g, b: b, a: max(0.0, min(1.0, alpha)))
    }

    public func lerp(to other: RGBAColor, t: Double) -> RGBAColor {
        let k = max(0.0, min(1.0, t))
        return RGBAColor(
            r: r + (other.r - r) * k,
            g: g + (other.g - g) * k,
            b: b + (other.b - b) * k,
            a: a + (other.a - a) * k
        )
    }

    public static func sample(_ stops: [RGBAColor], t: Double) -> RGBAColor {
        guard !stops.isEmpty else { return .white }
        if stops.count == 1 { return stops[0] }
        let clamped = max(0.0, min(1.0, t))
        let scaled = clamped * Double(stops.count - 1)
        let idx = Int(scaled.rounded(.down))
        let next = min(stops.count - 1, idx + 1)
        let localT = scaled - Double(idx)
        return stops[idx].lerp(to: stops[next], t: localT)
    }

    public static func sampleCyclic(_ stops: [RGBAColor], t: Double) -> RGBAColor {
        guard !stops.isEmpty else { return .white }
        if stops.count == 1 { return stops[0] }
        let wrapped = t - t.rounded(.down)
        let scaled = wrapped * Double(stops.count)
        let idx = Int(scaled.rounded(.down)) % stops.count
        let next = (idx + 1) % stops.count
        let localT = scaled - scaled.rounded(.down)
        return stops[idx].lerp(to: stops[next], t: localT)
    }

    /// Relative sRGB luminance (WCAG approximation, 0...1).
    public var relativeLuminance: Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    public func contrastRatio(against other: RGBAColor) -> Double {
        let l1 = max(relativeLuminance, other.relativeLuminance)
        let l2 = min(relativeLuminance, other.relativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }

    public var swiftUIColor: Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    public static let black = RGBAColor(hex: 0x000000)
    public static let white = RGBAColor(hex: 0xFFFFFF)
}
