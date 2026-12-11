import Foundation

struct TelegramUser: Identifiable, Equatable {
    let id: Int64
    let name: String
    let usernames: [String]
    var username: String? { usernames.first }
    let phone: String?
    let isBot: Bool
    let isContact: Bool
    let isMutualContact: Bool
    let isPremium: Bool
    let verification: String?
    let status: String

    init(_ raw: TDObject) {
        id = raw.int("id")
        let names = [raw.string("first_name"), raw.string("last_name")].filter { !$0.isEmpty }
        let handles = (raw.object("usernames")["active_usernames"] as? [String] ?? []).map(TextSafety.clean)
        usernames = handles
        name = names.isEmpty ? handles.first.map { "@\($0)" } ?? "Пользователь" : TextSafety.clean(names.joined(separator: " "))
        let number = raw.string("phone_number")
        phone = number.isEmpty ? nil : (number.hasPrefix("+") ? number : "+\(number)")
        isBot = raw.object("type").type == "userTypeBot"
        isContact = raw.bool("is_contact")
        isMutualContact = isContact && raw.bool("is_mutual_contact")
        isPremium = raw.bool("is_premium")
        let flags = raw.object("verification_status")
        if flags.bool("is_scam") { verification = "Помечен Telegram как мошеннический" }
        else if flags.bool("is_fake") { verification = "Помечен Telegram как поддельный" }
        else if flags.bool("is_verified") { verification = "Подтверждён Telegram" }
        else { verification = nil }
        let online = raw.object("status")
        switch online.type {
        case "userStatusOnline": status = "В сети"
        case "userStatusRecently": status = "Был недавно"
        case "userStatusLastWeek": status = "Был в течение недели"
        case "userStatusLastMonth": status = "Был в течение месяца"
        case "userStatusOffline":
            let timestamp = online.int("was_online")
            status = timestamp > 0 ? Date(timeIntervalSince1970: TimeInterval(timestamp)).formatted(
                .dateTime.day().month().year().hour().minute()) : ""
        default: status = ""
        }
    }

    var mutuality: String? {
        guard isContact else { return nil }
        return isMutualContact ? "Взаимный контакт" : "Нет взаимности"
    }
}

struct ActiveSession {
    let address: String
    let location: String
    let application: String
    let model: String
    let platform: String
    let system: String
    let version: String

    init(_ raw: TDObject) {
        address = raw.string("ip_address")
        location = raw.string("location")
        application = raw.string("application_name")
        model = raw.string("device_model")
        platform = raw.string("platform")
        system = raw.string("system_version")
        version = raw.string("application_version")
    }
}

struct ChatSummary: Identifiable, Hashable, Codable {
    let id: Int64
    var title: String
    let type: String
    let peerID: Int64
    let isChannel: Bool
    var protectedContent: Bool
    var autoDelete: Int64
    var order: Int64 = 0
    var archivedOrder: Int64 = 0
    var listedInArchive: Bool?
    var unread: Int64 = 0
    var markedUnread = false
    var preview = ""
    var replyKeyboardMessageID: Int64?

    init(_ raw: TDObject) {
        id = raw.int("id")
        title = TextSafety.clean(raw.string("title"))
        let kind = raw.object("type")
        type = kind.type
        peerID = kind.int("user_id")
        isChannel = kind.bool("is_channel")
        protectedContent = raw.bool("has_protected_content")
        autoDelete = raw.int("message_auto_delete_time")
        for position in raw.objects("positions") { setPosition(position) }
        if raw.objects("chat_lists").contains(where: { $0.type == "chatListArchive" }) {
            listedInArchive = true
        }
        unread = raw.int("unread_count")
        markedUnread = raw.bool("is_marked_as_unread")
        let keyboardID = raw.int("reply_markup_message_id")
        replyKeyboardMessageID = keyboardID > 0 ? keyboardID : nil
        let message = raw.object("last_message")
        if !message.isEmpty { preview = ChatMessage(message, chat: self).preview }
    }

    var isSecret: Bool { type == "chatTypeSecret" }
    var inArchive: Bool { listedInArchive ?? (archivedOrder != 0) }
    var hasUnread: Bool { unread > 0 || markedUnread }

    mutating func setPosition(_ position: TDObject) {
        let order = position.object("source").type == "chatSourceMtprotoProxy" ? 0 : position.int("order")
        switch position.object("list").type {
        case "chatListMain": self.order = order
        case "chatListArchive": archivedOrder = order
        default: break
        }
    }
}

