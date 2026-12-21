import Foundation

// MARK: - BinaryPath
/// `"0"` / `"1"` bit streams marching along right-angle Manhattan PCB traces from outer edges into each cell.
enum BinaryPathEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let cols = Double(max(1, grid.columns))
        let rows = Double(max(1, grid.rows))
        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 160)

        for (idx, cell) in grid.cells.enumerated() {
            let noise = scene.cellNoise[idx]
            let rank = scene.shuffledCellRank[idx]
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let start = rank * 0.34
            let arrive = min(0.95, start + 0.36 + noise * 0.14)

            if p >= arrive {
                let flash = exp(-(p - arrive) * 14.0)
                let col = finalColor.lerp(to: palette.highlightCore, t: flash * 0.72)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: col.withAlpha(1.0),
                    glow: 0.14 + flash * 0.72
                ))
            } else {
                // Dim PCB target node
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: palette.dimSilhouette.withAlpha(palette.isLightBackground ? 0.10 : 0.18),
                    glow: 0.0
                ))

                let travel = SplashEasing.easeInOutCubic((p - start) / max(0.08, arrive - start))
                if p >= start || idx % 6 == 0 {
                    let fromLeft = (idx % 2 == 0)
                    let fromTop = ((idx / 2) % 2 == 0)
                    let startX = fromLeft ? -4.0 : cols + 3.0
                    let startY = fromTop ? -3.0 : rows + 2.0
                    let tx = Double(cell.col)
                    let ty = Double(cell.row)

                    // 2-segment Manhattan path: vertical then horizontal (or reverse)
                    let cx: Double
                    let cy: Double
                    if travel < 0.45 {
                        let k = travel / 0.45
                        cx = SplashEasing.lerp(startX, tx, k)
                        cy = startY
                    } else {
                        let k = (travel - 0.45) / 0.55
                        cx = tx
                        cy = SplashEasing.lerp(startY, ty, k)
                    }

                    let bit = ((idx + Int(p * 18.0)) & 1) == 0 ? "0" : "1"
                    let bitColor = RGBAColor.sample(palette.accentStops, t: 0.35 + travel * 0.65)
                    let alpha = max(0.28, min(1.0, 0.3 + travel * 0.7))
                    out.append(RenderedGlyph(
                        x: cx,
                        y: cy,
                        shape: .glyphText(bit),
                        color: bitColor.withAlpha(alpha),
                        glow: 0.78
                    ))
                    // Trailing bit
                    if travel > 0.08 && travel < 0.96 && idx % 3 == 0 {
                        let prevT = max(0.0, travel - 0.07)
                        let px = prevT < 0.45 ? SplashEasing.lerp(startX, tx, prevT / 0.45) : tx
                        let py = prevT < 0.45 ? startY : SplashEasing.lerp(startY, ty, (prevT - 0.45) / 0.55)
                        out.append(RenderedGlyph(
                            x: px,
                            y: py,
                            shape: .glyphText(bit == "0" ? "1" : "0"),
                            color: bitColor.withAlpha(alpha * 0.42),
                            glow: 0.32
                        ))
                    }
                }
            }
        }
        return out
    }
}

// MARK: - Decrypt
/// All cells immediately scramble through safe SF Mono cipher symbols (zero tofu),
/// progressively locking into crisp gold-flashed Omarchy blocks.
enum DecryptEffect {
    private static let alphabet: [String] = [
        "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
        "A", "B", "C", "D", "E", "F", "#", "%", "&", "@",
        "$", "+", "=", "*", ":", "?", "/", "!",
    ]

    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        var out: [RenderedGlyph] = []
        out.reserveCapacity(scene.grid.cells.count)
        let tick = UInt64(p * 34.0)

        for (idx, cell) in scene.grid.cells.enumerated() {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let lockTime = 0.18 + scene.shuffledCellRank[idx] * 0.68

            if p >= lockTime {
                let flash = exp(-(p - lockTime) * 18.0)
                let col = finalColor.lerp(to: palette.highlightCore, t: flash * 0.88)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: col.withAlpha(1.0),
                    glow: 0.14 + flash * 0.86
                ))
            } else {
                let phaseShift = SplashEasing.hash01(UInt64(idx &* 7919) &+ tick &* 104729)
                let sym = alphabet[Int(phaseShift * Double(alphabet.count)) % alphabet.count]
                let nearLock = SplashEasing.smoothstep(lockTime - 0.14, lockTime, p)
                let color = RGBAColor.sample(palette.accentStops, t: 0.2 + phaseShift * 0.65)
                    .lerp(to: palette.highlightCore, t: nearLock * 0.55)
                let alpha = 0.55 + 0.45 * nearLock
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .glyphText(sym),
                    color: color.withAlpha(alpha),
                    glow: 0.28 + nearLock * 0.62
                ))
            }
        }
        return out
    }
}

