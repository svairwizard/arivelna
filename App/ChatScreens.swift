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
    @State private var chosenChat: ChatSummary?
    @State private var error: String?

    private var pastedURL: String? {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.contains("://") || value.lowercased().hasPrefix("t.me/") ? value : nil
    }

    private var term: String { pastedURL == nil ? ChatSearch.term(query) : "" }

    private var chats: [ChatSummary] {
        let term = self.term
        let candidates = account.chats.values.filter { item in
            if term.isEmpty { return archived ? item.inArchive : item.order != 0 && !item.inArchive }
            guard item.order != 0 || item.inArchive || account.people[item.peerID]?.isContact == true else { return false }
            return item.title.localizedCaseInsensitiveContains(term) ||
                account.username(of: item)?.localizedCaseInsensitiveContains(term) == true
        }
        let sorted = account.preferences.ordered(candidates)
        guard !term.isEmpty else { return sorted }
        let matches = ChatSearch.merge([sorted, knownSearch, account.preferences.globalSearch ? publicSearch : []],
                                       term: term, username: account.username)
        return matches.map { account.chats[$0.id] ?? $0 }
    }

    var body: some View {
        let rows = pastedURL == nil ? chats : []
        let upcoming = query.isEmpty && account.preferences.preload ? Array(rows.prefix(RecentPages.limit).map(\.id)) : []
        List {
            if query.isEmpty {
                Button { archived.toggle() } label: {
                    HStack(spacing: 12) {
                        Image(systemName: archived ? "chevron.left" : "archivebox")
                            .frame(width: account.preferences.compact ? 38 : 54)
                        Text(archived ? "Все чаты" : "Архив").font(.subheadline.weight(.medium))
                        Spacer()
                        if !archived { Image(systemName: "chevron.right").font(.caption2.bold()) }
                    }
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2).contentShape(Rectangle())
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
                    Button { chosenChat = chat } label: {
                        ChatListRow(account: account, chat: chat, showUnread: true, searching: !term.isEmpty)
                    }
                    .buttonStyle(.plain)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 4, trailing: 18))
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
                if query.isEmpty {
                    Button { Task { await run { try await account.moreChats(archived: archived) } } } label: {
                        Text("Загрузить ещё").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                    }
                    .listRowSeparator(.hidden)
                }
                if globalLoading {
                    ProgressView("Поиск в Telegram…").font(.footnote)
                } else if let searchError {
                    Text(searchError).font(.footnote).foregroundStyle(.secondary)
                } else if rows.isEmpty && pastedURL == nil {
                    Text(account.connection == "connectionStateReady" ? "Чаты не найдены" : account.connectionStatus.title)
                        .foregroundStyle(.secondary)
                }
            }
            .listSectionSeparator(.hidden)
        }
        .listStyle(.plain)
        .modifier(RemovalPrompt(account: account, flow: removal))
        .searchable(text: $query, prompt: account.preferences.globalSearch ? "Поиск в Telegram" : "Поиск в моих чатах")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .onChange(of: term) { _, _ in
            publicSearch = []
            knownSearch = []
            searchError = nil
        }
        .navigationTitle(archived ? "Архив" : "Чаты")
        .navigationBarTitleDisplayMode(.inline)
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
                try? await account.listChats(archived: true)
            } catch {}
        }
        .task(id: account.preferences.globalSearch ? term : "") {
            publicSearch = []
            await searchTelegram(account.preferences.globalSearch ? term : "")
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(account.connectionStatus.title, systemImage: account.connectionStatus.icon) { network = true }
                    Button("Локальная история", systemImage: "clock.arrow.circlepath") { history = true }
                } label: {
                    Label("Список чатов", systemImage: account.connectionStatus == .proxyUnavailable
                          || account.connectionStatus == .offline ? "exclamationmark.shield" : "ellipsis.circle")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Новое сообщение", systemImage: "square.and.pencil") { composingNew = true }
            }
        }
        .sheet(isPresented: $composingNew) {
            NavigationStack {
                ContactsScreen(account: account) { chat in
                    guard composingNew else { return }
                    composingNew = false
                    chosenChat = chat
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
        .task(id: archived) { await run { try await account.listChats(archived: archived) } }
        .task { await account.restorePins() }
        .task(id: account.preferences.stories) {
            if account.preferences.stories { try? await account.refreshStories() }
        }
        .refreshable {
            await run { try await account.moreChats(archived: archived) }
            if !archived && account.preferences.stories { try? await account.refreshStories() }
        }
        .sheet(item: $postStories) { StoryViewer(account: account, source: $0) }
        .sheet(isPresented: $history) { HistoryScreen(account: account) }
        .sheet(isPresented: $network) { ProxyScreen(hub: hub) }
        .telegramNavigation(account: account) { postStories = nil; history = false }
        .alert("Чаты", isPresented: isPresent($error)) { Button("ОК", role: .cancel) {} } message: { Text(error ?? "") }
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

    private func run(_ action: () async throws -> Void) async {
        do { try await action() }
        catch is CancellationError {}
        catch { self.error = error.localizedDescription }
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

private struct Monogram: View {
    let title: String
    var size: CGFloat = 40

    var body: some View {
        Text(String(title.prefix(1)).uppercased())
            .font(.system(size: size * 0.39, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: size, height: size)
            .background(.tint.opacity(0.13), in: Circle())
            .accessibilityHidden(true)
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
            AvatarView(account: account, title: chat.title, photo: chat.avatar, size: compact ? 38 : 54)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(verbatim: chat.title.isEmpty ? "Чат" : chat.title).font(.body.weight(.semibold)).lineLimit(1)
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
                    if searching, let handle = account.username(of: chat) {
                        Text("@\(handle)").lineLimit(1)
                    } else if account.preferences.previews {
                        if !draft.isEmpty { Text("Черновик").fontWeight(.medium) }
                        Text(verbatim: draft.isEmpty ? chat.preview : draft).lineLimit(compact ? 1 : 2)
                    }
                    Spacer(minLength: 0)
                    if account.preferences.pins.contains(chat.id) {
                        Image(systemName: "pin.fill").font(.caption2).rotationEffect(.degrees(30))
                            .accessibilityLabel("Закреплено")
                    }
                    if showUnread && chat.hasUnread {
                        Text(chat.unread > 0 ? chat.unread.formatted() : "•")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(chat.isMuted ? Color.secondary : Color(uiColor: .systemBackground))
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Color.primary.opacity(chat.isMuted ? 0.08 : 0.9), in: Capsule())
                            .accessibilityLabel(chat.unread > 0 ? "Непрочитанных \(chat.unread)" : "Чат отмечен непрочитанным")
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, compact ? 1 : 7)
        .contentShape(Rectangle())
    }
}

struct ChatScreen: View {
    @Environment(AccountHub.self) private var hub
    let account: TelegramAccount
    let initialChat: ChatSummary
    var linkedMessageID: Int64? = nil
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
    @State private var topID: Int64?
    @State private var nearBottom = true
    @State private var media: MediaSource?
    @State private var reactionTarget: ChatMessage?
    @State private var originalText: String?

    private var chat: ChatSummary { account.chats[initialChat.id] ?? initialChat }
    private var draft: String { account.drafts.text(for: chat.id) }

    var body: some View {
        timeline
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !selected.isEmpty { selectionBar }
            else if !chat.isChannel { composer }
        }
        .modifier(RemovalPrompt(account: account, flow: removal, done: { target in
            selected = []
            switch target {
            case .messages(let ids):
                if let replyTo, ids.contains(replyTo.messageID) { self.replyTo = nil }
            case .chat, .leave: dismiss()
            case .clear: replyTo = nil
            }
        }))
        .sheet(item: $editing) { EditMessageScreen(account: account, message: $0) }
        .navigationTitle(chat.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.hidden, for: .tabBar)
        .toolbar {
            if chat.peerID > 0 {
                ToolbarItem(placement: .principal) {
                    Button { profile = ProfileTarget(id: chat.peerID) } label: {
                        HStack(spacing: 8) {
                            AvatarView(account: account, title: chat.title, photo: chat.avatar, size: 32)
                            VStack(spacing: 2) {
                                Text(chat.title).font(.headline).lineLimit(1)
                                if let mutuality = account.people[chat.peerID]?.mutuality {
                                    Text(mutuality).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Открывает профиль собеседника")
                }
            } else {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) {
                        AvatarView(account: account, title: chat.title, photo: chat.avatar, size: 32)
                        Text(chat.title).font(.headline).lineLimit(1)
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Поиск по сообщениям", systemImage: "magnifyingglass") { searching = true }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Действия с чатом", systemImage: "ellipsis.circle") {
                    chatActions
                }
            }
        }
        .task(id: chat.id) {
            loading = true
            defer { loading = false }
            await run { try await account.enterChat(chat, owner: chatOwner, at: linkedMessageID) }
        }
        .task(id: suggestCommands) {
            guard suggestCommands, commands.isEmpty else { return }
            let result = try? await account.botCommands(in: chat)
            if !Task.isCancelled { commands = result ?? [] }
        }
        .onDisappear { account.leaveChat(chat.id, owner: chatOwner) }
        .sheet(item: $stories) { StoryViewer(account: account, source: $0) }
        .sheet(isPresented: $history) { HistoryScreen(account: account, chatID: chat.id) }
        .sheet(isPresented: $searching) {
            LocalChatSearchScreen(account: account, chat: chat) { id in
                searchJump = id
                searching = false
            }
        }
        .sheet(item: $botPanel) { panel in
            BotPanelScreen(account: account, chat: chat, panel: panel) { text in
                botPanel = nil
                switch panel {
                case .commands:
                    account.drafts.set(text, for: chat.id)
                    composing = true
                case .keyboard:
                    Task { await run { try await account.sendText(text, to: chat.id) } }
                }
            }
        }
        .sheet(item: $copy) { CopyScreen(account: account, message: $0) }
        .alert("Ответ бота", isPresented: isPresent($botResponse)) {
            Button("ОК", role: .cancel) {}
        } message: { Text(verbatim: botResponse ?? "") }
        .sheet(item: $profile) { target in
            InterlocutorProfileScreen(account: account, userID: target.id) { channel in
                profile = nil
                profileChannel = channel
            }
        }
        .navigationDestination(item: $profileChannel) { ChatScreen(account: account, initialChat: $0) }
        .telegramNavigation(account: account) {
            profile = nil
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
        if chat.peerID != 0 {
            Button("Профиль собеседника") { profile = ProfileTarget(id: chat.peerID) }
            Button("ID собеседника \(chat.peerID)") { UIPasteboard.general.setItems(
                [["public.utf8-plain-text": String(chat.peerID)]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)]
            ) }
        }
        Button("ID чата \(chat.id)") { UIPasteboard.general.setItems(
            [["public.utf8-plain-text": String(chat.id)]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)]
        ) }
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
        .padding(.horizontal, 18).frame(height: 52).background(.bar)
    }

    private func toggleSelection(_ message: ChatMessage) {
        guard message.id > 0, !message.pending else { return }
        composing = false
        if selected.contains(message.id) { selected.remove(message.id) }
        else if selected.count < 100 { selected.insert(message.id) }
        else { error = "За один раз можно выбрать до 100 сообщений." }
    }

    private var timeline: some View {
        let messages = account.currentChatID == chat.id ? account.messages : []
        let visibleHistory = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
        let dateHeaders = ChatDates.headers(messages)
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if !loading && account.hasOlder && !messages.isEmpty {
                        Button(loadingOlder ? "Загрузка…" : "Сообщения раньше") { loadingOlder = true }
                            .font(.footnote).disabled(loadingOlder).frame(maxWidth: .infinity, minHeight: 32)
                    }
                    if loading && messages.isEmpty { ProgressView().frame(maxWidth: .infinity) }
                    ForEach(messages) { message in
                        let original = message.reply?.sameChatMessageID.flatMap { visibleHistory[$0] }
                        if let day = dateHeaders[message.id] {
                            Text(day, format: .dateTime.day().month(.wide).year())
                                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                .padding(.horizontal, 12).padding(.vertical, 5)
                                .background(.thinMaterial, in: Capsule())
                                .frame(maxWidth: .infinity).padding(.vertical, 5)
                        }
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
                        .id(message.id)
                    }
                    Color.clear.frame(height: 1).id("tail")
                }
                .scrollTargetLayout()
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .alignment)
            .scrollPosition(id: $topID, anchor: .top)
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self) { g in
                g.visibleRect.maxY >= g.contentSize.height - 70
            } action: { _, close in nearBottom = close }
            .onScrollGeometryChange(for: Bool.self) { g in
                g.visibleRect.minY < 320 && g.contentSize.height > g.containerSize.height + 320
            } action: { _, close in
                if close && !loading && !loadingOlder && account.hasOlder { loadingOlder = true }
            }
            .task(id: loadingOlder) {
                guard loadingOlder else { return }
                defer { loadingOlder = false }
                guard let first = messages.first, account.hasOlder else { return }
                await run { try await account.loadHistory(chat, before: first.id) }
            }
            .onChange(of: messages.count) { _, _ in
                if !selected.isEmpty { selected.formIntersection(visibleHistory.keys) }
            }
            .onChange(of: loading) { _, busy in
                guard !busy else { return }
                if let linkedMessageID {
                    reader.scrollTo(linkedMessageID, anchor: .center)
                } else if nearBottom { reader.scrollTo("tail", anchor: .bottom) }
            }
            .onChange(of: messages.last?.id) { previous, last in
                guard !loadingOlder, !account.awayFromLatest, let last else { return }
                if previous == nil || loading || (nearBottom && last > (previous ?? 0)) ||
                    (messages.last?.outgoing == true && messages.last?.pending == true) {
                    reader.scrollTo("tail", anchor: .bottom)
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
                            if account.awayFromLatest { await run { try await account.loadHistory(chat, before: 0) } }
                            reader.scrollTo("tail", anchor: .bottom)
                        }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle)
                    .padding(12).disabled(loadingOlder)
                }
            }
        }
        .sheet(item: $media) { MediaViewer(account: account, source: $0) }
        .sheet(item: $reactionTarget) { target in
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
                if !message.outgoing, let name = account.people[message.senderID]?.name, chat.peerID == 0 {
                    Button(name) { profile = ProfileTarget(id: message.senderID) }
                        .font(.caption.weight(.semibold))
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
                Button { reactionTarget = message } label: {
                    HStack(spacing: 5) {
                        if message.edit > 0 { Text("Изменено") }
                        Text(message.date, style: .time)
                        if message.pending { Image(systemName: "clock").accessibilityLabel("Отправляется") }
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
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(message.outgoing ? Color.primary.opacity(0.115) : Color(uiColor: .secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contextMenu {
                if message.canReact {
                    Button("Реакции", systemImage: "face.smiling") { reactionTarget = message }
                }
                if let target {
                    Button("Ответить", systemImage: "arrowshape.turn.up.left") { startReply(target) }
                }
                if message.senderID > 0, message.senderID != account.myUserID, chat.peerID == 0 {
                    Button("Профиль отправителя", systemImage: "person.crop.circle") { profile = ProfileTarget(id: message.senderID) }
                }
                if message.canOfferEdit {
                    Button("Изменить", systemImage: "pencil") { editing = message }
                }
                if !message.ephemeral && !message.text.isEmpty && !chat.protectedContent {
                    Button("Скопировать", systemImage: "doc.on.doc") {
                        UIPasteboard.general.setItems([["public.utf8-plain-text": message.displayText]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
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
            if !message.outgoing { Spacer(minLength: 32) }
        }
        .modifier(SwipeToReply(enabled: target != nil) {
            if let target { startReply(target) }
        })
    }

    private var suggestCommands: Bool {
        guard !chat.isChannel, !chat.isSecret else { return false }
        let bot = account.people[chat.peerID]?.isBot == true
        return (bot && draft.isEmpty) || ((bot || chat.isGroup) && draft.hasPrefix("/") && !draft.contains(" "))
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if hub.accounts.count > 1 { composerIdentity }
            if account.drafts.hasStorageError {
                Label("Не удалось сохранить черновик на iPhone.", systemImage: "exclamationmark.circle")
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
                    account.drafts.set(value + " ", for: chat.id)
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
                    account.drafts.set(cleaned, for: chat.id)
                }), axis: .vertical)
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
                            try await account.sendText(text, to: chat.id, replyTo: target)
                            if draft == text {
                                account.drafts.set("", for: chat.id)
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
                .frame(width: 36, height: 40)
                .disabled(sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.bar)
    }

    private var composerIdentity: some View {
        let label = hub.accounts.firstIndex(where: { $0.id == account.id }).map { "Аккаунт \($0 + 1)" } ?? "Текущий аккаунт"
        let name = account.displayName.isEmpty ? label : account.displayName
        let subtitle = account.me?.username.map { "@\($0)" } ?? (name == label ? nil : label)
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
                        .textInputAutocapitalization(.never)
                } footer: {
                    Text("Поиск на iPhone по сообщениям, загруженным в открытом чате.")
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
            .navigationTitle("Поиск в чате")
            .navigationBarTitleDisplayMode(.inline)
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

private struct SwipeToReply: ViewModifier {
    let enabled: Bool
    let reply: () -> Void
    @GestureState private var offset: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .overlay(alignment: .trailing) {
                if offset < -28 {
                    Image(systemName: "arrowshape.turn.up.left")
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 9)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 15, coordinateSpace: .global)
                    .updating($offset) { value, offset, _ in
                        if isLeftSwipe(value.translation) { offset = max(-58, value.translation.width) }
                    }
                    .onEnded { value in
                        if isLeftSwipe(value.translation), value.translation.width <= -50 { reply() }
                    },
                isEnabled: enabled
            )
    }

    private func isLeftSwipe(_ translation: CGSize) -> Bool {
        -translation.width > abs(translation.height) * 1.5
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
