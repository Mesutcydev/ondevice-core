import XCTest
import OmarchySplashKit
@testable import NativeUIReview

final class LaunchSplashContractTests: XCTestCase {
    func testLaunchSplashMatchesRequestedConfiguration() {
        let config = LaunchSplash.configuration
        XCTAssertEqual(config.text, "TOKEN")
        XCTAssertEqual(config.effect, .unstable)
        XCTAssertEqual(config.theme, .vantablack)
        XCTAssertEqual(config.duration, 2.2, accuracy: 0.0001)
        XCTAssertEqual(config.holdDuration, 0.7, accuracy: 0.0001)
        XCTAssertEqual(config.glowIntensity, 0.44, accuracy: 0.0001)
        XCTAssertFalse(config.looping)
    }

    func testLaunchSplashSceneEvaluatesAcrossUnstablePhases() {
        let config = LaunchSplash.configuration
        let scene = SplashScene(
            text: config.text,
            letterSpacing: config.letterSpacing,
            maxColumnsPerLine: config.maxColumnsPerLine,
            seed: config.seed
        )
        XCTAssertEqual(scene.grid.rows, 8)
        XCTAssertFalse(scene.grid.cells.isEmpty)

        let palette = config.theme.resolve(effect: config.effect, colorScheme: .dark)
        XCTAssertEqual(palette.background, .black)

        let overheat = scene.evaluate(effect: config.effect, progress: 0.15, palette: palette)
        XCTAssertEqual(overheat.count, scene.grid.cells.count)

        let blast = scene.evaluate(effect: config.effect, progress: 0.50, palette: palette)
        XCTAssertEqual(blast.count, scene.grid.cells.count)

        let settled = scene.evaluate(effect: config.effect, progress: 1.0, palette: palette)
        XCTAssertEqual(settled.count, scene.grid.cells.count)
        for (rendered, target) in zip(settled, scene.grid.cells) {
            XCTAssertEqual(rendered.x, Double(target.col))
            XCTAssertEqual(rendered.y, Double(target.row))
            XCTAssertEqual(rendered.shape, .block(target.glyph))
            XCTAssertGreaterThanOrEqual(rendered.color.a, 0.99)
        }
    }
}
