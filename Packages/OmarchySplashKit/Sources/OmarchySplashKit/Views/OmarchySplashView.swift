import SwiftUI

private struct SplashSceneKey: Equatable, Sendable {
    let text: String
    let letterSpacing: Int
    let maxColumnsPerLine: Int?
    let seed: UInt64
}

@MainActor
@Observable
private final class SplashSceneStore {
    @ObservationIgnored private var cachedKey: SplashSceneKey?
    @ObservationIgnored private var cachedScene: SplashScene?
    var version: Int = 0

    func updateIfNeeded(for key: SplashSceneKey) {
        guard cachedKey != key else { return }
        cachedKey = key
        cachedScene = SplashScene(
            text: key.text,
            letterSpacing: key.letterSpacing,
            maxColumnsPerLine: key.maxColumnsPerLine,
            seed: key.seed
        )
        version &+= 1
    }

    func scene(for key: SplashSceneKey) -> SplashScene {
        if cachedKey == key, let cachedScene {
            return cachedScene
        }
        return SplashScene(
            text: key.text,
            letterSpacing: key.letterSpacing,
            maxColumnsPerLine: key.maxColumnsPerLine,
            seed: key.seed
        )
    }
}

/// Reusable 120Hz SwiftUI view rendering configurable Omarchy block-art splash animations.
public struct OmarchySplashView: View {
    public let configuration: SplashConfiguration
    public let scrubProgress: Double?
    public let isPaused: Bool
    public let replayToken: Int
    public let onPhaseChange: ((SplashPhase) -> Void)?
    public let onComplete: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var sceneStore = SplashSceneStore()
    @State private var playbackAnchorDate = Date.now
    @State private var pausedElapsed: Double = 0
    @State private var settleCount: Int = 0
    @State private var currentPhase: SplashPhase = .animating

    public init(
        configuration: SplashConfiguration,
        scrubProgress: Double? = nil,
        isPaused: Bool = false,
        replayToken: Int = 0,
        onPhaseChange: ((SplashPhase) -> Void)? = nil,
        onComplete: (() -> Void)? = nil
    ) {
        self.configuration = configuration
        self.scrubProgress = scrubProgress
        self.isPaused = isPaused
        self.replayToken = replayToken
        self.onPhaseChange = onPhaseChange
        self.onComplete = onComplete
    }

    /// Convenience initializer for quick drop-in splashes.
    public init(
        text: String = "OnDevice",
        effect: SplashEffect = .beams,
        theme: SplashTheme = .vantablack,
        subtitle: String = "",
        duration: Double = 2.1,
        holdDuration: Double = 0.7,
        looping: Bool = false,
        onComplete: (() -> Void)? = nil
    ) {
        self.init(
            configuration: SplashConfiguration(
                text: text,
                subtitle: subtitle,
                effect: effect,
                theme: theme,
                duration: duration,
                holdDuration: holdDuration,
                looping: looping
            ),
            onComplete: onComplete
        )
    }

    private var sceneKey: SplashSceneKey {
        SplashSceneKey(
            text: configuration.text,
            letterSpacing: configuration.letterSpacing,
            maxColumnsPerLine: configuration.maxColumnsPerLine,
            seed: configuration.seed
        )
    }

    private var playbackTaskID: String {
        "\(replayToken)-\(configuration.effect.rawValue)-\(configuration.duration)-\(configuration.holdDuration)-\(configuration.looping)-\(isPaused)-\(scrubProgress != nil)-\(reduceMotion)"
    }

    private var palette: ResolvedSplashPalette {
        configuration.theme.resolve(effect: configuration.effect, colorScheme: colorScheme)
    }

