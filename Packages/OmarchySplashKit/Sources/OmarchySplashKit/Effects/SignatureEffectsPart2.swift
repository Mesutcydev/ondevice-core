import Foundation

// MARK: - SolarOrbit
/// 3D-projected tilted elliptical Keplerian orbits with depth-scaled stars detaching
/// smoothly along tangent arcs into exact block coordinates.
enum SolarOrbitEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let cx = Double(grid.columns) * 0.5
        let cy = Double(grid.rows) * 0.5
        let maxRX = Double(grid.columns) * 0.48
        let maxRY = Double(grid.rows) * 0.68
        let orbitFade = 1.0 - SplashEasing.smoothstep(0.66, 0.92, p)

        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 8)

        // Glowing central star during orbit phase
        if orbitFade > 0.03 {
            out.append(RenderedGlyph(
                x: cx,
                y: cy,
                shape: .softPuff(radiusScale: 4.5),
                color: palette.highlightCore.withAlpha(0.55 * orbitFade),
                glow: 0.9 * orbitFade
            ))
            out.append(RenderedGlyph(
                x: cx,
                y: cy,
                shape: .ring(radiusScale: 3.4 + sin(p * 12.0) * 0.25, lineWidthScale: 0.22),
                color: (palette.accentStops.dropFirst().first ?? palette.highlightCore).withAlpha(0.65 * orbitFade),
                glow: 0.7 * orbitFade
            ))
        }

        for (idx, cell) in grid.cells.enumerated() {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let ring = Double((idx % 3) + 1) / 3.0
            let tilt = Double(idx % 3 - 1) * 0.28
            let angle0 = scene.shuffledCellRank[idx] * .pi * 2.0
            let detach = 0.24 + scene.shuffledCellRank[idx] * 0.42
            let k = SplashEasing.easeInOutCubic((p - detach) / max(0.20, 0.92 - detach))

            let spin = angle0 + p * (2.6 - ring * 0.6)
            let rx = maxRX * (0.45 + 0.55 * ring)
            let ry = maxRY * (0.45 + 0.55 * ring)
            let ox = cx + cos(spin) * rx
            let oy = cy + sin(spin) * ry + cos(spin) * rx * tilt * 0.14
            let depth = sin(spin) * 0.5 + 0.5

            let x = SplashEasing.lerp(ox, Double(cell.col), k)
            let y = SplashEasing.lerp(oy, Double(cell.row), k)
            let starCol = RGBAColor.sampleCyclic(palette.accentStops, t: ring + scene.cellNoise[idx] * 0.15)
            let col = starCol.lerp(to: finalColor, t: k)

            out.append(RenderedGlyph(
                x: x,
                y: y,
                shape: k > 0.72 ? .block(cell.glyph) : .particle(radiusScale: 0.36 + depth * 0.32),
                color: col.withAlpha(max(0.45, k + (1.0 - k) * (0.55 + depth * 0.45))),
                glow: 0.14 + (1.0 - k) * (0.45 + depth * 0.50)
            ))
        }
        return out
    }
}

