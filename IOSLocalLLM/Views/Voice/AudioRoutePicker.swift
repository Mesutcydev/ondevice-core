import AVKit
import SwiftUI

// MARK: - AudioRoutePicker
// System-native AVRoutePickerView wrapper. Does not invent fake devices.

struct AudioRoutePicker: UIViewRepresentable {
    var tintColor: UIColor = .label

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = tintColor
        picker.activeTintColor = tintColor
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tintColor
        uiView.activeTintColor = tintColor
    }
}

/// Compact Voice Mode control: route icon + name + system picker affordance.
struct VoiceRouteControl: View {
    @ObservedObject var sessionManager: VoiceAudioSessionManager
    @Environment(\.koduTheme) private var T
    @State private var observerToken: UUID?

    var body: some View {
        HStack(spacing: StudioSpacing.xs) {
            Image(systemName: sessionManager.route.symbolName)
                .font(.system(.caption2, weight: .semibold))
                .foregroundStyle(T.ink2)
            Text(sessionManager.route.displayName)
                .font(T.mono(10, .semibold))
                .foregroundStyle(T.ink2)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            AudioRoutePicker(tintColor: UIColor(T.ink2))
                .frame(width: 44, height: 44)
                .accessibilityLabel("Audio output route")
                .accessibilityHint("Opens system route picker")
        }
        .padding(.horizontal, StudioSpacing.s)
        .padding(.vertical, StudioSpacing.xs)
        .background(
            RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).fill(T.surface)
                .overlay(RoundedRectangle(cornerRadius: StudioRadius.panel, style: .continuous).stroke(T.rule, lineWidth: 0.5))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Audio output: \(sessionManager.route.displayName)")
        .onAppear {
            if observerToken == nil {
                observerToken = sessionManager.startObserving()
            }
        }
        .onDisappear {
            if let token = observerToken {
                sessionManager.stopObserving(token: token)
                observerToken = nil
            }
        }
    }
}
