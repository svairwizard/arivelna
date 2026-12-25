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
    @State private var changesOnly = false
    @State private var confirmClear = false
    @State private var error: String?

    var body: some View {
        let records = window.records
        let chat = chatID.flatMap { account.chats[$0] }
        NavigationStack {
            List {
                if let chat, !chat.isSecret, chat.autoDelete == 0 {
                    Section {
                        Toggle("Сохранять этот чат", isOn: Binding(get: { account.archives(chat) }, set: { enable in
                            var archive = account.archiveSettings
                            if enable {
                                if archive.scope == .off { archive.selectedChats = [] }
                                archive.scope = .selected
                                archive.selectedChats.insert(chat.id)
                            } else {
                                archive.selectedChats.remove(chat.id)
                            }
                            perform { try account.changeArchive(archive) }
                        }))
                        .disabled(account.archiveSettings.scope == .all)
                    } footer: {
                        if account.archiveSettings.scope == .all {
                            Text("Сохранение включено для всех чатов. Режим можно изменить в настройках.")
                        } else {
                            Text("Сохраняются уже полученные сообщения и их правки. Срок хранения задаётся в настройках.")
                        }
                    }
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

private struct HistoryRecordScreen: View {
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
                if record.message.canArchive {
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
