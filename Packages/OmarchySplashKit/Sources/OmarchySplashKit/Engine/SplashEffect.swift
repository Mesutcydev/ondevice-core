import Foundation

/// Filter categories for browsing all 37 Omarchy/`ttfx` animations.
public enum SplashEffectCategory: String, CaseIterable, Identifiable, Sendable, Hashable {
    case all
    case featured
    case signature
    case cyber
    case physics
    case weather
    case motion

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: "All"
        case .featured: "Featured"
        case .signature: "Originals"
        case .cyber: "Cyber"
        case .physics: "Physics"
        case .weather: "Elements"
        case .motion: "Kinetic"
        }
    }
}

/// All 37 audited Omarchy/`ttfx` screensaver animations, adapted as splash-ready iOS effects.
public enum SplashEffect: String, CaseIterable, Identifiable, Sendable, Hashable {
    // Featured (6)
    case beams
    case burn
    case colorShift
    case spotlights
    case waves
    case fireworks

    // Originals (10)
    case sonar
    case aurora
    case prism
    case domino
    case blueprint
    case solarOrbit
    case pulse
    case tetrisDrop
    case quantumPhase
    case eclipse

    // Cyber (7)
    case binaryPath
    case decrypt
    case matrix
    case errorCorrect
    case print
    case synthGrid
    case vhsTape

    // Physics (8)
    case blackHole
    case bouncyBalls
    case bubbles
    case crumble
    case orbitingVolley
    case rings
    case spray
    case swarm

    // Elements (5)
    case rain
    case smoke
    case thunderstorm
    case laserEtch
    case unstable

    // Kinetic (11)
    case expand
    case highlight
    case middleOut
    case overflow
    case pour
    case randomSequence
    case scattered
    case slice
    case slide
    case sweep
    case wipe

    public var id: String { rawValue }

    /// Case-insensitive lookup supporting rawValue and original `ttfx` CLI names (e.g. `orbittingvolley`, `colorshift`).
    public init?(cliName: String) {
        let normalized = cliName
            .lowercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
        if normalized == "orbittingvolley" {
            self = .orbitingVolley
            return
        }
        guard let match = Self.allCases.first(where: { $0.rawValue.lowercased() == normalized }) else {
            return nil
        }
        self = match
    }

    public var category: SplashEffectCategory {
        switch self {
        case .beams, .burn, .colorShift, .spotlights, .waves, .fireworks:
            .featured
        case .sonar, .aurora, .prism, .domino, .blueprint, .solarOrbit, .pulse, .tetrisDrop, .quantumPhase, .eclipse:
            .signature
        case .binaryPath, .decrypt, .matrix, .errorCorrect, .print, .synthGrid, .vhsTape:
            .cyber
        case .blackHole, .bouncyBalls, .bubbles, .crumble, .orbitingVolley, .rings, .spray, .swarm:
            .physics
        case .rain, .smoke, .thunderstorm, .laserEtch, .unstable:
            .weather
        case .expand, .highlight, .middleOut, .overflow, .pour, .randomSequence, .scattered, .slice, .slide, .sweep, .wipe:
            .motion
        }
    }

    public var displayName: String {
        switch self {
        case .beams: "Beams"
        case .burn: "Burn"
        case .colorShift: "ColorShift"
        case .spotlights: "Spotlights"
        case .waves: "Waves"
        case .fireworks: "Fireworks"
        case .sonar: "Sonar"
        case .aurora: "Aurora"
        case .prism: "Prism"
        case .domino: "Domino"
        case .blueprint: "Blueprint"
        case .solarOrbit: "SolarOrbit"
        case .pulse: "Pulse"
        case .tetrisDrop: "TetrisDrop"
        case .quantumPhase: "Quantum"
        case .eclipse: "Eclipse"
        case .binaryPath: "BinaryPath"
        case .decrypt: "Decrypt"
        case .matrix: "Matrix"
        case .errorCorrect: "ErrorCorrect"
        case .print: "Print"
        case .synthGrid: "SynthGrid"
        case .vhsTape: "VHSTape"
        case .blackHole: "BlackHole"
        case .bouncyBalls: "BouncyBalls"
        case .bubbles: "Bubbles"
        case .crumble: "Crumble"
        case .orbitingVolley: "OrbitingVolley"
        case .rings: "Rings"
        case .spray: "Spray"
        case .swarm: "Swarm"
        case .rain: "Rain"
        case .smoke: "Smoke"
        case .thunderstorm: "Thunderstorm"
        case .laserEtch: "LaserEtch"
        case .unstable: "Unstable"
        case .expand: "Expand"
        case .highlight: "Highlight"
        case .middleOut: "MiddleOut"
        case .overflow: "Overflow"
        case .pour: "Pour"
        case .randomSequence: "RandomSeq"
        case .scattered: "Scattered"
        case .slice: "Slice"
        case .slide: "Slide"
        case .sweep: "Sweep"
        case .wipe: "Wipe"
        }
    }

