import SwiftUI
import OnDeviceUI

// MARK: - KCapabilityPill
//
// Small capsule rendered next to a model name on catalog rows.
// Consumes the universal `ModelCapability` semantic colors but
// wraps them in a Liquid Glass surface (translucent fill + hairline
// border) so they read as part of the Kodu visual system rather
// than flat-bright chips.
//
// Usage:
//   KCapabilityPill(.vision)
//   KCapabilityPill(.thinking, size: .compact)

struct KCapabilityPill: View {

    enum Size { case standard, compact }

    let capability: ModelCapability
    var size: Size = .standard

    @Environment(\.koduTheme) private var T

    var body: some View {
        // Studio: capabilities read as quiet mono tags on a whisper fill —
        // the semantic hue survives as a small leading dot only, so a card
        // never becomes a rainbow of bordered capsules.
        HStack(spacing: StudioSpacing.xs) {
            RoundedRectangle(cornerRadius: StudioRadius.glyph, style: .continuous)
                .fill(capability.tint)
                .frame(width: 4, height: 4)
            Text(capability.label.lowercased())
                .font(T.mono(textSize))
                .tracking(0.2)
        }
        .foregroundColor(T.studio.ink2)
        .padding(.horizontal, hPad)
        .padding(.vertical, vPad)
        .background(
            RoundedRectangle(cornerRadius: StudioRadius.chip, style: .continuous)
                .fill(T.studio.fillActive)
        )
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(capability.label)
    }

    // MARK: - Size knobs

    private var textSize: CGFloat  { size == .standard ? 10 : 9 }
    private var hPad: CGFloat      { size == .standard ? 8 : 6 }
    private var vPad: CGFloat      { size == .standard ? 3.5 : 2.5 }
}

// MARK: - KCapabilityPillRow
//
// Wrapping row for a list of capabilities. Sorts them into the visual
// order matching the design: status markers first (recommended → best
// → new), capability markers next, then the gated lock last.

struct KCapabilityPillRow: View {
    let capabilities: [ModelCapability]
    var size: KCapabilityPill.Size = .standard

    var body: some View {
        let sorted = sortForDisplay(capabilities)
        if sorted.isEmpty {
            EmptyView()
        } else {
            KFlowLayout(horizontalSpacing: 6, verticalSpacing: 5) {
                ForEach(sorted, id: \.rawValue) { cap in
                    KCapabilityPill(capability: cap, size: size)
                }
            }
        }
    }

    private func sortForDisplay(_ caps: [ModelCapability]) -> [ModelCapability] {
        let order: [ModelCapability] = [.recommended, .best, .newRelease,
                                        .vision, .thinking, .tools, .coder,
                                        .fast, .multilingual, .gated]
        let seen = Set(caps)
        return order.filter { seen.contains($0) }
    }
}

// MARK: - KVendorThumb
//
// Rounded-square thumbnail tile that identifies the model publisher.
// Renders procedurally (gradient + monogram or SF Symbol) — no asset
// catalog dependency. The tile takes its colors from `ModelVendor.gradient`
// so the visual remains tied to vendor identity regardless of light/
// dark theme.
//
// Sizes:
//   • `.row`  — 38pt, used in catalog list rows
//   • `.card` — 48pt, used in onboarding cards
//   • `.hero` — 64pt, used in model-detail headers

struct KVendorThumb: View {

    enum Size { case row, card, hero
        var px: CGFloat {
            switch self {
            case .row: return 38
            case .card: return 48
            case .hero: return 64
            }
        }
    }

    let vendor: ModelVendor
    var name: String? = nil
    var identifier: String? = nil
    var size: Size = .row

    var body: some View {
        ODModelBrandTile(
            vendor: vendor == .generic ? nil : vendor.rawValue,
            name: name,
            identifier: identifier,
            fallbackSymbol: vendor.systemSymbol ?? "cube",
            fallbackMonogram: vendor.monogram.isEmpty ? nil : vendor.monogram,
            size: size.px,
            cornerRadius: size.px * 0.24
        )
    }
}

// MARK: - Preview (debug only)

#if DEBUG
private struct CapabilityPillPreview: View {
    var body: some View {
        VStack(spacing: StudioSpacing.l) {
            KCapabilityPillRow(capabilities: [.recommended, .best, .newRelease,
                                              .vision, .thinking, .gated])
            HStack(spacing: StudioSpacing.s) {
                KVendorThumb(vendor: .apple, size: .row)
                KVendorThumb(vendor: .google, size: .row)
                KVendorThumb(vendor: .mistral, size: .row)
                KVendorThumb(vendor: .qwen, size: .row)
                KVendorThumb(vendor: .ibm, size: .row)
                KVendorThumb(vendor: .huggingFace, size: .row)
                KVendorThumb(vendor: .ggmlOrg, size: .row)
                KVendorThumb(vendor: .mlxCommunity, size: .row)
                KVendorThumb(vendor: .liquid, size: .row)
            }
            HStack(spacing: StudioSpacing.m) {
                KVendorThumb(vendor: .qwen, size: .card)
                KVendorThumb(vendor: .google, size: .hero)
            }
        }
        .padding()
        .background(KoduTheme.dark.bg)
        .koduTheme(.dark)
    }
}

#Preview {
    CapabilityPillPreview()
}
#endif
