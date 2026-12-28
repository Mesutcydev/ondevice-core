import SwiftUI

// MARK: - AttributionsView
// Lists third-party models, datasets, typefaces, and frameworks used by the
// app, with author, license, source link, and citation. Supports license
// notice obligations (Apache-2.0, MIT, BSD-3-Clause, SIL OFL 1.1, LFM Open
// License v1.0, Apple Sample Code License, CMUdict, etc.).

struct AttributionsView: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(\.koduTheme) private var T

    private var grouped: [(category: String, items: [Attribution])] {
        let dict = Dictionary(grouping: LegalDocuments.attributions, by: { $0.category })
        let order = ["Language Model", "Vision–Language", "Object Detection", "Image Generation",
                     "Text-to-Speech", "Speech-to-Text", "Framework", "Typeface", "Service"]
        return order.compactMap { cat in
            guard let items = dict[cat] else { return nil }
            return (cat, items)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    // Header
                    VStack(alignment: .leading, spacing: StudioSpacing.xs) {
                        KCaption(text: "OPEN_SOURCE")
                        KPageTitle(title: "attributions", size: 28)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, StudioSpacing.l)
                    .padding(.top, StudioSpacing.xs)

                    headerSection

                    Text(verbatim: "Built with Llama")
                        .font(T.sans(18, .semibold))
                        .foregroundStyle(T.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, StudioSpacing.l)
                        .padding(.top, StudioSpacing.l)
                        .accessibilityIdentifier("legal.llamaAttribution")

                    ForEach(grouped, id: \.category) { group in
                        KSection(title: group.category.lowercased()
                                    .replacingOccurrences(of: " ", with: "_")) {
                            ForEach(Array(group.items.enumerated()), id: \.offset) { i, item in
                                if i > 0 { Rectangle().fill(T.rule).frame(height: 1) }
                                AttributionCard(item: item).padding(StudioSpacing.m)
                            }
                        }
                    }

                    disclosureSection
                }
                .padding(.bottom, StudioSpacing.section)
            }
            .navigationBarTitleDisplayMode(.inline)

            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.foregroundColor(T.ink)
                }
            }
            .background(StudioPageBackground())
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
            HStack(spacing: StudioSpacing.xs) {
                Image(systemName: "heart.fill")
                    .font(.system(.caption2))
                    .foregroundColor(T.bad)
                KMono(text: "thank you to the open-source community",
                       size: 12, weight: .semibold, color: T.ink)
            }
            Text("Token AI uses models, frameworks, and tools from many researchers and engineers. Selected components are listed below. The app also includes license texts in its third-party notices, and model details link to the selected source repository.")
                .font(T.sans(11))
                .foregroundColor(T.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(StudioSpacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .kGlass(cornerRadius: StudioRadius.tile, fallbackFill: T.surface)
        .padding(.horizontal, StudioSpacing.l)
        .padding(.top, StudioSpacing.m)
    }

    private var disclosureSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: StudioSpacing.s) {
                KCaption(text: "important_license_notes")
                Rectangle().fill(T.rule).frame(height: 1)
            }
            .padding(.bottom, StudioSpacing.s)

            VStack(alignment: .leading, spacing: StudioSpacing.s) {
                noteRow(glyph: "●", color: T.accent,
                        title: "apple ml research models",
                        body: "Apple's FastVLM sample code and model weights have separate licenses. Research model weights are excluded from the public App Store build.")
                Rectangle().fill(T.rule).frame(height: 1)
                noteRow(glyph: "●", color: T.accent,
                        title: "model-specific licenses",
                        body: "Model families and sizes can use different licenses. Review the exact repository's terms; Llama, Liquid AI, Stability AI, and other custom licenses include additional conditions beyond an open-source license tag.")
            }
            .padding(StudioSpacing.m)
            .kGlass(cornerRadius: StudioRadius.tile, fallbackFill: T.surface)
        }
        .padding(.horizontal, StudioSpacing.l)
        .padding(.top, StudioSpacing.l)
    }

    @ViewBuilder
    private func noteRow(glyph: String, color: Color, title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
            HStack(spacing: StudioSpacing.xs) {
                Text(glyph)
                    .font(T.mono(10))
                    .foregroundColor(color)
                KMono(text: title, size: 11, weight: .semibold, color: T.ink)
            }
            Text(body)
                .font(T.sans(11))
                .foregroundColor(T.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - AttributionCard

struct AttributionCard: View {
    let item: Attribution
    @Environment(\.koduTheme) private var T

    var body: some View {
        VStack(alignment: .leading, spacing: StudioSpacing.xs) {
            HStack {
                Text(item.name)
                    .font(T.mono(13, .semibold))
                    .foregroundColor(T.ink)
                Spacer()
                Text(item.license)
                    .font(T.mono(9, .medium))
                    .foregroundColor(licenseColor(item.license))
                    .padding(.horizontal, StudioSpacing.xs).padding(.vertical, StudioSpacing.xs)
                    .background(RoundedRectangle(cornerRadius: StudioRadius.panel)
                        .fill(licenseColor(item.license).opacity(0.12)))
            }

            KMono(text: "by \(item.author)", size: 10, color: T.ink3)

            Text(item.note)
                .font(T.sans(11))
                .foregroundColor(T.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, StudioSpacing.xs)

            HStack(spacing: StudioSpacing.s) {
                if let s = item.sourceURL, let url = URL(string: s) {
                    Link(destination: url) {
                        HStack(spacing: StudioSpacing.xs) {
                            Image(systemName: "link")
                                .font(.system(.caption2))
                            Text("source").font(T.mono(10))
                        }
                    }
                }
                if let l = item.licenseURL, let url = URL(string: l) {
                    Link(destination: url) {
                        HStack(spacing: StudioSpacing.xs) {
                            Image(systemName: "doc.text")
                                .font(.system(.caption2))
                            Text("license").font(T.mono(10))
                        }
                    }
                }
                if let p = item.paperURL, let url = URL(string: p) {
                    Link(destination: url) {
                        HStack(spacing: StudioSpacing.xs) {
                            Image(systemName: "doc.richtext")
                                .font(.system(.caption2))
                            Text("paper").font(T.mono(10))
                        }
                    }
                }
            }
            .foregroundColor(T.accent)
            .padding(.top, StudioSpacing.xs)
        }
    }

    private func licenseColor(_ name: String) -> Color {
        let lower = name.lowercased()
        if lower.contains("agpl")      { return T.warn }
        if lower.contains("lfm")
            || lower.contains("community")
            || lower.contains("openrail")
            || lower.contains("nvidia")
            || lower.contains("apple")
            || lower.contains("ofl")
            || lower.contains("cc by")
            || lower.contains("cmudict") { return T.accent }
        if lower.contains("mit")
            || lower.contains("apache")
            || lower.contains("bsd")   { return T.good }
        if lower.contains("tongyi")    { return T.accent }
        return T.ink3
    }
}
