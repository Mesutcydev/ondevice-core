import SwiftUI

/// The leading drawer: brand and Settings at the head, workspaces as a compact
/// grid or list, recent chats as the body, Search and New chat at the foot.
@MainActor
struct ODConversationDrawer: View {
    @EnvironmentObject private var store: ODStore
    @AppStorage("token.sidebar.listLayout") private var usesListLayout = false
    @Environment(\.odSidebarPinned) private var sidebarPinned

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ODSidebarHeader(usesListLayout: $usesListLayout)
            ScrollView {
                VStack(alignment: .leading, spacing: ODLayout.sidebarSectionGap) {
                    ODSidebarDestinations(usesListLayout: usesListLayout)
                    if usesListLayout { Divider().padding(.horizontal, ODLayout.sidebarContentInset) }
                    ODSidebarRecents()
                }
                .padding(.top, ODLayout.groupGap)
                .padding(.bottom, ODLayout.groupGap)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            if !sidebarPinned {
                ODVoiceSessionAccessory().padding(.horizontal, -ODLayout.pageInset)
            }
            ODSidebarFooter()
        }
        .padding(.horizontal, ODLayout.sidebarInset).padding(.bottom, ODLayout.elementGap)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Grouped background (black in dark, soft grey in light) so the
        // workspace reads as a lighter card resting on the drawer.
        .background { Color(uiColor: .systemGroupedBackground).ignoresSafeArea() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("App navigation", bundle: .module))
        .accessibilityIdentifier("navigation.sidebar")
        .accessibilityAction(.escape) { store.conversationsPresented = false }
    }
}

