import Foundation

/// Organic ignition spread from 3 deterministic seeds with quadrant embers,
/// rising flame sparks, and smooth cooling into the settled palette.
enum BurnEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 96)

        for (idx, cell) in grid.cells.enumerated() {
            let ignition = scene.burnIgnitionTimes[idx]
            let noise = scene.cellNoise[idx]
            let finalColor = palette.finalColor(
                normalizedX: cell.normalizedX,
                normalizedY: cell.normalizedY
            )
            let dt = p - ignition

            if dt < 0.0 {
                // Dim unlit charcoal blueprint visible from frame 0
                let blueprintAlpha = palette.isLightBackground ? 0.16 : 0.24
                out.append(
                    RenderedGlyph(
                        x: Double(cell.col),
                        y: Double(cell.row),
                        shape: .block(cell.glyph),
                        color: palette.dimSilhouette.withAlpha(blueprintAlpha),
                        glow: 0.0
                    )
                )
            } else if dt < 0.09 {
                // Pre-ignition scorching sub-cell quadrant embers (`▖▙▜▝`)
                let k = dt / 0.09
                let flicker = SplashEasing.hash01(UInt64(idx &* 2654435761) &+ UInt64(p * 30.0))
                let mask: UInt8
                if k < 0.35 {
                    mask = UInt8(1 << Int(flicker * 4.0) % 4)
                } else if k < 0.72 {
                    mask = 0b0101 | UInt8(1 << (Int(flicker * 2.0) * 2 + 1))
                } else {
                    mask = 0b1111
                }
                let flameColor = RGBAColor.sample(palette.accentStops, t: 0.15 + k * 0.65)
                out.append(
                    RenderedGlyph(
                        x: Double(cell.col),
                        y: Double(cell.row),
                        shape: .quadrant(mask),
                        color: flameColor.withAlpha(0.7 + k * 0.3),
                        glow: 0.45 + k * 0.45
                    )
                )
            } else if dt < 0.26 {
                // Peak incandescent blaze fading into cooling ember -> final color
                let k = (dt - 0.09) / 0.17
                let color: RGBAColor
                let glow: Double
                if k < 0.32 {
                    let heat = k / 0.32
                    color = RGBAColor.sample(palette.accentStops, t: 0.65 + heat * 0.35)
                        .lerp(to: palette.highlightCore, t: heat * 0.55)
                    glow = 1.0
                } else {
                    let cool = SplashEasing.easeOutCubic((k - 0.32) / 0.68)
                    let hotColor = RGBAColor.sample(palette.accentStops, t: 0.58)
                    color = hotColor.lerp(to: finalColor, t: cool)
                    glow = (1.0 - cool) * 0.85 + 0.14
                }
                out.append(
                    RenderedGlyph(
                        x: Double(cell.col),
                        y: Double(cell.row),
                        shape: .block(cell.glyph),
                        color: color.withAlpha(1.0),
                        glow: glow
                    )
                )

                // Emit crisp rising embers above the active combustion frontier
                if noise > 0.68 && k < 0.72 {
                    let rise = (k / 0.72) * (1.8 + noise * 2.6)
                    let drift = sin(k * .pi * 2.0 + noise * 12.0) * 0.65
                    let emberAlpha = (1.0 - k / 0.72) * 0.92
                    let emberColor = RGBAColor.sample(palette.accentStops, t: 0.45 + (1.0 - k) * 0.55)
                    out.append(
                        RenderedGlyph(
                            x: Double(cell.col) + drift,
                            y: Double(cell.row) - rise,
                            widthScale: 0.72,
                            heightScale: 0.72,
                            shape: .particle(radiusScale: 0.36 + (1.0 - k) * 0.25),
                            color: emberColor.withAlpha(emberAlpha),
                            glow: emberAlpha * 0.95
                        )
                    )
                }
            } else {
                // Cooled, crisp final block glyph
                let restFade = SplashEasing.smoothstep(0.26, 0.40, dt)
                out.append(
                    RenderedGlyph(
                        x: Double(cell.col),
                        y: Double(cell.row),
                        shape: .block(cell.glyph),
                        color: finalColor.withAlpha(1.0),
                        glow: 0.18 - restFade * 0.04
                    )
                )
            }
        }

        // Subtle final warm shimmer near end
        if p > 0.82 && p < 0.99 {
            let pulse = sin(((p - 0.82) / 0.17) * .pi) * 0.12
            for idx in stride(from: 0, to: out.count, by: 4) where out[idx].glow > 0.05 {
                let g = out[idx]
                out[idx] = RenderedGlyph(
                    x: g.x,
                    y: g.y,
                    widthScale: g.widthScale,
                    heightScale: g.heightScale,
                    shape: g.shape,
                    color: g.color.lerp(to: palette.highlightCore, t: pulse),
                    glow: min(1.0, g.glow + pulse)
                )
            }
        }

        return out
    }
}
