import SwiftUI

/// Observes one download manager directly. CoreAIDownloadCenter publishes only
/// insertion/removal of managers; it intentionally does not forward every
/// child progress tick because doing so would re-render the entire 16-card
/// catalog several times per second.
struct CoreAIDownloadControlsView: View {
    @ObservedObject var manager: CoreAIHFDownloadManager
    @Environment(\.koduTheme) private var T

    var body: some View {
        switch manager.state {
        case .enumerating, .downloading, .installing:
            VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                if manager.state == .enumerating {
                    ProgressView()
                        .controlSize(.small)
                        .tint(T.accent)
                } else {
                    ProgressView(value: manager.progress)
                        .tint(T.accent)
                }
                Text(manager.statusDetail)
                    .font(T.mono(9))
                    .foregroundStyle(T.ink3)
                    .lineLimit(2)
                if manager.totalBytes > 0 {
                    Text(
                        "\(manager.downloadedBytes.formattedBytes) / \(manager.totalBytes.formattedBytes)"
                        + (manager.speedMBps > 0
                           ? String(format: " · %.1f MB/s", manager.speedMBps)
                           : "")
                    )
                    .font(T.mono(9))
                    .foregroundStyle(T.ink3)
                }
                HStack(spacing: StudioSpacing.s) {
                    if manager.state != .installing {
                        StudioCompactSecondaryButton(title: "Pause", symbol: "pause.fill") {
                            manager.pause()
                        }
                    }
                    StudioCompactSecondaryButton(title: "Cancel", destructive: true) {
                        manager.cancel()
                    }
                    Spacer(minLength: 0)
                }
            }

        case .paused:
            HStack(spacing: StudioSpacing.s) {
                StudioCompactPrimaryButton(title: "Resume", symbol: "play.fill") {
                    manager.resume()
                    ToastCenter.shared.info("Resuming Core AI download")
                }
                StudioCompactSecondaryButton(title: "Cancel", destructive: true) {
                    manager.cancel()
                }
                Spacer(minLength: 0)
            }

        case .failed(let message):
            VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                Text(message)
                    .font(T.sans(10))
                    .foregroundStyle(T.bad)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: StudioSpacing.s) {
                    StudioCompactPrimaryButton(title: "Retry", symbol: "arrow.clockwise") {
                        manager.resume()
                        ToastCenter.shared.info("Retrying Core AI download")
                    }
                    StudioCompactSecondaryButton(title: "Clear") { manager.cancel() }
                    Spacer(minLength: 0)
                }
            }

        case .ready:
            Label("Installed", systemImage: "checkmark.circle.fill")
                .font(T.sans(11, .semibold))
                .foregroundStyle(T.good)

        case .idle:
            StudioCompactPrimaryButton(title: "Download", symbol: "arrow.down.circle") {
                manager.start()
                ToastCenter.shared.info("Starting Core AI download")
            }
        }
    }
}