// MARK: - Pulse
/// Biometric ECG waveform trace races across the center axis twice, illuminating
/// columns with a crisp double-beat heartbeat glow.
enum PulseEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let cols = Double(max(1, grid.columns))
        let midY = Double(grid.rows - 1) * 0.5
        let beatX = SplashEasing.easeInOutCubic(min(1.0, p / 0.86)) * 1.15 - 0.08
        let ecgFade = 1.0 - SplashEasing.smoothstep(0.76, 0.94, p)
        let accent = palette.accentStops.dropFirst().first ?? palette.highlightCore

        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 48)

        // Block cells pop and illuminate cleanly behind the passing ECG wave
        for cell in grid.cells {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let behind = beatX - cell.normalizedX
            let pulse = (behind >= -0.06 && behind < 0.22)
                ? exp(-abs(behind - 0.02) * 18.0) * (1.0 - SplashEasing.smoothstep(0.82, 0.95, p))
                : 0.0
            let reveal = max(SplashEasing.smoothstep(0.74, 0.92, p), SplashEasing.smoothstep(-0.04, 0.08, behind))
            let scaleY = 1.0 + pulse * 0.28
            let col = palette.dimSilhouette.lerp(to: finalColor, t: max(0.18, reveal))
                .lerp(to: palette.highlightCore, t: pulse * 0.82)

            out.append(RenderedGlyph(
                x: Double(cell.col),
                y: Double(cell.row),
                widthScale: 1.0,
                heightScale: scaleY,
                shape: .block(cell.glyph),
                color: col.withAlpha(max(0.24, reveal)),
                glow: 0.14 * reveal + pulse * 0.92
            ))
        }

        // Sharp P-QRS-T ECG trace overlay
        if ecgFade > 0.03 {
            let segs = 28
            var prevX = 0.0
            var prevY = midY
            for s in 1...segs {
                let frac = Double(s) / Double(segs)
                let x = frac * cols
                let dist = frac - beatX
                let spike: Double
                if abs(dist) < 0.025 {
                    spike = -3.6 * (1.0 - abs(dist) / 0.025)
                } else if abs(dist - 0.032) < 0.018 {
                    spike = 2.2 * (1.0 - abs(dist - 0.032) / 0.018)
                } else if abs(dist + 0.045) < 0.024 {
                    spike = -1.1 * (1.0 - abs(dist + 0.045) / 0.024)
                } else {
                    spike = 0.0
                }
                let y = midY + spike
                let distAlpha = max(0.14, exp(-abs(frac - beatX) * 4.5))
                out.append(RenderedGlyph(
                    x: prevX,
                    y: prevY,
                    shape: .lineSegment(dx: x - prevX, dy: y - prevY, thickness: 0.24),
                    color: (abs(dist) < 0.08 ? palette.highlightCore : accent).withAlpha(distAlpha * ecgFade),
                    glow: abs(dist) < 0.08 ? 1.0 * ecgFade : 0.45 * ecgFade
                ))
                prevX = x
                prevY = y
            }
        }
        return out
    }
}

// MARK: - TetrisDrop
/// Quantized 3-column-grouped arcade blocks stack cleanly downward row-by-row
/// with subtle drop guide rails and crisp lock flashes.
enum TetrisDropEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let dropH = Double(grid.rows) + 3.5
        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count)

        for cell in grid.cells {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let pieceGroup = cell.col / 3
            let groupNoise = scene.columnNoise[min(pieceGroup * 3, scene.columnNoise.count - 1)]
            let rowRank = 1.0 - cell.normalizedY // bottom rows land first!
            let start = rowRank * 0.46 + groupNoise * 0.16
            let land = min(0.92, start + 0.26)

            if p >= land {
                let flash = exp(-(p - land) * 18.0)
                let col = finalColor.lerp(to: palette.highlightCore, t: flash * 0.85)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: col.withAlpha(1.0),
                    glow: 0.14 + flash * 0.78
                ))
            } else if p >= start {
                let rawK = SplashEasing.clamp01((p - start) / max(0.06, land - start))
                // Crisp quantized arcade drop steps blended smoothly
                let eased = SplashEasing.easeInCubic(rawK)
                let y = SplashEasing.lerp(Double(cell.row) - dropH, Double(cell.row), eased)
                let pieceColor = RGBAColor.sampleCyclic(palette.accentStops, t: Double(pieceGroup) * 0.21)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: y,
                    shape: .block(cell.glyph),
                    color: pieceColor.withAlpha(0.95),
                    glow: 0.58
                ))
            } else {
                // Subtle ghost target silhouette
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: palette.dimSilhouette.withAlpha(palette.isLightBackground ? 0.08 : 0.14),
                    glow: 0.0
                ))
            }
        }
        return out
    }
}

