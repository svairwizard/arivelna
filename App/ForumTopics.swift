import SwiftUI

struct ForumTopic: Identifiable, Hashable {
    let id: Int64
    let name: String
    let closed: Bool
    let unread: Int64
    let color: Int64
    let pinned: Bool
    let lastID: Int64
    let readInbox: Int64

    init?(_ raw: TDObject, chatID: Int64) {
        let info = raw.object("info")
        id = info.int("forum_topic_id")
        guard info.int("chat_id") == chatID, id > 0, !info.bool("is_hidden") else { return nil }
        let title = TextSafety.clean(info.string("name"))
        name = title.isEmpty ? (info.bool("is_general") ? "Общая" : "Тема \(id)") : title
        color = info.object("icon").int("color")
        unread = raw.int("unread_count")
        closed = info.bool("is_closed")
        pinned = raw.bool("is_pinned")
        lastID = raw.object("last_message").int("id")
        readInbox = raw.int("last_read_inbox_message_id")
    }

    var tint: Color {
        guard color > 0 else { return .accentColor }
        return Color(red: Double(color >> 16 & 255) / 255, green: Double(color >> 8 & 255) / 255,
                     blue: Double(color & 255) / 255)
    }

    static func history(chat: Int64, topic: Int64?, cursor: Int64, count: Int) -> TDObject {
        var fields: TDObject = ["chat_id": chat, "from_message_id": cursor, "offset": 0,
                                "limit": count + (cursor == 0 ? 0 : 1)]
        if let topic {
            fields["forum_topic_id"] = topic
            return td("getForumTopicHistory", fields)
        }
        fields["only_local"] = false
        return td("getChatHistory", fields)
    }

    static func newer(chat: Int64, topic: Int64?, after cursor: Int64, count: Int) -> TDObject {
        var request = history(chat: chat, topic: topic, cursor: cursor, count: count)
        request["offset"] = -count
        return request
    }

    static func destination(chat: Int64, topic: Int64?, reply: ReplyTarget?) throws -> TDObject {
        var fields = try reply?.fields(for: chat) ?? [:]
        if let topic {
            guard topic > 0 else { throw ClientError.invalidResponse }
            if let original = fields["topic_id"] as? TDObject,
               MessageTopicReference(original)?.forumID != topic { throw ClientError.replyUnavailable }
            fields["topic_id"] = td("messageTopicForum", ["forum_topic_id": topic])
        }
        return fields
    }
}

struct TopicCursor: Hashable {
    var date: Int64 = 0
    var message: Int64 = 0
    var topic: Int64 = 0

    func next(_ page: TDObject) -> Self? {
        let value = Self(date: page.int("next_offset_date"), message: page.int("next_offset_message_id"),
                         topic: page.int("next_offset_forum_topic_id"))
        return value != self && value != Self() && !page.objects("topics").isEmpty ? value : nil
    }

    func request(chat: Int64, query: String) -> TDObject {
        td("getForumTopics", ["chat_id": chat, "query": query, "offset_date": date,
                              "offset_message_id": message, "offset_forum_topic_id": topic,
                              "icon_custom_emoji_id": 0, "exclude_open": false, "exclude_closed": false, "limit": 50])
    }
}

struct TopicPicker: View {
    @Environment(\.dismiss) private var dismiss
    let account: TelegramAccount
    let chat: ChatSummary
    @Binding var selected: ForumTopic?
    @State private var query = ""
    @State private var topics = [ForumTopic]()
    @State private var cursor: TopicCursor?
    @State private var loading = false
    @State private var failure: String?
    @State private var generation = UUID()

    var body: some View {
        NavigationStack {
            List {
                Button { choose(nil) } label: {
                    HStack {
                        Label("Все сообщения", systemImage: "bubble.left.and.bubble.right")
                        Spacer()
                        if selected == nil { Image(systemName: "checkmark") }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                ForEach(topics) { topic in
                    Button { choose(topic) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: topic.closed ? "lock.fill" : "number").font(.headline)
                                .foregroundStyle(.white).frame(width: 32, height: 32)
                                .background(topic.tint, in: RoundedRectangle(cornerRadius: 11))
                            Text(topic.name).lineLimit(2)
                            if topic.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            let count = account.history.unread(chat, topic: topic)
                            if count > 0 { UnreadBadge(count: count, muted: false) }
                            if selected?.id == topic.id { Image(systemName: "checkmark").foregroundStyle(Color.arivelnaBlue) }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if let failure {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Повторить") { Task { await load(cursor ?? TopicCursor(), generation) } }
                } else if let cursor {
                    PageBoundary(cursor: cursor, loading: loading) { await load(cursor, generation) }
                } else if loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if topics.isEmpty {
                    Text("Темы не найдены").foregroundStyle(.secondary)
                }
            }
            .screenBackground()
            .navigationTitle("Темы")
            .inlineTitle()
            .searchable(text: $query, prompt: "Поиск по темам")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
            .task(id: query) {
                let key = UUID()
                generation = key
                topics = []
                cursor = nil
                failure = nil
                loading = true
                if !query.isEmpty { try? await Task.sleep(for: .milliseconds(260)) }
                guard !Task.isCancelled, generation == key else { return }
                await load(TopicCursor(), key)
            }
        }
    }

    private func choose(_ topic: ForumTopic?) { selected = topic; dismiss() }

    private func load(_ offset: TopicCursor, _ key: UUID) async {
        loading = true
        failure = nil
        defer { if generation == key { loading = false } }
        do {
            let page = try await account.forumTopics(chat.id, query: query, cursor: offset)
            guard generation == key else { return }
            var seen = Set(topics.map(\.id))
            topics += page.items.filter { seen.insert($0.id).inserted }
            cursor = page.next
        } catch {
            if generation == key { failure = error.localizedDescription }
        }
    }
}
