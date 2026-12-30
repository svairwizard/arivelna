import Foundation
import SwiftUI

struct BasicReaction: Hashable, Identifiable {
    static let palette = ["👍", "👎", "❤", "🔥", "🥰", "👏", "😁", "🤔", "🤯", "😢", "🎉", "🤩", "🙏", "👌", "🤣", "💯"]
    let id: String
    let count: Int64
    let selected: Bool

    static func emoji(_ raw: TDObject) -> String? {
        guard raw.type == "reactionTypeEmoji" else { return nil }
        let value = raw.string("emoji")
        let normalized = value == "❤️" ? "❤" : value
        return palette.contains(normalized) ? normalized : nil
    }

    static func counts(_ info: TDObject) -> [Self] {
        let data = info.object("reactions")
        guard !data.bool("are_tags") else { return [] }
        var seen = Set<String>()
        return data.objects("reactions").compactMap {
            guard let emoji = emoji($0.object("type")), seen.insert(emoji).inserted, $0.int("total_count") > 0 else { return nil }
            return Self(id: emoji, count: $0.int("total_count"), selected: $0.bool("is_chosen"))
        }
    }

    static func available(_ raw: TDObject) -> [String] {
        guard raw.type == "availableReactions", !raw.bool("are_tags"), raw.object("unavailability_reason").isEmpty else { return [] }
        let choices = ["top_reactions", "recent_reactions", "popular_reactions"].flatMap { raw.objects($0) }
        let free = Set(choices.filter { !$0.bool("needs_premium") }.compactMap { emoji($0.object("type")) })
        return palette.filter(free.contains)
    }

    static func request(for message: ChatMessage, emoji: String, remove: Bool) throws -> TDObject {
        guard palette.contains(emoji), message.canReact else { throw ClientError.reactionUnavailable }
        var fields: TDObject = ["chat_id": message.chatID, "message_id": message.id,
                                "reaction_type": td("reactionTypeEmoji", ["emoji": emoji])]
        if !remove {
            fields["is_big"] = false
            fields["update_recent_reactions"] = false
        }
        return td(remove ? "removeMessageReaction" : "addMessageReaction", fields)
    }
}

enum SafeFormatting {
    // Only presentation attributes are created. No URL, HTML, attachments or Markdown extensions.
    private static let delimiters = ["***", "**", "__", "~~", "```", "`", "*", "_"]
    private static let styles: [String: InlinePresentationIntent] = [
        "textEntityTypeBold": .stronglyEmphasized, "textEntityTypeItalic": .emphasized,
        "textEntityTypeStrikethrough": .strikethrough, "textEntityTypeCode": .code,
        "textEntityTypePre": .code, "textEntityTypePreCode": .code
    ]

    static func render(_ formatted: TDObject, text: String) -> AttributedString? {
        guard !text.isEmpty, text.utf8.count <= 16_384 else { return nil }
        let entities = formatted.objects("entities")
        guard !entities.isEmpty else { return markdown(text) }
        // TDLib offsets refer to original UTF-16. Never reuse them after filtering.
        guard formatted.string("text") == text, entities.count <= 128 else { return nil }
        var output = AttributedString(text)
        var styled = false
        let length = text.utf16.count
        for entity in entities {
            let type = entity.object("type").type
            guard let offset = Int(exactly: entity.int("offset")), let size = Int(exactly: entity.int("length")),
                  offset >= 0, size > 0, offset <= length, size <= length - offset,
                  let original = Range(NSRange(location: offset, length: size), in: text),
                  let range = Range(original, in: output) else { continue }
            if let intent = styles[type] {
                output[range].inlinePresentationIntent = (output[range].inlinePresentationIntent ?? []).union(intent)
                styled = true
            } else if type == "textEntityTypeUnderline" {
                output[range].underlineStyle = .single
                styled = true
            }
        }
        return styled ? output : markdown(text)
    }

    private static func markdown(_ text: String) -> AttributedString? {
        guard text.contains(where: { "*_~`".contains($0) }) else { return nil }
        var result = AttributedString()
        var cursor = text.startIndex
        var plain = cursor
        var count = 0
        while cursor < text.endIndex {
            guard let marker = delimiters.first(where: { text[cursor...].hasPrefix($0) }) else {
                cursor = text.index(after: cursor)
                continue
            }
            count += 1
            guard count <= 128 else { return nil }
            let start = text.index(cursor, offsetBy: marker.count)
            guard !(marker == "_" && cursor > text.startIndex && text[text.index(before: cursor)].isLetter),
                  let end = text[start...].range(of: marker), start < end.lowerBound else {
                cursor = start
                continue
            }
            result += AttributedString(text[plain..<cursor])
            var part = AttributedString(text[start..<end.lowerBound])
            switch marker {
            case "***": part.inlinePresentationIntent = [.stronglyEmphasized, .emphasized]
            case "**": part.inlinePresentationIntent = .stronglyEmphasized
            case "__", "_", "*": part.inlinePresentationIntent = .emphasized
            case "~~": part.inlinePresentationIntent = .strikethrough
            default: part.inlinePresentationIntent = .code
            }
            result += part
            cursor = end.upperBound
            plain = cursor
        }
        guard plain != text.startIndex else { return nil }
        result += AttributedString(text[plain...])
        return result
    }
}

