import Foundation

// MARK: - BlackHole
/// Cells spiral tightly into a glowing central event-horizon ring before a shockwave
/// expands them cleanly back into their exact target coordinates.
enum BlackHoleEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let cx = Double(grid.columns) * 0.5
        let cy = Double(grid.rows) * 0.5
        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 16)

        // Central accretion disk / event horizon
        if p < 0.78 {
            let intensity = p < 0.56 ? (0.45 + p * 0.95) : max(0.0, 1.0 - (p - 0.56) / 0.22)
            let ringR = 5.5 + sin(p * 14.0) * 0.45 + (p > 0.46 ? (p - 0.46) * 26.0 : 0.0)
            let accent = RGBAColor.sample(palette.accentStops, t: 0.50 + sin(p * 10.0) * 0.35)
            out.append(RenderedGlyph(
                x: cx,
                y: cy,
                shape: .ring(radiusScale: ringR, lineWidthScale: 0.48),
                color: accent.withAlpha(intensity * 0.92),
                glow: intensity
            ))
            out.append(RenderedGlyph(
                x: cx,
                y: cy,
                shape: .ring(radiusScale: ringR * 0.55, lineWidthScale: 0.32),
                color: palette.highlightCore.withAlpha(intensity),
                glow: 1.0
            ))
        }

        // Cells spiral inward (0..0.46) then shockwave outward to exact home (0.46..0.96)
        for (idx, cell) in grid.cells.enumerated() {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let tx = Double(cell.col)
            let ty = Double(cell.row)
            let dx = tx - cx
            let dy = (ty - cy) * 2.0
            let radius = hypot(dx, dy)
            let baseAngle = atan2(dy, dx)
            let noise = scene.cellNoise[idx]

            if p < 0.46 {
                let k = SplashEasing.easeInCubic(p / 0.46)
                let curR = SplashEasing.lerp(radius * (1.22 + noise * 0.22), 5.2 + noise * 3.5, k)
                let ang = baseAngle + k * 4.2 + noise * 0.5
                let x = cx + cos(ang) * curR
                let y = cy + sin(ang) * curR * 0.5
                let col = finalColor.lerp(
                    to: RGBAColor.sample(palette.accentStops, t: 0.3 + k * 0.6),
                    t: k * 0.85
                )
                out.append(RenderedGlyph(
                    x: x,
                    y: y,
                    shape: .particle(radiusScale: 0.52),
                    color: col.withAlpha(0.75 + 0.25 * k),
                    glow: 0.45 + k * 0.55
                ))
            } else {
                let expandT = SplashEasing.easeOutQuart((p - 0.46) / 0.48)
                let curR = SplashEasing.lerp(5.2 + noise * 3.5, radius, expandT)
                let ang = baseAngle + (1.0 - expandT) * 2.2
                let x = cx + cos(ang) * curR
                let y = cy + sin(ang) * curR * 0.5
                let flash = exp(-(p - 0.46) * 8.0)
                let col = palette.highlightCore.lerp(to: finalColor, t: min(1.0, expandT * 1.15 - flash * 0.3))
                out.append(RenderedGlyph(
                    x: x,
                    y: y,
                    shape: expandT > 0.72 ? .block(cell.glyph) : .particle(radiusScale: 0.55),
                    color: col.withAlpha(1.0),
                    glow: 0.14 + (1.0 - expandT) * 0.82
                ))
            }
        }
        return out
    }
}

