import SwiftUI

/// Color palettes matching the audited Omarchy environment across all 37 effects.
public enum SplashTheme: String, CaseIterable, Identifiable, Sendable, Hashable {
    case vantablack
    case ttfxNeon
    case adaptive

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .vantablack: "Vantablack"
        case .ttfxNeon: "ttfx Neon"
        case .adaptive: "Adaptive"
        }
    }

    public var preferredColorScheme: ColorScheme? {
        switch self {
        case .vantablack, .ttfxNeon: .dark
        case .adaptive: nil
        }
    }

    public func resolve(effect: SplashEffect, colorScheme: ColorScheme) -> ResolvedSplashPalette {
        switch self {
        case .vantablack:
            Self.vantablackPalette(for: effect)
        case .ttfxNeon:
            Self.neonPalette(for: effect)
        case .adaptive:
            Self.adaptivePalette(for: effect, isDark: colorScheme == .dark)
        }
    }

    // Faithful to vantablack-colors.toml (#000000, #FFFFFF, #ECECEC, #CECECE, #B6B6B6, #8D8D8D, #505050, #1A1A1A)
    private static func vantablackPalette(for effect: SplashEffect) -> ResolvedSplashPalette {
        let bg = RGBAColor(hex: 0x000000)
        let dim = RGBAColor(hex: 0x1A1A1A)
        let subtitle = RGBAColor(hex: 0x8D8D8D)
        let core = RGBAColor(hex: 0xFFFFFF)

        let (finals, accents, glow): ([UInt32], [UInt32], Double) = switch effect.category {
        case .featured:
            ([0x9B9B9B, 0xDCDCDC, 0xFFFFFF, 0xB6B6B6], [0x505050, 0x9B9B9B, 0xECECEC, 0xFFFFFF], 0.76)
        case .signature:
            ([0x9E9E9E, 0xE2E2E2, 0xFFFFFF, 0xC4C4C4], [0x484848, 0x949494, 0xE8E8E8, 0xFFFFFF], 0.80)
        case .cyber:
            ([0x8D8D8D, 0xCECECE, 0xFFFFFF], [0x3D3D3D, 0x7A7A7A, 0xD0D0D0, 0xFFFFFF], 0.74)
        case .physics:
            ([0xA4A4A4, 0xE5E5E5, 0xFFFFFF], [0x5C5C5C, 0x9E9E9E, 0xECECEC, 0xFFFFFF], 0.78)
        case .weather:
            ([0x9A9A9A, 0xD6D6D6, 0xFFFFFF], [0x454545, 0x8D8D8D, 0xCECECE, 0xFFFFFF], 0.80)
        case .motion, .all:
            ([0x949494, 0xD8D8D8, 0xFFFFFF, 0xB0B0B0], [0x505050, 0xA4A4A4, 0xECECEC, 0xFFFFFF], 0.68)
        }

        return ResolvedSplashPalette(
            background: bg,
            dimSilhouette: dim,
            finalGradientStops: finals.map { RGBAColor(hex: $0) },
            highlightCore: core,
            accentStops: accents.map { RGBAColor(hex: $0) },
            subtitleColor: subtitle,
            glowBlendOpacity: glow,
            isLightBackground: false
        )
    }

    // Authentic ttfx RGB palettes extracted from audit_results.json and ondevice-effects-sheet.svg
    private static func neonPalette(for effect: SplashEffect) -> ResolvedSplashPalette {
        let bg = RGBAColor(hex: 0x000000)
        let subtitle = RGBAColor(hex: 0x98A2B3)

        func make(
            dimHex: UInt32 = 0x1A1A22,
            final: [UInt32],
            core: UInt32 = 0xFFFFFF,
            accent: [UInt32],
            glow: Double = 0.84
        ) -> ResolvedSplashPalette {
            ResolvedSplashPalette(
                background: bg,
                dimSilhouette: RGBAColor(hex: dimHex),
                finalGradientStops: final.map { RGBAColor(hex: $0) },
                highlightCore: RGBAColor(hex: core),
                accentStops: accent.map { RGBAColor(hex: $0) },
                subtitleColor: subtitle,
                glowBlendOpacity: glow,
                isLightBackground: false
            )
        }

        let cyanFinal: [UInt32] = [0x3677C9, 0x1E99DB, 0x00D1FF, 0x7FE8FF]
        let cyanAccent: [UInt32] = [0x8A008A, 0x2E8BD7, 0x00D1FF, 0x7FE8FF, 0xFFFFFF]

        switch effect {
        // Featured (6)
        case .beams:
            return make(dimHex: 0x1A202C, final: [0x8A008A, 0x5A44AE, 0x2E8BD7, 0x00D1FF, 0x7FE8FF], accent: cyanAccent, glow: 0.88)
        case .burn:
            return make(dimHex: 0x252020, final: [0x15C8EC, 0x3FD2C6, 0x69DCA0, 0x93E67A], core: 0xFFFF7A, accent: [0x510100, 0xC22D05, 0xFE650D, 0xFAAC35, 0xFDD94D, 0xFFFF1C], glow: 0.90)
        case .colorShift:
            return make(final: [0x70369D, 0x486BD2, 0x56998B, 0x79C314], accent: [0xE81416, 0xFFA500, 0xFAEB36, 0x79C314, 0x486BD2, 0x70369D], glow: 0.72)
        case .spotlights:
            return make(dimHex: 0x201824, final: [0xB558F1, 0xD890C0, 0xEBBEB2], core: 0xFFFEBD, accent: [0xD5764C, 0xF0C43A, 0xFFFC28, 0xFFFEBD], glow: 0.85)
        case .waves:
            return make(final: [0x31A0D4, 0x53A2B1, 0x75A48E, 0x97A66B], core: 0xF0FF65, accent: [0x31A0D4, 0x53A2B1, 0x97A66B, 0xFFB102, 0xF0FF65], glow: 0.74)
        case .fireworks:
            return make(final: [0x8A3FFC, 0x2A88D2, 0x00D1FF, 0x73E9E9], core: 0xFED3D8, accent: [0xDE3B56, 0xFC7B8A, 0xFED3D8, 0xFDD94D, 0x00D1FF, 0x73E9E9], glow: 0.90)

        // Originals (10)
        case .sonar:
            return make(dimHex: 0x071A12, final: [0x15803D, 0x22C55E, 0x4ADE80, 0xBBF7D0], core: 0xDCFCE7, accent: [0x052E16, 0x16A34A, 0x4ADE80, 0xDCFCE7], glow: 0.86)
        case .aurora:
            return make(dimHex: 0x091620, final: [0x2DD4BF, 0x38BDF8, 0x818CF8, 0xC084FC], core: 0xE0F2FE, accent: [0x10B981, 0x2DD4BF, 0x38BDF8, 0x8B5CF6, 0xEC4899], glow: 0.88)
        case .prism:
            return make(dimHex: 0x16161C, final: [0xE2E8F0, 0xF8FAFC, 0xFFFFFF], core: 0xFFFFFF, accent: [0xFF3B30, 0x34C759, 0x007AFF], glow: 0.82)
        case .domino:
            return make(dimHex: 0x1D1810, final: [0xF59E0B, 0xFBBF24, 0xFDE68A, 0xFEF3C7], core: 0xFFFBEB, accent: [0xB45309, 0xF59E0B, 0xFDE047, 0xFFFFFF], glow: 0.78)
        case .blueprint:
            return make(dimHex: 0x081529, final: [0x2563EB, 0x3B82F6, 0x60A5FA, 0xDBEAFE], core: 0xFFFFFF, accent: [0x1E3A8A, 0x3B82F6, 0x93C5FD, 0xFFFFFF], glow: 0.76)
        case .solarOrbit:
            return make(dimHex: 0x16121A, final: [0xF59E0B, 0xFBBF24, 0x93C5FD, 0xF8FAFC], core: 0xFEF9C3, accent: [0xEA580C, 0xFBBF24, 0x38BDF8, 0xE0E7FF], glow: 0.88)
        case .pulse:
            return make(dimHex: 0x1F0C12, final: [0xE11D48, 0xF43F5E, 0xFB7185, 0xFFE4E6], core: 0xFFF1F2, accent: [0x881337, 0xF43F5E, 0xFDA4AF, 0xFFFFFF], glow: 0.90)
        case .tetrisDrop:
            return make(dimHex: 0x161120, final: [0x7C3AED, 0xA855F7, 0x38BDF8, 0x2DD4BF], core: 0xFFFFFF, accent: [0x22D3EE, 0xA855F7, 0xFACC15, 0xFB7185, 0x4ADE80], glow: 0.82)
        case .quantumPhase:
            return make(dimHex: 0x0F1124, final: [0x6366F1, 0x818CF8, 0x67E8F9, 0xE0E7FF], core: 0xFFFFFF, accent: [0x4F46E5, 0x818CF8, 0xC084FC, 0x22D3EE], glow: 0.88)
        case .eclipse:
            return make(dimHex: 0x121014, final: [0xFDBA74, 0xFDE68A, 0xFFFBEB, 0xFFFFFF], core: 0xFFFFFF, accent: [0x7C2D12, 0xEA580C, 0xFDBA74, 0xFEF9C3, 0xFFFFFF], glow: 0.94)

        // Cyber (7)
        case .binaryPath:
            return make(dimHex: 0x0A1A0E, final: [0x007500, 0x009E2A, 0x00C853, 0x00E676], core: 0xB9F6CA, accent: [0x004D00, 0x009E2A, 0x00E676, 0xB9F6CA], glow: 0.86)
        case .decrypt:
            return make(dimHex: 0x1F1808, final: [0xE68A00, 0xEDA000, 0xFFC107, 0xFFD54F], core: 0xFFF8E1, accent: [0x7F4F00, 0xD97706, 0xEDA000, 0xFFE082], glow: 0.82)
        case .matrix:
            return make(dimHex: 0x071409, final: [0x2E7D32, 0x43A047, 0x66BB6A, 0xA5D6A7], core: 0xE8F5E9, accent: [0x1B5E20, 0x336B33, 0x4CAF50, 0xB9F6CA], glow: 0.88)
        case .errorCorrect:
            return make(final: cyanFinal, accent: [0xFF1744, 0xFF5252, 0xFFA726, 0x00D1FF], glow: 0.86)
        case .print:
            return make(dimHex: 0x0A1F18, final: [0x00C896, 0x00E6A8, 0x00FFA0, 0x11BCC0], core: 0xE0FFF4, accent: [0x00695C, 0x00FFA0, 0x11BCC0, 0xFFFFFF], glow: 0.78)
        case .synthGrid:
            return make(dimHex: 0x1A0B24, final: [0x3677C9, 0x00D1FF, 0x7FE8FF], core: 0xFFFFFF, accent: [0x9C27B0, 0xE040FB, 0xFF4081, 0x00D1FF], glow: 0.90)
        case .vhsTape:
            return make(dimHex: 0x1C1420, final: [0xB558F1, 0xD890C0, 0xEBBEB2], core: 0xFFFFFF, accent: [0xFF2A6D, 0x05D9E8, 0xD1F7FF, 0xB558F1], glow: 0.86)

        // Physics (8)
        case .blackHole:
            return make(final: cyanFinal, core: 0xFFFFFF, accent: [0x4C1D95, 0x7C3AED, 0xF97316, 0xFDE047, 0x00D1FF], glow: 0.92)
        case .bouncyBalls:
            return make(final: [0x26A69A, 0x43C6AC, 0x58CDA4, 0x68D2A5], accent: [0x43C6AC, 0xFDE047, 0xFB7185, 0x38BDF8], glow: 0.80)
        case .bubbles:
            return make(final: [0x02FF7F, 0x0DEA86, 0x1FDA91, 0x31CA9C], accent: [0x02FF7F, 0x5EEAD4, 0x38BDF8, 0xC4B5FD], glow: 0.82)
        case .crumble:
            return make(final: [0x5CE1FF, 0x69D9E9, 0x76D1D3, 0x83C9BD], accent: [0x475569, 0x94A3B8, 0x5CE1FF, 0xFFFFFF], glow: 0.78)
        case .orbitingVolley:
            return make(final: [0x44D492, 0x4FCD88, 0x5FC984, 0x6FC580], accent: [0xFDE047, 0x44D492, 0x38BDF8, 0xFFFFFF], glow: 0.88)
        case .rings:
            return make(final: [0xB558F1, 0xCE80CE, 0xD890C0, 0xEBBEB2], accent: [0x7C3AED, 0xB558F1, 0xF472B6, 0xFDE047], glow: 0.86)
        case .spray:
            return make(final: cyanFinal, accent: [0x38BDF8, 0x00D1FF, 0x818CF8, 0xF472B6], glow: 0.84)
        case .swarm:
            return make(final: [0x31B900, 0x40BE08, 0x4FC310, 0x5EC818], core: 0xF4FF81, accent: [0x31B900, 0x76FF03, 0xFFEA00, 0xFFFFFF], glow: 0.88)

        // Elements (5)
        case .rain:
            return make(dimHex: 0x0E1624, final: [0x5092FC, 0x57EAF7, 0x5899F9, 0x5AE7F4], accent: [0x1D4ED8, 0x5092FC, 0x57EAF7, 0xE0F2FE], glow: 0.82)
        case .smoke:
            return make(final: cyanFinal, accent: [0x1E293B, 0x475569, 0x94A3B8, 0xE2E8F0], glow: 0.72)
        case .thunderstorm:
            return make(dimHex: 0x0D111C, final: cyanFinal, core: 0xFEF9C3, accent: [0x3B82F6, 0x60A5FA, 0xFDE047, 0xFFFFFF], glow: 0.94)
        case .laserEtch:
            return make(dimHex: 0x0F172A, final: [0x00D1FF, 0x1E9CDE, 0x3082D0, 0x3EDBFF], core: 0xFFFFFF, accent: [0xFF1744, 0xFF9100, 0x00E5FF, 0xFFFFFF], glow: 0.92)
        case .unstable:
            return make(final: cyanFinal, core: 0xFFF3E0, accent: [0xD50000, 0xFF3D00, 0xFF9100, 0xFFD600], glow: 0.90)

        // Kinetic (11)
        case .expand, .highlight, .middleOut, .overflow, .pour, .randomSequence, .slice, .sweep:
            return make(final: cyanFinal, accent: cyanAccent, glow: 0.82)
        case .scattered:
            return make(final: [0xAB9DFF, 0xADADFB, 0xB0C5F5, 0xB2D5F1], accent: [0x7C3AED, 0xAB9DFF, 0xB2D5F1, 0xFFFFFF], glow: 0.80)
        case .slide, .wipe:
            return make(final: [0x97349A, 0xAB2E80, 0xC92559, 0xDD1F3F], accent: [0x97349A, 0xC92559, 0xDD1F3F, 0xFB7185], glow: 0.84)
        }
    }

    private static func adaptivePalette(for effect: SplashEffect, isDark: Bool) -> ResolvedSplashPalette {
        if isDark {
            let bg = RGBAColor(hex: 0x0A0A0C)
            let dim = RGBAColor(hex: 0x1E2028)
            let subtitle = RGBAColor(hex: 0x9094A6)
            return ResolvedSplashPalette(
                background: bg,
                dimSilhouette: dim,
                finalGradientStops: [
                    RGBAColor(hex: 0xB8C1D9),
                    RGBAColor(hex: 0xE5E9F2),
                    RGBAColor(hex: 0xF5F5F7),
                ],
                highlightCore: RGBAColor(hex: 0xFFFFFF),
                accentStops: adaptiveAccents(for: effect, isDark: true),
                subtitleColor: subtitle,
                glowBlendOpacity: 0.65,
                isLightBackground: false
            )
        } else {
            let bg = RGBAColor(hex: 0xFAFAFC)
            let dim = RGBAColor(hex: 0xE1E4EC)
            let subtitle = RGBAColor(hex: 0x5A6070)
            return ResolvedSplashPalette(
                background: bg,
                dimSilhouette: dim,
                finalGradientStops: [
                    RGBAColor(hex: 0x111114),
                    RGBAColor(hex: 0x262936),
                    RGBAColor(hex: 0x3E4663),
                ],
                highlightCore: RGBAColor(hex: 0x1D4ED8),
                accentStops: adaptiveAccents(for: effect, isDark: false),
                subtitleColor: subtitle,
                glowBlendOpacity: 0.22,
                isLightBackground: true
            )
        }
    }

    private static func adaptiveAccents(for effect: SplashEffect, isDark: Bool) -> [RGBAColor] {
        if isDark {
            switch effect.category {
            case .featured:
                return [RGBAColor(hex: effect.accentHex), RGBAColor(hex: 0xCBD5E1), RGBAColor(hex: 0xFFFFFF)]
            case .signature:
                return [RGBAColor(hex: effect.accentHex), RGBAColor(hex: 0xE2E8F0), RGBAColor(hex: 0xFFFFFF)]
            case .cyber:
                return [RGBAColor(hex: effect.accentHex), RGBAColor(hex: 0x93C5FD), RGBAColor(hex: 0xF8FAFC)]
            case .physics:
                return [RGBAColor(hex: effect.accentHex), RGBAColor(hex: 0xA78BFA), RGBAColor(hex: 0xF8FAFC)]
            case .weather:
                return [RGBAColor(hex: effect.accentHex), RGBAColor(hex: 0x67E8F9), RGBAColor(hex: 0xFFFFFF)]
            case .motion, .all:
                return [RGBAColor(hex: 0x64748B), RGBAColor(hex: effect.accentHex), RGBAColor(hex: 0xF5F5F7)]
            }
        } else {
            switch effect.category {
            case .featured:
                return [RGBAColor(hex: 0x4338CA), RGBAColor(hex: 0x0F766E), RGBAColor(hex: 0x0F172A)]
            case .signature:
                return [RGBAColor(hex: 0x1D4ED8), RGBAColor(hex: 0x7C3AED), RGBAColor(hex: 0x0F172A)]
            case .cyber:
                return [RGBAColor(hex: 0x047857), RGBAColor(hex: 0x1D4ED8), RGBAColor(hex: 0x0F172A)]
            case .physics:
                return [RGBAColor(hex: 0x6D28D9), RGBAColor(hex: 0x0284C7), RGBAColor(hex: 0x0F172A)]
            case .weather:
                return [RGBAColor(hex: 0xB45309), RGBAColor(hex: 0x0369A1), RGBAColor(hex: 0x0F172A)]
            case .motion, .all:
                return [RGBAColor(hex: 0x475569), RGBAColor(hex: 0x2563EB), RGBAColor(hex: 0x0F172A)]
            }
        }
    }
}

