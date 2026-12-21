import Foundation

/// Precomputed per-grid metadata so each 120Hz frame allocates minimal state across all 37 effects.
public struct SplashScene: Sendable, Equatable {
    public struct RowBeam: Sendable, Equatable {
        public let row: Int
        public let startTime: Double
        public let duration: Double
        public let fromLeft: Bool
    }

    public struct ColBeam: Sendable, Equatable {
        public let col: Int
        public let startTime: Double
        public let duration: Double
        public let fromTop: Bool
    }

    public struct FireworkCluster: Sendable, Equatable {
        public let index: Int
        public let apexX: Double
        public let apexY: Double
        public let launchX: Double
        public let launchStart: Double
        public let burstTime: Double
        public let accentIndex: Int
    }

    public struct CellFireworkData: Sendable, Equatable {
        public let clusterIndex: Int
        public let burstAngle: Double
        public let burstSpeed: Double
        public let swirlOffset: Double
        public let settleStart: Double
        public let settleEnd: Double
    }

    public let grid: BlockArtGrid
    public let seed: UInt64
    public let cellNoise: [Double]
    public let columnNoise: [Double]
    public let shuffledCellRank: [Double]
    public let errorSwapPartner: [Int]
    public let scatterOrigin: [(x: Double, y: Double)]
    public let etchOrder: [Int]
    public let rowBeams: [RowBeam]
    public let rowBeamByRow: [RowBeam?]
    public let colBeams: [ColBeam]
    public let rowBeamActivationTime: [Double]
    public let colBeamActivationTime: [Double]
    public let burnIgnitionTimes: [Double]
    public let burnSeeds: [(x: Double, y: Double)]
    public let fireworkClusters: [FireworkCluster]
    public let cellFireworkData: [CellFireworkData]

    public static func == (lhs: SplashScene, rhs: SplashScene) -> Bool {
        lhs.seed == rhs.seed
            && lhs.grid == rhs.grid
            && lhs.burnIgnitionTimes == rhs.burnIgnitionTimes
    }