// MARK: - BouncyBalls
/// Glowing round balls drop from above with damped parabolic bounce physics,
/// morphing into crisp beveled Omarchy blocks on their final landing.
enum BouncyBallsEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let dropStartY = -Double(grid.rows) - 3.5
        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count)

        for (idx, cell) in grid.cells.enumerated() {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let cn = scene.columnNoise[min(cell.col, scene.columnNoise.count - 1)]
            let delay = (1.0 - cell.normalizedY) * 0.28 + cn * 0.24
            let localT = SplashEasing.clamp01((p - delay * 0.65) / max(0.28, 0.94 - delay * 0.65))
            let bounced = SplashEasing.easeOutBounce(localT)
            let y = SplashEasing.lerp(dropStartY, Double(cell.row), bounced)

            let ballColor = RGBAColor.sampleCyclic(palette.accentStops, t: cell.normalizedX + scene.cellNoise[idx] * 0.25)
            let col = ballColor.lerp(to: finalColor, t: SplashEasing.smoothstep(0.62, 0.96, localT))
            let alpha = max(0.35, SplashEasing.smoothstep(0.0, 0.08, p + 0.04))

            let impact = (localT > 0.32 && localT < 0.44)
                ? sin(((localT - 0.32) / 0.12) * .pi) * 0.22
                : 0.0
            let squash = 1.0 + impact
            let shape: CellShape = localT > 0.82 ? .block(cell.glyph) : .particle(radiusScale: 0.62)

            out.append(RenderedGlyph(
                x: Double(cell.col),
                y: y,
                widthScale: squash,
                heightScale: 1.0 / squash,
                shape: shape,
                color: col.withAlpha(alpha),
                glow: 0.14 + (1.0 - localT) * 0.58
            ))
        }
        return out
    }
}

// MARK: - Bubbles
/// Grouped cells drift upward inside hollow soap bubbles before popping into
/// sparkling bursts that snap every block into place.
enum BubblesEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let cols = Double(max(1, grid.columns))
        let rows = Double(max(1, grid.rows))
        let bubbleCount = 6
        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + bubbleCount * 2)

        for bi in 0..<bubbleCount {
            let frac = (Double(bi) + 0.5) / Double(bubbleCount)
            let popTime = 0.34 + Double(bi) * 0.060
            let bx = cols * frac + sin(min(1.0, p / popTime) * .pi * 2.5 + Double(bi)) * 4.5
            let by = SplashEasing.lerp(rows + 2.5, rows * 0.45, SplashEasing.easeOutCubic(min(1.0, p / popTime)))
            let col = RGBAColor.sampleCyclic(palette.accentStops, t: frac)
            if p < popTime {
                let k = p / popTime
                let br = 2.6 + sin(k * 6.0 + Double(bi)) * 0.35
                out.append(RenderedGlyph(
                    x: bx,
                    y: by,
                    shape: .ring(radiusScale: br, lineWidthScale: 0.28),
                    color: col.withAlpha(0.88),
                    glow: 0.72
                ))
            } else if p < popTime + 0.14 {
                let popK = (p - popTime) / 0.14
                let r = 2.8 + popK * 2.8
                for s in 0..<6 {
                    let ang = Double(s) * (.pi / 3.0) + Double(bi) * 0.4
                    out.append(RenderedGlyph(
                        x: bx + cos(ang) * r,
                        y: by + sin(ang) * r * 0.5,
                        shape: .particle(radiusScale: 0.34 * (1.0 - popK * 0.6)),
                        color: col.lerp(to: palette.highlightCore, t: 0.6).withAlpha((1.0 - popK) * 0.9),
                        glow: (1.0 - popK) * 0.85
                    ))
                }
            }
        }

        for (idx, cell) in grid.cells.enumerated() {
            let bi = min(bubbleCount - 1, Int(cell.normalizedX * Double(bubbleCount)))
            let frac = (Double(bi) + 0.5) / Double(bubbleCount)
            let popTime = 0.34 + Double(bi) * 0.060
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let accent = RGBAColor.sampleCyclic(palette.accentStops, t: frac + scene.cellNoise[idx] * 0.15)

            if p < popTime {
                let k = p / popTime
                let bx = cols * frac + sin(k * .pi * 2.5 + Double(bi)) * 4.5
                let by = SplashEasing.lerp(rows + 2.5, rows * 0.45, SplashEasing.easeOutCubic(k))
                let ang = scene.cellNoise[idx] * .pi * 2.0 + p * 3.0
                let rad = 0.8 + (Double(idx % 5) * 0.32)
                out.append(RenderedGlyph(
                    x: bx + cos(ang) * rad,
                    y: by + sin(ang) * rad * 0.5,
                    shape: .particle(radiusScale: 0.42),
                    color: accent.withAlpha(0.85),
                    glow: 0.55
                ))
            } else {
                let k = SplashEasing.easeOutCubic((p - popTime) / 0.26)
                let bx = cols * frac + sin(.pi * 2.5 + Double(bi)) * 4.5
                let by = rows * 0.45
                let x = SplashEasing.lerp(bx, Double(cell.col), k)
                let y = SplashEasing.lerp(by, Double(cell.row), k)
                let col = accent.lerp(to: finalColor, t: k)
                out.append(RenderedGlyph(
                    x: x,
                    y: y,
                    shape: k > 0.72 ? .block(cell.glyph) : .particle(radiusScale: 0.52),
                    color: col.withAlpha(1.0),
                    glow: 0.14 + (1.0 - k) * 0.78
                ))
            }
        }
        return out
    }
}