    public var body: some View {
        let activePalette = palette
        let activeScene = sceneStore.scene(for: sceneKey)

        ZStack {
            activePalette.background.swiftUIColor

            TimelineView(.animation(paused: isPaused || scrubProgress != nil)) { timeline in
                let metrics = computeMetrics(at: timeline.date)
                SplashCanvasContent(
                    scene: activeScene,
                    effect: configuration.effect,
                    palette: activePalette,
                    progress: metrics.progress,
                    reduceMotionOpacity: metrics.reduceMotionOpacity,
                    useReduceMotion: reduceMotion,
                    subtitle: configuration.subtitle,
                    cellGapRatio: configuration.cellGapRatio,
                    glowIntensity: configuration.glowIntensity
                )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .onChange(of: sceneKey, initial: true) { _, newKey in
            sceneStore.updateIfNeeded(for: newKey)
        }
        .onChange(of: replayToken) { _, _ in
            resetClock()
        }
        .onChange(of: configuration.effect) { _, _ in
            resetClock()
        }
        .onChange(of: isPaused) { _, nowPaused in
            if nowPaused {
                pausedElapsed += max(0, Date.now.timeIntervalSince(playbackAnchorDate))
            } else {
                playbackAnchorDate = Date.now
            }
        }
        .task(id: playbackTaskID) {
            await runLifecycleScheduler()
        }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.5), trigger: settleCount) { _, _ in
            configuration.hapticsEnabled && scrubProgress == nil && !isPaused
        }
    }

    private var accessibilityTitle: Text {
        let trimmedSubtitle = configuration.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedSubtitle.isEmpty {
            return Text(configuration.text)
        }
        return Text("\(configuration.text), \(trimmedSubtitle)")
    }

    private func resetClock() {
        pausedElapsed = 0
        playbackAnchorDate = Date.now
        setPhase(.animating)
    }

    private func setPhase(_ phase: SplashPhase) {
        guard currentPhase != phase else { return }
        currentPhase = phase
        onPhaseChange?(phase)
    }

    private struct FrameMetrics {
        let progress: Double
        let reduceMotionOpacity: Double
    }

    private func computeMetrics(at date: Date) -> FrameMetrics {
        if let scrubProgress {
            let clamped = SplashEasing.clamp01(scrubProgress)
            return FrameMetrics(progress: clamped, reduceMotionOpacity: max(0.2, clamped))
        }

        let liveElapsed = isPaused
            ? pausedElapsed
            : (pausedElapsed + max(0, date.timeIntervalSince(playbackAnchorDate)))

        if reduceMotion {
            let fadeIn = SplashEasing.easeOutCubic(liveElapsed / 0.45)
            return FrameMetrics(progress: 1.0, reduceMotionOpacity: fadeIn)
        }

        let animDur = max(0.6, configuration.duration)
        let holdDur = max(0.0, configuration.holdDuration)
        let cycle = animDur + holdDur

        if configuration.looping && cycle > 0.01 {
            let wrapped = liveElapsed.truncatingRemainder(dividingBy: cycle)
            let p = min(1.0, wrapped / animDur)
            return FrameMetrics(progress: p, reduceMotionOpacity: 1.0)
        } else {
            let p = min(1.0, liveElapsed / animDur)
            return FrameMetrics(progress: p, reduceMotionOpacity: 1.0)
        }
    }

    private func runLifecycleScheduler() async {
        guard scrubProgress == nil, !isPaused else { return }

        let animDur = reduceMotion ? 0.45 : max(0.6, configuration.duration)
        let holdDur = max(0.0, configuration.holdDuration)
        let remainingTotal = max(0.0, (animDur + holdDur) - pausedElapsed)

        if pausedElapsed < animDur {
            setPhase(.animating)
            let waitAnim = animDur - pausedElapsed
            do {
                try await Task.sleep(for: .seconds(waitAnim))
            } catch {
                return
            }
            if !Task.isCancelled {
                settleCount &+= 1
                setPhase(.holding)
            }
        }

        if configuration.looping {
            while !Task.isCancelled {
                do {
                    if holdDur > 0 {
                        try await Task.sleep(for: .seconds(holdDur))
                    }
                    guard !Task.isCancelled else { return }
                    setPhase(.animating)
                    try await Task.sleep(for: .seconds(animDur))
                    guard !Task.isCancelled else { return }
                    settleCount &+= 1
                    setPhase(.holding)
                } catch {
                    return
                }
            }
            return
        }

        let remainingHold = pausedElapsed < animDur ? holdDur : remainingTotal
        if remainingHold > 0 {
            do {
                try await Task.sleep(for: .seconds(remainingHold))
            } catch {
                return
            }
        }

        guard !Task.isCancelled else { return }
        setPhase(.completed)
        onComplete?()
    }
}

