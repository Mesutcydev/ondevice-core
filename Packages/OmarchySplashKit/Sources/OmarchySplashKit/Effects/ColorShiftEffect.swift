import Foundation

/// Full beveled block letters enter swiftly with a diagonal wave, sweep through
/// liquid multi-stop spectrum bands, and decelerate into the resting gradient.
enum ColorShiftEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        var out: [RenderedGlyph] = []
        out.reserveCapacity(scene.grid.cells.count)

        let sweepPhase = SplashEasing.easeOutCubic(p) * 2.15
        let settleMix = SplashEasing.smoothstep(0.68, 0.98, p)
        let travelWave = sin(p * .pi * 2.4) * (1.0 - settleMix)

        for cell in scene.grid.cells {
            let diag = cell.normalizedX * 0.72 + cell.normalizedY * 0.28
            // Fast staggered diagonal entrance starting immediately at p = 0.0
            let enterStart = diag * 0.18
            let enterT = SplashEasing.easeOutCubic((p - enterStart) / 0.14)
            let alpha = 0.22 + 0.78 * enterT

            let bandPos = diag * 1.45 - sweepPhase + travelWave * 0.16
            let shiftingColor = RGBAColor.sampleCyclic(palette.accentStops, t: bandPos)
            let finalColor = palette.finalColor(
                normalizedX: cell.normalizedX,
                normalizedY: cell.normalizedY
            )

            var color = shiftingColor.lerp(to: finalColor, t: settleMix)

            // Crisp specular crest tracking across the letters
            let crestCoord = diag - SplashEasing.easeInOutCubic(min(1.0, p / 0.85)) * 1.35 + 0.2
            let crestDist = abs(crestCoord)
            let crest = crestDist < 0.16 ? pow(1.0 - crestDist / 0.16, 2.0) * (1.0 - settleMix) : 0.0
            color = color.lerp(to: palette.highlightCore, t: crest * 0.55)

            // Very subtle lift scale on entrance only
            let scale = 0.90 + 0.10 * enterT
            let glow = 0.18 + crest * 0.62 + (1.0 - settleMix) * 0.16

            out.append(
                RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    widthScale: scale,
                    heightScale: scale,
                    shape: .block(cell.glyph),
                    color: color.withAlpha(alpha),
                    glow: glow
                )
            )
        }

        return out
    }
}