// MARK: - Crumble
/// Dim weathered blocks fracture into falling debris on the floor, then smoothly
/// lift back upward into newly forged radiant blocks.
enum CrumbleEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let floorY = Double(scene.grid.rows) + 1.1
        var out: [RenderedGlyph] = []
        out.reserveCapacity(scene.grid.cells.count)

        for (idx, cell) in scene.grid.cells.enumerated() {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let noise = scene.cellNoise[idx]
            let dropStart = 0.04 + (1.0 - cell.normalizedY) * 0.14 + noise * 0.10
            let riseStart = 0.48 + cell.normalizedY * 0.12 + noise * 0.10

            if p < dropStart {
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: palette.dimSilhouette.withAlpha(0.55),
                    glow: 0.0
                ))
            } else if p < riseStart {
                let fallT = SplashEasing.clamp01((p - dropStart) / 0.24)
                let gy = SplashEasing.lerp(Double(cell.row), floorY, fallT * fallT)
                let gx = Double(cell.col) + (noise - 0.5) * 1.4 * fallT
                let mask = UInt8(1 + (idx % 14))
                let debrisColor = palette.dimSilhouette.lerp(to: palette.accentStops.first ?? finalColor, t: 0.35)
                out.append(RenderedGlyph(
                    x: gx,
                    y: gy,
                    shape: .quadrant(mask),
                    color: debrisColor.withAlpha(0.85),
                    glow: 0.18
                ))
            } else {
                let k = SplashEasing.easeOutQuart((p - riseStart) / max(0.12, 0.94 - riseStart))
                let gx = SplashEasing.lerp(Double(cell.col) + (noise - 0.5) * 1.4, Double(cell.col), k)
                let gy = SplashEasing.lerp(floorY, Double(cell.row), k)
                let flash = sin(k * .pi) * 0.65
                let col = (palette.accentStops.last ?? finalColor).lerp(to: finalColor, t: k)
                    .lerp(to: palette.highlightCore, t: flash * 0.4)
                out.append(RenderedGlyph(
                    x: gx,
                    y: gy,
                    shape: k > 0.55 ? .block(cell.glyph) : .quadrant(0b1111),
                    color: col.withAlpha(1.0),
                    glow: 0.14 + flash * 0.72
                ))
            }
        }
        return out
    }
}