/// Concrete resolved color ramp for a specific theme, effect, and system appearance.
public struct ResolvedSplashPalette: Sendable, Equatable {
    public let background: RGBAColor
    public let dimSilhouette: RGBAColor
    public let finalGradientStops: [RGBAColor]
    public let highlightCore: RGBAColor
    public let accentStops: [RGBAColor]
    public let subtitleColor: RGBAColor
    public let glowBlendOpacity: Double
    public let isLightBackground: Bool

    public init(
        background: RGBAColor,
        dimSilhouette: RGBAColor,
        finalGradientStops: [RGBAColor],
        highlightCore: RGBAColor,
        accentStops: [RGBAColor],
        subtitleColor: RGBAColor,
        glowBlendOpacity: Double,
        isLightBackground: Bool
    ) {
        self.background = background
        self.dimSilhouette = dimSilhouette
        self.finalGradientStops = finalGradientStops
        self.highlightCore = highlightCore
        self.accentStops = accentStops
        self.subtitleColor = subtitleColor
        self.glowBlendOpacity = glowBlendOpacity
        self.isLightBackground = isLightBackground
    }

    public func finalColor(normalizedX: Double, normalizedY: Double) -> RGBAColor {
        let diag = max(0.0, min(1.0, normalizedX * 0.72 + normalizedY * 0.28))
        return RGBAColor.sample(finalGradientStops, t: diag)
    }
}
