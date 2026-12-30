import SwiftUI

struct ChatListScreen: View {
    let account: TelegramAccount
    let hub: AccountHub
    @State private var archived = false
    @State private var removal = RemovalFlow()
    @State private var history = false
    @State private var query = ""
    @State private var postStories: ActiveStories?
    @State private var publicSearch: [ChatSummary] = []
    @State private var globalLoading = false
    @State private var searchError: String?
    @State private var knownSearch: [ChatSummary] = []
    @State private var network = false
    @State private var composingNew = false
    #if os(macOS)
    @Environment(\.macDestination) private var macDestination
    #endif
    @State private var chosenChat: ChatSummary?
    @State private var error: String?

    private func choose(_ chat: ChatSummary) {
        #if os(macOS)
        if let macDestination {
            macDestination.wrappedValue = .chat(chat, messageID: nil)
            return
        }
        #endif
        chosenChat = chat
    }

    private struct ListContext: Equatable {
        let archived: Bool
        let browsing: Bool
        let connected: Bool
        let ready: Bool
    }

    private var pastedURL: String? {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.contains("://") || value.lowercased().hasPrefix("t.me/") ? value : nil
    }

    private var term: String { pastedURL == nil ? ChatSearch.term(query) : "" }

    private var chats: [ChatSummary] {
        let term = self.term
        var candidates = account.chats.values.filter { item in
            if term.isEmpty { return archived ? item.inArchive : item.order != 0 && !item.inArchive }
            guard item.order != 0 || item.inArchive || account.people[item.peerID]?.isContact == true else { return false }
            return (item.isSaved(by: account.myUserID) && "Избранное".localizedCaseInsensitiveContains(term)) || item.title.localizedCaseInsensitiveContains(term) ||
                account.username(of: item)?.localizedCaseInsensitiveContains(term) == true
        }
        if !archived || !term.isEmpty {
            let copies = account.history.localCopies(excluding: account.chats).filter {
                term.isEmpty || $0.title.localizedCaseInsensitiveContains(term)
            }
            if !copies.isEmpty {
                let ids = Set(copies.map(\.id))
                candidates.removeAll { ids.contains($0.id) }
                candidates += copies
            }
        }
        let sorted = account.preferences.ordered(candidates)
        guard !term.isEmpty else { return sorted }
        let matches = ChatSearch.merge([sorted, knownSearch, account.preferences.globalSearch ? publicSearch : []],
                                       term: term, username: account.username)
        return matches.map { $0.localOnly == true ? $0 : (account.chats[$0.id] ?? $0).presented(for: account.myUserID) }
    }

