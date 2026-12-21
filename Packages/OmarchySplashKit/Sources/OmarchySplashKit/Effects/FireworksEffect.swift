import Foundation

/// Balanced firework rockets launch from below the wordmark, explode into radial
/// starburst arcs under gravity, then particles magnetically ease into every
/// target block-art cell with a subtle completion pulse.
enum FireworksEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let grid = scene.grid
        let bottomY = Double(grid.rows) + 4.8
        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count + 90)

        // 1. Rising rocket trails before each cluster bursts
        for cluster in scene.fireworkClusters {
            let launchDur = max(0.08, cluster.burstTime - cluster.launchStart)
            if p >= cluster.launchStart && p <= cluster.burstTime {
                let k = SplashEasing.clamp01((p - cluster.launchStart) / launchDur)
                let eased = SplashEasing.easeOutCubic(k)
                let curX = cluster.launchX + (cluster.apexX - cluster.launchX) * eased
                let curY = bottomY + (cluster.apexY - bottomY) * eased
                let rocketColor = RGBAColor.sampleCyclic(
                    palette.accentStops,
                    t: Double(cluster.accentIndex) / Double(max(1, scene.fireworkClusters.count))
                )

                // Bright rocket head
                out.append(
                    RenderedGlyph(
                        x: curX,
                        y: curY,
                        widthScale: 0.9,
                        heightScale: 0.9,
                        shape: .particle(radiusScale: 0.65),
                        color: palette.highlightCore.withAlpha(1.0),
                        glow: 1.0
                    )
                )

                // Glowing spark tail
                for step in 1...6 {
                    let frac = Double(step) / 6.0
                    let tk = max(0.0, k - frac * 0.24)
                    let te = SplashEasing.easeOutCubic(tk)
                    let tx = cluster.launchX + (cluster.apexX - cluster.launchX) * te
                    let ty = bottomY + (cluster.apexY - bottomY) * te
                    out.append(
                        RenderedGlyph(
                            x: tx,
                            y: ty,
                            widthScale: 0.7,
                            heightScale: 0.7,
                            shape: .particle(radiusScale: max(0.20, 0.50 * (1.0 - frac))),
                            color: rocketColor.withAlpha(max(0.0, 0.85 * (1.0 - frac))),
                            glow: (1.0 - frac) * 0.85
                        )
                    )
                }
            }

            // Brief radial flash ring right at burst apex
            let flashDT = p - cluster.burstTime
            if flashDT >= 0.0 && flashDT < 0.14 {
                let k = flashDT / 0.14
                let ringAlpha = (1.0 - k) * 0.85
                let radius = 0.8 + SplashEasing.easeOutCubic(k) * 5.2
                let accent = RGBAColor.sampleCyclic(
                    palette.accentStops,
                    t: Double(cluster.accentIndex) / Double(max(1, scene.fireworkClusters.count))
                )
                let spokeCount = 8
                for s in 0..<spokeCount {
                    let ang = Double(s) * (2.0 * .pi / Double(spokeCount)) + k * 0.35
                    out.append(
                        RenderedGlyph(
                            x: cluster.apexX + cos(ang) * radius,
                            y: cluster.apexY + sin(ang) * radius * 0.5,
                            widthScale: 0.8,
                            heightScale: 0.8,
                            shape: .particle(radiusScale: 0.38 * (1.0 - k * 0.5)),
                            color: accent.lerp(to: palette.highlightCore, t: (1.0 - k) * 0.7).withAlpha(ringAlpha),
                            glow: ringAlpha
                        )
                    )
                }
            }
        }

        // 2. Ensure visible leading spark immediately at p = 0.02 even before first rocket climbs far
        if p < 0.06 {
            let lead = scene.fireworkClusters[0]
            out.append(
                RenderedGlyph(
                    x: lead.launchX,
                    y: Double(grid.rows) + 3.2 - p * 45.0,
                    widthScale: 1.0,
                    heightScale: 1.0,
                    shape: .particle(radiusScale: 0.68),
                    color: palette.highlightCore.withAlpha(0.95),
                    glow: 1.0
                )
            )
        }

        // 3. Bursting particles converging smoothly into target logo cells
        for (idx, cell) in grid.cells.enumerated() {
            let data = scene.cellFireworkData[idx]
            let cluster = scene.fireworkClusters[data.clusterIndex]
            let finalColor = palette.finalColor(
                normalizedX: cell.normalizedX,
                normalizedY: cell.normalizedY
            )
            let burstAccent = RGBAColor.sampleCyclic(
                palette.accentStops,
                t: Double(cluster.accentIndex) / Double(max(1, scene.fireworkClusters.count))
                    + scene.cellNoise[idx] * 0.12
            )

            guard p >= cluster.burstTime else {
                continue
            }

            let targetX = Double(cell.col)
            let targetY = Double(cell.row)

            if p < data.settleStart {
                // Free starburst expansion under mild gravity
                let bt = (p - cluster.burstTime) / max(0.08, data.settleStart - cluster.burstTime)
                let spread = SplashEasing.easeOutQuart(bt)
                let bx = cluster.apexX + cos(data.burstAngle) * data.burstSpeed * spread * 1.45
                let by = cluster.apexY + sin(data.burstAngle) * data.burstSpeed * spread * 0.55 + bt * bt * 2.2
                let color = palette.highlightCore.lerp(to: burstAccent, t: min(1.0, bt * 1.4))

                out.append(
                    RenderedGlyph(
                        x: bx,
                        y: by,
                        widthScale: 0.85,
                        heightScale: 0.85,
                        shape: .particle(radiusScale: 0.50),
                        color: color.withAlpha(0.95),
                        glow: 0.95
                    )
                )
            } else if p < data.settleEnd {
                // Magnetic curved trajectory from burst apex arc -> exact block cell
                let startBt = 1.0
                let bx = cluster.apexX + cos(data.burstAngle) * data.burstSpeed * startBt * 1.45
                let by = cluster.apexY + sin(data.burstAngle) * data.burstSpeed * startBt * 0.55 + 2.2

                let k = SplashEasing.easeInOutCubic((p - data.settleStart) / max(0.08, data.settleEnd - data.settleStart))
                let arcLift = sin(k * .pi) * data.swirlOffset
                let curX = bx + (targetX - bx) * k
                let curY = by + (targetY - by) * k + arcLift * 0.45

                let color = burstAccent.lerp(to: finalColor, t: k)
                let shape: CellShape = k > 0.72 ? .block(cell.glyph) : .particle(radiusScale: 0.50 + 0.15 * k)

                out.append(
                    RenderedGlyph(
                        x: curX,
                        y: curY,
                        shape: shape,
                        color: color.withAlpha(0.95 + 0.05 * k),
                        glow: (1.0 - k) * 0.82 + 0.14
                    )
                )
            } else {
                // Settled cell with subtle celebratory arrival shimmer
                let since = p - data.settleEnd
                let pulse = exp(-since * 14.0) * 0.55
                let color = finalColor.lerp(to: palette.highlightCore, t: pulse)
                out.append(
                    RenderedGlyph(
                        x: targetX,
                        y: targetY,
                        shape: .block(cell.glyph),
                        color: color.withAlpha(1.0),
                        glow: 0.14 + pulse * 0.72
                    )
                )
            }
        }

        return out
    }
}
