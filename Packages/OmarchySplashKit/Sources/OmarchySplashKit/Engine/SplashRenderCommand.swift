import Foundation

/// Geometry primitive emitted by effect evaluators in grid-cell coordinates.
public enum CellShape: Sendable, Equatable {
    /// Standard Omarchy beveled block primitive (`█`, `▀`, `▄`).
    case block(BlockGlyph)
    /// Bottom-aligned vertical bar (0...1 height) used by `waves` (matching `▁▂▃▄▅▆▇█`).
    case verticalBar(Double)
    /// Centered thin horizontal beam segment (0...1 thickness) used by `beams`.
    case horizontalSlice(Double)
    /// 4-bit quadrant mask (bit 0=TL, 1=TR, 2=BL, 3=BR) for `burn` / `crumble` sub-cell embers.
    case quadrant(UInt8)
    /// Rounded spark particle for `fireworks`, `burn`, `spray`, `swarm`, etc.
    case particle(radiusScale: Double)
    /// Hollow circle/ring used by `bubbles`, `blackHole`, `orbitingVolley`, `rings`.
    case ring(radiusScale: Double, lineWidthScale: Double)
    /// Targeting crosshair / grid intersection node used by `synthGrid`, `errorCorrect`, `laserEtch`.
    case crosshair(thickness: Double)
    /// Vector line segment in grid-cell offsets starting at `(x, y)` (for lightning, rain, laser beams).
    case lineSegment(dx: Double, dy: Double, thickness: Double)
    /// Single safe SF Mono ASCII/hex/math glyph (zero `.notdef` tofu boxes).
    case glyphText(String)
    /// Soft radial-gradient puff used by atmospheric effects (`smoke`, `aurora`, `eclipse`).
    case softPuff(radiusScale: Double)
}

/// Pure render command produced for each frame — 100% testable without SwiftUI.
public struct RenderedGlyph: Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let widthScale: Double
    public let heightScale: Double
    public let shape: CellShape
    public let color: RGBAColor
    public let glow: Double

    public init(
        x: Double,
        y: Double,
        widthScale: Double = 1.0,
        heightScale: Double = 1.0,
        shape: CellShape,
        color: RGBAColor,
        glow: Double = 0.0
    ) {
        self.x = x
        self.y = y
        self.widthScale = widthScale
        self.heightScale = heightScale
        self.shape = shape
        self.color = color
        self.glow = max(0.0, min(1.0, glow))
    }
}

/// Shared cubic & smoothstep easing helpers tuned for crisp motion.
enum SplashEasing {
    @inline(__always)
    static func clamp01(_ x: Double) -> Double {
        min(max(x, 0.0), 1.0)
    }

    @inline(__always)
    static func easeOutCubic(_ t: Double) -> Double {
        let u = 1.0 - clamp01(t)
        return 1.0 - u * u * u
    }

    @inline(__always)
    static func easeInCubic(_ t: Double) -> Double {
        let x = clamp01(t)
        return x * x * x
    }

    @inline(__always)
    static func easeInOutCubic(_ t: Double) -> Double {
        let x = clamp01(t)
        if x < 0.5 {
            return 4.0 * x * x * x
        }
        let u = -2.0 * x + 2.0
        return 1.0 - (u * u * u) / 2.0
    }

    @inline(__always)
    static func easeOutQuart(_ t: Double) -> Double {
        let u = 1.0 - clamp01(t)
        return 1.0 - u * u * u * u
    }

    @inline(__always)
    static func easeOutBounce(_ t: Double) -> Double {
        let x = clamp01(t)
        let n1 = 7.5625
        let d1 = 2.75
        if x < 1.0 / d1 {
            return n1 * x * x
        } else if x < 2.0 / d1 {
            let u = x - 1.5 / d1
            return n1 * u * u + 0.75
        } else if x < 2.5 / d1 {
            let u = x - 2.25 / d1
            return n1 * u * u + 0.9375
        } else {
            let u = x - 2.625 / d1
            return n1 * u * u + 0.984375
        }
    }

    @inline(__always)
    static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    @inline(__always)
    static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge1 != edge0 else { return x >= edge1 ? 1.0 : 0.0 }
        let t = clamp01((x - edge0) / (edge1 - edge0))
        return t * t * (3.0 - 2.0 * t)
    }

    @inline(__always)
    static func hash01(_ value: UInt64) -> Double {
        var z = value &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z = z ^ (z >> 31)
        return Double(z >> 11) / Double(1 << 53)
    }
}