    var body: some View {
        let pages = archived ? account.archivePages : account.mainPages
        let context = ListContext(archived: archived, browsing: query.isEmpty, connected: account.isConnectedForUI,
                                  ready: account.connection == "connectionStateReady")
        let rows = pastedURL == nil ? chats : []
        let listed = rows.filter { $0.localOnly != true }
        let prefetchID = query.isEmpty && listed.count > 6 ? listed[listed.count - 6].id : nil
        let upcoming = query.isEmpty && account.preferences.preload ? Array(listed.prefix(RecentPages.limit).map(\.id)) : []
        List {
            if query.isEmpty {
                Button { archived.toggle() } label: {
                    HStack(spacing: 12) {
                        Image(systemName: archived ? "chevron.left" : "archivebox.fill").foregroundStyle(Color.arivelnaBlue)
                            .frame(width: account.preferences.compact ? 38 : 54)
                        Text(archived ? "Все чаты" : "Архив").font(.subheadline.weight(.medium))
                        Spacer()
                        if !archived { Image(systemName: "chevron.right").font(.caption2.bold()) }
                    }
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowSeparator(.hidden)
            }
            if account.preferences.stories && !archived && query.isEmpty && !account.activeStories.isEmpty {
                storiesBar.listRowSeparator(.hidden)
            }
            Section {
                if let pastedURL {
                    if let link = TelegramLink(pastedURL) {
                        TelegramLinkButton(link: link)
                    } else {
                        Text("Ссылка не поддерживается").foregroundStyle(.secondary)
                    }
                }
                ForEach(rows) { chat in
                    Button { choose(chat) } label: {
                        ChatListRow(account: account, chat: chat, showUnread: true, searching: !term.isEmpty)
                    }
                    .buttonStyle(.plain)
                    .listRowSeparator(.hidden)
                    #if os(macOS)
                    .listRowBackground(account.currentChatID == chat.id ? Color.arivelnaBlue.opacity(0.17) : .clear)
                    #endif
                    .listRowInsets(EdgeInsets(top: 1, leading: 12, bottom: 1, trailing: 14))
                    .onAppear {
                        // Start while there are still several rows left to scroll.
                        guard chat.id == prefetchID, pages.page > 0, pages.failure == nil else { return }
                        Task { await account.loadChats(archived: context.archived) }
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        ChatMenuActions(account: account, chat: chat, removal: removal, error: $error, only: .leading)
                            .tint(.gray)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        ChatMenuActions(account: account, chat: chat, removal: removal, error: $error, only: .trailing)
                    }
                    .contextMenu {
                        ChatMenuActions(account: account, chat: chat, removal: removal, error: $error)
                    }
                }
                if query.isEmpty && !pages.finished && account.isConnectedForUI {
                    if let failure = pages.failure {
                        Text(failure).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        PageBoundary(cursor: pages.page, loading: pages.loading) {
                            await account.loadChats(archived: context.archived)
                        }
                        .id(archived)
                    }
                }
                if globalLoading {
                    ProgressView("Поиск в Telegram…").font(.footnote)
                } else if let searchError {
                    Text(searchError).font(.footnote).foregroundStyle(.secondary)
                } else if rows.isEmpty && pastedURL == nil && (!query.isEmpty || pages.finished) {
                    Text(account.connection == "connectionStateReady" ? "Чаты не найдены" : account.connectionStatus.title)
                        .foregroundStyle(.secondary)
                }
            }
            #if os(iOS)
            .listSectionSeparator(.hidden)
            #endif
        }
        .screenBackground()
        .listStyle(.plain)
        .modifier(RemovalPrompt(account: account, flow: removal))
        #if os(macOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 10) {
                TextField(account.preferences.globalSearch ? "Поиск в Telegram" : "Поиск в моих чатах", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onExitCommand { query = "" }
                chatMenu
                Button("Новое сообщение", systemImage: "square.and.pencil") { composingNew = true }
                    .keyboardShortcut("n")
            }
            .padding(12).buttonStyle(.borderless).labelStyle(.iconOnly)
            .background { ChatBarBackground() }
        }
        #else
        .searchable(text: $query, prompt: account.preferences.globalSearch ? "Поиск в Telegram" : "Поиск в моих чатах")
        #endif
        .autocorrectionDisabled()
        .literalInput()
        .onChange(of: term) { _, _ in
            publicSearch = []
            knownSearch = []
            searchError = nil
        }
        .navigationTitle(archived ? "Архив" : "Чаты")
        .inlineTitle()
        .navigationDestination(for: ChatSummary.self) { chat in
            ChatScreen(account: account, initialChat: chat)
        }
        .task(id: term) {
            let input = term
            guard !input.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(120))
                let matches = try await account.searchChats(input, globally: false)
                try Task.checkCancellation()
                if input == term { knownSearch = matches }
                await account.loadChats(archived: true, initial: true)
            } catch {}
        }
        .task(id: account.preferences.globalSearch ? term : "") {
            publicSearch = []
            await searchTelegram(account.preferences.globalSearch ? term : "")
        }
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { chatMenu }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Новое сообщение", systemImage: "square.and.pencil") { composingNew = true }
            }
        }
        #endif
        .clientSheet(isPresented: $composingNew) {
            NavigationStack {
                ContactsScreen(account: account) { chat in
                    guard composingNew else { return }
                    composingNew = false
                    choose(chat)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Отмена") { composingNew = false } }
                }
            }
        }
        .navigationDestination(item: $chosenChat) { ChatScreen(account: account, initialChat: $0) }
        .task(id: upcoming) {
            guard !upcoming.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            await account.preload(upcoming)
        }
        .task(id: context) {
            guard context.connected, context.browsing else { return }
            if pages.page == 0 || (context.ready && pages.failure != nil) {
                await account.loadChats(archived: context.archived)
            }
        }
        .task { await account.restorePins() }
        .task(id: account.preferences.stories) {
            if account.preferences.stories { try? await account.refreshStories() }
        }
        .refreshable {
            await account.loadChats(archived: archived)
            if !archived && account.preferences.stories { try? await account.refreshStories() }
        }
        .clientSheet(item: $postStories) { StoryViewer(account: account, source: $0) }
        .clientSheet(isPresented: $history) { HistoryScreen(account: account) }
        .clientSheet(isPresented: $network) { ProxyScreen(hub: hub) }
        .telegramNavigation(account: account) { postStories = nil; history = false }
        .alert("Чаты", isPresented: isPresent($error)) { Button("ОК", role: .cancel) {} } message: { Text(error ?? "") }
    }

    private var chatMenu: some View {
        Menu {
            #if os(macOS)
            Button("Обновить", systemImage: "arrow.clockwise") {
                Task {
                    await account.loadChats(archived: archived)
                    if !archived && account.preferences.stories { try? await account.refreshStories() }
                }
            }
            #endif
            if account.myUserID > 0 {
                Button("Избранное", systemImage: "bookmark.fill") {
                    Task {
                        do { choose(try await account.privateChat(with: account.myUserID)) }
                        catch { self.error = error.localizedDescription }
                    }
                }
                #if os(macOS)
                .keyboardShortcut("s", modifiers: [.command, .shift])
                #endif
            }
            Button(account.connectionStatus.title, systemImage: account.connectionStatus.icon) { network = true }
            Button("Локальная история", systemImage: "clock.arrow.circlepath") { history = true }
        } label: {
            Label("Список чатов", systemImage: account.connectionStatus == .proxyUnavailable
                  || account.connectionStatus == .offline ? "exclamationmark.shield" : "ellipsis.circle")
        }
    }

    private func searchTelegram(_ input: String) async {
        globalLoading = !input.isEmpty
        guard !input.isEmpty else { return }
        defer { if !Task.isCancelled && term == input { globalLoading = false } }
        do {
            try await Task.sleep(for: .milliseconds(380))
            var results = try await account.searchChats(input, globally: true)
            try Task.checkCancellation()
            // Keep exact username resolution for handles missing from the ranked page.
            publicSearch = results
            if account.preferences.globalSearch, (results.isEmpty || query.hasPrefix("@")), input.count >= 4,
               !results.contains(where: { account.username(of: $0)?.caseInsensitiveCompare(input) == .orderedSame }),
               let direct = try? await account.lookupChat(input) {
                results.insert(direct, at: 0)
            }
            try Task.checkCancellation()
            guard term == input else { return }
            publicSearch = results
            searchError = nil
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, term == input else { return }
            searchError = "Глобальный поиск недоступен. " + error.localizedDescription
        }
    }

    private var storiesBar: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(account.activeStories.values.sorted { $0.order > $1.order }) { story in
                    Button {
                        postStories = story
                    } label: {
                        VStack(spacing: 5) {
                            AvatarView(account: account, title: name(story.id),
                                       photo: account.chats[story.id]?.avatar ?? account.people[story.id]?.avatar, size: 44)
                                .overlay(Circle().strokeBorder(.tint, lineWidth: 1.5))
                            Text(name(story.id)).font(.caption2).lineLimit(1)
                        }.frame(width: 62)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
    }

    private func name(_ id: Int64) -> String {
        account.chats[id]?.title ?? account.people[id]?.name ?? "Истории"
    }

}

struct AvatarView: View {
    let account: TelegramAccount
    let title: String
    let photo: AvatarPhoto?
    var size: CGFloat = 40
    @State private var loaded: (photo: AvatarPhoto, bitmap: CGImage)?

    var body: some View {
        ZStack {
            if account.preferences.avatars, let loaded, loaded.photo == photo {
                Image(decorative: loaded.bitmap, scale: 1)
                    .resizable().scaledToFill().frame(width: size, height: size).clipShape(Circle())
            } else {
                Monogram(title: title, size: size)
            }
        }
        .accessibilityHidden(true)
        .task(id: account.preferences.avatars ? photo : nil) {
            guard account.preferences.avatars else { loaded = nil; return }
            guard loaded?.photo != photo else { return }
            loaded = nil
            guard let photo else { return }
            // Avoid starting downloads for rows scrolled past immediately.
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            if let bitmap = await account.avatar(photo), !Task.isCancelled {
                loaded = (photo, bitmap)
            }
        }
    }
}