    public init(
        text: String,
        letterSpacing: Int = 2,
        maxColumnsPerLine: Int? = 96,
        seed: UInt64 = 42
    ) {
        let grid = BlockArtRenderer.buildGrid(
            text,
            letterSpacing: letterSpacing,
            maxColumnsPerLine: maxColumnsPerLine
        )
        self.grid = grid
        self.seed = seed

        var rng = SeededRNG(seed: seed)
        let cellCount = grid.cells.count
        let widthD = Double(max(1, grid.columns))
        let heightD = Double(max(1, grid.rows))

        // Per-cell deterministic noise
        var noise: [Double] = []
        noise.reserveCapacity(cellCount)
        for _ in 0..<cellCount {
            noise.append(rng.nextUnit())
        }
        self.cellNoise = noise

        // Per-column deterministic noise
        var colNoise: [Double] = []
        colNoise.reserveCapacity(max(1, grid.columns))
        for _ in 0..<max(1, grid.columns) {
            colNoise.append(rng.nextUnit())
        }
        self.columnNoise = colNoise

        // Normalized shuffled order per cell (0...1)
        let perm = Self.shuffledIndices(count: cellCount, rng: &rng)
        var ranks = Array(repeating: 0.0, count: cellCount)
        let rankDenom = max(1.0, Double(cellCount - 1))
        for (orderIdx, cellIdx) in perm.enumerated() {
            ranks[cellIdx] = Double(orderIdx) / rankDenom
        }
        self.shuffledCellRank = ranks

        // Deterministic paired swap partner for `errorCorrect`
        var swapPartner = Array(0..<cellCount)
        var i = 0
        while i + 1 < perm.count {
            let a = perm[i]
            let b = perm[i + 1]
            swapPartner[a] = b
            swapPartner[b] = a
            i += 2
        }
        self.errorSwapPartner = swapPartner

        // Viewport-spread scatter origins for `scattered`, `blackHole`, `unstable`
        var origins: [(x: Double, y: Double)] = []
        origins.reserveCapacity(cellCount)
        for _ in 0..<cellCount {
            let sx = rng.nextDouble(in: (-widthD * 0.28)...(widthD * 1.28))
            let sy = rng.nextDouble(in: (-heightD * 1.35)...(heightD * 2.35))
            origins.append((sx, sy))
        }
        self.scatterOrigin = origins

        // Pre-sorted engraving order for `laserEtch` (eliminates per-frame sort allocation)
        self.etchOrder = grid.cells.indices.sorted { ia, ib in
            let a = grid.cells[ia]
            let b = grid.cells[ib]
            if a.letterIndex != b.letterIndex { return a.letterIndex < b.letterIndex }
            if a.row != b.row { return a.row < b.row }
            return a.col < b.col
        }

        // Row & column beams for `beams`
        var rBeams: [RowBeam] = []
        var rByRow = Array<RowBeam?>(repeating: nil, count: max(1, grid.rows))
        var rActivation = Array(repeating: 0.0, count: max(1, grid.rows))
        rBeams.reserveCapacity(grid.rows)
        let rowOrder = Self.shuffledIndices(count: grid.rows, rng: &rng)
        for (orderIdx, row) in rowOrder.enumerated() {
            let frac = grid.rows <= 1 ? 0.0 : Double(orderIdx) / Double(grid.rows - 1)
            let start = frac * 0.30 + rng.nextDouble(in: 0.0...0.04)
            let dur = rng.nextDouble(in: 0.24...0.34)
            let fromLeft = (orderIdx % 2 == 0)
            let beam = RowBeam(row: row, startTime: start, duration: dur, fromLeft: fromLeft)
            rBeams.append(beam)
            rByRow[row] = beam
            rActivation[row] = start
        }
        self.rowBeams = rBeams
        self.rowBeamByRow = rByRow
        self.rowBeamActivationTime = rActivation

        var cBeams: [ColBeam] = []
        var cActivation = Array(repeating: 0.45, count: max(1, grid.columns))
        let colStep = max(1, grid.columns / 26)
        var candidateCols: [Int] = []
        var c = 0
        while c < grid.columns {
            candidateCols.append(c)
            c += colStep
        }
        if let last = candidateCols.last, last != grid.columns - 1 {
            candidateCols.append(max(0, grid.columns - 1))
        }
        let colOrder = Self.shuffledIndices(count: candidateCols.count, rng: &rng)
        for (orderIdx, posIdx) in colOrder.enumerated() {
            let col = candidateCols[posIdx]
            let frac = candidateCols.count <= 1 ? 0.0 : Double(orderIdx) / Double(candidateCols.count - 1)
            let start = 0.04 + frac * 0.40 + rng.nextDouble(in: 0.0...0.03)
            let dur = rng.nextDouble(in: 0.22...0.32)
            let fromTop = rng.nextUnit() < 0.68
            cBeams.append(ColBeam(col: col, startTime: start, duration: dur, fromTop: fromTop))
        }
        for col in 0..<grid.columns {
            var best = 0.50
            for beam in cBeams {
                let dist = abs(beam.col - col)
                let adjusted = beam.startTime + beam.duration * 0.35 + Double(dist) * 0.008
                if adjusted < best { best = adjusted }
            }
            cActivation[col] = min(best, 0.72)
        }
        self.colBeams = cBeams
        self.colBeamActivationTime = cActivation

        // Burn ignition seeds (3 balanced seeds across the wordmark)
        let seeds: [(x: Double, y: Double)] = [
            (widthD * rng.nextDouble(in: 0.14...0.26), heightD * rng.nextDouble(in: 0.45...0.85)),
            (widthD * rng.nextDouble(in: 0.46...0.58), heightD * rng.nextDouble(in: 0.18...0.65)),
            (widthD * rng.nextDouble(in: 0.74...0.88), heightD * rng.nextDouble(in: 0.35...0.80)),
        ]
        self.burnSeeds = seeds

        var ignitions: [Double] = []
        ignitions.reserveCapacity(cellCount)
        let normScale = max(1.0, hypot(widthD * 0.36, heightD * 0.9))
        for (idx, cell) in grid.cells.enumerated() {
            var minDist = Double.greatestFiniteMagnitude
            for s in seeds {
                let dx = Double(cell.col) - s.x
                let dy = (Double(cell.row) - s.y) * 1.6
                let d = hypot(dx, dy)
                if d < minDist { minDist = d }
            }
            let jitter = (noise[idx] - 0.5) * 0.14
            let t = SplashEasing.clamp01(0.01 + (minDist / normScale) * 0.54 + jitter)
            ignitions.append(min(t, 0.62))
        }
        self.burnIgnitionTimes = ignitions

        // Firework clusters (3-5 balanced clusters across horizontal width)
        let clusterCount = max(3, min(5, max(3, grid.columns / 18)))
        var clusters: [FireworkCluster] = []
        clusters.reserveCapacity(clusterCount)
        for ci in 0..<clusterCount {
            let frac = (Double(ci) + 0.5) / Double(clusterCount)
            let apexX = widthD * frac + rng.nextDouble(in: -widthD * 0.03...widthD * 0.03)
            let apexY = heightD * rng.nextDouble(in: 0.12...0.52)
            let launchX = apexX + rng.nextDouble(in: -widthD * 0.06...widthD * 0.06)
            let launchStart = Double(ci) * 0.045
            let burstTime = launchStart + rng.nextDouble(in: 0.16...0.21)
            clusters.append(
                FireworkCluster(
                    index: ci,
                    apexX: apexX,
                    apexY: apexY,
                    launchX: launchX,
                    launchStart: launchStart,
                    burstTime: burstTime,
                    accentIndex: ci
                )
            )
        }
        self.fireworkClusters = clusters

        var fwData: [CellFireworkData] = []
        fwData.reserveCapacity(cellCount)
        for cell in grid.cells {
            let ci = min(
                clusterCount - 1,
                max(0, Int((cell.normalizedX * Double(clusterCount)).rounded(.down)))
            )
            let angle = rng.nextDouble(in: 0...(2.0 * .pi))
            let speed = rng.nextDouble(in: 3.0...10.5)
            let swirl = rng.nextDouble(in: -2.4...2.4)
            let settleStart = clusters[ci].burstTime + rng.nextDouble(in: 0.14...0.24)
            let settleEnd = min(0.95, settleStart + rng.nextDouble(in: 0.24...0.36))
            fwData.append(
                CellFireworkData(
                    clusterIndex: ci,
                    burstAngle: angle,
                    burstSpeed: speed,
                    swirlOffset: swirl,
                    settleStart: settleStart,
                    settleEnd: settleEnd
                )
            )
        }
        self.cellFireworkData = fwData
    }

