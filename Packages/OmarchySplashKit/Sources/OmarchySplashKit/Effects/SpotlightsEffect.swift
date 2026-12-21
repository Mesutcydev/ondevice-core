import Foundation

/// Three independent overlapping circular stage spotlights orbit smoothly over
/// a shadowed wordmark, then converge and flood the full logo to 100% clarity.
enum SpotlightsEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let w = Double(max(1, grid.columns))
        let h = Double(max(1, grid.rows))
        let aspectY = 2.0 // Cells are twice as tall as wide on screen

        let converge = SplashEasing.easeInOutCubic((p - 0.56) / 0.34)
        let floodMix = SplashEasing.smoothstep(0.76, 0.94, p)
        let floodRadius = w * 0.16 + converge * (w * 0.96)

        // 3 smooth Lissajous/elliptical spotlight paths in grid space
        let orbitT = p * 2.0 * .pi
        let centers: [(x: Double, y: Double, r: Double)] = [
            (
                lerp(w * (0.24 + 0.24 * cos(orbitT * 0.95)), w * 0.50, converge),
                lerp(h * (0.50 + 0.34 * sin(orbitT * 1.45)), h * 0.50, converge),
                floodRadius
            ),
            (
                lerp(w * (0.76 - 0.26 * cos(orbitT * 1.15 + 1.2)), w * 0.50, converge),
                lerp(h * (0.48 + 0.32 * sin(orbitT * 1.25 + 2.1)), h * 0.50, converge),
                floodRadius * 0.92
            ),
            (
                lerp(w * (0.50 + 0.34 * sin(orbitT * 0.85 + 2.6)), w * 0.50, converge),
                lerp(h * (0.50 - 0.30 * cos(orbitT * 1.55 + 0.6)), h * 0.50, converge),
                floodRadius * 0.86
            ),
        ]

        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count)

        let shadowAlpha = palette.isLightBackground ? 0.14 : 0.22

        for cell in grid.cells {
            let cx = Double(cell.col)
            let cy = Double(cell.row)
            let finalColor = palette.finalColor(
                normalizedX: cell.normalizedX,
                normalizedY: cell.normalizedY
            )

            var totalLight = 0.0
            var peakCore = 0.0

            for spot in centers {
                let dx = cx - spot.x
                let dy = (cy - spot.y) * aspectY
                let dist = hypot(dx, dy)
                if dist < spot.r {
                    let norm = dist / spot.r
                    let soft = pow(1.0 - norm * norm, 1.5)
                    totalLight += soft
                    if soft > peakCore { peakCore = soft }
                }
            }

            let lit = max(floodMix, min(1.0, totalLight))
            if lit <= 0.01 {
                out.append(
                    RenderedGlyph(
                        x: cx,
                        y: cy,
                        shape: .block(cell.glyph),
                        color: palette.dimSilhouette.withAlpha(shadowAlpha),
                        glow: 0.0
                    )
                )
            } else {
                // Warm/bright core tint while beams orbit, fading smoothly to 0.0 by p = 0.94
                let warmBeam = RGBAColor.sample(palette.accentStops, t: min(1.0, peakCore * 1.15))
                let beamStrength = 1.0 - SplashEasing.smoothstep(0.56, 0.94, p)
                let baseLit = finalColor.lerp(to: warmBeam, t: peakCore * 0.72 * beamStrength)
                let coreBoost = peakCore > 0.78 ? (peakCore - 0.78) / 0.22 : 0.0
                let colored = baseLit.lerp(to: palette.highlightCore, t: coreBoost * 0.65 * beamStrength)

                let finalBlended = palette.dimSilhouette.withAlpha(shadowAlpha)
                    .lerp(to: colored.withAlpha(1.0), t: SplashEasing.smoothstep(0.0, 0.68, lit))
                let glow = peakCore * (0.48 + 0.42 * beamStrength) * (1.0 - floodMix) + floodMix * 0.14
                let outAlpha = max(floodMix, max(shadowAlpha, lit * 0.88 + 0.12))

                out.append(
                    RenderedGlyph(
                        x: cx,
                        y: cy,
                        shape: .block(cell.glyph),
                        color: finalBlended.withAlpha(outAlpha),
                        glow: glow
                    )
                )
            }
        }

        return out
    }

    @inline(__always)
    private static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }
}