struct Monogram: View {
    let title: String
    var size: CGFloat = 40

    var body: some View {
        let colors: [Color] = [.blue, .purple, .orange, .teal, .indigo, .pink, .green]
        let hash = title.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0x7fff }
        let initials = title.split(whereSeparator: { $0.isWhitespace }).prefix(2).compactMap {
            $0.first(where: { $0.isLetter || $0.isNumber })
        }
        Text(initials.isEmpty ? String(title.prefix(1)) : String(initials).uppercased())
            .font(.system(size: size * (initials.count > 1 ? 0.35 : 0.41), weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(colors[hash % colors.count].gradient, in: Circle())
            .accessibilityHidden(true)
    }
}

struct UnreadBadge: View {
    let count: Int64
    let muted: Bool
    var body: some View {
        Text(count > 0 ? count.formatted() : "•")
            .font(.caption.monospacedDigit().weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7).frame(minWidth: 21, minHeight: 21)
            .background(muted ? Color.gray : Color.arivelnaBlue, in: Capsule())
            .accessibilityLabel(count > 0 ? "Непрочитанных \(count)" : "Чат отмечен непрочитанным")
    }
}

private struct ChatAvatar: View {
    let account: TelegramAccount
    let chat: ChatSummary
    let size: CGFloat
    var body: some View {
        if chat.isSaved(by: account.myUserID) {
            Image(systemName: "bookmark.fill")
                .font(.system(size: size * 0.45)).foregroundStyle(.white)
                .frame(width: size, height: size).background(Color.arivelnaBlue.gradient, in: Circle())
                .accessibilityHidden(true)
        } else {
            AvatarView(account: account, title: chat.title, photo: chat.avatar, size: size)
        }
    }
}

struct ChatListRow: View {
    let account: TelegramAccount
    let chat: ChatSummary
    let showUnread: Bool
    var searching = false

    var body: some View {
        let compact = account.preferences.compact
        let draft = account.drafts.text(for: chat.id)
        HStack(spacing: compact ? 10 : 13) {
            ChatAvatar(account: account, chat: chat, size: compact ? 38 : 52)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(verbatim: chat.isSaved(by: account.myUserID) ? "Избранное" : (chat.title.isEmpty ? "Чат" : chat.title)).font(.body.weight(.semibold)).lineLimit(1)
                    if chat.isMuted { Image(systemName: "bell.slash.fill").font(.caption2).foregroundStyle(.secondary) }
                    Spacer(minLength: 4)
                    if let seconds = chat.lastDate, seconds > 0 {
                        let date = Date(timeIntervalSince1970: Double(seconds))
                        Text(date, format: Calendar.current.isDateInToday(date)
                             ? .dateTime.hour().minute() : .dateTime.day().month(.abbreviated))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 6) {
                    if chat.localOnly == true {
                        Label("Локальная копия", systemImage: "internaldrive").lineLimit(1)
                        if account.preferences.previews { Text(verbatim: chat.preview).lineLimit(1) }
                    } else if searching, let handle = account.username(of: chat) {
                        Text("@\(handle)").lineLimit(1)
                    } else if account.preferences.previews {
                        if !draft.isEmpty { Text("Черновик").fontWeight(.medium).foregroundStyle(.red) }
                        Text(verbatim: draft.isEmpty ? chat.preview : draft).lineLimit(compact ? 1 : 2)
                    }
                    Spacer(minLength: 0)
                    if account.preferences.pins.contains(chat.id) {
                        Image(systemName: "pin.fill").font(.caption2).rotationEffect(.degrees(30))
                            .accessibilityLabel("Закреплено")
                    }
                    if showUnread && chat.hasUnread {
                        let count = account.history.unread(chat)
                        if count > 0 || chat.markedUnread {
                            UnreadBadge(count: count, muted: chat.isMuted)
                        }
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, compact ? 3 : 7)
        .contentShape(Rectangle())
    }
}

struct ChatScreen: View {
    let account: TelegramAccount
    let initialChat: ChatSummary
    var linkedMessageID: Int64? = nil
    var onRemoved: (() -> Void)? = nil
    private struct Destination: Hashable {
        let topic: Int64?
        let anchor: UUID?
    }
    @State private var highlight: (id: Int64, token: UUID)?
    @State private var topic: ForumTopic?
    @State private var picker = false

    var body: some View {
        let chat = account.chats[initialChat.id] ?? initialChat
        if !chat.isListed && (initialChat.localOnly == true ||
            (initialChat.isListed && (chat.lastDate == nil || chat.type == "chatTypePrivate"))) {
            SavedConversation(account: account, chat: chat)
        } else {
            liveConversation(chat)
        }
    }

    private func liveConversation(_ chat: ChatSummary) -> some View {
        ConversationView(account: account, initialChat: initialChat,
                         linkedMessageID: topic == nil ? highlight?.id ?? linkedMessageID : nil,
                         onRemoved: onRemoved, topic: topic) { id in
                topic = nil
                highlight = (id, UUID())
            }
            .id(Destination(topic: topic?.id, anchor: highlight?.token))
            .onChange(of: topic?.id) { _, id in if id != nil { highlight = nil } }
            .safeAreaInset(edge: .top, spacing: 0) {
                if account.hasTopics(chat) || topic != nil {
                    HStack {
                        Button { picker = true } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "number.circle.fill").foregroundStyle(topic?.tint ?? Color.arivelnaBlue)
                                Text(topic?.name ?? "Все сообщения").lineLimit(1).fontWeight(.medium)
                                Image(systemName: "chevron.down").font(.caption.bold())
                            }
                        }.buttonStyle(.plain)
                        Spacer()
                        if topic == nil {
                            Button("Темы") { picker = true }.buttonStyle(.borderless)
                        } else {
                            Button("Все темы", systemImage: "xmark.circle.fill") { topic = nil }
                                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background { ChatBarBackground() }
                    .overlay(alignment: .bottom) { Divider() }
                }
            }
            .clientSheet(isPresented: $picker) { TopicPicker(account: account, chat: chat, selected: $topic) }
    }
}

private struct ConversationView: View {
    @Environment(AccountHub.self) private var hub
    let account: TelegramAccount
    let initialChat: ChatSummary
    var linkedMessageID: Int64? = nil
    var onRemoved: (() -> Void)? = nil
    let topic: ForumTopic?
    let showMessage: (Int64) -> Void
    @State private var groupInfo = false
    @State private var chatOwner = UUID()
    @State private var removal = RemovalFlow()
    @State private var selected = Set<Int64>()
    @State private var editing: ChatMessage?
    @Environment(\.dismiss) private var dismiss