    public var tagline: String {
        switch self {
        case .beams: "Crossed laser sweeps & sheen"
        case .burn: "Organic ignition & rising embers"
        case .colorShift: "Liquid diagonal spectrum sweep"
        case .spotlights: "Orbital stage beams & flood"
        case .waves: "Dual-sine equalizer swell"
        case .fireworks: "Rising bursts converging home"
        case .sonar: "Radar sweep & phosphor rings"
        case .aurora: "Swaying polar light curtains"
        case .prism: "RGB spectral split converging"
        case .domino: "3D-foreshortened tip cascade"
        case .blueprint: "CAD axes & technical fill"
        case .solarOrbit: "Tilted Keplerian ring detach"
        case .pulse: "Double-beat ECG focus wave"
        case .tetrisDrop: "Arcade stroke stack & lock"
        case .quantumPhase: "Wavefunction collapse reveal"
        case .eclipse: "Solar corona disk sweep"
        case .binaryPath: "Manhattan PCB bit streams"
        case .decrypt: "Cipher scramble locking crisp"
        case .matrix: "Digital rain crystallizing text"
        case .errorCorrect: "Swapped cells self-correcting"
        case .print: "Line-printer head & return"
        case .synthGrid: "Neon wireframe grid materializer"
        case .vhsTape: "Tracking shear & RGB ghosting"
        case .blackHole: "Spiral singularity & shockwave"
        case .bouncyBalls: "Damped parabolic bounce drop"
        case .bubbles: "Floating rings popping to text"
        case .crumble: "Debris shatter & vacuum forge"
        case .orbitingVolley: "Orbital launchers firing blocks"
        case .rings: "Concentric rings unspooling"
        case .spray: "Nozzle arc droplet painter"
        case .swarm: "Flocking fireflies peeling home"
        case .rain: "Falling streaks & splash settle"
        case .smoke: "Curl plumes parting cleanly"
        case .thunderstorm: "Lightning bolts & storm rain"
        case .laserEtch: "Precision beam engraving cells"
        case .unstable: "Jitter overheat, blast, settle"
        case .expand: "Radial center-out bloom"
        case .highlight: "Dual diagonal specular bands"
        case .middleOut: "Spine-first horizontal fan"
        case .overflow: "Terminal scroll row lock-in"
        case .pour: "Staggered vertical waterfall"
        case .randomSequence: "Shuffled cell flash reveal"
        case .scattered: "Starfield gliding into lock"
        case .slice: "Alternating row edge slices"
        case .slide: "Alternating side glide-in"
        case .sweep: "Two-pass curtain reveal"
        case .wipe: "Glowing diagonal curtain wipe"
        }
    }

    public var symbolName: String {
        switch self {
        case .beams: "rays"
        case .burn: "flame.fill"
        case .colorShift: "paintpalette.fill"
        case .spotlights: "flashlight.on.fill"
        case .waves: "waveform"
        case .fireworks: "sparkles"
        case .sonar: "dot.radiowaves.left.and.right"
        case .aurora: "wind"
        case .prism: "triangle.fill"
        case .domino: "rectangle.stack.fill"
        case .blueprint: "ruler.fill"
        case .solarOrbit: "globe"
        case .pulse: "waveform.path.ecg"
        case .tetrisDrop: "square.grid.2x2.fill"
        case .quantumPhase: "atom"
        case .eclipse: "moon.circle.fill"
        case .binaryPath: "point.3.connected.trianglepath.dotted"
        case .decrypt: "lock.open.fill"
        case .matrix: "chevron.left.forwardslash.chevron.right"
        case .errorCorrect: "arrow.triangle.2.circlepath"
        case .print: "printer.fill"
        case .synthGrid: "grid"
        case .vhsTape: "film.stack"
        case .blackHole: "hurricane"
        case .bouncyBalls: "circle.fill"
        case .bubbles: "bubbles.and.sparkles"
        case .crumble: "square.grid.3x3.topleft.filled"
        case .orbitingVolley: "scope"
        case .rings: "circle.dashed"
        case .spray: "aqi.medium"
        case .swarm: "sparkle"
        case .rain: "cloud.rain.fill"
        case .smoke: "smoke.fill"
        case .thunderstorm: "cloud.bolt.rain.fill"
        case .laserEtch: "wand.and.stars"
        case .unstable: "exclamationmark.triangle.fill"
        case .expand: "arrow.up.left.and.arrow.down.right"
        case .highlight: "sun.max.fill"
        case .middleOut: "arrow.left.and.right"
        case .overflow: "arrow.up.to.line"
        case .pour: "arrow.down.to.line"
        case .randomSequence: "dice.fill"
        case .scattered: "star.fill"
        case .slice: "rectangle.split.1x2.fill"
        case .slide: "arrow.right.arrow.left"
        case .sweep: "rectangle.righthalf.inset.filled"
        case .wipe: "square.split.diagonal.fill"
        }
    }

