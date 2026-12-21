import Foundation
import Testing
@testable import OmarchySplashKit

private let referenceOnDeviceLines: [String] = [
    " ▄█████▄              ███████▄                         ███",
    "███   ███             ███   ███",
    "███   ███  ██▄████▄   ███   ███   ▄█████▄   ███   ███  ███   ▄█████▄    ▄█████▄",
    "███   ███  ███▀▀▀███  ███   ███  ███   ███  ███   ███  ███  ███   ███  ███   ███",
    "███   ███  ███   ███  ███   ███  ███▄▄▄███  ▀███ ███▀  ███  ███        ███▄▄▄███",
    "███   ███  ███   ███  ███   ███  ███▀▀▀▀▀▀   ▀█████▀   ███  ███        ███▀▀▀▀▀▀",
    "███   ███  ███   ███  ███   ███  ███   ▄▄▄    ▀███▀    ███  ███   ███  ███   ▄▄▄",
    " ▀█████▀   ███   ███  ███████▀    ▀█████▀      ▀█▀     ███   ▀█████▀    ▀█████▀",
]

@Suite("OmarchySplashKit BlockArt Tests")
struct BlockArtTests {
    @Test("OnDevice matches reference ondevice-screensaver.txt byte-for-byte")
    func onDeviceExactMatch() {
        let lines = BlockArtRenderer.renderLines("OnDevice", letterSpacing: 2, maxColumnsPerLine: nil)
        #expect(lines.count == 8)
        #expect(lines == referenceOnDeviceLines)

        let grid = BlockArtRenderer.buildGrid("OnDevice", letterSpacing: 2, maxColumnsPerLine: nil)
        #expect(grid.rows == 8)
        #expect(grid.columns == 80)
        #expect(grid.cells.count == 319)
    }

    @Test("Digits, symbols, lowercase fallback, and unknown characters produce valid grids")
    func extendedAlphabetAndFallback() {
        for sample in ["v2.0", "AI/OS", "LOCAL_AI", "SWIFT!", "A&B+C:1", "hello", "???", "   "] {
            let grid = BlockArtRenderer.buildGrid(sample, letterSpacing: 2, maxColumnsPerLine: 96)
            #expect(grid.rows >= 8)
            #expect(grid.columns > 0)
            #expect(!grid.cells.isEmpty)
        }
    }

    @Test("Word wrapping and explicit newlines center cleanly with vertical gap")
    func wrappingAndNewlines() {
        let explicit = BlockArtRenderer.buildGrid("ON\nAI", letterSpacing: 2, maxColumnsPerLine: nil)
        #expect(explicit.rows == 18) // 8 + 2 gap + 8
        #expect(!explicit.cells.isEmpty)

        let wrapped = BlockArtRenderer.buildGrid("LOCAL INTELLIGENCE ENGINE", letterSpacing: 2, maxColumnsPerLine: 96)
        #expect(wrapped.rows == 28) // 3 wrapped lines: 8 + 2 + 8 + 2 + 8
        #expect(wrapped.columns == 122) // single word "INTELLIGENCE" stays intact on its own line

        let fits = BlockArtRenderer.buildGrid("LOCAL AI ON DEVICE", letterSpacing: 2, maxColumnsPerLine: 96)
        #expect(fits.rows == 18)
        #expect(fits.columns <= 96)
    }
}