    private struct ProfileTarget: Identifiable { let id: Int64 }

    @State private var replyTo: ReplyTarget?
    @FocusState private var composing: Bool
    @State private var loading = true
    @State private var sending = false
    @State private var sendError: String?
    @State private var error: String?
    @State private var stories: ActiveStories?
    @State private var history = false
    @State private var copy: ChatMessage?
    @State private var profile: ProfileTarget?
    @State private var profileChannel: ChatSummary?
    @State private var searching = false
    @State private var searchJump: Int64?
    @State private var commands = [BotCommand]()
    @State private var botPanel: BotPanel?
    @State private var botResponse: String?
    @State private var usingBotButton = false
    @State private var loadingOlder = false
    @State private var nearStart = false
    @State private var position = ScrollPosition(idType: Int64.self)
    @State private var nearEnd = false
    @State private var visibleID: Int64?
    @State private var scrolling = false
    @State private var jumping = false
    @State private var pagingFrom: Int64?
    @State private var changes = [Int64: HistoryRecord]()
    @State private var storedDetail: HistoryRecord?
    private struct ReadTrigger: Equatable { let id: Int64?; let unread: Int64; let latest: Int64? }
    private struct ChangeTrigger: Equatable { let revision: UInt64; let first: Int64?; let loading: Bool }
    private struct TimelineEdges: Equatable {
        let nearStart: Bool
        let nearEnd: Bool
        let atBottom: Bool
        init(start: Bool, end: CGFloat, ready: Bool) {
            nearStart = ready && start
            nearEnd = ready && end < 420
            atBottom = !ready || end < 70
        }
    }
    @State private var nearBottom = true
    @State private var media: MediaSource?
    @State private var reactionTarget: ChatMessage?
    @State private var originalText: String?

    private var chat: ChatSummary { (account.chats[initialChat.id] ?? initialChat).presented(for: account.myUserID) }
    private var draft: String { account.drafts.text(for: chat.id, topic: topic?.id) }

