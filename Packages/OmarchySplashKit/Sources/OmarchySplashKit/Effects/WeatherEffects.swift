import Foundation

// MARK: - Rain
/// Diagonal falling rain streaks drop into the wordmark with arrival splash ripples.
enum RainEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 36)

        let rainFade = 1.0 - SplashEasing.smoothstep(0.75, 0.96, p)
        if rainFade > 0.03 {
            let step = max(2, grid.columns / 24)
            let streakColor = palette.accentStops.last ?? palette.highlightCore
            var c = 0
            while c < grid.columns {
                let cn = scene.columnNoise[min(c, scene.columnNoise.count - 1)]
                let y = -3.0 + ((p * 2.4 + cn) .truncatingRemainder(dividingBy: 1.0)) * (Double(grid.rows) + 6.0)
                out.append(RenderedGlyph(
                    x: Double(c),
                    y: y,
                    shape: .lineSegment(dx: -0.6, dy: 2.2, thickness: 0.14),
                    color: streakColor.withAlpha(0.55 * rainFade),
                    glow: 0.42
                ))
                c += step
            }
        }

        for (idx, cell) in grid.cells.enumerated() {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let cn = scene.columnNoise[min(cell.col, scene.columnNoise.count - 1)]
            let start = (1.0 - cell.normalizedY) * 0.22 + cn * 0.30 + scene.cellNoise[idx] * 0.08
            let arrive = min(0.95, start + 0.28)

            if p >= arrive {
                let flash = exp(-(p - arrive) * 14.0)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: finalColor.lerp(to: palette.highlightCore, t: flash * 0.65).withAlpha(1.0),
                    glow: 0.14 + flash * 0.68
                ))
            } else if p >= start {
                let k = SplashEasing.easeInCubic((p - start) / max(0.05, arrive - start))
                let sy = SplashEasing.lerp(-Double(grid.rows) * 0.9, Double(cell.row), k)
                let col = RGBAColor.sample(palette.accentStops, t: 0.45 + k * 0.55)
                out.append(RenderedGlyph(
                    x: Double(cell.col) + (1.0 - k) * 0.9,
                    y: sy,
                    shape: .lineSegment(dx: -0.4, dy: 1.5 * (1.0 - k) + 0.3, thickness: 0.22),
                    color: col.withAlpha(0.92),
                    glow: 0.65
                ))
            }
        }
        return out
    }
}

// MARK: - Smoke
/// Soft billowing smoke puffs curl upward across the logo and part cleanly to unveil it.
enum SmokeEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 24)

        // Underlying wordmark illuminates as smoke clears
        for cell in grid.cells {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let reveal = SplashEasing.smoothstep(0.10 + cell.normalizedX * 0.24, 0.72 + cell.normalizedX * 0.20, p)
            let col = palette.dimSilhouette.lerp(to: finalColor, t: reveal)
            out.append(RenderedGlyph(
                x: Double(cell.col),
                y: Double(cell.row),
                shape: .block(cell.glyph),
                color: col.withAlpha(0.25 + 0.75 * reveal),
                glow: 0.14 * reveal
            ))
        }

        // Soft radial billowing smoke clouds clearing cleanly by p = 0.94
        let smokeFade = 1.0 - SplashEasing.smoothstep(0.42, 0.94, p)
        if smokeFade > 0.03 {
            let puffCount = 24
            for pi in 0..<puffCount {
                let frac = Double(pi) / Double(puffCount - 1)
                let h = SplashEasing.hash01(UInt64(pi &* 7919))
                let px = frac * Double(grid.columns) + sin(p * 4.5 + h * 10.0) * 6.0
                let py = Double(grid.rows) * (0.2 + 0.7 * h) - p * 3.8
                let r = 4.6 + h * 3.8 + p * 1.8
                let tone = RGBAColor.sample(palette.accentStops, t: 0.25 + h * 0.55)
                out.append(RenderedGlyph(
                    x: px,
                    y: py,
                    shape: .softPuff(radiusScale: r),
                    color: tone.withAlpha(smokeFade * (0.58 + h * 0.24)),
                    glow: smokeFade * 0.35
                ))
            }
        }
        return out
    }
}

