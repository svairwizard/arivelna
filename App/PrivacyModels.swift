import Foundation

enum TelegramPrivacySetting: String, CaseIterable, Identifiable {
    case showPhoneNumber = "ShowPhoneNumber"
    case findByPhone = "AllowFindingByPhoneNumber"
    case showStatus = "ShowStatus"
    case showProfilePhoto = "ShowProfilePhoto"
    case showBio = "ShowBio"
    case showBirthdate = "ShowBirthdate"
    case showProfileAudio = "ShowProfileAudio"
    case forwardedMessages = "ShowLinkInForwardedMessages"
    case allowChatInvites = "AllowChatInvites"
    case allowCalls = "AllowCalls"
    case peerToPeer = "AllowPeerToPeerCalls"
    case allowVoiceNotes = "AllowPrivateVoiceAndVideoNoteMessages"
    case autosaveGifts = "AutosaveGifts"
    case unpaidMessages = "AllowUnpaidMessages"

    var id: String { rawValue }
    var key: TDObject { td("userPrivacySetting" + rawValue) }

    var title: String {
        switch self {
        case .showPhoneNumber: "Номер телефона"
        case .findByPhone: "Поиск по номеру"
        case .showStatus: "Последняя активность и статус"
        case .showProfilePhoto: "Фото профиля"
        case .showBio: "Описание профиля"
        case .showBirthdate: "День рождения"
        case .showProfileAudio: "Музыка в профиле"
        case .forwardedMessages: "Ссылка на профиль при пересылке"
        case .allowChatInvites: "Приглашения в группы и каналы"
        case .allowCalls: "Звонки"
        case .peerToPeer: "Прямое соединение в звонках"
        case .allowVoiceNotes: "Голосовые и видеосообщения"
        case .autosaveGifts: "Подарки в профиле"
        case .unpaidMessages: "Сообщения без оплаты"
        }
    }

    var audiences: [PrivacyAudience] {
        self == .findByPhone ? [.everyone, .contacts] : PrivacyAudience.allCases
    }
}

enum PrivacyAudience: String, CaseIterable {
    case everyone = "AllowAll"
    case contacts = "AllowContacts"
    case nobody = "RestrictAll"

    var rule: String { "userPrivacySettingRule" + rawValue }
    var title: String {
        switch self {
        case .everyone: "Все"
        case .contacts: "Мои контакты"
        case .nobody: "Никто"
        }
    }
}

struct TelegramPrivacyRule: Equatable {
    let type: String
    var ids: [Int64]

    init(type: String, ids: [Int64] = []) {
        self.type = type
        self.ids = ids
    }

    init(_ raw: TDObject) {
        type = raw.type
        ids = raw.ids("chat_ids") + raw.ids("user_ids")
    }

    var audience: PrivacyAudience? { PrivacyAudience.allCases.first { $0.rule == type } }

    var request: TDObject {
        if type.hasSuffix("ChatMembers") { return td(type, ["chat_ids": ids]) }
        if type.hasSuffix("Users") && !type.hasSuffix("PremiumUsers") { return td(type, ["user_ids": ids]) }
        return td(type)
    }

    var detail: String? {
        switch type {
        case "userPrivacySettingRuleAllowPremiumUsers": "Разрешено пользователям Premium"
        case "userPrivacySettingRuleAllowBots": "Разрешено ботам"
        case "userPrivacySettingRuleRestrictBots": "Запрещено ботам"
        case "userPrivacySettingRuleRestrictContacts": "Запрещено контактам"
        default: nil
        }
    }

    static func replacingAudience(_ rules: [Self], with audience: PrivacyAudience) -> [Self] {
        var changed = rules.filter { $0.audience == nil }
        changed.append(Self(type: audience.rule))
        return changed
    }

    static func editingExceptions(_ rules: [Self], allow: Bool, chats: Bool, ids: Set<Int64>) -> [Self] {
        let subject = chats ? "ChatMembers" : "Users"
        let allowType = "userPrivacySettingRuleAllow" + subject
        let restrictType = "userPrivacySettingRuleRestrict" + subject
        let affected = allow ? allowType : restrictType
        let opposite = allow ? restrictType : allowType
        var result = rules.compactMap { rule -> Self? in
            if rule.type == affected { return nil }
            if rule.type != opposite { return rule }
            let remaining = rule.ids.filter { !ids.contains($0) }
            return remaining.isEmpty ? nil : Self(type: opposite, ids: remaining)
        }
        if !ids.isEmpty { result.insert(Self(type: affected, ids: ids.sorted()), at: 0) }
        return result
    }
}

struct PrivacyConnection: Identifiable {
    let id: String
    let title: String
    let device: String
    let address: String
    let current: Bool

    init?(_ raw: TDObject) {
        let identifier = raw.int("id")
        guard identifier != 0 else { return nil }
        id = raw.string("id").isEmpty ? String(identifier) : raw.string("id")
        title = TextSafety.clean(raw.type == "session" ? raw.string("application_name") : raw.string("domain_name"))
        let fields = raw.type == "session" ? ["device_model", "platform", "system_version"] : ["browser", "platform"]
        device = fields.map { TextSafety.clean(raw.string($0)) }.filter { !$0.isEmpty }.joined(separator: " · ")
        address = TextSafety.clean(raw.string("location"))
        current = raw.bool("is_current")
    }
}

struct PrivacySender: Identifiable, Hashable {
    let value: Int64
    let isUser: Bool
    var id: String { (isUser ? "user/" : "chat/") + String(value) }

    init?(_ raw: TDObject) {
        isUser = raw.type == "messageSenderUser"
        value = raw.int(isUser ? "user_id" : "chat_id")
        if value == 0 { return nil }
    }

    var request: TDObject {
        isUser ? td("messageSenderUser", ["user_id": value]) : td("messageSenderChat", ["chat_id": value])
    }
}

struct ArchivePrivacySettings: Equatable {
    var archiveUnknown: Bool
    var keepUnmuted: Bool
    var keepFolders: Bool

    init(_ raw: TDObject) {
        archiveUnknown = raw.bool("archive_and_mute_new_chats_from_unknown_users")
        keepUnmuted = raw.bool("keep_unmuted_chats_archived")
        keepFolders = raw.bool("keep_chats_from_folders_archived")
    }

    var request: TDObject {
        td("archiveChatListSettings", [
            "archive_and_mute_new_chats_from_unknown_users": archiveUnknown,
            "keep_unmuted_chats_archived": keepUnmuted,
            "keep_chats_from_folders_archived": keepFolders
        ])
    }
}

struct TelegramPasswordState {
    let isEnabled: Bool
    let hasRecoveryEmail: Bool
    let emailConfirmation: String

    init(_ raw: TDObject) {
        isEnabled = raw.bool("has_password")
        hasRecoveryEmail = raw.bool("has_recovery_email_address")
        emailConfirmation = raw.object("recovery_email_address_code_info").string("email_address_pattern")
    }
}

struct LoginPasskey: Identifiable {
    let id: String
    let name: String
    let added: Date?
    let lastUsed: Date?

    init?(_ raw: TDObject) {
        id = raw.string("id")
        guard !id.isEmpty else { return nil }
        name = TextSafety.clean(raw.string("name"))
        let addition = raw.int("addition_date"), usage = raw.int("last_usage_date")
        added = addition > 0 ? Date(timeIntervalSince1970: TimeInterval(addition)) : nil
        lastUsed = usage > 0 ? Date(timeIntervalSince1970: TimeInterval(usage)) : nil
    }
}