    var body: some View {
        timeline
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !selected.isEmpty { selectionBar }
            else if topic?.closed == true {
                Label("Тема закрыта", systemImage: "lock.fill").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding().background { ChatBarBackground() }
            } else if !chat.isChannel { composer.background { ChatBarBackground() } }
        }
        .modifier(RemovalPrompt(account: account, flow: removal, done: { target in
            selected = []
            switch target {
            case .messages(let ids):
                if let replyTo, ids.contains(replyTo.messageID) { self.replyTo = nil }
            case .chat, .leave:
                if let onRemoved { onRemoved() } else { dismiss() }
            case .clear: replyTo = nil
            }
        }))
        .clientSheet(item: $editing) { EditMessageScreen(account: account, message: $0) }
        .navigationTitle(chat.title)
        .inlineTitle()
        #if os(iOS)
        .toolbarVisibility(.hidden, for: .tabBar)
        #endif
        .toolbar {
            if chat.peerID > 0 && !chat.isSaved(by: account.myUserID) {
                ToolbarItem(placement: .principal) {
                    Button { profile = ProfileTarget(id: chat.peerID) } label: {
                        HStack(spacing: 8) {
                            ChatAvatar(account: account, chat: chat, size: 32)
                            VStack(spacing: 2) {
                                Text(chat.title).font(.headline).lineLimit(1)
                                if let status = account.people[chat.peerID]?.status, !status.isEmpty {
                                    Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                } else if let mutuality = account.people[chat.peerID]?.mutuality {
                                    Text(mutuality).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Открывает профиль собеседника")
                }
            } else if chat.isGroup {
                ToolbarItem(placement: .principal) {
                    Button { groupInfo = true } label: {
                        HStack(spacing: 8) {
                            ChatAvatar(account: account, chat: chat, size: 32)
                            Text(chat.title).font(.headline).lineLimit(1)
                            Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Информация, вложения и ссылки")
                }
            } else {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) {
                        ChatAvatar(account: account, chat: chat, size: 32)
                        Text(chat.title).font(.headline).lineLimit(1)
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Поиск по сообщениям", systemImage: "magnifyingglass") { searching = true }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu("Действия с чатом", systemImage: "ellipsis.circle") {
                    chatActions
                }
            }
        }
        .task(id: chat.id) {
            loading = true
            defer { loading = false }
            await run { try await account.enterChat(chat, owner: chatOwner, at: linkedMessageID, topic: topic?.id) }
        }
        .task(id: suggestCommands) {
            guard suggestCommands, commands.isEmpty else { return }
            let result = try? await account.botCommands(in: chat)
            if !Task.isCancelled { commands = result ?? [] }
        }
        .onDisappear { account.leaveChat(chat.id, owner: chatOwner) }
        .clientSheet(item: $stories) { StoryViewer(account: account, source: $0) }
        .clientSheet(isPresented: $history) { HistoryScreen(account: account, chatID: chat.id) }
        .clientSheet(isPresented: $searching) {
            LocalChatSearchScreen(account: account, chat: chat) { id in
                searchJump = id
                searching = false
            }
        }
        .clientSheet(item: $botPanel) { panel in
            BotPanelScreen(account: account, chat: chat, panel: panel) { text in
                botPanel = nil
                switch panel {
                case .commands:
                    account.drafts.set(text, for: chat.id, topic: topic?.id)
                    composing = true
                case .keyboard:
                    Task { await run { try await account.sendText(text, to: chat.id, topic: topic?.id) } }
                }
            }
        }
        .clientSheet(item: $copy) { CopyScreen(account: account, message: $0) }
        .alert("Ответ бота", isPresented: isPresent($botResponse)) {
            Button("ОК", role: .cancel) {}
        } message: { Text(verbatim: botResponse ?? "") }
        .clientSheet(isPresented: $groupInfo) {
            GroupInfoScreen(account: account, chat: chat) { id in
                groupInfo = false
                showMessage(id)
            }
        }
        .clientSheet(item: $profile) { target in
            InterlocutorProfileScreen(account: account, userID: target.id) { channel in
                profile = nil
                profileChannel = channel
            }
        }
        .navigationDestination(item: $profileChannel) { ChatScreen(account: account, initialChat: $0) }
        .telegramNavigation(account: account) {
            profile = nil
            groupInfo = false
            media = nil
            stories = nil
            history = false
            composing = false
        }
        .alert("Чат", isPresented: isPresent($error)) {
            Button("ОК", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    @ViewBuilder private var chatActions: some View {
        if chat.isGroup {
            Button("Вложения и ссылки", systemImage: "photo.on.rectangle") { groupInfo = true }
        }
        ChatMenuActions(account: account, chat: chat, removal: removal, error: $error)
        Divider()
        Button("Истории чата", systemImage: "circle.dashed") {
            Task {
                await run {
                    let result = try await account.stories(in: chat.id)
                    if result.stories.isEmpty { error = "Нет доступных историй" }
                    else { stories = result }
                }
            }
        }
        Button("Локальная история", systemImage: "clock.arrow.circlepath") { history = true }
        if chat.peerID != 0 && !chat.isSaved(by: account.myUserID) {
            Button("Профиль собеседника") { profile = ProfileTarget(id: chat.peerID) }
            Button("ID собеседника \(chat.peerID)") { PrivateClipboard.copy(String(chat.peerID)) }
        }
        Button("ID чата \(chat.id)") { PrivateClipboard.copy(String(chat.id)) }
    }

    private var selectionBar: some View {
        HStack {
            Button("Отмена") { selected = [] }
            Spacer()
            Text("Выбрано \(selected.count)").font(.subheadline.monospacedDigit())
            Spacer()
            Button("Удалить", systemImage: "trash", role: .destructive) {
                removal.prepare(account, chat: chat, target: .messages(selected.sorted()))
            }.labelStyle(.iconOnly).disabled(removal.busy)
        }
        .padding(.horizontal, 18).frame(height: 52).background { ChatBarBackground() }
    }

    private func toggleSelection(_ message: ChatMessage) {
        guard message.id > 0, !message.pending else { return }
        composing = false
        if selected.contains(message.id) { selected.remove(message.id) }
        else if selected.count < 100 { selected.insert(message.id) }
        else { error = "За один раз можно выбрать до 100 сообщений." }
    }

    private enum Direction: Equatable { case older(Int64), newer(Int64) }

    private func page(_ live: [ChatMessage]) -> Direction? {
        guard !loading, !jumping, account.isConnectedForUI else { return nil }
        if nearEnd, account.awayFromLatest, let id = live.last?.id { return .newer(id) }
        if nearStart, account.hasOlder, let id = live.first?.id { return .older(id) }
        return nil
    }

    private func readPosition(_ live: [ChatMessage]) -> Int64? {
        guard !loading, !account.awayFromLatest, hub.foreground, hub.selectedID == account.id,
              !scrolling, !groupInfo, profile == nil, !history, !searching, media == nil, storedDetail == nil, selected.isEmpty,
              let id = visibleID, let last = live.last, id <= last.id else { return nil }
        guard !last.pending, !last.failed else { return nil }
        if topic == nil, let latest = chat.lastID, latest > last.id { return nil }
        return id
    }

    private var timeline: some View {
        let active = account.currentChatID == chat.id && account.currentTopicID == topic?.id
        let live = active ? account.messages : []
        let deleted = changes.values.filter { $0.removed && (!account.awayFromLatest || $0.id <= (live.last?.id ?? 0)) }
        let visibleHistory = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
        let messages = deleted.isEmpty ? live : (live + deleted.filter { visibleHistory[$0.id] == nil }.map(\.message)).sorted { $0.id < $1.id }
        let dateHeaders = ChatDates.headers(messages)
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if loading && messages.isEmpty { ProgressView().frame(maxWidth: .infinity) }
                    ForEach(messages) { message in
                        let original = message.reply?.sameChatMessageID.flatMap { visibleHistory[$0] }
                        VStack(spacing: 6) {
                            if let day = dateHeaders[message.id] {
                                Text(day, format: .dateTime.day().month(.wide).year())
                                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 12).padding(.vertical, 5)
                                    .background(.thinMaterial, in: Capsule())
                                    .frame(maxWidth: .infinity).padding(.vertical, 5)
                            }
                            if let record = changes[message.id], record.removed {
                                StoredBubble(account: account, record: record) { storedDetail = record }
                            } else {
                                HStack(spacing: 8) {
                                    if !selected.isEmpty {
                                        Image(systemName: selected.contains(message.id) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(selected.contains(message.id) ? .primary : .tertiary)
                                            .accessibilityHidden(true)
                                    }
                                    messageRow(message, original: original) { id in
                                        reader.scrollTo(id, anchor: .center)
                                    }
                                    .allowsHitTesting(selected.isEmpty)
                                }
                                .overlay {
                                    if !selected.isEmpty {
                                        Button { toggleSelection(message) } label: {
                                            Color.clear.contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(message.preview)
                                        .accessibilityValue(selected.contains(message.id) ? "Выбрано" : "Не выбрано")
                                        .disabled(message.pending)
                                    }
                                }
                                .overlay {
                                    if message.id == linkedMessageID {
                                        RoundedRectangle(cornerRadius: 14).stroke(.secondary, lineWidth: 1)
                                            .allowsHitTesting(false)
                                    }
                                }
                            }
                        }
                        .id(message.id)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                #if os(iOS)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                #endif
            }
            .background(ConversationBackdrop())
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .alignment)
            .scrollPosition($position, anchor: .top)
            #if os(iOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .onScrollPhaseChange { _, phase in
                scrolling = phase == .interacting || phase == .decelerating || phase == .tracking
            }
            .onScrollGeometryChange(for: TimelineEdges.self) { g in
                TimelineEdges(start: g.visibleRect.minY < 380,
                              end: g.contentSize.height - g.visibleRect.maxY, ready: g.containerSize.height > 0)
            } action: { _, edges in
                nearBottom = edges.atBottom
                nearEnd = edges.nearEnd
                nearStart = edges.nearStart
            }
            .onScrollTargetVisibilityChange(idType: Int64.self, threshold: 0.1) { ids in
                visibleID = ids.filter { visibleHistory[$0] != nil }.max()
            }
            .task(id: ReadTrigger(id: readPosition(live), unread: chat.unread, latest: live.last?.id)) {
                guard let id = readPosition(live) else { return }
                do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                guard readPosition(live) == id, account.currentChatID == chat.id, account.currentTopicID == topic?.id else { return }
                let remaining = live.filter { $0.id > id && !$0.outgoing && !$0.pending && !$0.failed }.count
                account.history.markSeen(chat, through: id, remaining: Int64(remaining), topic: topic)
            }
            .task(id: ChangeTrigger(revision: account.history.revision, first: live.first?.id, loading: loading)) {
                guard active, !loading else { return }
                let since = account.hasOlder ? (live.first?.timestamp ?? 0) : 0
                changes = account.history.timelineChanges(in: chat.id, since: since, topic: topic?.id)
            }
            .task(id: page(live)) {
                guard let direction = page(live) else { return }
                do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
                guard active, account.currentChatID == chat.id, account.currentTopicID == topic?.id else { return }
                switch direction {
                case .older(let cursor):
                    loadingOlder = true
                    defer { loadingOlder = false }
                    await run { try await account.loadHistory(chat, before: cursor) }
                case .newer(let cursor):
                    pagingFrom = cursor
                    await run { try await account.loadNewer(chat, after: cursor, owner: chatOwner) }
                }
            }
            .overlay(alignment: .top) {
                if loadingOlder {
                    ProgressView().controlSize(.small).padding(7)
                        .background(.regularMaterial, in: Circle()).allowsHitTesting(false)
                }
            }
            .onChange(of: live.count) { _, _ in
                if !selected.isEmpty { selected.formIntersection(visibleHistory.keys) }
            }
            .onChange(of: loading) { _, busy in
                guard !busy else { return }
                if let linkedMessageID {
                    reader.scrollTo(linkedMessageID, anchor: .center)
                } else if !scrolling && nearBottom { position.scrollTo(edge: .bottom) }
            }
            .onChange(of: messages.last?.id) { previous, last in
                if let previous, pagingFrom == previous { pagingFrom = nil; return }
                guard !scrolling, !loadingOlder, !account.awayFromLatest, let last else { return }
                if previous == nil || (nearBottom && last > (previous ?? 0)) ||
                    (messages.last?.outgoing == true && messages.last?.pending == true) {
                    position.scrollTo(edge: .bottom)
                }
            }
            .onChange(of: searching) { _, isSearching in
                if !isSearching, let id = searchJump {
                    reader.scrollTo(id, anchor: .center)
                    searchJump = nil
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if (!nearBottom || account.awayFromLatest) && !messages.isEmpty {
                    Button("К последним сообщениям", systemImage: "arrow.down") {
                        Task {
                            jumping = true
                            defer { jumping = false }
                            if account.awayFromLatest { await run { try await account.loadHistory(chat, before: 0) } }
                            guard !account.awayFromLatest else { return }
                            await Task.yield()
                            position.scrollTo(edge: .bottom)
                        }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle)
                    .padding(12).disabled(jumping)
                }
            }
        }
        .clientSheet(item: $storedDetail) { StoredDetail(account: account, record: $0) }
        .clientSheet(item: $media) { MediaViewer(account: account, source: $0) }
        .clientSheet(item: $reactionTarget) { target in
            ReactionPicker(account: account, message: target) { emoji, remove in
                reactionTarget = nil
                Task { await run { try await account.react(target, emoji: emoji, remove: remove) } }
            }
            .presentationDetents([.medium])
        }
        .alert("Исходное сообщение", isPresented: isPresent($originalText)) {
            Button("Закрыть", role: .cancel) {}
        } message: { Text(verbatim: originalText ?? "") }
    }

    private func messageRow(_ message: ChatMessage, original: ChatMessage?, jump: @escaping (Int64) -> Void) -> some View {
        let target = chat.isChannel ? nil : ReplyTarget(message)
        return HStack {
            if message.outgoing { Spacer(minLength: 32) }
            VStack(alignment: message.outgoing ? .trailing : .leading, spacing: 4) {
                if chat.isSaved(by: account.myUserID), let source = sourceName(message) {
                    Label(source, systemImage: "arrowshape.turn.up.right.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(Color.arivelnaBlue).lineLimit(1)
                }
                if let id = message.profileID(in: chat) {
                    let person = account.people[id]
                    let name = person?.name ?? "Профиль отправителя"
                    Button { profile = ProfileTarget(id: id) } label: {
                        HStack(spacing: 7) {
                            AvatarView(account: account, title: name, photo: person?.avatar, size: 28)
                            Text(verbatim: name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(Color.arivelnaBlue)
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Открывает профиль отправителя")
                }
                if message.reply != nil {
                    if let original, !original.ephemeral {
                        Button { jump(original.id) } label: {
                            replyExcerpt(title: author(of: original), text: original.preview)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Переходит к исходному сообщению")
                    } else if message.reply?.sameChatMessageID != nil && !message.ephemeral {
                        Button {
                            Task {
                                await run {
                                    let original = try await account.originalReply(for: message)
                                    originalText = author(of: original) + "\n" + original.preview
                                }
                            }
                        } label: { replyExcerpt(title: "Показать исходное сообщение", text: nil) }
                        .buttonStyle(.plain)
                    } else {
                        replyExcerpt(title: "Ответ на сообщение", text: nil)
                    }
                }
                if let file = message.attachment, !message.ephemeral, !message.pending, !message.failed {
                    Button {
                        media = .message(chat: message.chatID, message: message.id, media: file)
                    } label: {
                        if let preview = message.thumbnail, account.preferences.showThumbnails, !chat.protectedContent {
                            InlineMediaPreview(account: account, chatID: chat.id, item: preview).id(preview)
                        } else {
                            Label(file.spoiler ? "Открыть спойлер" : (file.kind == .photo ? "Открыть фото" : "Открыть видео"),
                              systemImage: file.kind == .photo ? "photo" : "play.rectangle")
                            .font(.subheadline.weight(.medium)).padding(.vertical, 5)
                        }
                    }
                    .buttonStyle(.plain)
                } else if !message.ephemeral && !message.failed && !message.pending &&
                            (message.contentType == "messagePhoto" || message.contentType == "messageVideo") {
                    Label("Просмотр недоступен из-за формата или размера", systemImage: "shield.slash")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let voice = message.voice, !message.ephemeral, !message.failed, !message.pending, !chat.protectedContent {
                    VoiceRow(account: account, message: message, note: voice).id(voice.fileID)
                }
                if (message.attachment == nil && (message.voice == nil || chat.protectedContent)) || !message.text.isEmpty || message.ephemeral || message.failed || message.pending {
                    TelegramLinkText(message.preview, formatted: message.ephemeral ? nil : message.formatted,
                                     enabled: !message.ephemeral && message.allowsLinks)
                        .font(account.preferences.size.font).textSelection(.enabled)
                }
                if message.hiddenCommand {
                    Label("Скрытая ссылка с параметрами заблокирована", systemImage: "exclamationmark.triangle")
                        .font(.caption.weight(.medium))
                }
                if !message.reactions.isEmpty && message.canReact {
                    Button { reactionTarget = message } label: {
                        HStack(spacing: 5) {
                            ForEach(message.reactions.prefix(3)) { reaction in
                                Text("\(reaction.id) \(reaction.count)")
                                    .font(.caption.weight(reaction.selected ? .bold : .regular))
                                    .padding(.horizontal, 6).padding(.vertical, 4)
                                    .background(.primary.opacity(reaction.selected ? 0.17 : 0.06), in: Capsule())
                            }
                            if message.reactions.count > 3 { Text("…") }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Открывает список реакций")
                }
                if !message.ephemeral, !message.failed, !message.pending,
                   let keyboard = message.botKeyboard, keyboard.isInline {
                    BotKeyboardRows(keyboard: keyboard) { button in
                        usingBotButton = true
                        Task {
                            defer { usingBotButton = false }
                            await run {
                                let response = try await account.pressBotButton(button, on: message)
                                if !response.isEmpty { botResponse = response }
                            }
                        }
                    }
                    .disabled(usingBotButton)
                }
                if let record = changes[message.id], !record.versions.isEmpty || message.edit > 0 {
                    Button { storedDetail = record } label: {
                        Label("Изменено", systemImage: "clock.arrow.circlepath")
                            .font(.caption.weight(.medium)).foregroundStyle(Color.arivelnaBlue)
                            .padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)
                }
                Button { reactionTarget = message } label: {
                    HStack(spacing: 5) {
                        if message.edit > 0 && changes[message.id] == nil { Text("Изменено") }
                        Text(message.date, style: .time)
                        if message.pending { Image(systemName: "clock").accessibilityLabel("Отправляется") }
                        else if message.outgoing && !message.failed && !chat.isSaved(by: account.myUserID) {
                            let seen = message.id <= (chat.lastReadOutbox ?? 0)
                            HStack(spacing: -6) {
                                Image(systemName: "checkmark")
                                if seen { Image(systemName: "checkmark") }
                            }
                            .foregroundStyle(Color.arivelnaBlue).accessibilityLabel(seen ? "Прочитано" : "Отправлено")
                        }
                    }
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    .contentShape(Rectangle().inset(by: -6))
                }
                .buttonStyle(.plain)
                .disabled(!message.canReact)
                .accessibilityHint(message.canReact ? "Открывает реакции" : "")
                if message.failed {
                    Label(message.failureDescription ?? "Сообщение не отправлено.", systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(MessageBubble(outgoing: message.outgoing))
            .contextMenu {
                if message.canReact {
                    Button("Реакции", systemImage: "face.smiling") { reactionTarget = message }
                }
                if let target {
                    Button("Ответить", systemImage: "arrowshape.turn.up.left") { startReply(target) }
                }
                if message.profileID(in: chat) != nil {
                    Button("Профиль отправителя", systemImage: "person.crop.circle") { profile = ProfileTarget(id: message.senderID) }
                }
                if message.canOfferEdit {
                    Button("Изменить", systemImage: "pencil") { editing = message }
                }
                if !message.temporary && !message.text.isEmpty && !chat.protectedContent {
                    Button("Скопировать", systemImage: "doc.on.doc") {
                        PrivateClipboard.copy(message.displayText)
                    }
                }
                if message.id > 0 && !message.pending {
                    Button("Выбрать", systemImage: "checkmark.circle") { toggleSelection(message) }
                    Button("Удалить", systemImage: "trash", role: .destructive) {
                        removal.prepare(account, chat: chat, target: .messages([message.id]))
                    }
                }
                if message.canArchive {
                    Button("Отправить копию текста", systemImage: "arrowshape.turn.up.right") { copy = message }
                }
            }
            #if os(iOS)
            .modifier(SwipeToReply(enabled: target != nil && selected.isEmpty) {
                if let target { startReply(target) }
            })
            #endif
            if !message.outgoing { Spacer(minLength: 32) }
        }
        #if os(macOS)
        .modifier(SwipeToReply(enabled: target != nil) {
            if let target { startReply(target) }
        })
        #endif
    }

    private var suggestCommands: Bool {
        guard !chat.isChannel, !chat.isSecret else { return false }
        let bot = account.people[chat.peerID]?.isBot == true
        return (bot && draft.isEmpty) || ((bot || chat.isGroup) && draft.hasPrefix("/") && !draft.contains(" "))
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if hub.profiles.count > 1 || account.settings.localLabel != nil { composerIdentity }
            if account.history.hasStorageError {
                Label("Не удалось записать локальную историю", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            if account.drafts.hasStorageError {
                Label("Не удалось сохранить черновик на \(ClientPlatform.device).", systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let replyTo {
                let original = account.messages.first { $0.id == replyTo.messageID && !$0.ephemeral }
                HStack(spacing: 12) {
                    replyExcerpt(title: original.map { "Ответ · \(author(of: $0))" } ?? "Ответ на сообщение", text: original?.preview)
                    Spacer(minLength: 0)
                    Button("Отменить ответ", systemImage: "xmark") { self.replyTo = nil }
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .padding(.horizontal, 4)
            }
            if let sendError {
                HStack(alignment: .top, spacing: 10) {
                    Label(sendError, systemImage: "exclamationmark.circle")
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Скрыть ошибку", systemImage: "xmark") { self.sendError = nil }
                        .labelStyle(.iconOnly)
                        .font(.footnote)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .padding(.top, 4)
            }
            if suggestCommands {
                CommandSuggestions(commands: commands, draft: draft) { value in
                    account.drafts.set(value + " ", for: chat.id, topic: topic?.id)
                    composing = true
                }
            }
            HStack(alignment: .bottom, spacing: 9) {
                if account.people[chat.peerID]?.isBot == true {
                    Button("Команды бота", systemImage: "command") { botPanel = .commands }
                        .labelStyle(.iconOnly)
                        .frame(width: 40, height: 40)
                }
                if chat.replyKeyboardMessageID != nil {
                    Button("Кнопки бота", systemImage: "keyboard") { botPanel = .keyboard }
                        .labelStyle(.iconOnly)
                        .frame(width: 40, height: 40)
                }
                TextField("Сообщение", text: Binding(get: { draft }, set: { text in
                    let cleaned = TextSafety.clean(text)
                    account.drafts.set(cleaned, for: chat.id, topic: topic?.id)
                }), axis: .vertical)
                    #if os(macOS)
                    .textFieldStyle(.plain)
                    #endif
                    .focused($composing)
                    .autocorrectionDisabled()
                    .lineLimit(1...4)
                    .padding(.horizontal, 11).padding(.vertical, 9)
                    .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 19, style: .continuous))
                Button("Отправить", systemImage: "arrow.up.circle.fill") {
                    let text = draft
                    let target = replyTo
                    sending = true
                    sendError = nil
                    Task {
                        defer { sending = false }
                        do {
                            if account.awayFromLatest { try await account.loadHistory(chat, before: 0) }
                            try await account.sendText(text, to: chat.id, replyTo: target, topic: topic?.id)
                            if draft == text {
                                account.drafts.set("", for: chat.id, topic: topic?.id)
                                account.drafts.flush()
                            }
                            if replyTo == target { replyTo = nil }
                        } catch is CancellationError {
                        } catch {
                            sendError = error.localizedDescription
                        }
                    }
                }
                .labelStyle(.iconOnly)
                .font(.title)
                #if os(macOS)
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                #endif
                .frame(width: 36, height: 40)
                .disabled(sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background { ChatBarBackground() }
    }

    private var composerIdentity: some View {
        let label = hub.profiles.firstIndex(where: { $0.id == account.id }).map { "Аккаунт \($0 + 1)" } ?? "Текущий аккаунт"
        let name = account.settings.localLabel ?? (account.displayName.isEmpty ? label : account.displayName)
        let subtitle = account.me?.username.map { "@\($0)" } ??
            (account.settings.localLabel != nil && !account.displayName.isEmpty ? account.displayName : (name == label ? nil : label))
        return HStack(spacing: 6) {
            AvatarView(account: account, title: name, photo: account.me?.avatar, size: 20)
            Text(name).font(.caption.weight(.medium)).lineLimit(1)
            if let subtitle {
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Отправка от имени \(name)\(subtitle.map { ", \($0)" } ?? "")")
    }

    private func startReply(_ target: ReplyTarget) {
        replyTo = target
        sendError = nil
        composing = true
    }

    private func sourceName(_ message: ChatMessage) -> String? {
        guard !message.temporary else { return nil }
        if let id = message.forwardedUser { return account.people[id]?.name ?? "Пересланное сообщение" }
        if let id = message.forwardedChat { return account.chats[id]?.title ?? "Пересланное сообщение" }
        return message.forwardedFrom
    }

    private func author(of message: ChatMessage) -> String {
        message.outgoing ? "Вы" : account.people[message.senderID]?.name ?? chat.title
    }

    private func replyExcerpt(title: String, text: String?) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "arrowshape.turn.up.left").accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold).lineLimit(1)
                if let text { Text(String(text.prefix(180))).lineLimit(1) }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.vertical, 3)
    }

    private func run(_ action: () async throws -> Void) async {
        do { try await action() }
        catch is CancellationError {}
        catch { self.error = error.localizedDescription }
    }
}

private struct LocalChatSearchScreen: View {
    @Environment(\.dismiss) private var dismiss
    let account: TelegramAccount
    let chat: ChatSummary
    let jump: (Int64) -> Void
    @State private var query = ""
    @State private var completedQuery: String?
    @State private var matches: [ChatMessage] = []

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        NavigationStack {
            List {
                Section {
                    TextField("Слово или фраза", text: $query)
                        .autocorrectionDisabled()
                        .literalInput()
                } footer: {
                    Text("Поиск на \(ClientPlatform.device) по сообщениям, загруженным в открытом чате.")
                }
                if !term.isEmpty {
                    if completedQuery != term {
                        ProgressView().accessibilityLabel("Идёт поиск")
                    } else if matches.isEmpty {
                        Text("Совпадений нет").foregroundStyle(.secondary)
                    } else {
                        Section("Найдено \(matches.count)") {
                            ForEach(matches) { message in
                                Button { jump(message.id) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(verbatim: message.displayText).lineLimit(3)
                                        Text(message.date, format: .dateTime.day().month().hour().minute())
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .screenBackground()
            .navigationTitle("Поиск в чате")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
        .task(id: term) {
            completedQuery = nil
            matches = []
            guard !term.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(250))
                try Task.checkCancellation()
            } catch {
                return
            }
            matches = account.searchLocal(term, in: chat)
            completedQuery = term
        }
    }
}

func isPresent(_ value: Binding<String?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
}

private struct InlineMediaPreview: View {
    let account: TelegramAccount
    let chatID: Int64
    let item: MessageThumbnail
    @State private var bitmap: CGImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 13)
            .fill(.primary.opacity(0.06))
            .aspectRatio(item.aspect, contentMode: .fit)
            .frame(maxWidth: 250)
            .overlay {
                if let bitmap {
                    Image(decorative: bitmap, scale: 1).resizable().scaledToFit()
                } else if item.duration == nil {
                    Image(systemName: "photo").font(.title2).foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 13))
            .overlay {
                if item.duration != nil {
                    Image(systemName: "play.fill").font(.headline).foregroundStyle(.white)
                        .padding(14).background(.black.opacity(0.5), in: Circle())
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let seconds = item.duration, seconds > 0 {
                    Text(String(format: "%lld:%02lld", seconds / 60, seconds % 60))
                        .font(.caption.monospacedDigit()).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.black.opacity(0.6), in: Capsule()).padding(8)
                }
            }
            .accessibilityLabel(item.duration == nil ? "Открыть фото" : "Открыть видео")
            .task {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                let image = await account.thumbnail(item, chatID: chatID)
                if !Task.isCancelled { bitmap = image }
            }
            .onDisappear { bitmap = nil }
    }
}