// MARK: - Thunderstorm
/// Storm rain plus 4 jagged branching lightning bolts striking the letters with brief thunderflashes.
enum ThunderstormEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let strikeTimes: [Double] = [0.02, 0.26, 0.50, 0.72]
        let strikeXs: [Double] = [0.18, 0.44, 0.68, 0.86]
        var flashEnergy = 0.0
        for st in strikeTimes where p >= st && p < st + 0.14 {
            let k = (p - st) / 0.14
            let pulse = (1.0 - k) * (k < 0.25 ? 1.0 : 0.65)
            if pulse > flashEnergy { flashEnergy = pulse }
        }

        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 48)

        // Logo illuminated by storm flashes and final lock
        let baseReveal = SplashEasing.smoothstep(0.52, 0.90, p)
        for cell in grid.cells {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let lit = min(1.0, max(baseReveal, flashEnergy * 0.95))
            let col = palette.dimSilhouette.lerp(to: finalColor, t: lit)
                .lerp(to: palette.highlightCore, t: flashEnergy * 0.45)
            out.append(RenderedGlyph(
                x: Double(cell.col),
                y: Double(cell.row),
                shape: .block(cell.glyph),
                color: col.withAlpha(max(0.24, lit)),
                glow: 0.14 * baseReveal + flashEnergy * 0.82
            ))
        }

        // Light diagonal rain
        let rainFade = 1.0 - SplashEasing.smoothstep(0.76, 0.96, p)
        if rainFade > 0.03 {
            let step = max(3, grid.columns / 18)
            for c in stride(from: 0, to: grid.columns, by: step) {
                let cn = scene.columnNoise[min(c, scene.columnNoise.count - 1)]
                let y = -2.5 + ((p * 2.8 + cn).truncatingRemainder(dividingBy: 1.0)) * (Double(grid.rows) + 5.0)
                out.append(RenderedGlyph(
                    x: Double(c),
                    y: y,
                    shape: .lineSegment(dx: -0.7, dy: 2.0, thickness: 0.12),
                    color: (palette.accentStops.first ?? palette.highlightCore).withAlpha(0.45 * rainFade),
                    glow: 0.25
                ))
            }
        }

        // Jagged lightning bolt segments during active strikes
        for (si, st) in strikeTimes.enumerated() where p >= st && p < st + 0.14 {
            let k = (p - st) / 0.14
            let boltAlpha = (1.0 - k)
            let boltColor = palette.highlightCore.lerp(to: palette.accentStops.last ?? palette.highlightCore, t: k * 0.4)
            var bx = Double(grid.columns) * strikeXs[si]
            var by = -3.0
            let segs = 7
            let stepY = (Double(grid.rows) + 5.0) / Double(segs)
            for s in 0..<segs {
                let jitter = (SplashEasing.hash01(UInt64(si &* 131 + s &* 31)) - 0.5) * 6.5
                let nx = bx + jitter
                let ny = by + stepY
                out.append(RenderedGlyph(
                    x: bx,
                    y: by,
                    shape: .lineSegment(dx: nx - bx, dy: ny - by, thickness: 0.34),
                    color: boltColor.withAlpha(boltAlpha),
                    glow: 1.0
                ))
                // Short side branch
                if s == 2 || s == 4 {
                    let bdx = jitter > 0 ? -4.5 : 4.5
                    out.append(RenderedGlyph(
                        x: nx,
                        y: ny,
                        shape: .lineSegment(dx: bdx, dy: stepY * 1.15, thickness: 0.18),
                        color: boltColor.withAlpha(boltAlpha * 0.72),
                        glow: 0.85
                    ))
                }
                bx = nx
                by = ny
            }
        }
        return out
    }
}