// MARK: - OrbitingVolley
/// Four glowing orbital launchers circle the wordmark firing curved projectile
/// volleys that assemble the logo cell-by-cell.
enum OrbitingVolleyEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let cx = Double(grid.columns) * 0.5
        let cy = Double(grid.rows) * 0.5
        let rx = Double(grid.columns) * 0.56
        let ry = Double(grid.rows) * 0.92
        let launcherFade = 1.0 - SplashEasing.smoothstep(0.82, 0.98, p)

        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 12)

        func launcherPos(index: Int, at t: Double) -> (x: Double, y: Double) {
            let ang = t * 2.0 * .pi * 1.15 + Double(index) * (.pi * 0.5)
            return (cx + cos(ang) * rx, cy + sin(ang) * ry)
        }

        if launcherFade > 0.04 {
            for li in 0..<4 {
                let pos = launcherPos(index: li, at: p)
                out.append(RenderedGlyph(
                    x: pos.x,
                    y: pos.y,
                    shape: .ring(radiusScale: 1.05, lineWidthScale: 0.34),
                    color: palette.highlightCore.withAlpha(launcherFade),
                    glow: launcherFade
                ))
            }
        }

        for (idx, cell) in grid.cells.enumerated() {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let launchStart = scene.shuffledCellRank[idx] * 0.58
            let arrive = min(0.92, launchStart + 0.24)
            let li = idx % 4

            if p >= arrive {
                let flash = exp(-(p - arrive) * 14.0)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: finalColor.lerp(to: palette.highlightCore, t: flash * 0.78).withAlpha(1.0),
                    glow: 0.14 + flash * 0.78
                ))
            } else if p >= launchStart {
                let origin = launcherPos(index: li, at: launchStart)
                let k = SplashEasing.easeOutCubic((p - launchStart) / max(0.05, arrive - launchStart))
                let px = SplashEasing.lerp(origin.x, Double(cell.col), k)
                let py = SplashEasing.lerp(origin.y, Double(cell.row), k)
                let accent = RGBAColor.sampleCyclic(palette.accentStops, t: Double(li) * 0.25)
                out.append(RenderedGlyph(
                    x: px,
                    y: py,
                    shape: .particle(radiusScale: 0.56),
                    color: accent.lerp(to: palette.highlightCore, t: 1.0 - k).withAlpha(1.0),
                    glow: 0.92
                ))
            }
        }
        return out
    }
}

// MARK: - Rings
/// Cells orbit on 4 concentric counter-rotating rings around center before
/// unspooling smoothly into their final letter coordinates.
enum RingsEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let cx = Double(grid.columns) * 0.5
        let cy = Double(grid.rows) * 0.5
        let ringCount = 4
        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count)

        for (idx, cell) in grid.cells.enumerated() {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let ringIdx = idx % ringCount
            let ringRadius = (Double(ringIdx) + 1.0) * (Double(grid.columns) * 0.12)
            let dir = ringIdx % 2 == 0 ? 1.0 : -1.0
            let baseAngle = scene.shuffledCellRank[idx] * 2.0 * .pi
            let unspoolStart = 0.24 + Double(ringIdx) * 0.08
            let k = SplashEasing.easeInOutCubic((p - unspoolStart) / max(0.18, 0.90 - unspoolStart))

            let spinAngle = baseAngle + p * dir * 3.8
            let rx = cx + cos(spinAngle) * ringRadius
            let ry = cy + sin(spinAngle) * ringRadius * 0.42

            let x = SplashEasing.lerp(rx, Double(cell.col), k)
            let y = SplashEasing.lerp(ry, Double(cell.row), k)
            let accent = RGBAColor.sampleCyclic(palette.accentStops, t: Double(ringIdx) / Double(ringCount))
            let col = accent.lerp(to: finalColor, t: k)

            out.append(RenderedGlyph(
                x: x,
                y: y,
                shape: k > 0.68 ? .block(cell.glyph) : .particle(radiusScale: 0.52),
                color: col.withAlpha(0.92 + 0.08 * k),
                glow: 0.14 + (1.0 - k) * 0.68
            ))
        }
        return out
    }
}

