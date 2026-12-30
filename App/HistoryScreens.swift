import SwiftUI

/// Only decode the next batch during scrolling. A local change invalidates SQL offsets.
struct HistoryWindow {
    private static let size = 50
    private(set) var records: [HistoryRecord] = []
    private(set) var hasMore = false
    private var revision: UInt64?

    @MainActor mutating func reload(_ history: LocalHistory, chatID: Int64?, changesOnly: Bool) {
        let limit = max(Self.size, records.count)
        let rows = history.items(in: chatID, changesOnly: changesOnly, limit: limit + 1)
        records = Array(rows.prefix(limit))
        hasMore = rows.count > limit
        revision = history.revision
    }

    @MainActor mutating func append(_ history: LocalHistory, chatID: Int64?, changesOnly: Bool) {
        if revision != history.revision { reload(history, chatID: chatID, changesOnly: changesOnly) }
        guard hasMore else { return }
        let rows = history.items(in: chatID, changesOnly: changesOnly, limit: Self.size + 1, offset: records.count)
        records.append(contentsOf: rows.prefix(Self.size))
        hasMore = rows.count > Self.size
    }
}

struct HistoryScreen: View {
    @Environment(\.dismiss) private var dismiss
    let account: TelegramAccount
    var chatID: Int64?
    @State private var window = HistoryWindow()
    @State private var changesOnly: Bool
    init(account: TelegramAccount, chatID: Int64? = nil, changesOnly: Bool = false) {
        self.account = account
        self.chatID = chatID
        _changesOnly = State(initialValue: changesOnly)
    }
    @State private var confirmClear = false
    @State private var error: String?