enum HistoryPage {
    // Keep an ordered window. Incoming updates usually append just one item.
    static func merge(_ incoming: [ChatMessage], into messages: inout [ChatMessage], chatID: Int64, older: Bool) -> Bool {
        if let message = incoming.first, incoming.count == 1, message.chatID == chatID,
           message.id > (messages.last?.id ?? 0) {
            messages.append(message)
        } else {
            var byID = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
            for message in incoming where message.id > 0 && message.chatID == chatID {
                if let stored = byID[message.id], stored.edit > message.edit { continue }
                byID[message.id] = message
            }
            messages = byID.values.sorted { $0.id < $1.id }
        }
        let excess = messages.count - 400
        guard excess > 0 else { return false }
        if older { messages.removeLast(excess) }
        else { messages.removeFirst(excess) }
        return true
    }

    static func newer(_ raw: [TDObject], chat: ChatSummary, after cursor: Int64, count: Int) -> [ChatMessage] {
        let page = decode(raw, chat: chat, before: 0, count: raw.count)
        return Array(page.filter { $0.id > cursor }.sorted { $0.id < $1.id }.prefix(count))
    }

    static func decode(_ raw: [TDObject], chat: ChatSummary, before cursor: Int64, count: Int) -> [ChatMessage] {
        var seen = Set<Int64>()
        return raw.filter {
            let id = $0.int("id")
            return $0.int("chat_id") == chat.id && id > 0 && (cursor == 0 || id < cursor) && seen.insert(id).inserted
        }.prefix(count).map { ChatMessage($0, chat: chat) }
    }
}

struct RecentPages {
    private struct Entry {
        let messages: [ChatMessage]
        let created: ContinuousClock.Instant
    }
    private var entries = [Int64: Entry]()
    private var order = [Int64]()
    static let limit = 3

    mutating func insert(_ messages: [ChatMessage], for chat: ChatSummary, now: ContinuousClock.Instant = .now) {
        remove(chat.id)
        guard !chat.isSecret, !chat.protectedContent, chat.autoDelete == 0 else { return }
        let safe = messages.filter { $0.chatID == chat.id && !$0.temporary && !$0.pending && !$0.failed && $0.id > 0 }
        guard safe.count == messages.count, !safe.isEmpty else { return }
        if order.count >= Self.limit, let first = order.first { remove(first) }
        let page = safe.sorted { $0.id < $1.id }.suffix(40)
        entries[chat.id] = Entry(messages: Array(page), created: now)
        order.append(chat.id)
    }

    mutating func remove(_ id: Int64) {
        entries[id] = nil
        order.removeAll { $0 == id }
    }

    func get(_ id: Int64, now: ContinuousClock.Instant = .now) -> [ChatMessage]? {
        guard let entry = entries[id], entry.created.duration(to: now) < .seconds(45) else { return nil }
        return entry.messages
    }
}

struct ReactionPicker: View {
    @Environment(\.dismiss) private var dismiss
    let account: TelegramAccount
    let message: ChatMessage
    let select: (String, Bool) -> Void
    @State private var choices: [String] = []
    @State private var loading = true
    @State private var failure: String?

    private var selected: Set<String> { Set(message.reactions.filter(\.selected).map(\.id)) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Text("Реакцию увидят другие участники. Нажмите на свою реакцию, чтобы снять её.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if loading { ProgressView() }
                    let options = BasicReaction.palette.filter { choices.contains($0) || selected.contains($0) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 56))], spacing: 10) {
                        ForEach(options, id: \.self) { emoji in
                            Button { select(emoji, selected.contains(emoji)) } label: {
                                VStack(spacing: 4) {
                                    Text(emoji).font(.title2)
                                    if let item = message.reactions.first(where: { $0.id == emoji }) {
                                        Text(item.count.formatted()).font(.caption.monospacedDigit())
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 55)
                                .background(.primary.opacity(selected.contains(emoji) ? 0.16 : 0.05), in: RoundedRectangle(cornerRadius: 12))
                                .overlay(alignment: .topTrailing) {
                                    if selected.contains(emoji) { Image(systemName: "checkmark").font(.caption2).padding(5) }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if let failure { Text(failure).foregroundStyle(.secondary) }
                    else if !loading && options.isEmpty { Text("Для этого сообщения нет доступных базовых реакций.") }
                }
                .padding()
            }
            .navigationTitle("Реакции")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
            .task {
                defer { loading = false }
                do { choices = try await account.availableReactions(message) }
                catch is CancellationError {}
                catch { failure = error.localizedDescription }
            }
        }
    }
}