// MARK: - Matrix
/// Safe SF Mono digital rain columns with glowing leading drops; logo cells
/// crystallize cleanly as rain sweeps past each column.
enum MatrixEffect {
    private static let symbols: [String] = [
        "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
        "A", "C", "E", "F", "H", "K", "M", "N", "P", "R",
        "X", "Z", "+", "-", "=", "*", ":", ";", "#", "$",
    ]

    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let rows = Double(max(1, grid.rows))
        let rainSpan = rows + 7.0
        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + grid.columns * 5)

        // 1. Falling rain streams across every 2nd column (crisp, fast, legible on iPhone)
        let streamFade = 1.0 - SplashEasing.smoothstep(0.68, 0.96, p)
        if streamFade > 0.02 {
            let step = max(1, grid.columns / 36)
            var c = 0
            while c < grid.columns {
                let cn = scene.columnNoise[min(c, scene.columnNoise.count - 1)]
                let speed = 1.1 + cn * 0.85
                let rawY = (p * speed + cn * 0.55).truncatingRemainder(dividingBy: 1.0)
                let headY = -3.0 + rawY * rainSpan
                let tailLen = 5
                for t in 0...tailLen {
                    let y = headY - Double(t)
                    if y >= -2.5 && y <= rows + 2.5 {
                        let frac = Double(t) / Double(tailLen)
                        let h = SplashEasing.hash01(UInt64(c &* 31 + t &* 97) &+ UInt64(p * 26.0))
                        let sym = symbols[Int(h * Double(symbols.count)) % symbols.count]
                        let col = t == 0
                            ? palette.highlightCore
                            : RGBAColor.sample(palette.accentStops, t: 1.0 - frac * 0.85)
                        let alpha = (t == 0 ? 0.95 : (1.0 - frac * 0.86) * 0.72) * streamFade
                        out.append(RenderedGlyph(
                            x: Double(c),
                            y: y,
                            shape: .glyphText(sym),
                            color: col.withAlpha(alpha),
                            glow: t == 0 ? 0.95 : (1.0 - frac) * 0.42
                        ))
                    }
                }
                c += step
            }
        }

        // 2. Logo cells crystallize from rain into crisp blocks
        for (idx, cell) in grid.cells.enumerated() {
            let cn = scene.columnNoise[min(cell.col, scene.columnNoise.count - 1)]
            let reveal = 0.06 + cn * 0.30 + cell.normalizedY * 0.26 + scene.cellNoise[idx] * 0.08
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            if p >= reveal {
                let flash = exp(-(p - reveal) * 14.0)
                let col = finalColor.lerp(to: palette.highlightCore, t: flash * 0.75)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: col.withAlpha(1.0),
                    glow: 0.16 + flash * 0.75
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
        return out
    }
}

// MARK: - ErrorCorrect
/// Paired cells begin swapped in error-red with crosshair reticles, then arc cleanly
/// back into their true coordinates with bright confirmation flashes.
enum ErrorCorrectEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let cells = scene.grid.cells
        let errorColor = palette.accentStops.first ?? RGBAColor(hex: 0xFF1744)
        var out: [RenderedGlyph] = []
        out.reserveCapacity(cells.count + 40)

        for (idx, cell) in cells.enumerated() {
            let partnerIdx = scene.errorSwapPartner[idx]
            let partner = cells[partnerIdx]
            let rank = scene.shuffledCellRank[idx]
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let isSwapped = (idx % 3 == 0)

            guard isSwapped else {
                let alpha = 0.45 + 0.55 * SplashEasing.smoothstep(0.0, 0.35, p)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: finalColor.lerp(to: palette.dimSilhouette, t: (1.0 - alpha) * 0.5).withAlpha(alpha),
                    glow: 0.12
                ))
                continue
            }

            let fixStart = 0.10 + rank * 0.42
            let fixEnd = min(0.94, fixStart + 0.30)

            if p < fixStart {
                let jitter = sin(p * 55.0 + Double(idx)) * 0.12
                out.append(RenderedGlyph(
                    x: Double(partner.col) + jitter,
                    y: Double(partner.row),
                    shape: .block(cell.glyph),
                    color: errorColor.withAlpha(0.92),
                    glow: 0.65
                ))
                if idx % 9 == 0 {
                    out.append(RenderedGlyph(
                        x: Double(partner.col),
                        y: Double(partner.row),
                        widthScale: 1.8,
                        heightScale: 1.3,
                        shape: .crosshair(thickness: 0.14),
                        color: errorColor.withAlpha(0.65),
                        glow: 0.55
                    ))
                }
            } else if p < fixEnd {
                let k = SplashEasing.easeInOutCubic((p - fixStart) / max(0.05, fixEnd - fixStart))
                let arc = sin(k * .pi) * ((idx % 2 == 0) ? -2.2 : 2.2)
                let cx = SplashEasing.lerp(Double(partner.col), Double(cell.col), k)
                let cy = SplashEasing.lerp(Double(partner.row), Double(cell.row), k) + arc * 0.45
                let col = errorColor.lerp(to: palette.highlightCore, t: sin(k * .pi) * 0.7).lerp(to: finalColor, t: k * k)
                out.append(RenderedGlyph(
                    x: cx,
                    y: cy,
                    shape: .block(cell.glyph),
                    color: col.withAlpha(1.0),
                    glow: 0.75
                ))
            } else {
                let flash = exp(-(p - fixEnd) * 16.0)
                let col = finalColor.lerp(to: palette.highlightCore, t: flash * 0.85)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: col.withAlpha(1.0),
                    glow: 0.14 + flash * 0.82
                ))
            }
        }
        return out
    }
}

