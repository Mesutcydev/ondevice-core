import Foundation

// MARK: - Sonar
/// Rotating radar sweep arm & expanding concentric ping rings illuminate cells with phosphor persistence.
enum SonarEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let cx = Double(grid.columns) * 0.5
        let cy = Double(grid.rows) * 0.5
        let sweepAngle = p * .pi * 2.4 - .pi * 0.5
        let maxR = hypot(cx, cy * 2.0) * 1.15
        let settleMix = SplashEasing.smoothstep(0.76, 0.95, p)
        let ringFade = 1.0 - SplashEasing.smoothstep(0.78, 0.95, p)

        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 16)

        // Concentric expanding sonar rings
        if ringFade > 0.03 {
            let accent = palette.accentStops.last ?? palette.highlightCore
            for ri in 0..<3 {
                let phase = (p * 1.8 + Double(ri) * 0.33).truncatingRemainder(dividingBy: 1.0)
                let radius = 2.0 + phase * maxR * 0.72
                out.append(RenderedGlyph(
                    x: cx,
                    y: cy,
                    shape: .ring(radiusScale: radius, lineWidthScale: 0.22),
                    color: accent.withAlpha((1.0 - phase) * 0.58 * ringFade),
                    glow: (1.0 - phase) * 0.65 * ringFade
                ))
            }

            // Rotating sweep ray
            let rayLenX = cos(sweepAngle) * maxR * 0.92
            let rayLenY = sin(sweepAngle) * maxR * 0.46
            out.append(RenderedGlyph(
                x: cx,
                y: cy,
                shape: .lineSegment(dx: rayLenX, dy: rayLenY, thickness: 0.24),
                color: palette.highlightCore.withAlpha(0.85 * ringFade),
                glow: 0.95 * ringFade
            ))
        }

        for cell in grid.cells {
            let dx = Double(cell.col) - cx
            let dy = (Double(cell.row) - cy) * 2.0
            let ang = atan2(dy, dx)
            var delta = (sweepAngle - ang).truncatingRemainder(dividingBy: .pi * 2.0)
            if delta < 0 { delta += .pi * 2.0 }

            let phosphor = exp(-delta * 1.55)
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let lit = max(settleMix, min(1.0, phosphor * (p > 0.04 ? 1.0 : 0.6)))
            let col = palette.dimSilhouette.lerp(to: finalColor, t: max(0.22, lit))
                .lerp(to: palette.highlightCore, t: phosphor * 0.55 * (1.0 - settleMix))

            out.append(RenderedGlyph(
                x: Double(cell.col),
                y: Double(cell.row),
                shape: .block(cell.glyph),
                color: col.withAlpha(max(0.28, max(settleMix, 0.28 + 0.72 * lit))),
                glow: 0.14 * settleMix + phosphor * 0.80 * (1.0 - settleMix)
            ))
        }
        return out
    }
}

// MARK: - Aurora
/// Swaying translucent polar light curtains ripple across the block wordmark in luminous bands.
enum AuroraEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let cols = Double(max(1, grid.columns))
        let rows = Double(max(1, grid.rows))
        let curtainFade = 1.0 - SplashEasing.smoothstep(0.76, 0.95, p)
        let settleMix = SplashEasing.smoothstep(0.68, 0.94, p)

        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 24)

        // Atmospheric swaying polar light puffs behind the letters
        if curtainFade > 0.02 {
            let ribbonCount = 16
            for i in 0..<ribbonCount {
                let frac = Double(i) / Double(ribbonCount - 1)
                let wave = sin(frac * 6.5 - p * 5.8) * 1.4
                let x = frac * cols
                let y = rows * 0.42 + wave
                let color = RGBAColor.sampleCyclic(palette.accentStops, t: frac * 1.15 + p * 0.65)
                out.append(RenderedGlyph(
                    x: x,
                    y: y,
                    shape: .softPuff(radiusScale: 6.2 + sin(p * 4.0 + frac * 5.0) * 1.4),
                    color: color.withAlpha(0.32 * curtainFade),
                    glow: 0.65 * curtainFade
                ))
            }
        }

        // Crisp block cells shimmering with aurora bands before settling smoothly
        for cell in grid.cells {
            let nx = cell.normalizedX
            let ny = cell.normalizedY
            let waveA = sin(nx * 9.0 - p * 9.5 + ny * 1.6) * 0.5 + 0.5
            let waveB = cos(nx * 5.5 + p * 7.2 - ny * 2.1) * 0.5 + 0.5
            let shimmer = waveA * 0.6 + waveB * 0.4
            let enter = SplashEasing.easeOutCubic((p - nx * 0.14) / 0.22)
            let bandColor = RGBAColor.sampleCyclic(palette.accentStops, t: nx * 0.9 + shimmer * 0.35 + p * 0.4)
            let finalColor = palette.finalColor(normalizedX: nx, normalizedY: ny)
            let col = bandColor.lerp(to: finalColor, t: settleMix)
                .lerp(to: palette.highlightCore, t: shimmer * 0.28 * (1.0 - settleMix))
            let alpha = max(settleMix, 0.32 + 0.68 * enter)

            out.append(RenderedGlyph(
                x: Double(cell.col),
                y: Double(cell.row),
                shape: .block(cell.glyph),
                color: col.withAlpha(alpha),
                glow: 0.14 + shimmer * 0.58 * (1.0 - settleMix)
            ))
        }
        return out
    }
}