// MARK: - Spray
/// Sweeping nozzle arcs along the bottom edge spraying curved droplet streams
/// that paint the wordmark left-to-right.
enum SprayEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let nozzleX = Double(grid.columns) * (0.1 + 0.8 * SplashEasing.easeInOutCubic(min(1.0, p / 0.82)))
        let nozzleY = Double(grid.rows) + 3.2
        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 8)

        if p < 0.86 {
            let fade = 1.0 - SplashEasing.smoothstep(0.76, 0.86, p)
            out.append(RenderedGlyph(
                x: nozzleX,
                y: nozzleY,
                shape: .ring(radiusScale: 0.95, lineWidthScale: 0.35),
                color: palette.highlightCore.withAlpha(fade),
                glow: fade
            ))
        }

        for (idx, cell) in grid.cells.enumerated() {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let launchStart = cell.normalizedX * 0.52 + scene.cellNoise[idx] * 0.08
            let arrive = min(0.92, launchStart + 0.24)
            let originX = Double(grid.columns) * (0.1 + 0.8 * SplashEasing.easeInOutCubic(min(1.0, launchStart / 0.82)))

            if p >= arrive {
                let flash = exp(-(p - arrive) * 14.0)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: finalColor.lerp(to: palette.highlightCore, t: flash * 0.72).withAlpha(1.0),
                    glow: 0.14 + flash * 0.72
                ))
            } else if p >= launchStart {
                let k = SplashEasing.easeOutCubic((p - launchStart) / max(0.05, arrive - launchStart))
                let arc = sin(k * .pi) * -2.0
                let x = SplashEasing.lerp(originX, Double(cell.col), k)
                let y = SplashEasing.lerp(nozzleY, Double(cell.row), k) + arc
                let col = RGBAColor.sampleCyclic(palette.accentStops, t: cell.normalizedX + scene.cellNoise[idx] * 0.2)
                out.append(RenderedGlyph(
                    x: x,
                    y: y,
                    shape: .particle(radiusScale: 0.48),
                    color: col.withAlpha(0.95),
                    glow: 0.82
                ))
            }
        }
        return out
    }
}

// MARK: - Swarm
/// Glowing firefly flocks weave across the canvas in smooth sinusoidal ribbons,
/// peeling off cells into place as the swarm passes over.
enum SwarmEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let cols = Double(max(1, grid.columns))
        let rows = Double(max(1, grid.rows))
        let flockCount = 3
        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count)

        for (idx, cell) in grid.cells.enumerated() {
            let finalColor = palette.finalColor(normalizedX: cell.normalizedX, normalizedY: cell.normalizedY)
            let fi = idx % flockCount
            let noise = scene.cellNoise[idx]
            let settleStart = 0.22 + scene.shuffledCellRank[idx] * 0.44
            let settleEnd = min(0.92, settleStart + 0.24)

            if p >= settleEnd {
                let flash = exp(-(p - settleEnd) * 14.0)
                out.append(RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: finalColor.lerp(to: palette.highlightCore, t: flash * 0.65).withAlpha(1.0),
                    glow: 0.14 + flash * 0.68
                ))
            } else {
                let tFlock = min(p, settleStart)
                let flockX = (cols * 0.5) + sin(tFlock * 7.5 + Double(fi) * 2.1) * cols * 0.48
                let flockY = (rows * 0.5) + cos(tFlock * 9.2 + Double(fi) * 1.7) * rows * 0.58
                let fx = flockX + (noise - 0.5) * 8.0
                let fy = flockY + sin(tFlock * 15.0 + noise * 12.0) * 2.2

                if p < settleStart {
                    let accent = RGBAColor.sample(palette.accentStops, t: 0.45 + 0.55 * abs(sin(p * 18.0 + noise * 10.0)))
                    out.append(RenderedGlyph(
                        x: fx,
                        y: fy,
                        shape: .particle(radiusScale: 0.46),
                        color: accent.withAlpha(0.92),
                        glow: 0.85
                    ))
                } else {
                    let k = SplashEasing.easeInOutCubic((p - settleStart) / max(0.05, settleEnd - settleStart))
                    let x = SplashEasing.lerp(fx, Double(cell.col), k)
                    let y = SplashEasing.lerp(fy, Double(cell.row), k)
                    let col = (palette.accentStops.last ?? finalColor).lerp(to: finalColor, t: k)
                    out.append(RenderedGlyph(
                        x: x,
                        y: y,
                        shape: k > 0.72 ? .block(cell.glyph) : .particle(radiusScale: 0.48),
                        color: col.withAlpha(1.0),
                        glow: 0.14 + (1.0 - k) * 0.72
                    ))
                }
            }
        }
        return out
    }
}
