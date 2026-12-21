import Foundation

// MARK: - Expand
/// Snappy radial bloom expanding outward from center with ease-out-quart deceleration.
enum ExpandEffect {
    static func evaluate(scene: SplashScene, progress p: Double, palette: ResolvedSplashPalette) -> [RenderedGlyph] {
        let cx = Double(scene.grid.columns) * 0.5
        let cy = Double(scene.grid.rows) * 0.5
        let k = SplashEasing.easeOutQuart(min(1.0, p / 0.92))
        let alpha = 0.25 + 0.75 * SplashEasing.smoothstep(0.0, 0.22, p)
        let flash = exp(-p * 5.0)
        return scene.grid.cells.map { cell in
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let x = SplashEasing.lerp(cx, Double(cell.col), 0.18 + 0.82 * k)
            let y = SplashEasing.lerp(cy, Double(cell.row), 0.18 + 0.82 * k)
            return RenderedGlyph(
                x: x,
                y: y,
                shape: .block(cell.glyph),
                color: finalColor.lerp(to: palette.highlightCore, t: flash * 0.55).withAlpha(alpha),
                glow: 0.14 + flash * 0.65
            )
        }
    }
}

// MARK: - Highlight
/// Dual sweeping diagonal specular light bands gliding gracefully across the wordmark.
enum HighlightEffect {
    static func evaluate(scene: SplashScene, progress p: Double, palette: ResolvedSplashPalette) -> [RenderedGlyph] {
        let band1 = -0.2 + SplashEasing.easeInOutCubic(min(1.0, p / 0.72)) * 1.45
        let band2 = -0.25 + SplashEasing.easeInOutCubic(max(0.0, (p - 0.24) / 0.72)) * 1.45
        let reveal = SplashEasing.smoothstep(0.0, 0.18, p)
        return scene.grid.cells.map { cell in
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let diag = cell.normalizedX * 0.76 + cell.normalizedY * 0.24
            let d1 = abs(diag - band1)
            let d2 = abs(diag - band2)
            let s1 = d1 < 0.15 ? pow(1.0 - d1 / 0.15, 2.0) : 0.0
            let s2 = d2 < 0.12 ? pow(1.0 - d2 / 0.12, 2.0) : 0.0
            let spec = min(1.0, max(s1, s2 * 0.85))
            let base = palette.dimSilhouette.lerp(to: finalColor, t: 0.35 + 0.65 * reveal)
            return RenderedGlyph(
                x: Double(cell.col),
                y: Double(cell.row),
                shape: .block(cell.glyph),
                color: base.lerp(to: palette.highlightCore, t: spec * 0.85).withAlpha(0.35 + 0.65 * reveal),
                glow: 0.14 + spec * 0.86
            )
        }
    }
}

// MARK: - MiddleOut
/// Two-stage reveal: vertical center spine unfolds first, then fans horizontally left and right.
enum MiddleOutEffect {
    static func evaluate(scene: SplashScene, progress p: Double, palette: ResolvedSplashPalette) -> [RenderedGlyph] {
        let cx = Double(scene.grid.columns) * 0.5
        let cy = Double(scene.grid.rows) * 0.5
        let stage1 = SplashEasing.easeOutCubic(min(1.0, p / 0.38))
        let stage2 = SplashEasing.easeOutQuart(max(0.0, (p - 0.32) / 0.64))
        return scene.grid.cells.map { cell in
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let x = SplashEasing.lerp(cx, Double(cell.col), 0.05 + 0.95 * stage2)
            let y = SplashEasing.lerp(cy, Double(cell.row), 0.25 + 0.75 * stage1)
            let flash = (1.0 - stage2) * 0.55
            return RenderedGlyph(
                x: x,
                y: y,
                shape: .block(cell.glyph),
                color: finalColor.lerp(to: palette.highlightCore, t: flash).withAlpha(0.35 + 0.65 * stage1),
                glow: 0.14 + flash * 0.78
            )
        }
    }
}

// MARK: - Overflow
/// Rapid upward terminal scroll of vibrant displaced echo rows locking cleanly onto center.
enum OverflowEffect {
    static func evaluate(scene: SplashScene, progress p: Double, palette: ResolvedSplashPalette) -> [RenderedGlyph] {
        let rows = Double(max(1, scene.grid.rows))
        let scroll = (1.0 - SplashEasing.easeOutQuart(min(1.0, p / 0.92))) * (rows * 2.2)
        var out: [RenderedGlyph] = []
        out.reserveCapacity(scene.grid.cells.count * 2)
        let echoFade = max(0.0, 1.0 - p * 1.45)

        if echoFade > 0.04 {
            for (idx, cell) in scene.grid.cells.enumerated() where idx % 2 == 0 {
                let echoY = Double(cell.row) + scroll - rows * 1.1
                let accent = RGBAColor.sampleCyclic(palette.accentStops, t: cell.normalizedX + p)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: echoY,
                    shape: .block(cell.glyph),
                    color: accent.withAlpha(echoFade * 0.45),
                    glow: echoFade * 0.4
                ))
            }
        }

        for cell in scene.grid.cells {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            out.append(RenderedGlyph(
                x: Double(cell.col),
                y: Double(cell.row) + scroll,
                shape: .block(cell.glyph),
                color: finalColor.lerp(to: palette.highlightCore, t: echoFade * 0.35).withAlpha(1.0),
                glow: 0.14 + echoFade * 0.55
            ))
        }
        return out
    }
}