    public var recommendedDuration: Double {
        switch self {
        case .beams: 2.0
        case .burn: 2.2
        case .colorShift: 1.9
        case .spotlights: 2.1
        case .waves: 2.0
        case .fireworks: 2.4
        case .sonar: 2.2
        case .aurora: 2.3
        case .prism: 1.9
        case .domino: 2.0
        case .blueprint: 2.3
        case .solarOrbit: 2.4
        case .pulse: 2.1
        case .tetrisDrop: 2.2
        case .quantumPhase: 2.2
        case .eclipse: 2.4
        case .binaryPath: 2.3
        case .decrypt: 2.2
        case .matrix: 2.5
        case .errorCorrect: 2.1
        case .print: 2.0
        case .synthGrid: 2.1
        case .vhsTape: 2.0
        case .blackHole: 2.5
        case .bouncyBalls: 2.3
        case .bubbles: 2.4
        case .crumble: 2.3
        case .orbitingVolley: 2.3
        case .rings: 2.4
        case .spray: 2.2
        case .swarm: 2.6
        case .rain: 2.0
        case .smoke: 2.1
        case .thunderstorm: 2.3
        case .laserEtch: 2.2
        case .unstable: 2.2
        case .expand: 1.4
        case .highlight: 1.5
        case .middleOut: 1.5
        case .overflow: 1.4
        case .pour: 1.8
        case .randomSequence: 1.7
        case .scattered: 1.8
        case .slice: 1.6
        case .slide: 1.6
        case .sweep: 1.7
        case .wipe: 1.5
        }
    }

    public var accentHex: UInt32 {
        switch self {
        case .beams: 0x00D1FF
        case .burn: 0xFE650D
        case .colorShift: 0xA855F7
        case .spotlights: 0xF0C43A
        case .waves: 0x31A0D4
        case .fireworks: 0xFC7B8A
        case .sonar: 0x22C55E
        case .aurora: 0x2DD4BF
        case .prism: 0x38BDF8
        case .domino: 0xF59E0B
        case .blueprint: 0x3B82F6
        case .solarOrbit: 0xFBBF24
        case .pulse: 0xF43F5E
        case .tetrisDrop: 0xA855F7
        case .quantumPhase: 0x818CF8
        case .eclipse: 0xFDBA74
        case .binaryPath: 0x00E676
        case .decrypt: 0xEDA000
        case .matrix: 0x4CAF50
        case .errorCorrect: 0xFF5252
        case .print: 0x00FFA0
        case .synthGrid: 0xE040FB
        case .vhsTape: 0xFF2A6D
        case .blackHole: 0x60A5FA
        case .bouncyBalls: 0x43C6AC
        case .bubbles: 0x02FF7F
        case .crumble: 0x5CE1FF
        case .orbitingVolley: 0x44D492
        case .rings: 0xB558F1
        case .spray: 0x38BDF8
        case .swarm: 0x76FF03
        case .rain: 0x5092FC
        case .smoke: 0x94A3B8
        case .thunderstorm: 0xFDE047
        case .laserEtch: 0x00E5FF
        case .unstable: 0xFF6D00
        case .expand: 0x00D1FF
        case .highlight: 0xE2E8F0
        case .middleOut: 0x2AD7FF
        case .overflow: 0x1E99DB
        case .pour: 0x38BDF8
        case .randomSequence: 0x7FE8FF
        case .scattered: 0xAB9DFF
        case .slice: 0x06BBED
        case .slide: 0xDD1F3F
        case .sweep: 0x00D1FF
        case .wipe: 0x97349A
        }
    }
}

/// Lifecycle phase emitted by `OmarchySplashView`.
public enum SplashPhase: String, Sendable, Equatable {
    case animating
    case holding
    case completed
}