// MARK: - Prism
/// Optical dispersion splits the wordmark into 3 displaced RGB spectral ghosts that converge into razor-sharp lock.
enum PrismEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let settle = SplashEasing.easeInOutCubic(min(1.0, p / 0.88))
        let spread = (1.0 - settle) * 1.0
        let wobble = sin(p * .pi * 2.2) * (1.0 - settle) * 2.4

        let redGhost = palette.accentStops.first ?? RGBAColor(hex: 0xFF3B30)
        let greenGhost = palette.accentStops.dropFirst().first ?? RGBAColor(hex: 0x34C759)
        let blueGhost = palette.accentStops.last ?? RGBAColor(hex: 0x007AFF)

        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count * 3 + 4)

        let ghostAlpha = (1.0 - settle) * 0.72
        if ghostAlpha > 0.03 {
            let offR = -(3.4 + wobble) * spread
            let offG = (0.8 * wobble) * spread
            let offB = (3.4 + wobble) * spread
            let vertR = -0.8 * spread
            let vertB = 0.8 * spread

            for cell in grid.cells {
                out.append(RenderedGlyph(
                    x: Double(cell.col) + offR,
                    y: Double(cell.row) + vertR,
                    shape: .block(cell.glyph),
                    color: redGhost.withAlpha(ghostAlpha),
                    glow: ghostAlpha * 0.75
                ))
                out.append(RenderedGlyph(
                    x: Double(cell.col) + offG,
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: greenGhost.withAlpha(ghostAlpha * 0.85),
                    glow: ghostAlpha * 0.65
                ))
                out.append(RenderedGlyph(
                    x: Double(cell.col) + offB,
                    y: Double(cell.row) + vertB,
                    shape: .block(cell.glyph),
                    color: blueGhost.withAlpha(ghostAlpha),
                    glow: ghostAlpha * 0.75
                ))
            }
        }

        // Primary white/final layer snapping sharply into place
        let snapFlash = exp(-pow((p - 0.84) * 14.0, 2.0)) * 0.75
        let coreAlpha = 0.35 + 0.65 * SplashEasing.smoothstep(0.0, 0.78, p)
        for cell in grid.cells {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            out.append(RenderedGlyph(
                x: Double(cell.col),
                y: Double(cell.row),
                shape: .block(cell.glyph),
                color: finalColor.lerp(to: palette.highlightCore, t: snapFlash).withAlpha(coreAlpha),
                glow: 0.14 + snapFlash * 0.86
            ))
        }

        // Thin optical beam sweeping across right at convergence
        let beamAlpha = (1.0 - SplashEasing.smoothstep(0.70, 0.92, p)) * 0.65
        if beamAlpha > 0.03 {
            let bx = SplashEasing.lerp(-4.0, Double(grid.columns) + 4.0, min(1.0, p / 0.84))
            out.append(RenderedGlyph(
                x: bx,
                y: -2.0,
                shape: .lineSegment(dx: 2.5, dy: Double(grid.rows) + 4.0, thickness: 0.22),
                color: palette.highlightCore.withAlpha(beamAlpha),
                glow: beamAlpha
            ))
        }
        return out
    }
}

