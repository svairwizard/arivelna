import Foundation

struct TelegramUser: Identifiable, Equatable {
    let id: Int64
    let name: String
    let firstName: String
    let lastName: String
    let editableUsername: String
    let avatar: AvatarPhoto?
    let portrait: ProfilePicture?
    let usernames: [String]
    var username: String? { usernames.first }
    let phone: String?
    let isBot: Bool
    let isContact: Bool
    let isMutualContact: Bool
    let isPremium: Bool
    let verification: String?
    private(set) var status = ""

    init(_ raw: TDObject) {
        id = raw.int("id")
        avatar = AvatarPhoto(raw.object("profile_photo"))
        portrait = ProfilePicture(current: raw.object("profile_photo"))
        firstName = TextSafety.clean(raw.string("first_name"))
        lastName = TextSafety.clean(raw.string("last_name"))
        editableUsername = TextSafety.clean(raw.object("usernames").string("editable_username"))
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
        updateStatus(raw.object("status"))
    }

    mutating func updateStatus(_ online: TDObject) {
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

struct SessionDiagnostics: Codable, Equatable {
    let unconfirmed: Bool?
    let platformMismatch: Bool?
    let elapsedSeconds: Int?
    var code: String?
    var disconnectedAt: Date?

    init(session: ActiveSession?, code: String?, now: Date = .now) {
        unconfirmed = session?.unconfirmed
        platformMismatch = session?.platformMismatch
        if let date = session?.loginDate, date <= now {
            elapsedSeconds = Int(now.timeIntervalSince(date))
        } else { elapsedSeconds = nil }
        self.code = Self.knownCode(code)
    }

    init(previous: SessionDiagnostics?, loginDate: Date?, code: String?, now: Date = .now) {
        unconfirmed = previous?.unconfirmed
        platformMismatch = previous?.platformMismatch
        if let date = loginDate, date <= now { elapsedSeconds = Int(now.timeIntervalSince(date)) }
        else { elapsedSeconds = nil }
        self.code = Self.knownCode(code)
    }

    static func knownCode(_ code: String?) -> String? {
        guard let code, ["SESSION_REVOKED", "SESSION_EXPIRED", "AUTH_KEY_UNREGISTERED",
                         "AUTH_KEY_DUPLICATED", "USER_DEACTIVATED", "USER_DEACTIVATED_BAN"].contains(code) else { return nil }
        return code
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
    let unconfirmed: Bool
    let loginDate: Date?
    var platformMismatch: Bool { platform.localizedCaseInsensitiveContains("android") }

    init(_ raw: TDObject) {
        unconfirmed = raw.bool("is_unconfirmed")
        let login = raw.int("log_in_date")
        loginDate = login > 0 ? Date(timeIntervalSince1970: TimeInterval(login)) : nil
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
    var avatar: AvatarPhoto?
    let basicGroupID: Int64?
    let supergroupID: Int64?
    let type: String
    let peerID: Int64
    let isChannel: Bool
    var protectedContent: Bool
    var viewAsTopics: Bool?
    var autoDelete: Int64
    var order: Int64 = 0
    var archivedOrder: Int64 = 0
    var listedInArchive: Bool?
    var unread: Int64 = 0
    var markedUnread = false
    var preview = ""
    var lastDate: Int64?
    var lastID: Int64?
    var lastReadInbox: Int64?
    var lastReadOutbox: Int64?
    var localOnly: Bool?
    var mutedUntil: Int64?
    var isMuted: Bool { (mutedUntil ?? 0) > Int64(Date.now.timeIntervalSince1970) }
    var isGroup: Bool { type == "chatTypeBasicGroup" || type == "chatTypeSupergroup" }
    var isListed: Bool { order != 0 || inArchive }

    mutating func updateMute(_ settings: TDObject) {
        let duration = settings.int("mute_for")
        mutedUntil = duration > 0 ? Int64(Date.now.timeIntervalSince1970) + min(duration, Int64(Int32.max)) : nil
    }

    var replyKeyboardMessageID: Int64?

    init(_ raw: TDObject) {
        id = raw.int("id")
        title = TextSafety.clean(raw.string("title"))
        let kind = raw.object("type")
        type = kind.type
        peerID = kind.int("user_id")
        avatar = AvatarPhoto(raw.object("photo"))
        basicGroupID = kind.type == "chatTypeBasicGroup" ? kind.int("basic_group_id") : nil
        supergroupID = kind.type == "chatTypeSupergroup" ? kind.int("supergroup_id") : nil
        isChannel = kind.bool("is_channel")
        protectedContent = raw.bool("has_protected_content")
        viewAsTopics = raw.bool("view_as_topics")
        autoDelete = raw.int("message_auto_delete_time")
        for position in raw.objects("positions") { setPosition(position) }
        if raw.objects("chat_lists").contains(where: { $0.type == "chatListArchive" }) {
            listedInArchive = true
        }
        unread = raw.int("unread_count")
        lastReadInbox = raw.int("last_read_inbox_message_id")
        lastReadOutbox = raw.int("last_read_outbox_message_id")
        markedUnread = raw.bool("is_marked_as_unread")
        let keyboardID = raw.int("reply_markup_message_id")
        replyKeyboardMessageID = keyboardID > 0 ? keyboardID : nil
        let message = raw.object("last_message")
        updateMute(raw.object("notification_settings"))
        if !message.isEmpty {
            lastID = message.int("id")
            preview = ChatMessage(message, chat: self).preview
            lastDate = message.int("date")
        }
    }

    func isSaved(by owner: Int64) -> Bool {
        owner > 0 && type == "chatTypePrivate" && (peerID == owner || id == owner)
    }

    func presented(for owner: Int64) -> Self {
        guard isSaved(by: owner) else { return self }
        var copy = self
        copy.title = "Избранное"
        copy.avatar = nil
        return copy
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

enum ChatSearch {
    static func term(_ text: String) -> String {
        let cleaned = TextSafety.clean(text).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.drop(while: { $0 == "@" })).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func merge(_ groups: [[ChatSummary]], term: String, username: (ChatSummary) -> String?) -> [ChatSummary] {
        var seen = Set<Int64>()
        var exact = [ChatSummary]()
        var rest = [ChatSummary]()
        for group in groups {
            for chat in group where chat.id != 0 && !chat.isSecret && seen.insert(chat.id).inserted {
                if username(chat)?.caseInsensitiveCompare(term) == .orderedSame { exact.append(chat) }
                else { rest.append(chat) }
            }
        }
        return exact + rest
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

    var forumID: Int64? { type == "messageTopicForum" ? id : nil }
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
    // A chat timer affects retention, not whether ordinary messages can be rendered.
    var autoDeleting = false
    var forwardedFrom: String?
    var forwardedUser: Int64?
    var forwardedChat: Int64?
    var temporary: Bool { ephemeral || autoDeleting }
    var pending: Bool
    var failed: Bool
    var failureDescription: String?
    let topic: MessageTopicReference?
    let reply: MessageReplyReference?
    var contentType = ""
    var reactions = [BasicReaction]()
    var formatted: AttributedString?
    var allowsLinks = false
    var hiddenCommand = false
    var thumbnail: MessageThumbnail?
    var attachment: DisplayMedia?
    var voice: VoiceNote?
    func profileID(in chat: ChatSummary) -> Int64? {
        chat.id == chatID && chat.isGroup && !chat.isChannel && senderID > 0 && !outgoing ? senderID : nil
    }

    var canReact: Bool { id > 0 && !ephemeral && !pending && !failed && chatID != 0 }

    private enum CodingKeys: String, CodingKey {
        case id, chatID, senderID, outgoing, timestamp, edit, text, ephemeral, pending, failed
        case failureDescription, topic, reply, contentType
    }

    init(_ raw: TDObject, chat: ChatSummary?) {
        id = raw.int("id")
        chatID = raw.int("chat_id")
        let sender = raw.object("sender_id")
        senderID = sender.type == "messageSenderChat" ? 0 : sender.int("user_id")
        outgoing = raw.bool("is_outgoing")
        timestamp = raw.int("date")
        edit = raw.int("edit_date")
        let origin = raw.object("forward_info").object("origin")
        switch origin.type {
        case "messageOriginUser": forwardedUser = origin.int("sender_user_id")
        case "messageOriginChat": forwardedChat = origin.int("sender_chat_id")
        case "messageOriginChannel": forwardedChat = origin.int("chat_id")
        case "messageOriginHiddenUser": forwardedFrom = TextSafety.clean(origin.string("sender_name"))
        default: break
        }
        topic = MessageTopicReference(raw.object("topic_id"))
        reply = MessageReplyReference(raw.object("reply_to"), chatID: chatID)
        ephemeral = chat?.isSecret == true ||
            !raw.object("self_destruct_type").isEmpty ||
            !raw.object("ephemeral_content").isEmpty || raw.int("ephemeral_message_id") != 0 ||
            ((raw["self_destruct_in"] as? NSNumber)?.doubleValue ?? 0) > 0
        autoDeleting = (chat?.autoDelete ?? 0) > 0 ||
            ((raw["auto_delete_in"] as? NSNumber)?.doubleValue ?? 0) > 0
        let state = raw.object("sending_state")
        pending = state.type == "messageSendingStatePending"
        failed = state.type == "messageSendingStateFailed"
        if failed {
            failureDescription = TelegramError(state.object("error")).errorDescription
        }
        reactions = BasicReaction.counts(raw.object("interaction_info"))
        apply(raw.object("content"))
        botKeyboard = temporary ? nil : BotKeyboard(raw.object("reply_markup"))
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
        attachment = nil
        thumbnail = nil
        contentType = content.type
        ephemeral = ephemeral || content.bool("is_secret") || content.type == "messagePaidMedia"
        voice = ephemeral ? nil : VoiceNote(content)
        self.formatted = ephemeral ? nil : SafeFormatting.render(formatted, text: text)
        hiddenCommand = !ephemeral && !content.bool("has_spoiler") && formatted.objects("entities").contains {
            let type = $0.object("type")
            return type.type == "textEntityTypeTextUrl" && TelegramLink(type.string("url"))?.needsWarning == true
        }
        allowsLinks = !temporary && formatted.string("text") == text && !text.isEmpty
        if !ephemeral, ["messagePhoto", "messageVideo"].contains(content.type) {
            attachment = DisplayMedia(content)
            if let attachment { thumbnail = MessageThumbnail(content, media: attachment) }
        }
    }

    mutating func discardPresentationData() {
        thumbnail = nil
        forwardedUser = nil
        forwardedChat = nil
        forwardedFrom = nil
        allowsLinks = false
        hiddenCommand = false
        botKeyboard = nil
        voice = nil
        reactions = []
        formatted = nil
        attachment = nil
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

    var storable: Bool {
        !temporary && !pending && !failed && id > 0 && !contentType.isEmpty
    }

    var canArchive: Bool {
        !temporary && !pending && !failed && id > 0 && !displayText.isEmpty
    }

    func matchesLocalSearch(_ query: String) -> Bool {
        !query.isEmpty && !temporary && displayText.localizedStandardContains(query)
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
    private(set) var stories: [StoryKey]
    private(set) var nextPostedID: Int64?
    private var postedCount = 0

    mutating func appendPosted(_ page: TDObject) throws {
        guard page.type == "stories" else { throw ClientError.invalidResponse }
        var seen = Set(stories)
        let items = page.objects("stories")
        for item in items {
            let key = StoryKey(chatID: id, storyID: item.int("id"))
            guard item.int("poster_chat_id") == id, key.storyID > 0 else { continue }
            if seen.insert(key).inserted { stories.append(key) }
        }
        postedCount += items.count
        let last = items.last?.int("id") ?? 0
        nextPostedID = last > 0 && last != nextPostedID && postedCount < page.int("total_count") ? last : nil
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

struct DisplayMedia: Hashable {
    enum Kind { case photo, video }

    let kind: Kind
    let fileID: Int64
    let byteLimit: Int64
    private let directory: MediaDirectory
    let spoiler: Bool
    let identity: String
    var isStory: Bool { directory == .stories }

    init?(_ content: TDObject) {
        guard !content.bool("is_secret") else { return nil }
        spoiler = content.bool("has_spoiler")
        let file: TDObject
        switch content.type {
        case "storyContentPhoto", "messagePhoto":
            directory = content.type == "storyContentPhoto" ? .stories : .photos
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
        case "storyContentVideo", "messageVideo":
            directory = content.type == "storyContentVideo" ? .stories : .videos
            kind = .video
            byteLimit = 30 * 1_048_576
            let storyVideo = content.type == "storyContentVideo"
            let fields = storyVideo ? ["video", "alternative_video"] : ["video"]
            let files = fields.compactMap { name -> TDObject? in
                let video = content.object(name)
                guard video.int("duration") <= (storyVideo ? 65 : 180),
                      video.int("width") <= 4096, video.int("height") <= 4096 else { return nil }
                return video.object("video")
            }
            guard let video = files.first(where: { $0.int("id") > 0 && max($0.int("size"), $0.int("expected_size")) <= 30 * 1_048_576 }) else {
                return nil
            }
            file = video
        default:
            return nil
        }
        identity = file.object("remote").string("unique_id")
        fileID = file.int("id")
        guard file.type == "file", fileID > 0, fileID <= Int32.max else { return nil }
    }

    func checkedFile(_ file: TDObject, database: URL, media: URL) throws -> URL {
        try directory.checkedFile(file, id: fileID, limit: byteLimit, database: database, media: media)
    }
}

struct MessageThumbnail: Hashable {
    static let limit: Int64 = 256 * 1024
    let fileID: Int64
    let aspect: Double
    let duration: Int64?
    let embedded: Data?
    private let directory: MediaDirectory

    init?(_ content: TDObject, media: DisplayMedia) {
        guard !media.spoiler, !media.isStory, !content.bool("is_secret") else { return nil }
        let video = media.kind == .video
        let object = content.object(video ? "video" : "photo")
        let small = object.object("minithumbnail")
        let base64 = small.string("data")
        let bytes = base64.utf8.count <= 16_384 ? Data(base64Encoded: base64) : nil
        embedded = bytes?.starts(with: [0xff, 0xd8]) == true ? bytes : nil
        directory = video ? .thumbnails : .photos
        duration = video ? max(0, object.int("duration")) : nil
        let sizes = video ? [object.object("thumbnail")] : object.objects("sizes")
        let field = video ? "file" : "photo"
        let best = sizes.filter { size in
            let file = size.object(field)
            let id = file.int("id")
            let length = max(file.int("size"), file.int("expected_size"))
            return (!video || size.object("format").type == "thumbnailFormatJpeg")
                && (1...640).contains(size.int("width")) && (1...640).contains(size.int("height"))
                && file.type == "file" && id > 0 && id <= Int32.max && id != media.fileID
                && length >= 0 && length <= Self.limit
        }.max { $0.int("width") < $1.int("width") }
        guard best != nil || embedded != nil else { return nil }
        fileID = best?.object(field).int("id") ?? 0
        let size = best ?? small
        aspect = min(1.9, max(0.78, Double(size.int("width")) / Double(max(1, size.int("height")))))
    }

    func checkedFile(_ file: TDObject, database: URL, media: URL) throws -> URL {
        try directory.checkedFile(file, id: fileID, limit: Self.limit, database: database, media: media)
    }
}

struct AvatarPhoto: Hashable, Codable {
    static let byteLimit: Int64 = 512 * 1024
    let fileID: Int64

    init?(_ photo: TDObject) {
        guard photo.type == "profilePhoto" || photo.type == "chatPhotoInfo" else { return nil }
        let small = photo.object("small")
        fileID = small.int("id")
        guard small.type == "file", fileID > 0, fileID <= Int32.max,
              max(small.int("size"), small.int("expected_size")) <= Self.byteLimit else { return nil }
    }

    func checkedFile(_ file: TDObject, database: URL, media: URL) throws -> URL {
        try MediaDirectory.avatars.checkedFile(file, id: fileID, limit: Self.byteLimit, database: database, media: media)
    }
}

enum MediaDirectory: String {
    case stories, photos, videos, thumbnails
    case avatars = "profile_photos"

    func checkedFile(_ file: TDObject, id fileID: Int64, limit byteLimit: Int64, database: URL, media: URL) throws -> URL {
        let local = file.object("local")
        let path = local.string("path")
        guard file.type == "file", file.int("id") == fileID, path.hasPrefix("/") else { throw ClientError.storyDownloadIncomplete }
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let directories = [database, media].map { $0.resolvingSymlinksInPath().appending(path: rawValue).path }
        guard directories.contains(url.deletingLastPathComponent().path), url.lastPathComponent == URL(fileURLWithPath: path).lastPathComponent else { throw ClientError.unsupportedMedia }
        let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        let bytes = Int64(attributes.fileSize ?? 0)
        guard max(bytes, file.int("size"), file.int("expected_size"), local.int("downloaded_size")) <= byteLimit else { throw ClientError.oversized }
        guard attributes.isRegularFile == true, bytes > 0, local.bool("is_downloading_completed") else {
            throw ClientError.storyDownloadIncomplete
        }
        return url
    }
}

struct StoryViewData {
    let caption: String
    let media: DisplayMedia?

    init(_ raw: TDObject) {
        caption = raw.object("caption").plainText
        media = DisplayMedia(raw.object("content"))
    }
}

extension TDObject {
    static func formattedText(_ text: String) -> TDObject {
        td("formattedText", ["text": text, "entities": []])
    }
}