// MARK: - QuantumPhase
/// Superposed probability-cloud ghosts oscillate around target cells until an
/// observation wave sweeps across and collapses them sharply into crisp blocks.
enum QuantumPhaseEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let waveX = -0.10 + SplashEasing.easeInOutCubic(p) * 1.28
        let waveFade = 1.0 - SplashEasing.smoothstep(0.78, 0.95, p)
        var out: [RenderedGlyph] = []
        out.reserveCapacity(scene.grid.cells.count * 2 + 4)

        for (idx, cell) in scene.grid.cells.enumerated() {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let noise = scene.cellNoise[idx]
            let dist = waveX - cell.normalizedX

            if dist >= 0.04 {
                // Collapsed eigenstate — crisp solid block
                let flash = exp(-max(0.0, dist - 0.04) * 14.0) * (1.0 - SplashEasing.smoothstep(0.86, 0.96, p))
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: finalColor.lerp(to: palette.highlightCore, t: flash * 0.85).withAlpha(1.0),
                    glow: 0.14 + flash * 0.85
                ))
            } else {
                // Superposed probability ghosts oscillating smoothly
                let jitterAmp = 1.8 * (1.0 - SplashEasing.smoothstep(0.0, 0.78, p)) + 0.35
                let shift = sin(p * 26.0 + noise * 25.0) * jitterAmp
                let vShift = cos(p * 19.0 + noise * 17.0) * (jitterAmp * 0.35)
                let colA = RGBAColor.sampleCyclic(palette.accentStops, t: noise + p)
                let colB = RGBAColor.sampleCyclic(palette.accentStops, t: noise + p + 0.45)

                out.append(RenderedGlyph(
                    x: Double(cell.col) + shift,
                    y: Double(cell.row) + vShift,
                    shape: .block(cell.glyph),
                    color: colA.withAlpha(0.45),
                    glow: 0.42
                ))
                out.append(RenderedGlyph(
                    x: Double(cell.col) - shift * 0.85,
                    y: Double(cell.row) - vShift,
                    shape: .ring(radiusScale: 0.56, lineWidthScale: 0.18),
                    color: colB.withAlpha(0.55),
                    glow: 0.58
                ))
            }
        }

        // Observation measurement wave bar
        if waveFade > 0.03 {
            let bx = waveX * Double(scene.grid.columns)
            out.append(RenderedGlyph(
                x: bx,
                y: -1.5,
                shape: .lineSegment(dx: 0.0, dy: Double(scene.grid.rows) + 3.0, thickness: 0.24),
                color: palette.highlightCore.withAlpha(waveFade * 0.85),
                glow: waveFade
            ))
        }
        return out
    }
}

// MARK: - Eclipse
/// A blazing solar corona ring sweeps left-to-right across the silhouetted wordmark,
/// igniting letters incandescent at the rim and leaving them serenely unveiled.
enum EclipseEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let cols = Double(max(1, grid.columns))
        let rows = Double(max(1, grid.rows))
        let centerX = SplashEasing.lerp(-4.0, cols + 4.0, SplashEasing.easeInOutCubic(min(1.0, p / 0.88)))
        let centerY = rows * 0.5
        let coronaFade = 1.0 - SplashEasing.smoothstep(0.76, 0.94, p)
        let settleMix = SplashEasing.smoothstep(0.72, 0.94, p)

        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 10)

        // Wordmark cells blaze incandescent at the coronal edge
        for cell in grid.cells {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let dx = Double(cell.col) - centerX
            let dy = (Double(cell.row) - centerY) * 2.0
            let dist = hypot(dx, dy)
            let passed = max(settleMix, SplashEasing.smoothstep(-2.0, 12.0, -dx))
            let rim = exp(-pow((dist - 7.5) / 3.8, 2.0)) * coronaFade

            let baseCol = palette.dimSilhouette.lerp(to: finalColor, t: max(0.22, passed))
            let flareCol = RGBAColor.sample(palette.accentStops, t: 0.65)
            let col = baseCol
                .lerp(to: flareCol, t: rim * 0.72)
                .lerp(to: palette.highlightCore, t: rim * 0.65)

            out.append(RenderedGlyph(
                x: Double(cell.col),
                y: Double(cell.row),
                shape: .block(cell.glyph),
                color: col.withAlpha(max(0.26, max(settleMix, 0.26 + 0.74 * max(passed, rim)))),
                glow: 0.14 * passed + rim * 0.95
            ))
        }

        // Solar corona flare & sharp ring
        if coronaFade > 0.03 {
            out.append(RenderedGlyph(
                x: centerX,
                y: centerY,
                shape: .softPuff(radiusScale: 8.5),
                color: (palette.accentStops.dropFirst().first ?? palette.highlightCore).withAlpha(0.45 * coronaFade),
                glow: 0.95 * coronaFade
            ))
            out.append(RenderedGlyph(
                x: centerX,
                y: centerY,
                shape: .ring(radiusScale: 4.8, lineWidthScale: 0.34),
                color: palette.highlightCore.withAlpha(0.92 * coronaFade),
                glow: 1.0 * coronaFade
            ))
        }
        return out
    }
}
