import SwiftUI

/// Chats owns conversation browsing; the drawer owns workspace navigation.
@MainActor
struct ODConversationsHome: View {
    @EnvironmentObject private var store: ODStore
    @Environment(\.odSidebarPinned) private var sidebarPinned
    @State private var search = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: ODLayout.groupGap) {
                    if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ODGettingStartedCard()
                            .padding(.top, ODLayout.elementGap)
                    }
                    ODConversationListing(query: search, sidebar: false)
                }
                .padding(.horizontal, ODLayout.pageInset)
                .padding(.bottom, ODLayout.groupGap)
            }
            .swipeActionsContainer()
            .scrollDismissesKeyboard(.interactively)
            .background { ODPageBackground().ignoresSafeArea() }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search chats", bundle: .module))
            .searchFocused($searchFocused)
            .onSubmit(of: .search) { searchFocused = false }
            .odNavigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ODWorkspaceBottomBar { EmptyView() }
            }
            .toolbar {
                if !sidebarPinned {
                    ToolbarItem(placement: .topBarLeading) {
                        ODAppMenuButton { searchFocused = false; store.conversationsPresented = true }
                            .accessibilityIdentifier("navigation.menu")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Section {
                            Button { store.send(.showHistory) } label: {
                                Label(ODLocalizedString("Manage chats"), systemImage: "square.stack")
                                Text("Delete, export, or copy", bundle: .module)
                            }
                            .disabled(!store.capabilities.canShowHistory)
                        }
                        Section {
                            if store.capabilities.canOpenUserGuide {
                                Button(ODLocalizedString("User guide"), systemImage: "book.closed") {
                                    store.send(.openUserGuide(topic: "navigation"))
                                }
                                .accessibilityIdentifier("home.userGuide")
                            }
                            Button(ODLocalizedString("Settings"), systemImage: "gearshape") { store.secondaryRoute = .settings }
                        }
                    } label: { Image(systemName: "ellipsis") }
                    .menuOrder(.fixed)
                    .accessibilityLabel(Text("Conversation options", bundle: .module))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(ODLocalizedString("New chat"), systemImage: "square.and.pencil") {
                        store.leaveCurrentReply {
                            store.selectedTab = .chat
                            store.send(.newConversation)
                        }
                    }
                    .disabled(!store.canPerformActions)
                    .accessibilityIdentifier("home.newChat")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    ODKeyboardDismissKey(focus: $searchFocused)
                    Spacer(minLength: 0)
                }
            }
            .onChange(of: store.chatSearchRequested, initial: true) { _, requested in
                guard requested else { return }
                store.chatSearchRequested = false
                Task { @MainActor in
                    await Task.yield()
                    searchFocused = true
                }
            }
            .onChange(of: store.conversationsPresented) { _, open in if open { searchFocused = false } }
            .onChange(of: store.selectedTab) { _, destination in if destination != .home { searchFocused = false } }
        }
    }
}

/// Computed only when the query or host conversation snapshot changes.
struct ODConversationGroups: Equatable {
    struct Section: Equatable, Identifiable {
        let title: String
        var conversations: [ODRecentConversation]
        var id: String { title }
    }

    var pinned: [ODRecentConversation] = []
    var recent: [ODRecentConversation] = []
    /// `recent` by age, newest group first. One "Recents" group while
    /// searching, or when the host gives no dates.
    var sections: [Section] = []

    init(conversations: [ODRecentConversation] = [], query: String = "", transcriptMatches: Set<String> = [],
         now: Date = .now, calendar: Calendar = .current) {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        for conversation in conversations {
            guard query.isEmpty || transcriptMatches.contains(conversation.id)
                || "\(conversation.title) \(conversation.subtitle)".localizedCaseInsensitiveContains(query) else { continue }
            if conversation.isPinned { pinned.append(conversation) }
            else { recent.append(conversation) }
        }
        let today = calendar.startOfDay(for: now)
        for conversation in recent {
            var title = "Recents"
            if query.isEmpty, let date = conversation.updatedAt {
                let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day ?? 0
                title = switch days {
                case ...0: "Today"
                case 1: "Yesterday"
                case ...7: "Previous 7 days"
                case ...30: "Previous 30 days"
                default: "Older"
                }
            }
            if let index = sections.firstIndex(where: { $0.title == title }) {
                sections[index].conversations.append(conversation)
            } else {
                sections.append(Section(title: title, conversations: [conversation]))
            }
        }
    }
}

@MainActor
struct ODConversationListing: View {
    @EnvironmentObject private var store: ODStore
    let query: String
    let sidebar: Bool
    @State private var groups = ODConversationGroups()
    @State private var pinnedExpanded = true
    @State private var dayStamp = Calendar.current.startOfDay(for: .now)
    @ScaledMetric(relativeTo: .body) private var sidebarIconWidth = ODLayout.sidebarIconColumn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private struct SearchKey: Equatable {
        let conversations: [ODRecentConversation]
        let query: String
        let dayStamp: Date
    }