// MARK: - Pour
/// Staggered column-by-column vertical waterfall pour from the top edge into lock.
enum PourEffect {
    static func evaluate(scene: SplashScene, progress p: Double, palette: ResolvedSplashPalette) -> [RenderedGlyph] {
        let dropH = Double(scene.grid.rows) + 4.5
        return scene.grid.cells.map { cell in
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let delay = cell.normalizedX * 0.42 + (1.0 - cell.normalizedY) * 0.10
            let localT = SplashEasing.clamp01((p - delay) / max(0.20, 0.92 - delay))
            let eased = SplashEasing.easeOutQuart(localT)
            let y = SplashEasing.lerp(Double(cell.row) - dropH, Double(cell.row), eased)
            let trail = (1.0 - eased) * 0.65
            let alpha = max(0.18, SplashEasing.smoothstep(0.0, 0.08, p + (1.0 - cell.normalizedX) * 0.08))
            return RenderedGlyph(
                x: Double(cell.col),
                y: y,
                shape: .block(cell.glyph),
                color: finalColor.lerp(to: palette.highlightCore, t: trail * 0.5).withAlpha(alpha),
                glow: 0.14 + trail * 0.72
            )
        }
    }
}

// MARK: - RandomSequence
/// Deterministic shuffled cell pop-in with bright arrival flash.
enum RandomSequenceEffect {
    static func evaluate(scene: SplashScene, progress p: Double, palette: ResolvedSplashPalette) -> [RenderedGlyph] {
        var out: [RenderedGlyph] = []
        out.reserveCapacity(scene.grid.cells.count)
        for (idx, cell) in scene.grid.cells.enumerated() {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let appear = scene.shuffledCellRank[idx] * 0.72
            if p >= appear {
                let dt = p - appear
                let pop = SplashEasing.easeOutCubic(dt / 0.14)
                let flash = exp(-dt * 12.0)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    widthScale: 0.6 + 0.4 * pop,
                    heightScale: 0.6 + 0.4 * pop,
                    shape: .block(cell.glyph),
                    color: finalColor.lerp(to: palette.highlightCore, t: flash * 0.85).withAlpha(max(0.2, pop)),
                    glow: 0.14 + flash * 0.82
                ))
            } else {
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: palette.dimSilhouette.withAlpha(palette.isLightBackground ? 0.06 : 0.10),
                    glow: 0.0
                ))
            }
        }
        return out
    }
}

// MARK: - Scattered
/// Starry viewport-wide constellation gliding smoothly along curved arcs into exact target cells.
enum ScatteredEffect {
    static func evaluate(scene: SplashScene, progress p: Double, palette: ResolvedSplashPalette) -> [RenderedGlyph] {
        var out: [RenderedGlyph] = []
        out.reserveCapacity(scene.grid.cells.count)
        for (idx, cell) in scene.grid.cells.enumerated() {
            let origin = scene.scatterOrigin[idx]
            let delay = scene.cellNoise[idx] * 0.20
            let k = SplashEasing.easeInOutCubic((p - delay) / max(0.24, 0.92 - delay))
            let arc = sin(k * .pi) * ((idx % 2 == 0) ? 2.0 : -2.0)
            let x = SplashEasing.lerp(origin.x, Double(cell.col), k)
            let y = SplashEasing.lerp(origin.y, Double(cell.row), k) + arc * 0.35
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let accent = RGBAColor.sampleCyclic(palette.accentStops, t: scene.cellNoise[idx])
            out.append(RenderedGlyph(
                x: x,
                y: y,
                shape: k > 0.72 ? .block(cell.glyph) : .particle(radiusScale: 0.50),
                color: accent.lerp(to: finalColor, t: k).withAlpha(0.75 + 0.25 * k),
                glow: 0.14 + (1.0 - k) * 0.72
            ))
        }
        return out
    }
}

