import OmarchySplashKit
import SwiftUI

/// Cold-launch splash configuration for Token AI.
enum LaunchSplash {
    static let configuration = SplashConfiguration(
        text: "TOKEN",
        effect: .unstable,
        theme: .vantablack,
        duration: 2.2,
        holdDuration: 0.7,
        glowIntensity: 0.44
    )
}

/// Launch interstitial wrapper for previews and QA harnesses.
///
/// The shipping root view uses `.omarchySplashOverlay(isPresented:configuration:)`
/// with `LaunchSplash.configuration`. `LaunchBackground` in the asset catalog
/// matches `.vantablack` (`#000000`) so launch screen → splash has no jump.
struct BootSplashView: View {
    var scrubProgress: Double? = nil
    let onFinished: () -> Void

    init(scrubProgress: Double? = nil, onFinished: @escaping () -> Void = {}) {
        self.scrubProgress = scrubProgress
        self.onFinished = onFinished
    }

    var body: some View {
        OmarchySplashView(
            configuration: LaunchSplash.configuration,
            scrubProgress: scrubProgress,
            onComplete: onFinished
        )
        .ignoresSafeArea()
    }
}