struct MessageTopicReference: Codable, Hashable {
    private let type: String
    private let field: String
    private let id: Int64

    init?(_ raw: TDObject) {
        type = raw.type
        switch type {
        case "messageTopicThread": field = "message_thread_id"
        case "messageTopicForum": field = "forum_topic_id"
        case "messageTopicDirectMessages": field = "direct_messages_chat_topic_id"
        case "messageTopicSavedMessages": field = "saved_messages_topic_id"
        default: return nil
        }
        id = raw.int(field)
        guard id != 0 else { return nil }
    }

    var request: TDObject { td(type, [field: id]) }
}

struct MessageReplyReference: Codable, Hashable {
    let sameChatMessageID: Int64?

    init?(_ raw: TDObject, chatID: Int64) {
        guard raw.type == "messageReplyToMessage" else { return nil }
        let id = raw.int("message_id")
        sameChatMessageID = raw.int("chat_id") == chatID && id > 0 ? id : nil
    }
}

struct ReplyTarget: Equatable {
    let chatID: Int64
    let messageID: Int64
    private let topic: MessageTopicReference?

    init?(_ message: ChatMessage) {
        guard message.id > 0, message.chatID != 0, !message.ephemeral, !message.pending, !message.failed else { return nil }
        chatID = message.chatID
        messageID = message.id
        topic = message.topic
    }

    func fields(for destination: Int64) throws -> TDObject {
        guard chatID == destination else { throw ClientError.replyUnavailable }
        var fields: TDObject = ["reply_to": td("inputMessageReplyToMessage", ["message_id": messageID])]
        if let topic { fields["topic_id"] = topic.request }
        return fields
    }
}

struct ChatMessage: Identifiable, Codable, Hashable {
    let id: Int64
    let chatID: Int64
    let senderID: Int64
    let outgoing: Bool
    let timestamp: Int64
    var edit: Int64
    var text = ""
    var botKeyboard: BotKeyboard? = nil
    var ephemeral: Bool
    var pending: Bool
    var failed: Bool
    var failureDescription: String?
    let topic: MessageTopicReference?
    let reply: MessageReplyReference?
    var contentType = ""
    var hasStoryPreview: Bool?

    private enum CodingKeys: String, CodingKey {
        case id, chatID, senderID, outgoing, timestamp, edit, text, ephemeral, pending, failed
        case failureDescription, topic, reply, contentType, hasStoryPreview
    }

    init(_ raw: TDObject, chat: ChatSummary?) {
        id = raw.int("id")
        chatID = raw.int("chat_id")
        senderID = raw.object("sender_id").int("user_id")
        outgoing = raw.bool("is_outgoing")
        timestamp = raw.int("date")
        edit = raw.int("edit_date")
        topic = MessageTopicReference(raw.object("topic_id"))
        reply = MessageReplyReference(raw.object("reply_to"), chatID: chatID)
        ephemeral = chat?.isSecret == true || (chat?.autoDelete ?? 0) > 0 ||
            !raw.object("self_destruct_type").isEmpty ||
            !raw.object("ephemeral_content").isEmpty || raw.int("ephemeral_message_id") != 0 ||
            ((raw["self_destruct_in"] as? NSNumber)?.doubleValue ?? 0) > 0 ||
            ((raw["auto_delete_in"] as? NSNumber)?.doubleValue ?? 0) > 0
        let state = raw.object("sending_state")
        pending = state.type == "messageSendingStatePending"
        failed = state.type == "messageSendingStateFailed"
        if failed {
            failureDescription = TelegramError(state.object("error")).errorDescription
        }
        apply(raw.object("content"))
        botKeyboard = BotKeyboard(raw.object("reply_markup"))
    }

    mutating func apply(_ content: TDObject) {
        let formatted = content.type == "messageText" ? content.object("text") : content.object("caption")
        switch content.type {
        case "messageAnimatedEmoji":
            let emoji = content.string("emoji")
            text = emoji.unicodeScalars.contains(where: { $0.properties.isEmoji }) ? TextSafety.clean(emoji) : ""
        default:
            text = content.bool("has_spoiler") ? "" : formatted.plainText
        }
        contentType = content.type
        let previewType = content.object("link_preview").object("type").type
        hasStoryPreview = previewType == "linkPreviewTypeStory" || previewType == "linkPreviewTypeStoryAlbum" ? true : nil
        ephemeral = ephemeral || content.bool("is_secret") || content.type == "messagePaidMedia"
    }