// MARK: - LaserEtch
/// Precision laser beam sweeps from top-center to an active focal point, engraving
/// cells permanently into place with glowing sparks.
enum LaserEtchEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let emitterX = Double(grid.columns) * 0.5
        let emitterY = -5.5
        let order = scene.etchOrder
        let etchCount = min(order.count, max(1, Int((p / 0.88) * Double(order.count))))
        let focalCell = grid.cells[order[min(order.count - 1, max(0, etchCount - 1))]]
        let laserFade = 1.0 - SplashEasing.smoothstep(0.84, 0.95, p)
        let laserColor = palette.accentStops.first ?? RGBAColor(hex: 0xFF1744)

        var out: [RenderedGlyph] = []
        out.reserveCapacity(order.count + 12)

        for (i, cellIdx) in order.enumerated() {
            let cell = grid.cells[cellIdx]
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            if i < etchCount {
                let recency = Double(etchCount - i)
                let hot = p < 0.92 && recency < 10.0 ? (1.0 - recency / 10.0) : 0.0
                let col = finalColor.lerp(to: palette.highlightCore, t: hot * 0.88)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: col.withAlpha(1.0),
                    glow: 0.14 + hot * 0.86
                ))
            } else {
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: palette.dimSilhouette.withAlpha(palette.isLightBackground ? 0.08 : 0.14),
                    glow: 0.0
                ))
            }
        }

        if laserFade > 0.03 {
            let fx = Double(focalCell.col)
            let fy = Double(focalCell.row)
            out.append(RenderedGlyph(
                x: emitterX,
                y: emitterY,
                shape: .lineSegment(dx: fx - emitterX, dy: fy - emitterY, thickness: 0.24),
                color: laserColor.withAlpha(laserFade * 0.92),
                glow: 1.0
            ))
            out.append(RenderedGlyph(
                x: fx,
                y: fy,
                widthScale: 1.8,
                heightScale: 1.2,
                shape: .crosshair(thickness: 0.16),
                color: palette.highlightCore.withAlpha(laserFade),
                glow: 1.0
            ))
            // Tiny hot sparks radiating off focal point
            for s in 0..<5 {
                let ang = Double(s) * 1.25 + p * 30.0
                out.append(RenderedGlyph(
                    x: fx + cos(ang) * 1.6,
                    y: fy + sin(ang) * 0.9,
                    shape: .particle(radiusScale: 0.34),
                    color: palette.highlightCore.withAlpha(laserFade * 0.88),
                    glow: 0.95
                ))
            }
        }
        return out
    }
}

// MARK: - Unstable
/// Assembled cells vibrate with escalating jitter while overheating, explode outward,
/// then snap smoothly back into calm equilibrium.
enum UnstableEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let cx = Double(grid.columns) * 0.5
        let cy = Double(grid.rows) * 0.5
        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count)

        for (idx, cell) in grid.cells.enumerated() {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let noise = scene.cellNoise[idx]
            let tx = Double(cell.col)
            let ty = Double(cell.row)

            if p < 0.36 {
                let heat = p / 0.36
                let amp = heat * heat * 0.95
                let jx = sin(p * 110.0 + noise * 40.0) * amp
                let jy = cos(p * 95.0 + noise * 27.0) * amp * 0.65
                let col = finalColor.lerp(to: RGBAColor.sample(palette.accentStops, t: heat), t: heat)
                out.append(RenderedGlyph(
                    x: tx + jx,
                    y: ty + jy,
                    shape: .block(cell.glyph),
                    color: col.withAlpha(1.0),
                    glow: 0.2 + heat * 0.78
                ))
            } else if p < 0.62 {
                let k = SplashEasing.easeOutQuart((p - 0.36) / 0.26)
                let dx = tx - cx
                let dy = ty - cy
                let dist = max(1.0, hypot(dx, dy))
                let blast = (12.0 + noise * 14.0) * k
                let ex = tx + (dx / dist) * blast
                let ey = ty + (dy / dist) * blast * 0.55
                let col = RGBAColor.sample(palette.accentStops, t: 1.0 - k * 0.5)
                out.append(RenderedGlyph(
                    x: ex,
                    y: ey,
                    shape: k > 0.35 ? .particle(radiusScale: 0.56) : .block(cell.glyph),
                    color: col.withAlpha(1.0),
                    glow: 0.95
                ))
            } else {
                let k = SplashEasing.easeInOutCubic((p - 0.62) / 0.35)
                let dx = tx - cx
                let dy = ty - cy
                let dist = max(1.0, hypot(dx, dy))
                let blast = (12.0 + noise * 14.0)
                let ex = tx + (dx / dist) * blast
                let ey = ty + (dy / dist) * blast * 0.55
                let x = SplashEasing.lerp(ex, tx, k)
                let y = SplashEasing.lerp(ey, ty, k)
                let col = (palette.accentStops.last ?? finalColor).lerp(to: finalColor, t: k)
                out.append(RenderedGlyph(
                    x: x,
                    y: y,
                    shape: k > 0.55 ? .block(cell.glyph) : .particle(radiusScale: 0.56),
                    color: col.withAlpha(1.0),
                    glow: 0.14 + (1.0 - k) * 0.75
                ))
            }
        }
        return out
    }
}
