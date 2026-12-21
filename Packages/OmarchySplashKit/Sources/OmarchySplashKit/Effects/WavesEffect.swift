import Foundation

/// Overlapping left-to-right dual sine swells turn columns into stacked vertical
/// equalizer bars (`▁▂▃▄▅▆▇█`) colored by elevation, then morph cleanly into
/// exact beveled Omarchy block glyphs.
enum WavesEffect {
    static func evaluate(
        scene: SplashScene,
        progress p: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        var out: [RenderedGlyph] = []
        out.reserveCapacity(scene.grid.cells.count)

        let waveFront = -0.18 + SplashEasing.easeInOutCubic(p) * 1.48
        let globalDamp = 1.0 - SplashEasing.smoothstep(0.68, 0.96, p)

        for cell in scene.grid.cells {
            let nx = cell.normalizedX
            let ny = cell.normalizedY
            let finalColor = palette.finalColor(normalizedX: nx, normalizedY: ny)

            // Column wave timing
            let colDist = waveFront - nx
            let waveEnvelope: Double
            if colDist < -0.22 {
                waveEnvelope = 0.25 * (1.0 - SplashEasing.smoothstep(-0.22, -0.45, colDist))
            } else {
                waveEnvelope = exp(-max(0.0, colDist - 0.12) * 3.8)
            }

            let primary = sin(nx * 14.0 - p * 16.5) * 0.5 + 0.5
            let secondary = cos(nx * 9.0 + ny * 3.2 - p * 11.0) * 0.5 + 0.5
            let elevation = SplashEasing.clamp01(primary * 0.65 + secondary * 0.35)

            let barFactor = SplashEasing.clamp01(waveEnvelope * globalDamp)
            let morphToBlock = 1.0 - SplashEasing.smoothstep(0.18, 0.58, barFactor)

            // Slight vertical bobbing while wave crest passes
            let bobY = sin(nx * 11.0 - p * 15.0) * 0.42 * barFactor * (1.0 - morphToBlock * 0.5)

            // Color shifts dramatically with wave height during crest, settling to finalColor
            let crestColor = RGBAColor.sample(palette.accentStops, t: elevation)
            let color = crestColor.lerp(to: finalColor, t: morphToBlock)

            let alpha = 0.32 + 0.68 * max(morphToBlock, SplashEasing.smoothstep(0.0, 0.08, p + nx * 0.08))

            let shape: CellShape
            if barFactor > 0.22 && morphToBlock < 0.85 {
                // Discrete 8-level equalizer bar feel inspired by `▁▂▃▄▅▆▇█`
                let rawHeight = 0.20 + 0.80 * elevation
                let quantized = (rawHeight * 8.0).rounded() / 8.0
                let barHeight = max(0.18, quantized * (1.0 - morphToBlock) + morphToBlock)
                shape = .verticalBar(barHeight)
            } else {
                shape = .block(cell.glyph)
            }

            out.append(
                RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row) + bobY,
                    shape: shape,
                    color: color.withAlpha(alpha),
                    glow: 0.14 + elevation * barFactor * 0.64
                )
            )
        }

        return out
    }
}