    var preview: String {
        if ephemeral { return "Самоуничтожающееся или защищённое по времени сообщение" }
        if !displayText.isEmpty { return displayText }
        switch contentType {
        case "messageAnimation": return "GIF"
        case "messageSticker": return "Стикер"
        case "messagePhoto": return "Фото"
        case "messageVideo", "messageVideoNote", "messageLivePhoto": return "Видео"
        case "messageAudio", "messageVoiceNote": return "Аудио"
        case "messageDocument": return "Файл"
        case "messageStory": return "История"
        default: return "Сообщение"
        }
    }

    var displayText: String { TextSafety.clean(text) }

    var canArchive: Bool {
        !ephemeral && !pending && !failed && id > 0 && !displayText.isEmpty
    }

    var canAnchorManualRead: Bool {
        id > 0 && !ephemeral && !pending && !failed && contentType != "messageStory" && hasStoryPreview != true
    }

    func matchesLocalSearch(_ query: String) -> Bool {
        !query.isEmpty && !ephemeral && displayText.localizedStandardContains(query)
    }

    var date: Date { Date(timeIntervalSince1970: TimeInterval(timestamp)) }
}

struct StoryKey: Identifiable, Hashable {
    let chatID: Int64
    let storyID: Int64
    var id: String { "\(chatID)/\(storyID)" }
}

struct ActiveStories: Identifiable {
    let id: Int64
    let order: Int64
    let stories: [StoryKey]

    init(id: Int64, order: Int64, stories: [StoryKey]) {
        self.id = id
        self.order = order
        self.stories = stories
    }

    init(_ raw: TDObject) {
        id = raw.int("chat_id")
        order = raw.int("order")
        let chatID = id
        stories = raw.objects("stories").compactMap {
            let storyID = $0.int("story_id")
            return storyID > 0 ? StoryKey(chatID: chatID, storyID: storyID) : nil
        }
    }
}

struct StoryMedia {
    enum Kind { case photo, video }

    let kind: Kind
    let fileID: Int64
    let byteLimit: Int64

    init?(_ content: TDObject) {
        let file: TDObject
        switch content.type {
        case "storyContentPhoto":
            kind = .photo
            byteLimit = 10 * 1_048_576
            let sizes = content.object("photo").objects("sizes").filter {
                let info = $0.object("photo")
                return info.int("id") > 0 && max(info.int("size"), info.int("expected_size")) <= 10 * 1_048_576
            }.sorted { max($0.int("width"), $0.int("height")) < max($1.int("width"), $1.int("height")) }
            guard let size = sizes.last(where: { max($0.int("width"), $0.int("height")) <= 1600 }) ?? sizes.first else {
                return nil
            }
            file = size.object("photo")
        case "storyContentVideo":
            kind = .video
            byteLimit = 30 * 1_048_576
            let files = ["alternative_video", "video"].map { content.object($0).object("video") }
            guard let video = files.first(where: { $0.int("id") > 0 && max($0.int("size"), $0.int("expected_size")) <= 30 * 1_048_576 }) else {
                return nil
            }
            file = video
        default:
            return nil
        }
        fileID = file.int("id")
    }

    func checkedFile(_ file: TDObject, database: URL, media: URL) throws -> URL {
        let local = file.object("local")
        let path = local.string("path")
        guard file.int("id") == fileID, !path.isEmpty else { throw ClientError.storyDownloadIncomplete }
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let directories = [database, media].map { $0.resolvingSymlinksInPath().appending(path: "stories").path }
        guard directories.contains(url.deletingLastPathComponent().path) else { throw ClientError.unsupportedMedia }
        let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        let bytes = Int64(attributes.fileSize ?? 0)
        guard max(bytes, file.int("size"), local.int("downloaded_size")) <= byteLimit else { throw ClientError.oversized }
        guard attributes.isRegularFile == true, bytes > 0, local.bool("is_downloading_completed") else {
            throw ClientError.storyDownloadIncomplete
        }
        return url
    }
}

struct StoryViewData {
    let caption: String
    let media: StoryMedia?

    init(_ raw: TDObject) {
        caption = raw.object("caption").plainText
        media = StoryMedia(raw.object("content"))
    }
}

extension TDObject {
    static func formattedText(_ text: String) -> TDObject {
        td("formattedText", ["text": text, "entities": []])
    }
}
