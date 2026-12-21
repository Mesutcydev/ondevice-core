import Foundation

/// Crossed horizontal & vertical laser beams sweep across the grid, lighting cells
/// hot-white before cooling into the settled gradient with a crisp diagonal sheen.
enum BeamsEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let cols = Double(max(1, grid.columns))
        let rows = Double(max(1, grid.rows))
        let marginX = max(8.0, cols * 0.12)

        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 160)

        let sheenCenter = (p - 0.70) / 0.28 // 0...1 during final diagonal sheen

        // 1. Logo cells illuminated as row/col beams cross them
        for (idx, cell) in grid.cells.enumerated() {
            let baseColor = palette.finalColor(
                normalizedX: cell.normalizedX,
                normalizedY: cell.normalizedY
            )
            let noise = scene.cellNoise[idx]

            // O(1) hit-time lookup from the corresponding row beam
            var hitTime = 0.72
            if cell.row < scene.rowBeamByRow.count, let beam = scene.rowBeamByRow[cell.row] {
                let travelFrac = beam.fromLeft
                    ? (Double(cell.col) + marginX) / (cols + marginX * 2.0)
                    : (cols + marginX - Double(cell.col)) / (cols + marginX * 2.0)
                let tRow = beam.startTime + beam.duration * travelFrac
                if tRow < hitTime { hitTime = tRow }
            }
            // Or nearest vertical column beam
            let tCol = scene.colBeamActivationTime[min(cell.col, scene.colBeamActivationTime.count - 1)] * 0.88 + noise * 0.06
            let activate = min(hitTime, tCol) * 0.82

            if p < activate {
                // Dim architectural silhouette so the grid is subtly legible from frame 1
                let introAlpha = palette.isLightBackground ? 0.14 : 0.22
                out.append(
                    RenderedGlyph(
                        x: Double(cell.col),
                        y: Double(cell.row),
                        shape: .block(cell.glyph),
                        color: palette.dimSilhouette.withAlpha(introAlpha),
                        glow: 0.0
                    )
                )
            } else {
                let elapsed = p - activate
                let flash = exp(-elapsed * 12.0)
                var color = baseColor.lerp(to: palette.highlightCore, t: flash * 0.90 * (1.0 - SplashEasing.smoothstep(0.88, 0.96, p)))
                var glow = flash * 0.95 + 0.14

                // Crisp final diagonal sheen sweep (0.68...0.95)
                if sheenCenter > -0.15 && sheenCenter < 1.25 {
                    let diag = cell.normalizedX * 0.78 + cell.normalizedY * 0.22
                    let dist = abs(diag - sheenCenter)
                    if dist < 0.12 {
                        let sheen = pow(1.0 - dist / 0.12, 2.0) * (1.0 - SplashEasing.smoothstep(0.90, 0.97, p))
                        color = color.lerp(to: palette.highlightCore, t: sheen * 0.78)
                        glow = max(glow, sheen * 0.9)
                    }
                }

                // Guarantee settled alpha smoothly ramps to 1.0 well before p = 0.98
                let settleAlpha = max(SplashEasing.smoothstep(0.0, 0.04, elapsed), SplashEasing.smoothstep(0.85, 0.95, p))
                out.append(
                    RenderedGlyph(
                        x: Double(cell.col),
                        y: Double(cell.row),
                        shape: .block(cell.glyph),
                        color: color.withAlpha(max(0.88, settleAlpha)),
                        glow: glow
                    )
                )
            }
        }

        // 2. Horizontal row beam streaks (active immediately at p = 0.02!)
        for beam in scene.rowBeams {
            let localT = (p - beam.startTime) / beam.duration
            guard localT >= -0.04 && localT <= 1.18 else { continue }
            let eased = SplashEasing.easeOutCubic(max(0.0, min(1.0, localT)))
            let headX: Double
            let dir: Double
            if beam.fromLeft {
                headX = -marginX + (cols + marginX * 2.0) * eased
                dir = 1.0
            } else {
                headX = (cols + marginX) - (cols + marginX * 2.0) * eased
                dir = -1.0
            }

            let trailLen = 14.0
            let step = 2.0
            var offset = 0.0
            while offset <= trailLen {
                let bx = headX - dir * offset
                if bx >= -3.0 && bx <= cols + 2.0 {
                    let frac = offset / trailLen
                    let fadeOut = localT > 1.0 ? max(0.0, 1.0 - (localT - 1.0) / 0.18) : 1.0
                    let alpha = (1.0 - frac * 0.88) * fadeOut
                    if alpha > 0.04 {
                        let color = offset < 1.5
                            ? palette.highlightCore
                            : RGBAColor.sample(palette.accentStops, t: 1.0 - frac)
                        let thickness = offset < 1.5 ? 0.24 : max(0.08, 0.18 * (1.0 - frac))
                        out.append(
                            RenderedGlyph(
                                x: bx,
                                y: Double(beam.row),
                                widthScale: offset < 1.5 ? 1.6 : 2.1,
                                heightScale: 1.0,
                                shape: .horizontalSlice(thickness),
                                color: color.withAlpha(alpha),
                                glow: offset < 3.5 ? alpha : alpha * 0.45
                            )
                        )
                    }
                }
                offset += step
            }
        }

        // 3. Vertical column beam streaks slicing across the logo height
        let vMargin = max(3.5, rows * 0.55)
        for beam in scene.colBeams {
            let localT = (p - beam.startTime) / beam.duration
            guard localT >= 0.0 && localT <= 1.22 else { continue }
            let eased = SplashEasing.easeInOutCubic(min(1.0, localT))
            let headY: Double
            let dir: Double
            if beam.fromTop {
                headY = -vMargin + (rows + vMargin * 2.0) * eased
                dir = 1.0
            } else {
                headY = (rows + vMargin) - (rows + vMargin * 2.0) * eased
                dir = -1.0
            }

            let trailLen = 8.0
            var offset = 0.0
            while offset <= trailLen {
                let by = headY - dir * offset
                if by >= -vMargin && by <= rows + vMargin {
                    let frac = offset / trailLen
                    let fadeOut = localT > 1.0 ? max(0.0, 1.0 - (localT - 1.0) / 0.22) : 1.0
                    let alpha = (1.0 - frac * 0.90) * fadeOut
                    if alpha > 0.05 {
                        let color = offset < 1.0
                            ? palette.highlightCore
                            : RGBAColor.sample(palette.accentStops, t: 1.0 - frac)
                        let width = offset < 1.0 ? 0.36 : max(0.14, 0.28 * (1.0 - frac))
                        out.append(
                            RenderedGlyph(
                                x: Double(beam.col),
                                y: by,
                                widthScale: width,
                                heightScale: 1.15,
                                shape: .block(.full),
                                color: color.withAlpha(alpha),
                                glow: offset < 2.2 ? alpha : alpha * 0.5
                            )
                        )
                    }
                }
                offset += 0.85
            }
        }

        // Guarantee an immediate visible opening spark at p = 0.02 if row beams haven't crossed grid yet
        if p < 0.08 {
            let lead = Double(grid.columns) * (0.12 + p * 2.5)
            out.append(
                RenderedGlyph(
                    x: lead,
                    y: Double(grid.rows) * 0.5,
                    widthScale: 2.2,
                    heightScale: 1.0,
                    shape: .horizontalSlice(0.28),
                    color: palette.highlightCore.withAlpha(0.95),
                    glow: 1.0
                )
            )
        }

        return out
    }
}