@Suite("OmarchySplashKit Effect & Theme Tests")
struct EffectAndThemeTests {
    @Test("All 47 effects pass early visibility, determinism, p=0.98 continuity, and exact t=1.0 fidelity")
    func effectsInvariants() {
        #expect(SplashEffect.allCases.count == 47)
        let scene = SplashScene(text: "OnDevice", letterSpacing: 2, maxColumnsPerLine: nil, seed: 42)
        let expected = scene.grid.cells

        for effect in SplashEffect.allCases {
            for theme in [SplashTheme.vantablack, .ttfxNeon] {
                let palette = theme.resolve(effect: effect, colorScheme: .dark)
                let early = scene.evaluate(effect: effect, progress: 0.02, palette: palette)
                #expect(!early.isEmpty, "Expected visible glyphs at t=0.02 for \(effect.rawValue)")
                let maxAlphaEarly = early.map(\.color.a).max() ?? 0.0
                #expect(maxAlphaEarly > 0.1, "Expected legible alpha at t=0.02 for \(effect.rawValue)")
            }

            let palette = SplashTheme.ttfxNeon.resolve(effect: effect, colorScheme: .dark)

            // Deterministic repeatability with identical seed
            let midA = scene.evaluate(effect: effect, progress: 0.45, palette: palette)
            let midB = scene.evaluate(effect: effect, progress: 0.45, palette: palette)
            #expect(midA == midB, "Expected deterministic output for \(effect.rawValue)")

            // Strict continuity audit at p=0.98: every target cell must already be settled cleanly (zero snaps/teleports)
            let nearEnd = scene.evaluate(effect: effect, progress: 0.98, palette: palette)
            var matched = 0
            for target in expected {
                let found = nearEnd.contains { g in
                    guard case .block(let b) = g.shape, b == target.glyph else { return false }
                    return abs(g.x - Double(target.col)) <= 0.35
                        && abs(g.y - Double(target.row)) <= 0.35
                        && g.color.a >= 0.94
                }
                if found { matched += 1 }
            }
            #expect(matched == expected.count, "Continuity audit failed at p=0.98 for \(effect.rawValue): \(matched)/\(expected.count) settled")

            // 100% settled fidelity at t=1.0
            let settled = scene.evaluate(effect: effect, progress: 1.0, palette: palette)
            #expect(settled.count == expected.count, "Expected exact cell count at t=1.0 for \(effect.rawValue)")
            for (rendered, target) in zip(settled, expected) {
                #expect(rendered.x == Double(target.col))
                #expect(rendered.y == Double(target.row))
                #expect(rendered.shape == .block(target.glyph))
                #expect(rendered.color.a >= 0.99)
            }
        }
    }

    @Test("All 47 effects meet 120Hz CPU evaluation budget (< 2.0 ms/frame average)")
    func performanceAudit() {
        let scene = SplashScene(text: "OnDevice", letterSpacing: 2, maxColumnsPerLine: nil, seed: 42)
        let samples: [Double] = [0.05, 0.15, 0.25, 0.35, 0.45, 0.55, 0.65, 0.75, 0.85, 0.95]
        let clock = ContinuousClock()
        var totalSeconds = 0.0
        var totalFrames = 0

        for effect in SplashEffect.allCases {
            let palette = SplashTheme.ttfxNeon.resolve(effect: effect, colorScheme: .dark)
            let start = clock.now
            for p in samples {
                let glyphs = scene.evaluate(effect: effect, progress: p, palette: palette)
                #expect(!glyphs.isEmpty)
            }
            let elapsed = start.duration(to: clock.now)
            let secs = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
            totalSeconds += secs
            totalFrames += samples.count
        }
        let avgMs = (totalSeconds / Double(totalFrames)) * 1000.0
        #expect(avgMs < 2.0, "Average frame eval time \(avgMs)ms exceeded 2.0ms budget")
    }

    @Test("All themes produce distinct high-contrast palettes in dark and light modes across all 47 effects")
    func themeContrastAndDistinctness() {
        for effect in SplashEffect.allCases {
            let vanta = SplashTheme.vantablack.resolve(effect: effect, colorScheme: .dark)
            let neon = SplashTheme.ttfxNeon.resolve(effect: effect, colorScheme: .dark)
            let adaptDark = SplashTheme.adaptive.resolve(effect: effect, colorScheme: .dark)
            let adaptLight = SplashTheme.adaptive.resolve(effect: effect, colorScheme: .light)

            #expect(vanta != neon)
            #expect(adaptDark != adaptLight)
            #expect(vanta.background == .black)
            #expect(adaptLight.isLightBackground)
            #expect(!adaptDark.isLightBackground)

            for palette in [vanta, neon, adaptDark, adaptLight] {
                let fgSample = palette.finalColor(normalizedX: 0.5, normalizedY: 0.5)
                let contrast = fgSample.contrastRatio(against: palette.background)
                #expect(contrast >= 3.0, "Expected crisp contrast for \(effect.rawValue), got \(contrast)")
            }
        }
    }

    @Test("SwiftUI code snippet reflects active configuration")
    func snippetGeneration() {
        let cfg = SplashConfiguration(
            text: "LOCAL AI",
            subtitle: "Private",
            effect: .waves,
            theme: .ttfxNeon,
            duration: 2.0,
            holdDuration: 0.8,
            cellGapRatio: 0.14,
            glowIntensity: 0.65
        )
        let code = cfg.swiftUISnippet()
        #expect(code.contains("text: \"LOCAL AI\""))
        #expect(code.contains("subtitle: \"Private\""))
        #expect(code.contains("effect: .waves"))
        #expect(code.contains("theme: .ttfxNeon"))
        #expect(code.contains("cellGapRatio: 0.14"))
    }
}
