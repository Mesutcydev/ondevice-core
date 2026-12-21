import SwiftUI

/// Full-screen launch overlay with an asymmetric ease-out exit transition
/// (opacity + subtle scale + slight blur) that reveals the root view seamlessly.
private struct OmarchySplashOverlayModifier: ViewModifier {
    @Binding var isPresented: Bool
    let configuration: SplashConfiguration
    let allowTapToSkip: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDismissing = false

    func body(content: Content) -> some View {
        ZStack {
            content

            if isPresented {
                OmarchySplashView(
                    configuration: configuration,
                    onComplete: {
                        dismissSplash()
                    }
                )
                .ignoresSafeArea()
                .opacity(isDismissing ? 0.0 : 1.0)
                .scaleEffect(isDismissing && !reduceMotion ? 1.035 : 1.0)
                .blur(radius: isDismissing && !reduceMotion ? 2.5 : 0.0)
                .contentShape(.rect)
                .onTapGesture {
                    if allowTapToSkip {
                        dismissSplash()
                    }
                }
                .zIndex(999)
                .onChange(of: isPresented) { _, presented in
                    if presented {
                        isDismissing = false
                    }
                }
            }
        }
    }

    private func dismissSplash() {
        guard isPresented, !isDismissing else { return }
        let animDuration = reduceMotion ? 0.22 : 0.34
        withAnimation(.easeOut(duration: animDuration)) {
            isDismissing = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(animDuration + 0.02))
            isPresented = false
            isDismissing = false
        }
    }
}

public extension View {
    /// Presents a full-screen configurable Omarchy block-art splash overlay that
    /// auto-dismisses smoothly once the animation and hold pause finish.
    func omarchySplashOverlay(
        isPresented: Binding<Bool>,
        configuration: SplashConfiguration = SplashConfiguration(),
        allowTapToSkip: Bool = true
    ) -> some View {
        modifier(
            OmarchySplashOverlayModifier(
                isPresented: isPresented,
                configuration: configuration,
                allowTapToSkip: allowTapToSkip
            )
        )
    }
}
