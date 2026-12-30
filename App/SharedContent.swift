import Foundation

struct GroupDetails {
    let about: String
    let members: Int
    init(_ raw: TDObject) {
        about = TextSafety.clean(raw.string("description"))
        members = raw.type == "basicGroupFullInfo" ? raw.objects("members").count : Int(raw.int("member_count"))
    }
}

enum SharedSection: String, CaseIterable, Identifiable {
    case media = "Медиа"
    case saved = "В избранном"
    case files = "Файлы"
    case links = "Ссылки"
    case audio = "Музыка"
    case voice = "Голосовые"
    case animations = "GIF"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .media: "photo.on.rectangle"
        case .files: "doc.fill"
        case .links: "link"
        case .audio: "music.note"
        case .voice: "waveform"
        case .animations: "play.rectangle"
        case .saved: "bookmark.fill"
        }
    }

    private var filter: String {
        switch self {
        case .media: "PhotoAndVideo"
        case .files: "Document"
        case .links: "Url"
        case .audio: "Audio"
        case .voice: "VoiceAndVideoNote"
        case .animations: "Animation"
        case .saved: "Empty"
        }
    }

    func request(chat: Int64, cursor: Int64) -> TDObject {
        td("searchChatMessages", ["chat_id": chat, "query": "", "from_message_id": cursor,
            "offset": 0, "limit": 48, "filter": td("searchMessagesFilter" + filter)])
    }
}

struct SavedTopicIndex {
    private(set) var topics = [Int64: Int64]()
    var exhausted = false

    mutating func update(_ topic: TDObject) {
        let type = topic.object("type")
        let group = type.int("chat_id")
        let id = topic.int("id")
        guard type.type == "savedMessagesTopicTypeSavedFromChat", group != 0, id != 0 else { return }
        if topic.int("order") != 0 { topics[group] = id }
        else if topics[group] == id { topics[group] = nil }
    }
}

struct SharedLink: Hashable {
    let value: String
    let hidden: Bool

    static func caption(_ text: String, excluding links: [Self]) -> String {
        guard !links.isEmpty else { return text }
        let addresses = Set(links.filter { !$0.hidden }.map(\.value))
        return text.components(separatedBy: .newlines)
            .filter { !addresses.contains($0.trimmingCharacters(in: .whitespaces)) }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func extract(_ formatted: TDObject) -> [Self] {
        let text = formatted.string("text")
        var seen = Set<String>()
        return formatted.objects("entities").compactMap { entity in
            let type = entity.object("type")
            let hidden = type.type == "textEntityTypeTextUrl"
            guard hidden || type.type == "textEntityTypeUrl" else { return nil }
            let start = Int(entity.int("offset")), count = Int(entity.int("length"))
            guard start >= 0, count > 0, start <= text.utf16.count, count <= text.utf16.count - start,
                  let range = Range(NSRange(location: start, length: count), in: text) else { return nil }
            let value = hidden ? type.string("url") : String(text[range])
            guard !value.isEmpty, value.utf8.count <= 4096, TextSafety.clean(value) == value,
                  !value.contains(where: \.isWhitespace), seen.insert(value).inserted else { return nil }
            return Self(value: value, hidden: hidden)
        }
    }
}

struct SharedItem: Identifiable {
    let message: ChatMessage
    let title: String
    let caption: String
    let links: [SharedLink]
    let originalID: Int64?
    var id: Int64 { message.id }

    static func sourceID(_ raw: TDObject, group: Int64, owner: Int64) -> Int64? {
        guard owner > 0, raw.int("chat_id") == owner, group != 0 else { return nil }
        let info = raw.object("forward_info")
        let source = info.object("source")
        let original = source.int("chat_id") != 0 ? source : info.object("origin")
        guard original.type == "forwardSource" || original.type == "messageOriginChannel" else { return nil }
        guard original.int("chat_id") == group, original.int("message_id") > 0 else { return nil }
        return original.int("message_id")
    }

    init?(_ raw: TDObject, room: ChatSummary, group: Int64? = nil) {
        let message = ChatMessage(raw, chat: room)
        guard raw.type == "message", message.id > 0, message.chatID == room.id, !room.isSecret,
              !message.ephemeral, !message.pending, !message.failed else { return nil }
        self.message = message
        originalID = group.flatMap { Self.sourceID(raw, group: $0, owner: room.id) }
        let content = raw.object("content")
        let text = content.object(content.type == "messageText" ? "text" : "caption")
        links = content.bool("has_spoiler") ? [] : SharedLink.extract(text)
        let audio = content.object("audio")
        let name: String
        switch content.type {
        case "messageDocument": name = content.object("document").string("file_name")
        case "messageAudio": name = audio.string("title").isEmpty ? audio.string("file_name") : audio.string("title")
        case "messageVoiceNote": name = "Голосовое сообщение"
        case "messageVideoNote": name = "Видеосообщение"
        default: name = ""
        }
        let clean = TextSafety.clean(name)
        title = clean.isEmpty ? SharedLink.caption(message.preview, excluding: links) : clean
        caption = clean.isEmpty ? "" : SharedLink.caption(message.displayText, excluding: links)
    }
}

struct SharedPage {
    let items: [SharedItem]
    let next: Int64?

    init(_ raw: TDObject, room: ChatSummary, cursor: Int64, savedFrom group: Int64? = nil) throws {
        guard raw.type == (group == nil ? "foundChatMessages" : "messages") else { throw ClientError.invalidResponse }
        let rows = raw.objects("messages")
        var seen = Set<Int64>()
        items = rows.compactMap { row -> SharedItem? in
            guard let item = SharedItem(row, room: room, group: group),
                  group == nil || cursor == 0 || item.id < cursor,
                  seen.insert(item.id).inserted else { return nil }
            return item
        }
        let offset = group == nil ? raw.int("next_from_message_id") : (rows.last?.int("id") ?? 0)
        next = offset > 0 && (cursor == 0 || offset < cursor) ? offset : nil
    }
}