private struct TextCacheKey: Hashable {
    let symbol: String
    let rgbaPacked: UInt32
}

/// Pure geometric rendering layer isolated from playback lifecycle state.
private struct SplashCanvasContent: View {
    let scene: SplashScene
    let effect: SplashEffect
    let palette: ResolvedSplashPalette
    let progress: Double
    let reduceMotionOpacity: Double
    let useReduceMotion: Bool
    let subtitle: String
    let cellGapRatio: Double
    let glowIntensity: Double

    var body: some View {
        let trimmedSubtitle = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitleAlpha = useReduceMotion
            ? reduceMotionOpacity
            : SplashEasing.smoothstep(0.62, 0.94, progress)

        GeometryReader { geometry in
            let layout = computeLayout(size: geometry.size, grid: scene.grid)
            ZStack(alignment: .top) {
                Canvas(rendersAsynchronously: false) { context, size in
                    let grid = scene.grid
                    guard grid.columns > 0, grid.rows > 0, size.width > 0, size.height > 0 else {
                        return
                    }

                    let cellW = layout.cellW
                    let cellH = layout.cellH
                    let originX = layout.originX
                    let originY = layout.originY

                    let glyphs = scene.evaluate(
                        effect: effect,
                        progress: progress,
                        palette: palette
                    )

                    let gapX = cellW * cellGapRatio
                    let gapY = cellH * (cellGapRatio * 0.65)
                    let bleed: Double = cellGapRatio < 0.01 ? 0.35 : 0.0
                    var textCache: [TextCacheKey: GraphicsContext.ResolvedText] = [:]

                    if useReduceMotion {
                        context.opacity = reduceMotionOpacity
                    }

                    // Pass 1: Optional hardware-accelerated bloom halo for glowing primitives
                    let effectiveGlow = palette.isLightBackground ? glowIntensity * 0.45 : glowIntensity
                    if effectiveGlow > 0.02 {
                        let blurRadius = max(3.0, cellW * (0.9 + effectiveGlow * 1.15))
                        context.drawLayer { layer in
                            layer.addFilter(.blur(radius: blurRadius))
                            if !palette.isLightBackground {
                                layer.blendMode = .plusLighter
                            }
                            layer.opacity = effectiveGlow * palette.glowBlendOpacity * 0.72
                            for glyph in glyphs where glyph.glow > 0.06 && glyph.color.a > 0.04 {
                                drawGlyph(
                                    glyph,
                                    into: &layer,
                                    originX: originX,
                                    originY: originY,
                                    cellW: cellW,
                                    cellH: cellH,
                                    gapX: gapX,
                                    gapY: gapY,
                                    bleed: bleed,
                                    textCache: &textCache
                                )
                            }
                        }
                    }

                    // Pass 2: Crisp geometric foreground pass
                    for glyph in glyphs where glyph.color.a > 0.01 {
                        drawGlyph(
                            glyph,
                            into: &context,
                            originX: originX,
                            originY: originY,
                            cellW: cellW,
                            cellH: cellH,
                            gapX: gapX,
                            gapY: gapY,
                            bleed: bleed,
                            textCache: &textCache
                        )
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)

                if !trimmedSubtitle.isEmpty {
                    let subtitleY = min(
                        max(0, geometry.size.height - 28),
                        layout.originY + layout.artH + 24
                    )
                    Text(trimmedSubtitle.uppercased())
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .tracking(3.2)
                        .foregroundStyle(palette.subtitleColor.swiftUIColor)
                        .opacity(subtitleAlpha)
                        .offset(y: subtitleY + (1.0 - subtitleAlpha) * 4.0)
                }
            }
        }
    }

    private struct GridLayout {
        let cellW: Double
        let cellH: Double
        let artW: Double
        let artH: Double
        let originX: Double
        let originY: Double
    }

    private func computeLayout(size: CGSize, grid: BlockArtGrid) -> GridLayout {
        guard grid.columns > 0, grid.rows > 0, size.width > 0, size.height > 0 else {
            return GridLayout(cellW: 1, cellH: 2, artW: 0, artH: 0, originX: 0, originY: 0)
        }
        let horizontalPadding: Double = min(28, size.width * 0.06)
        let verticalPadding: Double = min(24, size.height * 0.14)
        let usableW = max(1.0, size.width - horizontalPadding * 2.0)
        let usableH = max(1.0, size.height - verticalPadding * 2.0)
        let widthFit = usableW / Double(grid.columns)
        let heightFit = (usableH / Double(grid.rows)) / 2.0
        let cellW = max(1.0, min(11.0, min(widthFit, heightFit)))
        let cellH = cellW * 2.0
        let artW = cellW * Double(grid.columns)
        let artH = cellH * Double(grid.rows)
        let originX = (size.width - artW) * 0.5
        let originY = (size.height - artH) * 0.5
        return GridLayout(cellW: cellW, cellH: cellH, artW: artW, artH: artH, originX: originX, originY: originY)
    }

    private func drawGlyph(
        _ glyph: RenderedGlyph,
        into context: inout GraphicsContext,
        originX: Double,
        originY: Double,
        cellW: Double,
        cellH: Double,
        gapX: Double,
        gapY: Double,
        bleed: Double,
        textCache: inout [TextCacheKey: GraphicsContext.ResolvedText]
    ) {
        let baseW = max(0.5, cellW - gapX) * glyph.widthScale
        let baseH = max(0.5, cellH - gapY) * glyph.heightScale
        let centerX = originX + (glyph.x + 0.5) * cellW
        let centerY = originY + (glyph.y + 0.5) * cellH
        let cellX = centerX - baseW * 0.5
        let cellY = centerY - baseH * 0.5
        let shading = GraphicsContext.Shading.color(glyph.color.swiftUIColor)

        switch glyph.shape {
        case .block(let block):
            let rect: CGRect
            switch block {
            case .full:
                rect = CGRect(
                    x: cellX - bleed * 0.5,
                    y: cellY - bleed * 0.5,
                    width: baseW + bleed,
                    height: baseH + bleed
                )
            case .upperHalf:
                rect = CGRect(
                    x: cellX - bleed * 0.5,
                    y: cellY - bleed * 0.5,
                    width: baseW + bleed,
                    height: baseH * 0.5 + bleed * 0.5
                )
            case .lowerHalf:
                rect = CGRect(
                    x: cellX - bleed * 0.5,
                    y: cellY + baseH * 0.5,
                    width: baseW + bleed,
                    height: baseH * 0.5 + bleed * 0.5
                )
            }
            context.fill(Path(rect), with: shading)

        case .verticalBar(let level):
            let clamped = max(0.08, min(1.0, level))
            let barH = baseH * clamped
            let rect = CGRect(
                x: cellX,
                y: cellY + baseH - barH,
                width: baseW + bleed * 0.5,
                height: barH
            )
            context.fill(Path(rect), with: shading)

        case .horizontalSlice(let thickness):
            let sliceH = max(1.0, baseH * max(0.05, min(1.0, thickness)))
            let rect = CGRect(
                x: cellX,
                y: centerY - sliceH * 0.5,
                width: baseW + bleed * 0.5,
                height: sliceH
            )
            context.fill(Path(rect), with: shading)

        case .quadrant(let mask):
            let qw = baseW * 0.5
            let qh = baseH * 0.5
            if (mask & 0b0001) != 0 {
                context.fill(Path(CGRect(x: cellX, y: cellY, width: qw, height: qh)), with: shading)
            }
            if (mask & 0b0010) != 0 {
                context.fill(Path(CGRect(x: cellX + qw, y: cellY, width: qw, height: qh)), with: shading)
            }
            if (mask & 0b0100) != 0 {
                context.fill(Path(CGRect(x: cellX, y: cellY + qh, width: qw, height: qh)), with: shading)
            }
            if (mask & 0b1000) != 0 {
                context.fill(Path(CGRect(x: cellX + qw, y: cellY + qh, width: qw, height: qh)), with: shading)
            }

        case .particle(let radiusScale):
            let diameter = max(1.5, min(baseW, baseH) * max(0.25, radiusScale) * 1.45)
            let rect = CGRect(
                x: centerX - diameter * 0.5,
                y: centerY - diameter * 0.5,
                width: diameter,
                height: diameter
            )
            context.fill(Path(ellipseIn: rect), with: shading)

        case .ring(let radiusScale, let lineWidthScale):
            let diameter = max(2.0, cellW * max(0.25, radiusScale) * 2.0)
            let rect = CGRect(
                x: centerX - diameter * 0.5,
                y: centerY - diameter * 0.5,
                width: diameter,
                height: diameter
            )
            let lw = max(0.8, cellW * max(0.08, lineWidthScale))
            context.stroke(Path(ellipseIn: rect), with: shading, lineWidth: lw)

        case .crosshair(let thickness):
            let lw = max(0.8, cellW * max(0.06, thickness))
            let halfW = baseW * 0.65
            let halfH = baseH * 0.55
            var path = Path()
            path.move(to: CGPoint(x: centerX - halfW, y: centerY))
            path.addLine(to: CGPoint(x: centerX + halfW, y: centerY))
            path.move(to: CGPoint(x: centerX, y: centerY - halfH))
            path.addLine(to: CGPoint(x: centerX, y: centerY + halfH))
            context.stroke(path, with: shading, lineWidth: lw)

        case .lineSegment(let dx, let dy, let thickness):
            let start = CGPoint(x: centerX, y: centerY)
            let end = CGPoint(x: centerX + dx * cellW, y: centerY + dy * cellH)
            var path = Path()
            path.move(to: start)
            path.addLine(to: end)
            let lw = max(0.8, cellW * max(0.06, thickness))
            context.stroke(
                path,
                with: shading,
                style: StrokeStyle(lineWidth: lw, lineCap: .round)
            )

        case .glyphText(let symbol):
            let fontSize = max(6.0, cellH * 0.88)
            let packed = (UInt32(max(0, min(31, Int(glyph.color.r * 31)))) << 20)
                | (UInt32(max(0, min(31, Int(glyph.color.g * 31)))) << 14)
                | (UInt32(max(0, min(31, Int(glyph.color.b * 31)))) << 8)
                | UInt32(max(0, min(15, Int(glyph.color.a * 15))))
            let textKey = TextCacheKey(symbol: symbol, rgbaPacked: packed)
            let resolved: GraphicsContext.ResolvedText
            if let cached = textCache[textKey] {
                resolved = cached
            } else {
                let text = Text(symbol)
                    .font(.system(size: fontSize, weight: .bold, design: .monospaced))
                    .foregroundStyle(glyph.color.swiftUIColor)
                let built = context.resolve(text)
                textCache[textKey] = built
                resolved = built
            }
            context.draw(resolved, at: CGPoint(x: centerX, y: centerY), anchor: .center)

        case .softPuff(let radiusScale):
            let radius = max(3.0, min(baseW, baseH) * max(0.3, radiusScale))
            let rect = CGRect(
                x: centerX - radius,
                y: centerY - radius,
                width: radius * 2.0,
                height: radius * 2.0
            )
            let gradient = Gradient(colors: [
                glyph.color.swiftUIColor,
                glyph.color.withAlpha(0.0).swiftUIColor,
            ])
            let radial = GraphicsContext.Shading.radialGradient(
                gradient,
                center: CGPoint(x: centerX, y: centerY),
                startRadius: 0.0,
                endRadius: radius
            )
            context.fill(Path(ellipseIn: rect), with: radial)
        }
    }
}
