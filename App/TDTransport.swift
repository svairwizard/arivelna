import Foundation

typealias TDObject = [String: Any]

func td(_ type: String, _ fields: TDObject = [:]) -> TDObject {
    var object = fields
    object["@type"] = type
    return object
}

extension Dictionary where Key == String, Value == Any {
    var type: String { string("@type") }
    func string(_ key: String) -> String { self[key] as? String ?? "" }
    func int(_ key: String) -> Int64 {
        (self[key] as? NSNumber)?.int64Value ?? Int64(string(key)) ?? 0
    }

    func bool(_ key: String) -> Bool { self[key] as? Bool ?? false }
    func object(_ key: String) -> TDObject { self[key] as? TDObject ?? [:] }
    func objects(_ key: String) -> [TDObject] { self[key] as? [TDObject] ?? [] }
    func ids(_ key: String) -> [Int64] {
        (self[key] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.int64Value ?? ($0 as? String).flatMap(Int64.init) }
    }
}

struct TelegramError: LocalizedError {
    let code: Int64
    let token: String
    private let requiresPremium: Bool

    init(_ object: TDObject) {
        code = object.int("code")
        let raw = object.string("message")
        requiresPremium = raw == "The user restricts new chats"
        token = raw.utf8.count <= 64 && raw.utf8.allSatisfy {
            (65...90).contains($0) || (48...57).contains($0) || $0 == 95
        } ? raw : ""
    }

    var errorDescription: String? {
        if requiresPremium { return Self.recipientRestrictsNewChats }
        if token.hasPrefix("ALLOW_PAYMENT_REQUIRED") {
            return "Собеседник принимает сообщения за звёзды Telegram. Попробуйте связаться с ним другим способом."
        }
        if token.hasPrefix("FLOOD_WAIT") || token.hasPrefix("SLOWMODE_WAIT") || code == 429 {
            return "Telegram временно ограничил это действие. Попробуйте немного позже."
        }
        if code >= 500 { return "Telegram временно недоступен. Попробуйте позже." }
        switch token {
        case "PRIVACY_PREMIUM_REQUIRED", "CONTACT_REQUIRE_PREMIUM":
            return Self.recipientRestrictsNewChats
        case "PREMIUM_ACCOUNT_REQUIRED":
            return "Для этого действия нужен Telegram Premium."
        case "CHAT_WRITE_FORBIDDEN", "CHAT_SEND_PLAIN_FORBIDDEN", "CHAT_RESTRICTED", "USER_BANNED_IN_CHANNEL":
            return "У этого аккаунта нет права отправлять сообщения в этом чате."
        case "USER_PRIVACY_RESTRICTED", "USER_IS_BLOCKED", "YOU_BLOCKED_USER":
            return "Настройки приватности или блокировка мешают связаться с этим пользователем."
        case "USER_DEACTIVATED", "INPUT_USER_DEACTIVATED":
            return "Аккаунт получателя удалён или недоступен."
        case "PEER_FLOOD":
            return "Telegram ограничил отправку новых сообщений с этого аккаунта."
        case "MESSAGE_ID_INVALID", "REPLY_MESSAGE_ID_INVALID", "REPLY_TO_INVALID":
            return "Исходное сообщение недоступно для ответа."
        case "REACTION_INVALID", "REACTIONS_TOO_MANY", "REACTION_EMPTY": return ClientError.reactionUnavailable.errorDescription
        case "MESSAGE_TOO_LONG":
            return "Сообщение слишком длинное. Разделите его на несколько частей."
        case "PHONE_CODE_INVALID": return "Неверный код входа."
        case "PHONE_CODE_EXPIRED": return "Код истёк. Запросите новый."
        case "PASSWORD_HASH_INVALID": return "Неверный пароль."
        case "API_ID_INVALID": return "Telegram отклонил API ID или API hash."
        case "SESSION_REVOKED", "SESSION_EXPIRED", "AUTH_KEY_UNREGISTERED", "AUTH_KEY_DUPLICATED":
            return "Сессия Telegram больше недействительна. Проверьте раздел «Устройства» в официальном Telegram."
        case "USERNAME_OCCUPIED": return "Это имя пользователя уже занято."
        case "USERNAME_PURCHASE_AVAILABLE": return "Это имя доступно только через покупку на Fragment."
        case "USERNAME_INVALID": return "Проверьте имя пользователя. Допустимы латинские буквы, цифры и подчёркивания."
        case "FIRSTNAME_INVALID", "LASTNAME_INVALID": return "Проверьте имя и фамилию."
        case "ABOUT_TOO_LONG": return "Сократите текст «О себе»."
        case "MESSAGE_EDIT_TIME_EXPIRED": return "Срок редактирования этого сообщения истёк."
        case "MESSAGE_NOT_MODIFIED": return "Текст сообщения не изменился."
        case "MESSAGE_DELETE_FORBIDDEN": return "Telegram не разрешает удалить это сообщение."
        case "CHAT_ADMIN_REQUIRED": return "Для этого нужны права администратора."
        case "USER_CREATOR": return "Перед выходом передайте права владельца другому участнику."
        case "USERNAME_NOT_OCCUPIED": return "Пользователь или канал с таким именем не найден."
        default: return "Telegram не смог выполнить действие. Проверьте подключение и повторите попытку."
        }
    }

    private static let recipientRestrictsNewChats = "Собеседник принимает новые сообщения только от своих контактов и пользователей Telegram Premium. Попросите его добавить вас в контакты или написать первым."
}

enum ClientError: LocalizedError {
    case missingLinkTarget, inviteUnavailable, reactionUnavailable, unavailable, timeout, invalidResponse, oversized, unsupportedMedia, protectedContent, proxyUnavailable, replyUnavailable, storyDownloadIncomplete