// MARK: - Print
/// Row-by-row line-printer sweep with bright glowing printhead cursor and carriage return.
enum PrintEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let totalRows = max(1, grid.rows)
        let rowPos = min(Double(totalRows), (p / 0.88) * Double(totalRows))
        let activeRow = min(totalRows - 1, Int(rowPos.rounded(.down)))
        let rowFrac = rowPos >= Double(totalRows) ? 1.0 : (rowPos - Double(activeRow))
        let headX = rowFrac * Double(grid.columns)

        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 20)

        for cell in grid.cells {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            if p >= 0.88 || cell.row < activeRow || (cell.row == activeRow && Double(cell.col) <= headX) {
                let isFresh = p < 0.88 && (cell.row == activeRow && headX - Double(cell.col) < 6.0)
                let freshT = isFresh ? max(0.0, 1.0 - (headX - Double(cell.col)) / 6.0) : 0.0
                let col = finalColor.lerp(to: palette.highlightCore, t: freshT * 0.78)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: col.withAlpha(1.0),
                    glow: 0.14 + freshT * 0.82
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

        // Bright printhead cursor
        let cursorFade = 1.0 - SplashEasing.smoothstep(0.84, 0.94, p)
        if cursorFade > 0.05 {
            out.append(RenderedGlyph(
                x: headX,
                y: Double(activeRow),
                widthScale: 1.25,
                heightScale: 1.05,
                shape: .block(.full),
                color: palette.highlightCore.withAlpha(cursorFade),
                glow: 1.0
            ))
            out.append(RenderedGlyph(
                x: headX - 2.0,
                y: Double(activeRow),
                widthScale: 4.0,
                heightScale: 0.65,
                shape: .horizontalSlice(0.28),
                color: (palette.accentStops.last ?? palette.highlightCore).withAlpha(cursorFade * 0.75),
                glow: 0.85
            ))
        }
        return out
    }
}

