import Foundation

struct ProfileDetails {
    let bio: String
    let birthday: DateComponents?
    let personalChatID: Int64
    let gifts: Int64
    let groupsInCommon: Int64
    let rating: Int64
    let photos: [ProfilePicture]
    let primaryAudio: ProfileAudio?
    let usesUnofficialApp: Bool
    let restrictsVoiceNotes: Bool

    init(_ raw: TDObject) {
        bio = raw.object("bio").plainText
        let date = raw.object("birthdate")
        let day = Int(date.int("day")), month = Int(date.int("month")), year = Int(date.int("year"))
        birthday = (1...31).contains(day) && (1...12).contains(month)
            ? DateComponents(year: year > 0 ? year : nil, month: month, day: day) : nil
        personalChatID = raw.int("personal_chat_id")
        gifts = raw.int("gift_count")
        groupsInCommon = raw.int("group_in_common_count")
        rating = raw.object("rating").int("level")
        photos = ["personal_photo", "photo", "public_photo"].compactMap { ProfilePicture(raw.object($0)) }
        primaryAudio = ProfileAudio(raw.object("first_profile_audio"))
        usesUnofficialApp = raw.bool("uses_unofficial_app")
        restrictsVoiceNotes = raw.bool("has_restricted_voice_and_video_note_messages")
    }

    var birthdayLabel: String? {
        guard let birthday, let day = birthday.day, let month = birthday.month else { return nil }
        let date = DateFormatter()
        date.locale = Locale(identifier: "ru_RU")
        return "\(day) \(date.monthSymbols[month - 1])" + (birthday.year.map { " \($0)" } ?? "")
    }
}

struct ProfileAudio: Hashable {
    let title: String
    let performer: String
    let seconds: Int64

    init?(_ raw: TDObject) {
        guard raw.type == "audio" else { return nil }
        title = TextSafety.clean(raw.string("title"))
        performer = TextSafety.clean(raw.string("performer"))
        seconds = raw.int("duration")
    }

    var duration: String { "\(seconds / 60):" + String(format: "%02lld", seconds % 60) }
}

struct ProfileGift: Identifiable {
    let id = UUID()
    let title: String
    let giftID: String
    let sender: String?
    let originalSender: String?
    let originalReceiver: String?
    let text: String
    let originalMessage: String
    let date: Date?
    let originalDate: Date?
    let edition: Int64
    let price: Int64
    let totalUpgraded: Int64
    let maximumUpgraded: Int64
    let model: String
    let symbol: String
    let backdrop: String
    let publishedBy: Int64
    let pinned: Bool
    let onChain: Bool

    init(_ raw: TDObject) {
        let wrapped = raw.object("gift")
        let gift = wrapped.object("gift")
        let original = gift.object("original_details")
        let name = TextSafety.clean(gift.string("title"))
        title = name.isEmpty ? "Подарок" : name
        giftID = gift.string("id").isEmpty ? String(gift.int("id")) : gift.string("id")
        sender = Self.senderLabel(raw.object("sender_id"))
        originalSender = Self.senderLabel(original.object("sender_id"))
        originalReceiver = Self.senderLabel(original.object("receiver_id"))
        text = raw.object("text").plainText
        originalMessage = original.object("text").plainText
        date = Self.date(raw.int("date"))
        originalDate = Self.date(original.int("date"))
        edition = max(raw.int("unique_gift_number"), gift.int("number"))
        price = gift.int("star_count")
        totalUpgraded = gift.int("total_upgraded_count")
        maximumUpgraded = gift.int("max_upgraded_count")
        model = TextSafety.clean(gift.object("model").string("name"))
        symbol = TextSafety.clean(gift.object("symbol").string("name"))
        backdrop = TextSafety.clean(gift.object("backdrop").string("name"))
        publishedBy = gift.int("publisher_chat_id")
        pinned = raw.bool("is_pinned")
        onChain = !gift.string("gift_address").isEmpty
    }

    private static func senderLabel(_ raw: TDObject) -> String? {
        if raw.type == "messageSenderUser", raw.int("user_id") > 0 {
            return "Пользователь \(raw.int("user_id"))"
        }
        if raw.type == "messageSenderChat", raw.int("chat_id") != 0 {
            return "Чат \(raw.int("chat_id"))"
        }
        return nil
    }

    private static func date(_ timestamp: Int64) -> Date? {
        timestamp > 0 ? Date(timeIntervalSince1970: TimeInterval(timestamp)) : nil
    }
}