@MainActor
private struct ODSidebarHeader: View {
    @Binding var usesListLayout: Bool
    @EnvironmentObject private var store: ODStore
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: ODLayout.elementGap))
            : AnyLayout(HStackLayout(spacing: ODLayout.elementGap))
        layout {
            HStack(spacing: ODLayout.labelGap) {
                ODBrandTile(size: ODLayout.sidebarIconColumn)
                Text("Token AI", bundle: .module)
                    .font(.title2.weight(.bold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("sidebar.title")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, ODLayout.sidebarContentInset)
            HStack(spacing: ODLayout.elementGap) {
                if typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Button {
                    usesListLayout.toggle()
                } label: {
                    Image(systemName: usesListLayout ? "square.grid.2x2" : "list.bullet")
                        .font(.body.weight(.medium))
                        .foregroundStyle(ODPalette.secondary)
                        .frame(width: ODLayout.minimumHit, height: ODLayout.minimumHit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ODPressButtonStyle())
                .accessibilityLabel(Text(odKey: usesListLayout ? "Switch to grid view" : "Switch to list view"))
                .accessibilityValue(Text(odKey: usesListLayout ? "List view" : "Grid view"))
                .accessibilityIdentifier("sidebar.layout")
                ODIconButton("gearshape", label: "Settings") {
                    store.conversationsPresented = false
                    store.secondaryRoute = .settings
                }
                .accessibilityIdentifier("sidebar.settings")
            }
        }
    }
}

/// Workspaces as tiles: every destination stays one tap away without pushing
/// the conversation list below the fold.
@MainActor
private struct ODSidebarDestinations: View {
    let usesListLayout: Bool
    @EnvironmentObject private var store: ODStore
    @Environment(\.dynamicTypeSize) private var typeSize

    private var destinations: [(title: String, symbol: String, tab: ODTab, id: String)] {
        var items: [(title: String, symbol: String, tab: ODTab, id: String)] = [
            ("Lens", "camera", .lens, "lens"),
            ("Voice", "waveform", .voice, "voice"),
            ("Image studio", "photo", .imageStudio, "imageStudio"),
            ("Models", "cube", .models, "models"),
            ("Classifiers", "checklist", .classifiers, "classifiers"),
            ("Device", "iphone", .device, "device"),
        ]
        if store.capabilities.canOpenCodeWorkspace {
            items.insert(("Code", "chevron.left.forwardslash.chevron.right", .code, "code"), at: 0)
        }
        if store.capabilities.canOpenAPIServer { items.append(("API server", "network", .apiServer, "apiServer")) }
        return items
    }

    @Environment(\.locale) private var locale
    @State private var gridWidth: CGFloat = 0
    @State private var fitsThreeColumns = true

    /// Whether every label fits a three-column tile once it has scaled down as
    /// far as the tile allows. Longer translations, such as "Студия
    /// изображений" or "Estudio de imágenes", would otherwise be cut off.
    /// Cached in `@State` so body evaluations never measure fonts/strings per render.
    private func computeFitsThreeColumns(width: CGFloat, items: [(title: String, symbol: String, tab: ODTab, id: String)]) -> Bool {
        guard width > 0 else { return true }
        let spacing = ODLayout.elementGap
        let textWidth = (width - 2 * spacing) / 3 - 2 * ODLayout.elementGap
        let base = UIFont.preferredFont(forTextStyle: .caption1)
        let font = UIFont.systemFont(ofSize: base.pointSize, weight: .medium)
        let widest = items.map { item -> CGFloat in
            var resource = ODLocalizedString(key: item.title)
            resource.locale = locale
            return (String(localized: resource) as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        return widest * ODSidebarTile.minimumLabelScale <= textWidth
    }

    var body: some View {
        let items = destinations
        let count = usesListLayout || typeSize.isAccessibilitySize ? 1 : (fitsThreeColumns ? 3 : 2)
        VStack(spacing: usesListLayout ? ODLayout.unit : ODLayout.elementGap) {
            // Rows of `count`; a shorter last row stretches its tiles so every row fills the width.
            ForEach(Array(stride(from: 0, to: items.count, by: count)), id: \.self) { start in
                HStack(spacing: ODLayout.elementGap) {
                    ForEach(items[start..<min(start + count, items.count)], id: \.id) { item in
                        ODSidebarTile(title: item.title, subtitle: item.tab.summary, symbol: item.symbol,
                                      selected: store.selectedTab == item.tab, id: item.id, usesListLayout: usesListLayout) {
                            store.conversationsPresented = false
                            store.selectedTab = item.tab
                        }
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
            gridWidth = newWidth
            let fits = computeFitsThreeColumns(width: newWidth, items: destinations)
            if fitsThreeColumns != fits { fitsThreeColumns = fits }
        }
        .onChange(of: locale) { _, _ in
            let fits = computeFitsThreeColumns(width: gridWidth, items: destinations)
            if fitsThreeColumns != fits { fitsThreeColumns = fits }
        }
        .onChange(of: typeSize) { _, _ in
            let fits = computeFitsThreeColumns(width: gridWidth, items: destinations)
            if fitsThreeColumns != fits { fitsThreeColumns = fits }
        }
        .onChange(of: items.count) { _, _ in
            let fits = computeFitsThreeColumns(width: gridWidth, items: destinations)
            if fitsThreeColumns != fits { fitsThreeColumns = fits }
        }
    }
}

private struct ODSidebarTile: View {
    /// How far a grid label may shrink before the grid moves to two columns.
    static let minimumLabelScale: CGFloat = 0.8
    let title: String
    let subtitle: String
    let symbol: String
    let selected: Bool
    let id: String
    let usesListLayout: Bool
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var listIconWidth: CGFloat = ODLayout.sidebarIconColumn
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isList = usesListLayout || typeSize.isAccessibilitySize
        Button(action: action) {
            let layout = isList
                ? AnyLayout(HStackLayout(spacing: ODLayout.labelGap))
                : AnyLayout(VStackLayout(spacing: ODLayout.elementGap))
            layout {
                Image(systemName: symbol).font(.body.weight(.medium)).frame(width: isList ? listIconWidth : nil, height: typeSize.isAccessibilitySize ? nil : ODLayout.panelCorner).accessibilityHidden(true)
                if isList {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(odKey: title).font(.body.weight(.medium))
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        Text(odKey: subtitle).font(.caption).foregroundStyle(ODPalette.secondary)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(odKey: title).font(.caption.weight(.medium))
                        .lineLimit(1).minimumScaleFactor(Self.minimumLabelScale)
                }
            }
            .foregroundStyle(ODPalette.text)
            .padding(.horizontal, isList ? ODLayout.sidebarContentInset : ODLayout.elementGap)
            .padding(.vertical, isList ? ODLayout.elementGap : 0)
            .frame(maxWidth: .infinity, minHeight: isList ? ODLayout.sidebarRowHeight : ODLayout.tileMinimumHeight)
            .background(usesListLayout && !selected ? Color.clear : Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: ODLayout.cornerLarge, style: .continuous))
            .overlay {
                if selected && !usesListLayout {
                    RoundedRectangle(cornerRadius: ODLayout.cornerLarge, style: .continuous)
                        .strokeBorder(ODPalette.text.opacity(0.35), lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: ODLayout.cornerLarge, style: .continuous))
        }
        .buttonStyle(ODPressButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(isList ? Text(verbatim: "") : Text(odKey: subtitle))
        .accessibilityIdentifier("sidebar.\(id)")
    }
}

@MainActor
private struct ODSidebarRecents: View {
    @EnvironmentObject private var store: ODStore
    var body: some View {
        VStack(alignment: .leading, spacing: ODLayout.smallGap) {
            HStack(alignment: .firstTextBaseline) {
                Text("Recents", bundle: .module).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: ODLayout.elementGap)
                Button {
                    store.conversationsPresented = false
                    store.selectedTab = .home
                } label: {
                    HStack(spacing: ODLayout.unit) {
                        Text("All chats", bundle: .module)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).accessibilityHidden(true)
                    }
                    .font(.subheadline).foregroundStyle(ODPalette.secondary)
                    .frame(minHeight: ODLayout.minimumHit).contentShape(Rectangle())
                }
                .buttonStyle(ODPressButtonStyle())
                .accessibilityLabel(Text("All chats", bundle: .module))
                .accessibilityIdentifier("sidebar.home")
            }
            .padding(.horizontal, ODLayout.sidebarContentInset)
            // A new chat is not in Recents until it is saved; keep a way back to it.
            if store.hasOpenChat,
               !store.recentConversations.contains(where: { $0.id == store.selectedConversationID }) {
                Button {
                    store.conversationsPresented = false
                    store.selectedTab = .chat
                } label: {
                    VStack(alignment: .leading, spacing: ODLayout.unit) {
                        Text("New chat", bundle: .module).font(.body).lineLimit(1)
                        Text("Current chat", bundle: .module).font(.subheadline).foregroundStyle(ODPalette.secondary)
                    }
                    .foregroundStyle(ODPalette.text)
                    .padding(.horizontal, ODLayout.sidebarContentInset).padding(.vertical, ODLayout.elementGap)
                    .frame(maxWidth: .infinity, minHeight: ODLayout.sidebarRowHeight, alignment: .leading)
                    .background(store.selectedTab == .chat ? Color(uiColor: .secondarySystemGroupedBackground) : .clear,
                                in: RoundedRectangle(cornerRadius: ODLayout.cornerLarge, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(ODPressButtonStyle())
                .accessibilityAddTraits(store.selectedTab == .chat ? .isSelected : [])
                .accessibilityIdentifier("sidebar.chat")
            }
            ODConversationListing(query: "", sidebar: true)
        }
    }
}

@MainActor
private struct ODSidebarFooter: View {
    @EnvironmentObject private var store: ODStore
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: ODLayout.elementGap))
            : AnyLayout(HStackLayout(spacing: ODLayout.elementGap))
        layout {
            HStack(spacing: ODLayout.elementGap) {
                ODIconButton("magnifyingglass", label: "Search chats") {
                    store.conversationsPresented = false
                    store.selectedTab = .home
                    store.chatSearchRequested = true
                }
                if store.capabilities.canOpenUserGuide {
                    ODIconButton("book.closed", label: "User guide") {
                        store.conversationsPresented = false
                        store.send(.openUserGuide(topic: nil))
                    }
                    .accessibilityIdentifier("sidebar.guide")
                }
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Button {
                store.leaveCurrentReply {
                    store.conversationsPresented = false
                    store.selectedTab = .chat
                    store.send(.newConversation)
                }
            } label: {
                Label(ODLocalizedString("New chat"), systemImage: "square.and.pencil").font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .buttonStyle(.glassProminent).buttonBorderShape(.capsule).controlSize(.large)
            .odInkProminent()
            .disabled(!store.canPerformActions)
            .accessibilityLabel(Text("New chat", bundle: .module)).accessibilityIdentifier("sidebar.newChat")
        }
        .padding(.top, ODLayout.elementGap)
    }
}