// MARK: - SynthGrid
/// Retro neon wireframe grid draws across the stage while logo cells materialize
/// in glowing wave tiles, then the grid dissolves cleanly.
enum SynthGridEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let cols = Double(max(1, grid.columns))
        let rows = Double(max(1, grid.rows))
        let gridBuild = SplashEasing.easeOutCubic(min(1.0, p / 0.25))
        let gridFade = 1.0 - SplashEasing.smoothstep(0.68, 0.96, p)
        let gridAlpha = (0.35 + 0.35 * gridBuild) * gridFade

        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 60)

        if gridAlpha > 0.02 {
            let wireColor = palette.accentStops.first ?? RGBAColor(hex: 0xE040FB)
            let wireColor2 = palette.accentStops.dropFirst().first ?? wireColor
            // Horizontal rails
            for r in stride(from: -1, through: grid.rows + 1, by: 2) {
                let len = (cols + 4.0) * gridBuild
                out.append(RenderedGlyph(
                    x: -2.0,
                    y: Double(r),
                    shape: .lineSegment(dx: len, dy: 0.0, thickness: 0.14),
                    color: wireColor.withAlpha(gridAlpha),
                    glow: 0.55
                ))
            }
            // Vertical rails
            let colStep = max(4, grid.columns / 12)
            for c in stride(from: 0, through: grid.columns, by: colStep) {
                let len = (rows + 4.0) * gridBuild
                out.append(RenderedGlyph(
                    x: Double(c),
                    y: -2.0,
                    shape: .lineSegment(dx: 0.0, dy: len, thickness: 0.14),
                    color: wireColor2.withAlpha(gridAlpha * 0.85),
                    glow: 0.48
                ))
            }
            // Glowing intersections
            if gridBuild > 0.5 {
                for r in stride(from: 0, through: grid.rows, by: 4) {
                    for c in stride(from: 0, through: grid.columns, by: colStep * 2) {
                        out.append(RenderedGlyph(
                            x: Double(c),
                            y: Double(r),
                            widthScale: 1.4,
                            heightScale: 0.8,
                            shape: .crosshair(thickness: 0.14),
                            color: palette.highlightCore.withAlpha(gridAlpha * 0.8),
                            glow: 0.72
                        ))
                    }
                }
            }
        }

        // Logo cells materialize row-by-row with neon crest, guaranteed t = 1.0 by p = 0.88
        let waveFront = -0.08 + SplashEasing.easeInOutCubic((p - 0.04) / 0.78) * 1.32
        for cell in grid.cells {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let target = cell.normalizedX * 0.55 + cell.normalizedY * 0.45
            let t = SplashEasing.easeOutCubic((waveFront - target + 0.18) / 0.24)
            if t <= 0.02 {
                continue
            }
            let edge = sin(min(1.0, t) * .pi)
            let neon = RGBAColor.sampleCyclic(palette.accentStops, t: target + p)
            let col = neon.lerp(to: finalColor, t: SplashEasing.smoothstep(0.3, 1.0, t))
            out.append(RenderedGlyph(
                x: Double(cell.col),
                y: Double(cell.row),
                widthScale: 0.5 + 0.5 * t,
                heightScale: 0.5 + 0.5 * t,
                shape: .block(cell.glyph),
                color: col.withAlpha(t),
                glow: 0.14 + edge * 0.78
            ))
        }
        return out
    }
}

// MARK: - VHSTape
/// Horizontal tracking shear, chromatic RGB ghosting, and analog snow stabilizing into lock.
enum VHSTapeEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let instability = pow(1.0 - SplashEasing.smoothstep(0.0, 0.88, p), 1.45)
        let tick = UInt64(p * 38.0)
        let ghostR = palette.isLightBackground
            ? RGBAColor(hex: 0xDC2626)
            : (palette.accentStops.first ?? RGBAColor(hex: 0xFF2A6D))
        let ghostC = palette.isLightBackground
            ? RGBAColor(hex: 0x0284C7)
            : (palette.accentStops.dropFirst().first ?? RGBAColor(hex: 0x05D9E8))

        var out: [RenderedGlyph] = []
        out.reserveCapacity(scene.grid.cells.count * 2 + 24)

        for (idx, cell) in scene.grid.cells.enumerated() {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let rowHash = SplashEasing.hash01(UInt64(cell.row &* 193) &+ tick &* 7919)
            let bigGlitch = rowHash > 0.72 ? (rowHash - 0.72) * 28.0 : (rowHash - 0.5) * 3.0
            let shearX = bigGlitch * instability
            let split = (0.3 + rowHash * 2.2) * instability

            if instability > 0.08 && idx % 2 == 0 {
                out.append(RenderedGlyph(
                    x: Double(cell.col) + shearX - split,
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: ghostR.withAlpha(instability * 0.55),
                    glow: instability * 0.5
                ))
                out.append(RenderedGlyph(
                    x: Double(cell.col) + shearX + split,
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: ghostC.withAlpha(instability * 0.55),
                    glow: instability * 0.5
                ))
            }

            let snow = rowHash > 0.94 && instability > 0.15
            let col = snow ? palette.highlightCore : finalColor
            out.append(RenderedGlyph(
                x: Double(cell.col) + shearX,
                y: Double(cell.row),
                shape: snow ? .horizontalSlice(0.35) : .block(cell.glyph),
                color: col.withAlpha(0.92 + 0.08 * (1.0 - instability)),
                glow: snow ? 0.9 : 0.14 + instability * 0.25
            ))
        }

        // Tracking scanline bars
        if instability > 0.06 {
            let scanY = (p * 3.2).truncatingRemainder(dividingBy: 1.0) * Double(scene.grid.rows)
            out.append(RenderedGlyph(
                x: 0.0,
                y: scanY,
                shape: .lineSegment(dx: Double(scene.grid.columns), dy: 0.0, thickness: 0.24),
                color: palette.highlightCore.withAlpha(instability * 0.6),
                glow: 0.85
            ))
        }
        return out
    }
}