    var errorDescription: String? {
        switch self {
        case .missingLinkTarget: "Сообщение удалено или у этого аккаунта нет доступа к нему."
        case .inviteUnavailable: "Чат пока недоступен. Клиент не вступает в группы по приглашению автоматически."
        case .reactionUnavailable: "Эта реакция недоступна для сообщения."
        case .unavailable: "Подключение к аккаунту недоступно."
        case .timeout: "Telegram долго не отвечает. Проверьте соединение перед повтором."
        case .invalidResponse: "Не удалось обработать ответ Telegram."
        case .oversized: "Файл превышает лимит загрузки приложения."
        case .unsupportedMedia: "Этот формат пока не поддерживается."
        case .protectedContent: "Для этого сообщения недоступно локальное копирование."
        case .storyDownloadIncomplete: "Telegram не закончил загрузку файла. Попробуйте ещё раз."
        case .proxyUnavailable: "Не удалось включить защищённое подключение. Проверьте параметры MTProto-прокси. Прямое подключение отключено."
        case .replyUnavailable: "Исходное сообщение недоступно для ответа. Можно отменить ответ и отправить текст отдельно."
        }
    }
}

enum ActivityPolicy {
    // All clients, including direct ask/post callers, pass this boundary.
    static func allows(_ request: TDObject) -> Bool {
        switch request.type {
        case "deleteChat", "recognizeSpeechInFile", "viewMessages", "openMessageContent", "sendMessageViewMetrics", "sendChatAction",
             "openStory", "closeStory", "openChat", "readChatList", "readBusinessMessage",
             "toggleChatIsMarkedAsUnread", "setDirectMessagesChatTopicIsMarkedAsUnread",
             "readNewsfeed", "sendNewsfeedEvent", "viewSponsoredChat", "viewVideoMessageAdvertisement",
             "viewNewsfeedSponsoredMessage", "openWebApp", "openWebAppMessage", "openLoginUrl":
            return false
        case "setOption" where request.string("name") == "online":
            let option = request.object("value")
            return option.type == "optionValueBoolean" && (option["value"] as? Bool) == false
        default:
            return !request.type.hasPrefix("readAll")
        }
    }
}

@MainActor
final class TDTransport {
    static let shared = TDTransport()

    private struct Pending {
        let client: Int32
        let continuation: CheckedContinuation<Data, Error>
        let timeout: Task<Void, Never>
    }

    private var handlers: [Int32: (TDObject) -> Void] = [:]
    private var pending: [String: Pending] = [:]
    private var receiverStarted = false

    func connect(handler: @escaping (TDObject) -> Void) -> Int32 {
        if !receiverStarted {
            receiverStarted = true
            _ = td_execute(#"{"@type":"setLogVerbosityLevel","new_verbosity_level":0}"#)
            _ = td_execute(#"{"@type":"setLogStream","log_stream":{"@type":"logStreamEmpty"}}"#)
            DispatchQueue(label: "local.arivelna.td.receive", qos: .utility).async { [weak self] in
                while true {
                    if let response = td_receive(120) {
                        let data = Data(bytes: response, count: strlen(response))
                        DispatchQueue.main.async { [weak self] in self?.deliver(data) }
                    }
                }
            }
        }
        let client = td_create_client_id()
        handlers[client] = handler
        return client
    }

    func post(_ client: Int32, _ request: TDObject) {
        guard ActivityPolicy.allows(request), handlers[client] != nil,
              let data = try? JSONSerialization.data(withJSONObject: request),
              let json = String(data: data, encoding: .utf8) else { return }
        json.withCString { td_send(client, $0) }
    }

    func ask(_ client: Int32, _ request: TDObject, seconds: Int = 25) async throws -> TDObject {
        guard ActivityPolicy.allows(request) else { throw ClientError.unavailable }
        let tag = UUID().uuidString
        let data: Data = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                guard handlers[client] != nil else {
                    continuation.resume(throwing: ClientError.unavailable)
                    return
                }
                var request = request
                request["@extra"] = tag
                let timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(seconds)) }
                    catch { return }
                    self?.finish(tag, with: .failure(ClientError.timeout))
                }
                pending[tag] = Pending(client: client, continuation: continuation, timeout: timeout)
                post(client, request)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finish(tag, with: .failure(CancellationError()))
            }
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? TDObject else {
            throw ClientError.invalidResponse
        }
        return object
    }

    private func finish(_ tag: String, with result: Result<Data, Error>) {
        guard let entry = pending.removeValue(forKey: tag) else { return }
        entry.timeout.cancel()
        entry.continuation.resume(with: result)
    }

    private func deliver(_ data: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? TDObject,
              let client = Int32(exactly: object.int("@client_id")) else { return }
        let tag = object.string("@extra")
        // A terminal error can race the logout update or arrive after a request timed out.
        if object.type == "error", !tag.isEmpty, SessionDiagnostics.knownCode(object.string("message")) != nil {
            handlers[client]?(object)
        }
        if !tag.isEmpty {
            guard pending[tag]?.client == client else { return }
            if object.type == "error" {
                finish(tag, with: .failure(TelegramError(object)))
            } else {
                finish(tag, with: .success(data))
            }
            return
        }
        handlers[client]?(object)
        if object.type == "updateAuthorizationState",
           object.object("authorization_state").type == "authorizationStateClosed" {
            handlers.removeValue(forKey: client)
            let tags = pending.filter { $0.value.client == client }.map(\.key)
            for tag in tags { finish(tag, with: .failure(ClientError.unavailable)) }
        }
    }
}