    private var searchKey: SearchKey {
        SearchKey(conversations: store.recentConversations, query: query, dayStamp: dayStamp)
    }

    var body: some View {
        if sidebar { sidebarBody } else { homeBody }
    }

    /// Drawer: one flat Recents list, pinned first, like the reference chat apps.
    private var sidebarBody: some View {
        LazyVStack(alignment: .leading, spacing: ODLayout.sidebarRowGap) {
            if groups.pinned.isEmpty && groups.recent.isEmpty {
                HStack(alignment: .top, spacing: ODLayout.labelGap) {
                    Image(systemName: "clock").font(.body).foregroundStyle(ODPalette.secondary)
                        .frame(width: sidebarIconWidth)
                        .padding(.top, 2).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: ODLayout.sidebarRowGap) {
                        Text("No recent chats", bundle: .module).font(.body)
                        Text("Start a new conversation", bundle: .module).font(.subheadline).foregroundStyle(ODPalette.secondary)
                    }
                }
                .padding(.vertical, ODLayout.elementGap)
                .padding(.horizontal, ODLayout.sidebarContentInset)
                .accessibilityElement(children: .combine)
            }
            ForEach(groups.pinned + groups.recent) { conversation in
                ODConversationNavigationRow(conversation: conversation, sidebar: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: store.recentConversations, initial: true) { _, conversations in
            groups = ODConversationGroups(conversations: conversations, now: dayStamp)
        }
        .onChange(of: dayStamp) { _, newDay in
            groups = ODConversationGroups(conversations: store.recentConversations, now: newDay)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshDayStampIfNeeded() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            refreshDayStampIfNeeded()
        }
    }

    private func refreshDayStampIfNeeded() {
        let today = Calendar.current.startOfDay(for: .now)
        if today != dayStamp {
            dayStamp = today
        }
    }

    private var homeBody: some View {
        LazyVStack(alignment: .leading, spacing: ODLayout.groupGap) {
            if groups.pinned.isEmpty && groups.recent.isEmpty {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    VStack(alignment: .leading, spacing: ODLayout.elementGap) {
                        Text("Your conversations", bundle: .module).font(.headline)
                        Text("Start a chat to keep your ideas here.", bundle: .module).font(.subheadline).foregroundStyle(.secondary)
                    }.padding(.vertical, ODLayout.groupGap)
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
            if !groups.pinned.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        withAnimation(ODMotion.resolve(ODMotion.standard, reduceMotion: reduceMotion)) { pinnedExpanded.toggle() }
                    } label: {
                        HStack(spacing: ODLayout.unit) {
                            Text("Pinned", bundle: .module).font(.subheadline.weight(.semibold))
                            Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
                                .rotationEffect(.degrees(pinnedExpanded ? 0 : -90))
                        }.frame(minHeight: ODLayout.minimumHit).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(sidebar ? "sidebar.pinned" : "home.pinned")
                    .accessibilityValue(Text(odKey: pinnedExpanded ? "Expanded" : "Collapsed"))
                    if pinnedExpanded {
                        ForEach(groups.pinned) { conversation in
                            ODConversationNavigationRow(conversation: conversation, sidebar: sidebar)
                        }
                    }
                }
            }
            ForEach(groups.sections) { section in
                VStack(alignment: .leading, spacing: 0) {
                    Text(odKey: section.title).font(.subheadline.weight(.semibold))
                        .frame(minHeight: ODLayout.minimumHit, alignment: .leading).accessibilityAddTraits(.isHeader)
                    ForEach(section.conversations) { conversation in
                        ODConversationNavigationRow(conversation: conversation, sidebar: sidebar)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, ODLayout.elementGap).padding(.bottom, ODLayout.pageInset)
        // Only pin changes animate; streaming subtitle updates must not.
        .animation(ODMotion.resolve(ODMotion.standard, reduceMotion: reduceMotion), value: groups.pinned.map(\.id))
        .onChange(of: query) { _, value in
            if !value.isEmpty { pinnedExpanded = true }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshDayStampIfNeeded() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            refreshDayStampIfNeeded()
        }
        .task(id: searchKey) {
            let key = searchKey
            let trimmed = key.query.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                groups = ODConversationGroups(conversations: key.conversations, now: key.dayStamp)
                return
            }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let matches: Set<String>
            if let transcriptMatchesAsync = store.transcriptMatchesAsync {
                matches = await transcriptMatchesAsync(trimmed)
            } else {
                matches = store.transcriptMatches?(trimmed) ?? []
            }
            guard !Task.isCancelled else { return }
            groups = ODConversationGroups(
                conversations: key.conversations,
                query: trimmed,
                transcriptMatches: matches,
                now: key.dayStamp
            )
        }
    }
}

@MainActor
struct ODConversationNavigationRow: View {
    @EnvironmentObject private var store: ODStore
    @Environment(\.dynamicTypeSize) private var typeSize
    let conversation: ODRecentConversation
    let sidebar: Bool

    private var isOpen: Bool { store.selectedTab == .chat && store.selectedConversationID == conversation.id }

    var body: some View {
        Button {
            if store.hasOpenChat && store.selectedConversationID == conversation.id {
                store.conversationsPresented = false
                store.selectedTab = .chat
            } else {
                store.leaveCurrentReply {
                    store.conversationsPresented = false
                    store.selectedTab = .chat
                    store.send(.openConversation(conversation.id))
                }
            }
        } label: {
            if sidebar { sidebarLabel } else { homeLabel }
        }
        .buttonStyle(ODPressButtonStyle())
        .disabled(!store.canPerformActions)
        .accessibilityIdentifier("\(sidebar ? "sidebar" : "home").conversation.\(conversation.id)")
        .accessibilityAddTraits(sidebar && isOpen ? .isSelected : [])
        .accessibilityHint(store.capabilities.canPinConversations ? Text("Open conversation. More actions are available.", bundle: .module) : Text(verbatim: ""))
        .contextMenu {
            if store.capabilities.canPinConversations {
                Button(ODLocalizedString(key: conversation.isPinned ? "Unpin conversation" : "Pin conversation"),
                       systemImage: conversation.isPinned ? "pin.slash" : "pin") {
                    store.send(.setConversationPinned(conversation.id, !conversation.isPinned))
                }
                Button(ODLocalizedString("Rename chat"), systemImage: "pencil") { store.beginRename(conversation) }
            }
        }
        .accessibilityActions {
            if store.capabilities.canPinConversations {
                Button(ODLocalizedString(key: conversation.isPinned ? "Unpin conversation" : "Pin conversation")) {
                    store.send(.setConversationPinned(conversation.id, !conversation.isPinned))
                }
                Button(ODLocalizedString("Rename chat")) { store.beginRename(conversation) }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if !sidebar && store.capabilities.canPinConversations {
                Button {
                    store.send(.setConversationPinned(conversation.id, !conversation.isPinned))
                } label: {
                    Label(
                        ODLocalizedString(key: conversation.isPinned ? "Unpin" : "Pin"),
                        systemImage: conversation.isPinned ? "pin.slash" : "pin"
                    )
                }
                .tint(ODPalette.text)
            }
        }
    }

    private var sidebarLabel: some View {
        HStack(spacing: ODLayout.labelGap) {
            VStack(alignment: .leading, spacing: ODLayout.smallGap) {
                HStack(spacing: ODLayout.elementGap) {
                    Text(conversation.title).font(.body)
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                }
                if !conversation.subtitle.isEmpty {
                    Text(conversation.subtitle).font(.subheadline).foregroundStyle(ODPalette.secondary)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if conversation.isPinned {
                Image(systemName: "pin.fill").font(.caption2).foregroundStyle(ODPalette.secondary)
                    .accessibilityLabel(Text("Pinned", bundle: .module))
            }
            if store.isResponding && store.selectedConversationID == conversation.id {
                ODBrandMark(height: ODLayout.liveMarkHeight, motion: .live).foregroundStyle(ODPalette.text)
                    .accessibilityElement(children: .ignore).accessibilityLabel(Text("Responding", bundle: .module))
            }
        }
        .foregroundStyle(ODPalette.text)
        .padding(.horizontal, ODLayout.sidebarContentInset).padding(.vertical, ODLayout.elementGap)
        .frame(minHeight: ODLayout.sidebarRowHeight)
        .background(isOpen ? Color(uiColor: .secondarySystemGroupedBackground) : .clear,
                    in: RoundedRectangle(cornerRadius: ODLayout.cornerLarge, style: .continuous))
        .contentShape(Rectangle())
    }

    private var homeLabel: some View {
            HStack(spacing: ODLayout.labelGap) {
                VStack(alignment: .leading, spacing: ODLayout.smallGap) {
                    let titleLayout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: ODLayout.unit))
                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: ODLayout.labelGap))
                    titleLayout {
                        Text(conversation.title).font(.body.weight(.semibold))
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !conversation.dateLabel.isEmpty {
                            Text(odKey: conversation.dateLabel).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
                        }
                    }
                    if !conversation.subtitle.isEmpty {
                        Text(conversation.subtitle).font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if store.isResponding && store.selectedConversationID == conversation.id {
                    ODBrandMark(height: ODLayout.liveMarkHeight, motion: .live).foregroundStyle(ODPalette.text)
                    .accessibilityElement(children: .ignore).accessibilityLabel(Text("Responding", bundle: .module))
                }
            }
            .foregroundStyle(ODPalette.text)
            .padding(.vertical, ODLayout.labelGap).frame(minHeight: ODLayout.listRowMinimumHeight)
            .overlay(alignment: .bottom) { ODHairline() }
            .contentShape(Rectangle())
    }
}