// MARK: - Slice
/// Alternating horizontal rows slicing briskly from opposite edges with zero blank dead frames.
enum SliceEffect {
    static func evaluate(scene: SplashScene, progress p: Double, palette: ResolvedSplashPalette) -> [RenderedGlyph] {
        let slideDist = Double(scene.grid.columns) * 0.65
        return scene.grid.cells.map { cell in
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let delay = Double(cell.row) / Double(max(1, scene.grid.rows)) * 0.22
            let k = SplashEasing.easeOutQuart((p - delay) / max(0.28, 0.92 - delay))
            let dir = (cell.row % 2 == 0) ? -1.0 : 1.0
            let x = Double(cell.col) + dir * slideDist * (1.0 - k)
            let flash = (1.0 - k) * 0.45
            return RenderedGlyph(
                x: x,
                y: Double(cell.row),
                shape: .block(cell.glyph),
                color: finalColor.lerp(to: palette.highlightCore, t: flash).withAlpha(0.55 + 0.45 * k),
                glow: 0.14 + flash * 0.70
            )
        }
    }
}

// MARK: - Slide
/// Staggered letter groups gliding smoothly in from alternating sides.
enum SlideEffect {
    static func evaluate(scene: SplashScene, progress p: Double, palette: ResolvedSplashPalette) -> [RenderedGlyph] {
        let dist = Double(scene.grid.columns) * 0.55
        return scene.grid.cells.map { cell in
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let delay = Double(cell.letterIndex % 4) * 0.08
            let k = SplashEasing.easeOutCubic((p - delay) / max(0.32, 0.94 - delay))
            let dir = (cell.letterIndex % 2 == 0) ? -1.0 : 1.0
            let x = Double(cell.col) + dir * dist * (1.0 - k)
            let accent = RGBAColor.sample(palette.accentStops, t: cell.normalizedX)
            return RenderedGlyph(
                x: x,
                y: Double(cell.row),
                shape: .block(cell.glyph),
                color: accent.lerp(to: finalColor, t: k).withAlpha(0.50 + 0.50 * k),
                glow: 0.14 + (1.0 - k) * 0.52
            )
        }
    }
}

// MARK: - Sweep
/// Two-pass curtain sweep: dim silhouette sweep left-to-right, then radiant reveal right-to-left.
enum SweepEffect {
    static func evaluate(scene: SplashScene, progress p: Double, palette: ResolvedSplashPalette) -> [RenderedGlyph] {
        let pass1 = SplashEasing.easeInOutCubic(min(1.0, p / 0.48))
        let pass2 = SplashEasing.easeInOutCubic(max(0.0, (p - 0.44) / 0.52))
        var out: [RenderedGlyph] = []
        out.reserveCapacity(scene.grid.cells.count + 4)

        for cell in scene.grid.cells {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let inPass1 = cell.normalizedX <= pass1 + 0.04
            let inPass2 = (1.0 - cell.normalizedX) <= pass2 + 0.04
            if inPass2 && p > 0.44 {
                let edge = max(0.0, 1.0 - abs((1.0 - cell.normalizedX) - pass2) / 0.10)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: finalColor.lerp(to: palette.highlightCore, t: edge * 0.78).withAlpha(1.0),
                    glow: 0.14 + edge * 0.85
                ))
            } else if inPass1 {
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: palette.dimSilhouette.lerp(to: palette.accentStops.first ?? finalColor, t: 0.45).withAlpha(0.72),
                    glow: 0.22
                ))
            }
        }

        let barX = p < 0.46 ? pass1 * Double(scene.grid.columns) : (1.0 - pass2) * Double(scene.grid.columns)
        if p < 0.96 {
            out.append(RenderedGlyph(
                x: barX,
                y: -1.0,
                shape: .lineSegment(dx: 0.0, dy: Double(scene.grid.rows) + 2.0, thickness: 0.30),
                color: palette.highlightCore.withAlpha(0.9),
                glow: 1.0
            ))
        }
        return out
    }
}

// MARK: - Wipe
/// Glowing diagonal curtain wipe from top-left to bottom-right with zero blank lead-in.
enum WipeEffect {
    static func evaluate(scene: SplashScene, progress p: Double, palette: ResolvedSplashPalette) -> [RenderedGlyph] {
        let front = -0.05 + SplashEasing.easeInOutCubic(p) * 1.25
        return scene.grid.cells.map { cell in
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let diag = cell.normalizedX * 0.75 + cell.normalizedY * 0.25
            let dist = front - diag
            if dist >= 0.0 {
                let edge = max(0.0, 1.0 - dist / 0.12)
                return RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: finalColor.lerp(to: palette.highlightCore, t: edge * 0.80).withAlpha(1.0),
                    glow: 0.14 + edge * 0.82
                )
            } else {
                let alpha = palette.isLightBackground ? 0.10 : 0.16
                return RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: palette.dimSilhouette.withAlpha(alpha),
                    glow: 0.0
                )
            }
        }
    }
}