    /// Evaluates the exact list of render primitives for `effect` at normalized `progress` (0...1).
    public func evaluate(
        effect: SplashEffect,
        progress: Double,
        palette: ResolvedSplashPalette
    ) -> [RenderedGlyph] {
        let p = SplashEasing.clamp01(progress)
        guard !grid.isEmpty else { return [] }

        // Guaranteed 100% fidelity on completion frame across every single effect.
        if p >= 0.9999 {
            return settledGlyphs(palette: palette)
        }

        switch effect {
        // Featured (6)
        case .beams:
            return BeamsEffect.evaluate(scene: self, progress: p, palette: palette)
        case .burn:
            return BurnEffect.evaluate(scene: self, progress: p, palette: palette)
        case .colorShift:
            return ColorShiftEffect.evaluate(scene: self, progress: p, palette: palette)
        case .spotlights:
            return SpotlightsEffect.evaluate(scene: self, progress: p, palette: palette)
        case .waves:
            return WavesEffect.evaluate(scene: self, progress: p, palette: palette)
        case .fireworks:
            return FireworksEffect.evaluate(scene: self, progress: p, palette: palette)

        // Originals (10)
        case .sonar:
            return SonarEffect.evaluate(scene: self, progress: p, palette: palette)
        case .aurora:
            return AuroraEffect.evaluate(scene: self, progress: p, palette: palette)
        case .prism:
            return PrismEffect.evaluate(scene: self, progress: p, palette: palette)
        case .domino:
            return DominoEffect.evaluate(scene: self, progress: p, palette: palette)
        case .blueprint:
            return BlueprintEffect.evaluate(scene: self, progress: p, palette: palette)
        case .solarOrbit:
            return SolarOrbitEffect.evaluate(scene: self, progress: p, palette: palette)
        case .pulse:
            return PulseEffect.evaluate(scene: self, progress: p, palette: palette)
        case .tetrisDrop:
            return TetrisDropEffect.evaluate(scene: self, progress: p, palette: palette)
        case .quantumPhase:
            return QuantumPhaseEffect.evaluate(scene: self, progress: p, palette: palette)
        case .eclipse:
            return EclipseEffect.evaluate(scene: self, progress: p, palette: palette)

        // Cyber (7)
        case .binaryPath:
            return BinaryPathEffect.evaluate(scene: self, progress: p, palette: palette)
        case .decrypt:
            return DecryptEffect.evaluate(scene: self, progress: p, palette: palette)
        case .matrix:
            return MatrixEffect.evaluate(scene: self, progress: p, palette: palette)
        case .errorCorrect:
            return ErrorCorrectEffect.evaluate(scene: self, progress: p, palette: palette)
        case .print:
            return PrintEffect.evaluate(scene: self, progress: p, palette: palette)
        case .synthGrid:
            return SynthGridEffect.evaluate(scene: self, progress: p, palette: palette)
        case .vhsTape:
            return VHSTapeEffect.evaluate(scene: self, progress: p, palette: palette)

        // Physics (8)
        case .blackHole:
            return BlackHoleEffect.evaluate(scene: self, progress: p, palette: palette)
        case .bouncyBalls:
            return BouncyBallsEffect.evaluate(scene: self, progress: p, palette: palette)
        case .bubbles:
            return BubblesEffect.evaluate(scene: self, progress: p, palette: palette)
        case .crumble:
            return CrumbleEffect.evaluate(scene: self, progress: p, palette: palette)
        case .orbitingVolley:
            return OrbitingVolleyEffect.evaluate(scene: self, progress: p, palette: palette)
        case .rings:
            return RingsEffect.evaluate(scene: self, progress: p, palette: palette)
        case .spray:
            return SprayEffect.evaluate(scene: self, progress: p, palette: palette)
        case .swarm:
            return SwarmEffect.evaluate(scene: self, progress: p, palette: palette)

        // Elements (5)
        case .rain:
            return RainEffect.evaluate(scene: self, progress: p, palette: palette)
        case .smoke:
            return SmokeEffect.evaluate(scene: self, progress: p, palette: palette)
        case .thunderstorm:
            return ThunderstormEffect.evaluate(scene: self, progress: p, palette: palette)
        case .laserEtch:
            return LaserEtchEffect.evaluate(scene: self, progress: p, palette: palette)
        case .unstable:
            return UnstableEffect.evaluate(scene: self, progress: p, palette: palette)

        // Kinetic (11)
        case .expand:
            return ExpandEffect.evaluate(scene: self, progress: p, palette: palette)
        case .highlight:
            return HighlightEffect.evaluate(scene: self, progress: p, palette: palette)
        case .middleOut:
            return MiddleOutEffect.evaluate(scene: self, progress: p, palette: palette)
        case .overflow:
            return OverflowEffect.evaluate(scene: self, progress: p, palette: palette)
        case .pour:
            return PourEffect.evaluate(scene: self, progress: p, palette: palette)
        case .randomSequence:
            return RandomSequenceEffect.evaluate(scene: self, progress: p, palette: palette)
        case .scattered:
            return ScatteredEffect.evaluate(scene: self, progress: p, palette: palette)
        case .slice:
            return SliceEffect.evaluate(scene: self, progress: p, palette: palette)
        case .slide:
            return SlideEffect.evaluate(scene: self, progress: p, palette: palette)
        case .sweep:
            return SweepEffect.evaluate(scene: self, progress: p, palette: palette)
        case .wipe:
            return WipeEffect.evaluate(scene: self, progress: p, palette: palette)
        }
    }

    func settledGlyphs(palette: ResolvedSplashPalette) -> [RenderedGlyph] {
        var out: [RenderedGlyph] = []
        out.reserveCapacity(grid.cells.count)
        for cell in grid.cells {
            out.append(
                RenderedGlyph(
                    x: Double(cell.col),
                    y: Double(cell.row),
                    shape: .block(cell.glyph),
                    color: palette.finalColor(
                        normalizedX: cell.normalizedX,
                        normalizedY: cell.normalizedY
                    ).withAlpha(1.0),
                    glow: 0.14
                )
            )
        }
        return out
    }

    private static func shuffledIndices(count: Int, rng: inout SeededRNG) -> [Int] {
        var array = Array(0..<count)
        guard count > 1 else { return array }
        for i in stride(from: count - 1, through: 1, by: -1) {
            let j = rng.nextInt(in: 0...i)
            array.swapAt(i, j)
        }
        return array
    }
}