    var body: some View {
        let records = window.records
        NavigationStack {
            List {
                if let chatID, let chat = account.chats[chatID], chat.autoDelete > 0 {
                    Label("В этом чате включено автоудаление. Новые копии не сохраняются.", systemImage: "timer")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Toggle("Только удаления и правки", isOn: $changesOnly)
                    .onChange(of: changesOnly) { _, _ in
                        window = HistoryWindow()
                        window.reload(account.history, chatID: chatID, changesOnly: changesOnly)
                    }
                ForEach(records, id: \.message) { record in
                    NavigationLink {
                        HistoryRecordScreen(account: account, record: record)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            if chatID == nil { Text(record.chatTitle).font(.caption.weight(.medium)).foregroundStyle(.secondary) }
                            Text(record.message.preview).lineLimit(2)
                            HStack {
                                Text(record.message.date, format: .dateTime.day().month().hour().minute())
                                if record.removed { Text("Удалено").foregroundStyle(.secondary) }
                                if !record.versions.isEmpty { Text("Правки \(record.versions.count)") }
                                else if record.message.edit > 0 { Text("Изменено") }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if window.hasMore {
                    PageBoundary(cursor: records.count) {
                        window.append(account.history, chatID: chatID, changesOnly: changesOnly)
                    }
                }
                if records.isEmpty {
                    Text("Подходящих записей пока нет.")
                        .foregroundStyle(.secondary)
                }
                if !records.isEmpty || !account.history.items(in: chatID, limit: 1).isEmpty {
                    Button("Очистить локальную историю", role: .destructive) { confirmClear = true }
                }
                if account.history.hasStorageError {
                    Text("Не удалось обновить локальный архив.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .screenBackground()
            .navigationTitle("Локальная история")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
            .task { account.history.flushPending(); account.history.pruneExpired() }
            .onChange(of: account.history.revision, initial: true) { _, _ in
                window.reload(account.history, chatID: chatID, changesOnly: changesOnly)
            }
            .confirmationDialog("Удалить сохранённые копии?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Удалить копии", role: .destructive) { perform { try account.history.clear(chat: chatID) } }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text(chatID == nil ? "Очистится локальный архив этого аккаунта на \(ClientPlatform.device)." : "Очистится локальный архив этого чата на \(ClientPlatform.device).")
            }
            .alert("Локальная история", isPresented: isPresent($error)) {
                Button("ОК", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() }
        catch { self.error = error.localizedDescription }
    }
}

struct HistoryRecordScreen: View {
    let account: TelegramAccount
    let record: HistoryRecord
    @State private var copy = false
    @State private var showMedia = false

    var body: some View {
        List {
            Section(record.removed ? "Удалённое сообщение" : "Последняя версия") {
                TelegramLinkText(record.message.preview).textSelection(.enabled)
                if record.media != nil, ["messagePhoto", "messageVideo"].contains(record.message.contentType) {
                    Button("Открыть сохранённую копию", systemImage: "internaldrive") { showMedia = true }
                }
                if !account.sessionEnded && record.message.canArchive {
                    Button("Отправить копию текста", systemImage: "arrowshape.turn.up.right") { copy = true }
                }
            }
            if !record.versions.isEmpty {
                Section("Ранее") {
                    ForEach(Array(record.versions.reversed().enumerated()), id: \.offset) { _, version in
                        TelegramLinkText(TextSafety.clean(version).isEmpty ? "Без текста" : TextSafety.clean(version)).textSelection(.enabled)
                    }
                }
            }
        }
        .screenBackground()
        .navigationTitle(record.chatTitle)
        .inlineTitle()
        .clientSheet(isPresented: $showMedia) { MediaViewer(account: account, source: .stored(record)) }
        .clientSheet(isPresented: $copy) { CopyScreen(account: account, message: record.message) }
    }
}

struct CopyScreen: View {
    @Environment(\.dismiss) private var dismiss
    let account: TelegramAccount
    let message: ChatMessage
    @State private var search = ""
    @State private var destination: ChatSummary?
    @State private var confirmDestination = false
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        let chats = account.chats.values.filter {
            !$0.isSecret && !$0.isChannel && ($0.order != 0 || $0.archivedOrder != 0) &&
            (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search))
        }.sorted { max($0.order, $0.archivedOrder) > max($1.order, $1.archivedOrder) }

        NavigationStack {
            List {
                ForEach(chats) { chat in
                    Button { destination = chat; confirmDestination = true } label: { ChatListRow(account: account, chat: chat, showUnread: false) }
                }
                if chats.isEmpty { Text("Подходящих чатов нет").foregroundStyle(.secondary) }
            }
            .screenBackground()
            .searchable(text: $search, prompt: "Чат получателя")
            .disabled(sending)
            .navigationTitle("Отправить копию")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() }.disabled(sending) } }
            .confirmationDialog("Отправить копию в «\(destination?.title ?? "")»?", isPresented: $confirmDestination, titleVisibility: .visible) {
                Button("Отправить") {
                    guard let chat = destination else { return }
                    destination = nil
                    sending = true
                    Task {
                        defer { sending = false }
                        do { try await account.copy(message, to: chat.id); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }
                Button("Отмена", role: .cancel) { destination = nil }
            }
            .alert("Отправка копии", isPresented: isPresent($error)) { Button("ОК", role: .cancel) {} } message: { Text(error ?? "") }
        }
    }
}

struct StoredBubble: View {
    let account: TelegramAccount
    let record: HistoryRecord
    let open: () -> Void

    var body: some View {
        let message = record.message
        HStack {
            if message.outgoing { Spacer(minLength: 32) }
            Button(action: open) {
                VStack(alignment: .leading, spacing: 5) {
                    if !message.outgoing, let name = account.people[message.senderID]?.name {
                        Text(verbatim: name).font(.caption.weight(.semibold)).foregroundStyle(Color.arivelnaBlue)
                    }
                    Text(verbatim: message.preview).font(account.preferences.size.font).multilineTextAlignment(.leading)
                    HStack(spacing: 5) {
                        if record.removed { Label("Удалено", systemImage: "trash").foregroundStyle(.red) }
                        if !record.versions.isEmpty || message.edit > 0 { Text("Изменено") }
                        Text(message.date, format: .dateTime.day().month().hour().minute())
                        Image(systemName: "chevron.right")
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(MessageBubble(outgoing: message.outgoing))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Посмотреть локальную историю сообщения")
            if !message.outgoing { Spacer(minLength: 32) }
        }
    }
}

struct SavedConversation: View {
    let account: TelegramAccount
    let chat: ChatSummary
    @State private var window = HistoryWindow()
    @State private var detail: HistoryRecord?
    @State private var archive = false
    @State private var profile = false
    @State private var channel: ChatSummary?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                if window.hasMore {
                    PageBoundary(cursor: window.records.count) {
                        window.append(account.history, chatID: chat.id, changesOnly: false)
                    }
                }
                ForEach(window.records.reversed()) { record in
                    StoredBubble(account: account, record: record) { detail = record }
                }
            }
            .padding(12)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .alignment)
        .background(ConversationBackdrop())
        .safeAreaInset(edge: .bottom) {
            Label("Локальная копия · Только чтение", systemImage: "internaldrive")
                .font(.callout).frame(maxWidth: .infinity).padding().background { ChatBarBackground() }
        }
        .navigationTitle(chat.title)
        .inlineTitle()
        .toolbar {
            if chat.peerID > 0 && !chat.isSaved(by: account.myUserID) {
                ToolbarItem(placement: .principal) {
                    Button { profile = true } label: {
                        HStack(spacing: 8) {
                            AvatarView(account: account, title: chat.title, photo: account.people[chat.peerID]?.avatar, size: 32)
                            Text(verbatim: account.people[chat.peerID]?.name ?? chat.title).font(.headline).lineLimit(1)
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Открывает профиль собеседника")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Локальная история", systemImage: "clock.arrow.circlepath") { archive = true }
            }
        }
        .clientSheet(isPresented: $profile) {
            InterlocutorProfileScreen(account: account, userID: chat.peerID, fallbackName: chat.title) { target in
                profile = false
                channel = target
            }
        }
        .navigationDestination(item: $channel) { ChatScreen(account: account, initialChat: $0) }
        .telegramNavigation(account: account) { profile = false; archive = false; detail = nil }
        .onChange(of: account.history.revision, initial: true) { _, _ in
            window.reload(account.history, chatID: chat.id, changesOnly: false)
        }
        .clientSheet(item: $detail) { StoredDetail(account: account, record: $0) }
        .clientSheet(isPresented: $archive) { HistoryScreen(account: account, chatID: chat.id) }
    }
}

struct StoredDetail: View {
    @Environment(\.dismiss) private var dismiss
    let account: TelegramAccount
    let record: HistoryRecord
    var body: some View {
        NavigationStack {
            HistoryRecordScreen(account: account, record: record)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
    }
}