// MARK: - Domino
/// Left-to-right 3D-foreshortened cascade tipping squashed tiles upright with subtle spring overshoot.
enum DominoEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        var out: [RenderedGlyph] = []
        out.reserveCapacity(scene.grid.cells.count)

        for cell in scene.grid.cells {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let delay = cell.normalizedX * 0.56 + cell.normalizedY * 0.08
            let k = SplashEasing.clamp01((p - delay) / 0.30)

            let heightScale: Double
            let alpha: Double
            let glow: Double
            let tiltOffset: Double

            if k <= 0.0 {
                // Flat lying edge visible immediately as subtle blueprint
                heightScale = 0.12
                alpha = palette.isLightBackground ? 0.16 : 0.24
                glow = 0.0
                tiltOffset = 0.38
            } else {
                // Smooth damped spring-like rise (0.12 -> 1.09 -> 1.00)
                let overshoot = sin(k * .pi) * (1.0 - k) * 0.16
                let rise = SplashEasing.easeOutQuart(k)
                heightScale = max(0.12, 0.12 + 0.88 * rise + overshoot)
                alpha = max(0.28, min(1.0, 0.28 + 0.72 * SplashEasing.smoothstep(0.0, 0.35, k)))
                tiltOffset = (1.0 - rise) * 0.38
                glow = 0.14 + sin(k * .pi) * 0.76
            }

            let hot = (k > 0.0 && k < 0.95) ? sin(k * .pi) * 0.78 : 0.0
            let col = (k <= 0.0 ? palette.dimSilhouette : finalColor)
                .lerp(to: palette.highlightCore, t: hot)

            out.append(RenderedGlyph(
                x: Double(cell.col),
                y: Double(cell.row) + tiltOffset,
                widthScale: 0.92 + 0.08 * min(1.0, k),
                heightScale: heightScale,
                shape: .block(cell.glyph),
                color: col.withAlpha(alpha),
                glow: glow
            ))
        }
        return out
    }
}

// MARK: - Blueprint
/// CAD drafting guidelines and crosshair registration marks sketch the wordmark frame
/// before crisp illuminated fills sweep in and construction lines fade cleanly away.
enum BlueprintEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let cols = Double(max(1, grid.columns))
        let rows = Double(max(1, grid.rows))
        let drawGuides = SplashEasing.easeOutCubic(min(1.0, p / 0.28))
        let guideFade = 1.0 - SplashEasing.smoothstep(0.66, 0.94, p)
        let guideAlpha = (0.42 + 0.38 * drawGuides) * guideFade
        let guideColor = palette.accentStops.dropFirst().first ?? palette.highlightCore

        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 32)

        // Technical CAD framing lines (baseline, cap height, x-height, outer margins)
        if guideAlpha > 0.02 {
            let hLen = (cols + 4.0) * drawGuides
            let vLen = (rows + 2.0) * drawGuides
            for yLine in [-0.5, 1.5, rows - 0.5] {
                out.append(RenderedGlyph(
                    x: -2.0,
                    y: yLine,
                    shape: .lineSegment(dx: hLen, dy: 0.0, thickness: 0.14),
                    color: guideColor.withAlpha(guideAlpha),
                    glow: 0.48 * guideFade
                ))
            }
            for xLine in [-0.5, cols * 0.5, cols - 0.5] {
                out.append(RenderedGlyph(
                    x: xLine,
                    y: -1.0,
                    shape: .lineSegment(dx: 0.0, dy: vLen, thickness: 0.14),
                    color: guideColor.withAlpha(guideAlpha * 0.8),
                    glow: 0.40 * guideFade
                ))
            }
            // Registration corner crosshairs
            let corners: [(Double, Double)] = [
                (-1.0, -0.5), (cols, -0.5), (-1.0, rows - 0.5), (cols, rows - 0.5),
            ]
            for (cx, cy) in corners {
                out.append(RenderedGlyph(
                    x: cx,
                    y: cy,
                    widthScale: 1.8,
                    heightScale: 1.2,
                    shape: .crosshair(thickness: 0.16),
                    color: palette.highlightCore.withAlpha(guideAlpha),
                    glow: 0.65 * guideFade
                ))
            }
        }

        // Cells first sketch as thin wireframe crosshairs, then fill solidly left-to-right
        let fillSweep = -0.05 + SplashEasing.easeInOutCubic((p - 0.14) / 0.72) * 1.25
        for cell in grid.cells {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let filled = SplashEasing.smoothstep(cell.normalizedX - 0.08, cell.normalizedX + 0.08, fillSweep)

            if filled > 0.02 {
                let flash = sin(filled * .pi) * 0.65
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: finalColor.lerp(to: palette.highlightCore, t: flash).withAlpha(filled),
                    glow: 0.14 + flash * 0.75
                ))
            } else {
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    widthScale: 0.72,
                    heightScale: 0.72,
                    shape: .crosshair(thickness: 0.10),
                    color: guideColor.withAlpha(0.28 * guideFade),
                    glow: 0.0
                ))
            }
        }
        return out
    }
}
