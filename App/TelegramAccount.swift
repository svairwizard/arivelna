import Foundation
import CoreGraphics
import Observation

enum ChatConnectionStatus: Equatable {
    case direct, proxy, legacyProxy, connecting, connectingProxy, offline, proxyUnavailable

    var title: String {
        switch self {
        case .direct: "Напрямую"
        case .proxy: "Через прокси"
        case .legacyProxy: "Через прежний прокси"
        case .connecting: "Подключение к Telegram…"
        case .connectingProxy: "Подключение через прокси…"
        case .offline: "Нет подключения"
        case .proxyUnavailable: "Прокси недоступен"
        }
    }

    var icon: String {
        switch self {
        case .direct: "shield"
        case .proxy, .legacyProxy: "checkmark.shield"
        case .connecting, .connectingProxy: "arrow.trianglehead.clockwise"
        case .offline, .proxyUnavailable: "exclamationmark.shield"
        }
    }
}

@Observable @MainActor
final class TelegramAccount: Identifiable {
    let id: UUID
    let history: LocalHistory
    let drafts: LocalDrafts
    private(set) var preferences = ChatPreferences()
    private let preferencesFile: URL
    private var preferencesUnreadable = false
    private(set) var trial: SpeechTrial?
    private(set) var bioLimit = 70
    private(set) var profileLoaded = false
    private(set) var settings: AccountSettings
    private(set) var authorization = "starting"
    private(set) var authorizationDetail = ""
    private(set) var connection = ""
    private(set) var displayName = ""
    private(set) var myUserID: Int64 = 0
    private(set) var chats = [Int64: ChatSummary]()
    private(set) var people = [Int64: TelegramUser]()
    private var groupHandles = [Int64: String]()
    @ObservationIgnored private let avatars: NSCache<NSNumber, CGImage> = {
        let cache = NSCache<NSNumber, CGImage>()
        cache.countLimit = 32
        cache.totalCostLimit = 2 * 1_048_576
        return cache
    }()
    @ObservationIgnored private let thumbnails: NSCache<NSNumber, CGImage> = {
        let cache = NSCache<NSNumber, CGImage>()
        cache.countLimit = 24
        cache.totalCostLimit = 2 * 1_048_576
        return cache
    }()
    @ObservationIgnored private var thumbnailTasks = [Int64: Task<CGImage?, Never>]()
    @ObservationIgnored private var avatarDownloads = [Int64: Task<CGImage?, Never>]()
    private(set) var contactIDs = Set<Int64>()
    private(set) var bio = ""
    private(set) var activeStories = [Int64: ActiveStories]()
    private(set) var currentChatID: Int64?
    private(set) var currentTopicID: Int64?
    private var savedTopics = SavedTopicIndex()
    struct RemovedMessages: Equatable {
        let chat: Int64
        let ids: Set<Int64>
    }
    private(set) var removal: RemovedMessages?
    private var forumGroups = Set<Int64>()

    func hasTopics(_ chat: ChatSummary) -> Bool {
        guard let group = chat.supergroupID, !chat.isChannel else { return false }
        return forumGroups.contains(group) || chat.viewAsTopics == true
    }

    func forumTopics(_ chatID: Int64, query: String, cursor: TopicCursor) async throws
        -> (items: [ForumTopic], next: TopicCursor?) {
        let response = try await request(cursor.request(chat: chatID, query: query))
        guard response.type == "forumTopics" else { throw ClientError.invalidResponse }
        return (response.objects("topics").compactMap { ForumTopic($0, chatID: chatID) }, cursor.next(response))
    }
    @ObservationIgnored private var currentOwner: UUID?
    private(set) var messages = [ChatMessage]()
    private(set) var hasOlder = true
    private(set) var awayFromLatest = false
    @ObservationIgnored private var recent = RecentPages()
    @ObservationIgnored private var pendingPrefetch: Int64?
    @ObservationIgnored private var historyRequest: UUID?
    @ObservationIgnored private var pendingReactions = Set<Int64>()
    @ObservationIgnored private var recentExpiry: Task<Void, Never>?
    private(set) var error: String?
    private(set) var isConnectedForUI = false
    private(set) var transportReady = false
    private(set) var mainPages = ChatListPager()
    private var didCleanMedia = false
    private(set) var archivePages = ChatListPager()
    private var didLoadContacts = false
    private var closeInProgress = false
    private var eraseOnClose = false
    private var isRestarting = false
    @ObservationIgnored private var lastSessionCheck: SessionDiagnostics?
    @ObservationIgnored private var loginDate: Date?
    @ObservationIgnored private var sessionErrorCode: String?
    @ObservationIgnored private var needsSessionCheck = false
    @ObservationIgnored private var profileRequest: UUID?
    private var offlineTask: Task<Void, Never>?
    private var client: Int32?
    private var proxy: MTProtoProxy?
    private var legacyProxyEnabled = false
    private var proxyTimedOut = false
    @ObservationIgnored private var proxyStatusTask: Task<Void, Never>?
    private let credentials: TelegramCredentials
    private let tdFiles: URL
    private let tdDB: URL
    private let key: Data
    @ObservationIgnored var onIdle: (() -> Void)?
    private let onErase: (UUID) -> Void

    init(id: UUID, credentials: TelegramCredentials, directory: URL, proxy: MTProtoProxy?, onErase: @escaping (UUID) -> Void) throws {
        self.id = id
        self.credentials = credentials
        self.onErase = onErase
        self.proxy = proxy
        let settingsKey = "settings.\(id.uuidString)"
        var configuration = try LocalVault.get(AccountSettings.self, name: settingsKey) ?? AccountSettings()
        if configuration.device.updateLegacyClientName() {
            try LocalVault.save(configuration, name: settingsKey)
        }
        guard configuration.device.valid else { throw VaultError.storage }
        let archiveDirectory = directory.appending(path: "archive")
        settings = configuration
        displayName = configuration.lastName ?? ""
        key = try LocalVault.accountKey(id, create: !FileManager.default.fileExists(atPath: directory.path))
        _ = try LocalVault.protectedDirectory(directory)
        tdDB = try LocalVault.protectedDirectory(directory.appending(path: "session"))
        tdFiles = try LocalVault.protectedDirectory(directory.appending(path: "media"))
        history = try LocalHistory(directory: archiveDirectory, key: key, retention: configuration.archiveSettings.retention,
                                   limit: configuration.archiveSettings.byteLimit)
        drafts = LocalDrafts(file: directory.appending(path: "drafts.sealed"), key: key)
        preferencesFile = directory.appending(path: "chats.sealed")
        thumbnails.totalCostLimit = configuration.archiveSettings.previewBudget
        if FileManager.default.fileExists(atPath: preferencesFile.path) {
            do {
                preferences = try LocalVault.openSealed(ChatPreferences.self, in: preferencesFile, key: key)
            } catch {
                preferencesUnreadable = true
                preferences.preload = false
                preferences.globalSearch = false
                preferences.previews = false
                preferences.avatars = false
                preferences.showThumbnails = false
                self.error = "Не удалось открыть настройки чатов. Их файл сохранён без изменений."
            }
        }
    }

    var sessionEnded: Bool { settings.sessionEnded == true }
    var isReady: Bool { !sessionEnded && transportReady && authorization == "authorizationStateReady" }
    var me: TelegramUser? { people[myUserID] }

    var connectionStatus: ChatConnectionStatus {
        if sessionEnded { return .offline }
        if isConnectedForUI && transportReady && !closeInProgress && connection == "connectionStateReady" {
            if proxy != nil { return .proxy }
            return legacyProxyEnabled ? .legacyProxy : .direct
        }
        if proxy != nil {
            if proxyTimedOut || (transportReady && connection == "connectionStateWaitingForNetwork") || !isConnectedForUI {
                return .proxyUnavailable
            }
            return .connectingProxy
        }
        return isConnectedForUI && connection != "connectionStateWaitingForNetwork" ? .connecting : .offline
    }

    var storageDirectory: URL { tdDB.deletingLastPathComponent() }
    var archiveSettings: ArchiveSettings { settings.archiveSettings }

    func archives(_ chat: ChatSummary) -> Bool {
        archiveSettings.includes(chats[chat.id] ?? chat)
    }

    func changeArchive(_ archive: ArchiveSettings) throws {
        guard archiveSettings != archive else { return }
        let previous = archiveSettings
        var update = settings
        update.archive = archive
        update.ghost.retainHistory = true
        try LocalVault.save(update, name: "settings.\(id.uuidString)")
        settings = update
        if thumbnails.totalCostLimit != archive.previewBudget {
            thumbnails.removeAllObjects()
            thumbnails.totalCostLimit = archive.previewBudget
        }
        if previous.byteLimit != archive.byteLimit {
            history.setRetention(.forever, limit: archive.byteLimit)
        }
    }

    func setForeground(_ active: Bool) {
        guard active != isConnectedForUI else { return }
        isConnectedForUI = active
        offlineTask?.cancel()
        offlineTask = nil
        if active {
            if client == nil { start() }
            else {
                setNetwork(transportReady && !closeInProgress)
                if isReady {
                    if me == nil { prepareAuthorizedAccount() }
                    else { setOption("online", false) }
                }
            }
        } else {
            clearTransientCaches()
            if isReady { setOption("online", false) }
            setNetwork(false)
            history.flushPending()
            drafts.flush()
        }
        updateProxyStatusTimer()
    }

    // In selected-only mode, release TDLib's caches and open files as well as stopping traffic.
    // A quick switch back during close is handled by authorizationStateClosed.
    func releaseInactiveSession() {
        guard !isConnectedForUI, !closeInProgress, !eraseOnClose else { return }
        if client == nil { drafts.flush(); history.flushPending(); onIdle?(); return }
        guard isReady || authorization == "authorizationStateWaitPhoneNumber" else { return }
        isRestarting = true
        close()
    }

    func setLocalLabel(_ text: String) throws {
        var next = settings
        next.localLabel = AccountSettings.label(text)
        guard next.localLabel != settings.localLabel else { return }
        try LocalVault.save(next, name: "settings.\(id.uuidString)")
        settings = next
    }

    func changeDevice(_ device: DeviceProfile) throws {
        guard device.valid else { throw VaultError.storage }
        guard settings.device != device else { return }
        var update = settings
        update.device = device
        try LocalVault.save(update, name: "settings.\(id.uuidString)")
        settings = update
        if client != nil {
            isRestarting = true
            close()
        }
    }

    func clearError() { error = nil }

    func legacyProxyAddress() async throws -> String? {
        guard proxy == nil else { return nil }
        let response = try await request(td("getProxies"))
        guard let enabled = response.objects("proxies").first(where: { $0.bool("is_enabled") }) else { return nil }
        let proxy = enabled.object("proxy")
        return "\(proxy.string("server")):\(proxy.int("port"))"
    }

    func changeProxy(_ proxy: MTProtoProxy?) {
        guard self.proxy != proxy else { return }
        self.proxy = proxy
        connection = ""
        legacyProxyEnabled = false
        proxyTimedOut = false
        proxyStatusTask?.cancel()
        proxyStatusTask = nil
        updateProxyStatusTimer()
        guard client != nil else { return }
        setNetwork(false)
        transportReady = false
        isRestarting = true
        close()
    }

    func disableLegacyProxy() async throws {
        guard proxy == nil else { return }
        let currentClient = client
        _ = try await request(td("disableProxy"))
        guard currentClient == client, proxy == nil, !closeInProgress else { return }
        legacyProxyEnabled = false
    }

    func loadContacts(refresh: Bool = false) async throws {
        guard refresh || !didLoadContacts else { return }
        let response = try await request(td("getContacts"))
        contactIDs = Set((response["user_ids"] as? [NSNumber] ?? []).map(\.int64Value))
        didLoadContacts = true
    }

    func privateChat(with userID: Int64) async throws -> ChatSummary {
        let response = try await request(td("createPrivateChat", ["user_id": userID, "force": false]))
        let chat = ChatSummary(response)
        guard chat.id != 0, chat.type == "chatTypePrivate", chat.peerID == userID else { throw ClientError.invalidResponse }
        if chats[chat.id] == nil { chats[chat.id] = chat }
        return chats[chat.id] ?? chat
    }

    func refreshProfile() async throws {
        let user = try await request(td("getMe"))
        myUserID = user.int("id")
        rememberUser(user)
        bio = try await profileBio(for: myUserID)
        profileLoaded = true
        if let result = try? await request(td("getOption", ["name": "bio_length_max"])),
           (1...4096).contains(result.int("value")) { bioLimit = Int(result.int("value")) }
    }

    func profileBio(for userID: Int64) async throws -> String {
        try await profileDetails(for: userID).bio
    }

    func profileDetails(for userID: Int64) async throws -> ProfileDetails {
        if people[userID] == nil {
            let user = try await request(td("getUser", ["user_id": userID]))
            guard user.type == "user", user.int("id") == userID else { throw ClientError.invalidResponse }
            rememberUser(user)
        }
        let full = try await request(td("getUserFullInfo", ["user_id": userID]))
        return ProfileDetails(full)
    }

    func profileGifts(for userID: Int64, after offset: String) async throws -> ([ProfileGift], String) {
        let raw = try await request(td("getReceivedGifts", [
            "business_connection_id": "", "owner_id": td("messageSenderUser", ["user_id": userID]),
            "exclude_unsaved": true, "offset": offset, "limit": 25
        ]))
        return (raw.objects("gifts").map(ProfileGift.init), raw.string("next_offset"))
    }

    func profileAudio(for userID: Int64, offset: Int) async throws -> ([ProfileAudio], Int) {
        let raw = try await request(td("getUserProfileAudios", ["user_id": userID, "offset": offset, "limit": 25]))
        let audios = raw.objects("audios")
        let next = offset + audios.count
        return (audios.compactMap(ProfileAudio.init), !audios.isEmpty && next < raw.int("total_count") ? next : 0)
    }

    func currentSession() async throws -> ActiveSession {
        let result = try await request(td("getActiveSessions"))
        guard let session = result.objects("sessions").first(where: { $0.bool("is_current") }) else {
            throw ClientError.invalidResponse
        }
        let current = ActiveSession(session)
        lastSessionCheck = SessionDiagnostics(session: current, code: nil)
        loginDate = current.loginDate
        return current
    }

    func authenticate(_ value: String) async throws {
        switch authorization {
        case "authorizationStateWaitPhoneNumber":
            let clean = value.filter { $0 == "+" || $0.isASCII && $0.isNumber }
            guard clean.first == "+", (8...16).contains(clean.count),
                  clean.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) else {
                throw LoginError.invalidPhone
            }
            _ = try await request(td("setAuthenticationPhoneNumber", ["phone_number": clean]))
        case "authorizationStateWaitCode":
            _ = try await request(td("checkAuthenticationCode", ["code": value.trimmingCharacters(in: .whitespacesAndNewlines)]))
        case "authorizationStateWaitPassword":
            _ = try await request(td("checkAuthenticationPassword", ["password": value]))
        case "authorizationStateWaitEmailAddress":
            _ = try await request(td("setAuthenticationEmailAddress", ["email_address": value.trimmingCharacters(in: .whitespacesAndNewlines)]))
        case "authorizationStateWaitEmailCode":
            let code = td("emailAddressAuthenticationCode", ["code": value.trimmingCharacters(in: .whitespacesAndNewlines)])
            _ = try await request(td("checkAuthenticationEmailCode", ["code": code]))
        default:
            throw ClientError.unavailable
        }
    }

    func resendCode() async throws {
        guard authorization == "authorizationStateWaitCode" else { throw ClientError.unavailable }
        _ = try await request(td("resendAuthenticationCode", ["reason": td("resendCodeReasonUserRequest")]))
    }

    func resolve(_ link: TelegramLink) async throws -> TelegramDestination {
        switch link {
        case .parameterized: throw ClientError.missingLinkTarget
        case .chat(let name):
            return .chat(try await lookupChat(name), messageID: nil)
        case .story(let name, let id):
            let chat = try await lookupChat(name)
            return .story(StoryKey(chatID: chat.id, storyID: id))
        case .post(let url):
            let raw = try await request(td("getMessageLinkInfo", ["url": url]))
            let id = raw.int("chat_id")
            let message = raw.object("message")
            guard raw.type == "messageLinkInfo", id != 0, message.type == "message",
                  message.int("chat_id") == id, message.int("id") > 0 else { throw ClientError.missingLinkTarget }
            return .chat(try await chatDetails(id), messageID: message.int("id"))
        case .invite(let url):
            let raw = try await request(td("checkChatInviteLink", ["invite_link": url]))
            guard raw.type == "chatInviteLinkInfo", raw.int("chat_id") != 0 else { throw ClientError.inviteUnavailable }
            return .chat(try await chatDetails(raw.int("chat_id")), messageID: nil)
        }
    }

    func lookupChat(_ query: String) async throws -> ChatSummary {
        let handle = query.trimmingCharacters(in: .whitespacesAndNewlines).trimmingPrefix("@")
        guard !handle.isEmpty, handle.utf8.count <= 64,
              handle.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 }) else {
            throw LoginError.invalidUsername
        }
        let raw = try await request(td("searchPublicChat", ["username": String(handle)]))
        let chat = ChatSummary(raw)
        guard chat.id != 0, !chat.isSecret else { throw ClientError.invalidResponse }
        if chats[chat.id] == nil { chats[chat.id] = chat }
        return chat
    }

    func logout() async throws {
        guard !closeInProgress else { throw ClientError.unavailable }
        eraseOnClose = true
        do {
            if authorization == "authorizationStateReady" {
                _ = try await request(td("logOut"), seconds: 40)
            } else if client != nil {
                close()
            } else {
                onErase(id)
            }
        } catch {
            if authorization != "authorizationStateLoggingOut" &&
                authorization != "authorizationStateClosing" && authorization != "authorizationStateClosed" {
                eraseOnClose = false
            }
            throw error
        }
    }

    func loadChats(archived: Bool, initial: Bool = false) async {
        let pages = archived ? archivePages : mainPages
        guard isConnectedForUI, isReady, !initial || pages.page == 0 else { return }
        await pages.load { [self] in
            let list = td(archived ? "chatListArchive" : "chatListMain")
            _ = try await request(td("loadChats", ["chat_list": list, "limit": 50]))
        }
    }

    func chatDetails(_ id: Int64) async throws -> ChatSummary {
        let raw = try await request(td("getChat", ["chat_id": id]))
        let chat = ChatSummary(raw)
        guard chat.id == id, !chat.isSecret else { throw ClientError.invalidResponse }
        if chats[id] == nil { chats[id] = chat }
        return chats[id] ?? chat
    }

    func username(of chat: ChatSummary) -> String? {
        if let group = chat.supergroupID { return groupHandles[group] }
        return people[chat.peerID]?.username
    }

    func searchChats(_ term: String, globally: Bool) async throws -> [ChatSummary] {
        guard !globally || preferences.globalSearch else { return [] }
        guard !term.isEmpty else { return [] }
        let query = globally ? td("searchPublicChats", ["query": term]) : td("searchChats", ["query": term, "limit": 50])
        let result = try await request(query)
        guard result.type == "chats" else { throw ClientError.invalidResponse }
        var matches: [ChatSummary] = []
        for id in result.ids("chat_ids") {
            try Task.checkCancellation()
            if let known = chats[id] { matches.append(known) }
            else if let chat = try? await chatDetails(id) { matches.append(chat) }
        }
        return matches
    }

    func refreshStories() async throws {
        try await loadStories(archived: false)
    }

    func loadStories(archived: Bool) async throws {
        do {
            _ = try await request(td("loadActiveStories", ["story_list": td(archived ? "storyListArchive" : "storyListMain")]))
        } catch let error as TelegramError where error.code == 404 {
            // All active stories in this list are loaded.
        }
    }

    func stories(in chatID: Int64) async throws -> ActiveStories {
        let active = try await request(td("getChatActiveStories", ["chat_id": chatID]))
        guard active.type == "chatActiveStories", active.int("chat_id") == chatID else { throw ClientError.invalidResponse }
        let result = ActiveStories(active)
        do {
            return try await addingPostedStories(to: result)
        } catch {
            try Task.checkCancellation()
            guard !result.stories.isEmpty else { throw error }
            return result
        }
    }

    func addingPostedStories(to current: ActiveStories) async throws -> ActiveStories {
        let page = try await request(td("getChatPostedToChatPageStories", [
            "chat_id": current.id, "from_story_id": current.nextPostedID ?? 0, "limit": 20
        ]))
        try Task.checkCancellation()
        var result = current
        try result.appendPosted(page)
        return result
    }

    private func invalidatePage(_ id: Int64) {
        recent.remove(id)
        if pendingPrefetch == id { pendingPrefetch = nil }
    }

    func preload(_ ids: [Int64]) async {
        guard preferences.preload, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        for id in ids.prefix(RecentPages.limit) {
            guard !Task.isCancelled, isReady, isConnectedForUI, currentChatID == nil else { return }
            guard let chat = chats[id], !chat.isSecret, !chat.protectedContent, chat.autoDelete == 0,
                  recent.get(id) == nil else { continue }
            pendingPrefetch = id
            do {
                var page = try await historyPage(chat, before: 0, count: 40)
                if page.count < 40, let cursor = page.last?.id, pendingPrefetch == id, currentChatID == nil {
                    let older = try await historyPage(chat, before: cursor, count: 40 - page.count)
                    page.append(contentsOf: older)
                }
                guard !Task.isCancelled, pendingPrefetch == id, currentChatID == nil, isConnectedForUI else { continue }
                let live = chats[id] ?? chat
                if archives(live) { history.ingest(page, chat: live) }
                recent.insert(page, for: live)
                recentExpiry?.cancel()
                recentExpiry = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(45)) } catch { return }
                    self?.recent = RecentPages()
                }
            } catch { return }
        }
        pendingPrefetch = nil
    }

    func enterChat(_ chat: ChatSummary, owner: UUID, at messageID: Int64?, topic: Int64? = nil) async throws {
        guard !chat.isSecret else { throw ClientError.protectedContent }
        try Task.checkCancellation()
        if currentOwner != owner || currentChatID != chat.id || currentTopicID != topic {
            currentTopicID = topic
            currentOwner = owner
            pendingPrefetch = nil
            historyRequest = nil
            currentChatID = chat.id
            let live = chats[chat.id] ?? chat
            messages = topic == nil && messageID == nil && live.autoDelete == 0 && !live.protectedContent ? recent.get(chat.id) ?? [] : []
            invalidatePage(chat.id)
            hasOlder = true
            awayFromLatest = false
        }
        guard let messageID else {
            try await loadHistory(chat, before: 0)
            return
        }
        awayFromLatest = true
        let token = UUID()
        historyRequest = token
        defer { if historyRequest == token { historyRequest = nil } }
        let raw = try await request(td("getChatHistory", [
            "chat_id": chat.id, "from_message_id": messageID, "offset": -15,
            "limit": 40, "only_local": false
        ]))
        try Task.checkCancellation()
        guard historyRequest == token, currentOwner == owner else { return }
        let live = chats[chat.id] ?? chat
        var page = HistoryPage.decode(raw.objects("messages"), chat: live, before: 0, count: 40)
        if !page.contains(where: { $0.id == messageID }) {
            let item = try await request(td("getMessage", ["chat_id": chat.id, "message_id": messageID]))
            try Task.checkCancellation()
            guard historyRequest == token, currentOwner == owner else { return }
            guard item.type == "message", item.int("id") == messageID, item.int("chat_id") == chat.id
            else { throw ClientError.missingLinkTarget }
            page.append(ChatMessage(item, chat: live))
        }
        if archives(live) { history.ingest(page, chat: live) }
        merge(page)
    }

    func leaveChat(_ chatID: Int64, owner: UUID) {
        guard currentChatID == chatID, currentOwner == owner else { return }
        currentOwner = nil
        drafts.flush()
        historyRequest = nil
        currentChatID = nil
        currentTopicID = nil
        messages = []
        awayFromLatest = false
    }

    private func historyPage(_ chat: ChatSummary, before cursor: Int64, count: Int, topic: Int64? = nil) async throws -> [ChatMessage] {
        let raw = try await request(ForumTopic.history(chat: chat.id, topic: topic, cursor: cursor, count: count))
        try Task.checkCancellation()
        guard raw.type == "messages" else { throw ClientError.invalidResponse }
        return HistoryPage.decode(raw.objects("messages"), chat: chats[chat.id] ?? chat, before: cursor, count: count)
    }

    func loadNewer(_ chat: ChatSummary, after cursor: Int64, owner: UUID) async throws {
        guard currentOwner == owner, currentChatID == chat.id, awayFromLatest,
              messages.last?.id == cursor else { return }
        let token = UUID()
        historyRequest = token
        defer { if historyRequest == token { historyRequest = nil } }
        let requestBody = ForumTopic.newer(chat: chat.id, topic: currentTopicID, after: cursor, count: 40)
        let raw = try await request(requestBody)
        try Task.checkCancellation()
        guard historyRequest == token, currentOwner == owner, messages.last?.id == cursor else { return }
        guard raw.type == "messages" else { throw ClientError.invalidResponse }
        let live = chats[chat.id] ?? chat
        let page = HistoryPage.newer(raw.objects("messages"), chat: live, after: cursor, count: 40)
        if archives(live) { history.ingest(page, chat: live) }
        merge(page)
        if messages.last?.id == cursor || (currentTopicID == nil && messages.last?.id == live.lastID) {
            awayFromLatest = false
        }
    }

    func loadHistory(_ chat: ChatSummary, before: Int64) async throws {
        guard currentChatID == chat.id, before == 0 || messages.first?.id == before else { return }
        let token = UUID()
        historyRequest = token
        defer { if historyRequest == token { historyRequest = nil } }
        var cursor = before
        var batch = [ChatMessage]()
        var reachedStart = false
        for _ in 0..<8 {
            let page = try await historyPage(chat, before: cursor, count: 40 - batch.count, topic: currentTopicID)
            guard historyRequest == token, currentChatID == chat.id else { return }
            guard let oldest = page.map(\.id).min() else { reachedStart = true; break }
            batch.append(contentsOf: page)
            let live = chats[chat.id] ?? chat
            if archives(live) { history.ingest(page, chat: live) }
            if before == 0 && messages.isEmpty { merge(page) }
            if batch.count >= 40 { break }
            cursor = oldest
        }
        guard historyRequest == token else { return }
        if before == 0 && awayFromLatest {
            messages = []
            awayFromLatest = false
        }
        if before > 0 || messages.count <= 40 { hasOlder = !reachedStart }
        merge(batch, loadingOlder: before > 0)
    }

    func originalReply(for message: ChatMessage) async throws -> ChatMessage {
        guard message.chatID == currentChatID, let id = message.reply?.sameChatMessageID else {
            throw ClientError.replyUnavailable
        }
        let raw = try await request(td("getRepliedMessage", ["chat_id": message.chatID, "message_id": message.id]))
        let result = ChatMessage(raw, chat: chats[message.chatID])
        guard result.id == id, result.chatID == currentChatID, result.chatID == message.chatID,
              !result.ephemeral, !result.pending, !result.failed else { throw ClientError.replyUnavailable }
        if let chat = chats[result.chatID], archives(chat) { history.ingest([result], chat: chat) }
        return result
    }

    func availableReactions(_ message: ChatMessage) async throws -> [String] {
        guard message.chatID == currentChatID, message.canReact else { throw ClientError.reactionUnavailable }
        let raw = try await request(td("getMessageAvailableReactions", [
            "chat_id": message.chatID, "message_id": message.id, "row_size": 8
        ]))
        return BasicReaction.available(raw)
    }

    func react(_ message: ChatMessage, emoji: String, remove: Bool) async throws {
        guard message.chatID == currentChatID, pendingReactions.insert(message.id).inserted else { return }
        defer { pendingReactions.remove(message.id) }
        if !remove {
            guard try await availableReactions(message).contains(emoji) else { throw ClientError.reactionUnavailable }
        }
        try Task.checkCancellation()
        guard message.chatID == currentChatID, let live = messages.first(where: { $0.id == message.id }),
              live.reactions.contains(where: { $0.id == emoji && $0.selected }) == remove else { return }
        _ = try await request(BasicReaction.request(for: live, emoji: emoji, remove: remove))
        returnOfflineIfNeeded()
    }

    func checkAttachment(_ media: DisplayMedia, message: Int64, chat: Int64,
                         sharedGroup: Int64? = nil) async throws -> ChatMessage {
        let context = sharedGroup ?? chat
        guard currentChatID == context, chat == context || (chat == myUserID && chat > 0),
              chats[chat]?.isSecret == false || (sharedGroup != nil && chat == myUserID && chat > 0) else {
            throw ClientError.unsupportedMedia
        }
        let raw = try await request(td("getMessage", ["chat_id": chat, "message_id": message]))
        let fresh = ChatMessage(raw, chat: chats[chat])
        guard fresh.id == message, fresh.chatID == chat, !fresh.ephemeral, !fresh.failed, !fresh.pending,
              fresh.attachment == media, !media.isStory else { throw ClientError.unsupportedMedia }
        return fresh
    }

    func searchLocal(_ query: String, in chat: ChatSummary) -> [ChatMessage] {
        guard !chat.isSecret, !query.isEmpty else { return [] }
        return messages.reversed().filter { $0.chatID == chat.id && $0.matchesLocalSearch(query) }
    }

    func story(_ story: StoryKey) async throws -> StoryViewData {
        let value = try await request(td("getStory", storyFields(story).merging(["only_local": false]) { _, new in new }))
        guard value.type == "story", value.int("poster_chat_id") == story.chatID,
              value.int("id") == story.storyID else { throw ClientError.invalidResponse }
        return StoryViewData(value)
    }

    func sendText(_ text: String, to chatID: Int64, replyTo: ReplyTarget? = nil, topic: Int64? = nil) async throws {
        let clean = TextSafety.clean(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        try await send(td("inputMessageText", [
            "text": TDObject.formattedText(clean),
            "link_preview_options": td("linkPreviewOptions", ["is_disabled": true])
        ]), to: chatID, replyTo: replyTo, topic: topic)
    }

    func botCommands(in chat: ChatSummary) async throws -> [BotCommand] {
        if chat.isGroup, !chat.isChannel {
            let info: TDObject
            if let id = chat.supergroupID, id > 0 {
                info = try await request(td("getSupergroupFullInfo", ["supergroup_id": id]))
            } else if let id = chat.basicGroupID, id > 0 {
                info = try await request(td("getBasicGroupFullInfo", ["basic_group_id": id]))
            } else { return [] }
            try Task.checkCancellation()
            var result = [BotCommand]()
            var seen = Set<String>()
            for bot in info.objects("bot_commands") {
                guard let user = people[bot.int("bot_user_id")], user.isBot, let handle = user.username,
                      TelegramLink("@" + handle) == .chat(handle) else { continue }
                for raw in bot.objects("commands") {
                    guard var command = BotCommand(raw) else { continue }
                    command.text += "@" + handle
                    if seen.insert(command.text).inserted { result.append(command) }
                    if result.count >= 200 { return result }
                }
            }
            return result
        }
        guard chat.type == "chatTypePrivate", chat.peerID > 0 else { return [] }
        if people[chat.peerID] == nil {
            let user = try await request(td("getUser", ["user_id": chat.peerID]))
            try Task.checkCancellation()
            if user.int("id") == chat.peerID { rememberUser(user) }
        }
        guard people[chat.peerID]?.isBot == true else { return [] }
        let info = try await request(td("getUserFullInfo", ["user_id": chat.peerID]))
        try Task.checkCancellation()
        var seen = Set<String>()
        var commands = info.object("bot_info").objects("commands").compactMap(BotCommand.init)
            .filter { seen.insert($0.text).inserted }
        if !seen.contains("/start") { commands.insert(.start, at: 0) }
        return commands
    }

    func replyKeyboard(in chat: ChatSummary) async throws -> BotKeyboard? {
        guard let id = (chats[chat.id] ?? chat).replyKeyboardMessageID else { return nil }
        if let message = messages.first(where: { $0.chatID == chat.id && $0.id == id }) {
            return message.botKeyboard
        }
        let raw = try await request(td("getMessage", ["chat_id": chat.id, "message_id": id]))
        try Task.checkCancellation()
        guard raw.int("chat_id") == chat.id, raw.int("id") == id,
              chats[chat.id]?.replyKeyboardMessageID == id else { return nil }
        let keyboard = BotKeyboard(raw.object("reply_markup"))
        return keyboard?.isInline == false ? keyboard : nil
    }

    func pressBotButton(_ button: BotButton, on message: ChatMessage) async throws -> String {
        guard currentChatID == message.chatID, !message.ephemeral, !message.pending, !message.failed,
              case let .callback(data) = button.action,
              let keyboard = messages.first(where: { $0.id == message.id && $0.chatID == message.chatID })?.botKeyboard,
              keyboard.isInline, keyboard.rows.contains(where: { $0.contains(button) }) else {
            throw ClientError.unavailable
        }
        let answer = try await request(td("getCallbackQueryAnswer", [
            "chat_id": message.chatID, "message_id": message.id,
            "payload": td("callbackQueryPayloadData", ["data": data])
        ]))
        returnOfflineIfNeeded()
        return TextSafety.clean(answer.string("text"))
    }

    func copy(_ message: ChatMessage, to chatID: Int64) async throws {
        guard message.canArchive else { throw ClientError.protectedContent }
        try await sendText(message.displayText, to: chatID)
    }

    func clearTransientCaches() {
        pendingPrefetch = nil
        recentExpiry?.cancel()
        recent = RecentPages()
        clearAvatars()
        for (fileID, task) in thumbnailTasks {
            task.cancel()
            post(td("cancelDownloadFile", ["file_id": fileID, "only_if_pending": false]))
        }
        thumbnailTasks.removeAll()
        thumbnails.removeAllObjects()
    }

    func thumbnail(_ item: MessageThumbnail, chatID: Int64) async -> CGImage? {
        let id = item.fileID
        let key = NSNumber(value: id)
        while !Task.isCancelled, preferences.showThumbnails, currentChatID == chatID,
              isConnectedForUI, isReady, let session = client {
            if id > 0, let image = thumbnails.object(forKey: key) { return image }
            if id == 0 || ProcessInfo.processInfo.isLowPowerModeEnabled {
                guard let embedded = item.embedded else { return nil }
                return try? await MediaSafety.thumbnail(embedded)
            }
            if let task = thumbnailTasks[id] { return await task.value }
            if thumbnailTasks.count >= 2, let pending = thumbnailTasks.values.first {
                _ = await pending.value
                continue
            }
            let task = Task<CGImage?, Never> {
                defer {
                    if client == session { post(td("deleteFile", ["file_id": id])) }
                    if !Task.isCancelled { thumbnailTasks[id] = nil }
                }
                do {
                    try Task.checkCancellation()
                    let file = try await request(td("downloadFile", [
                        "file_id": id, "priority": 2, "offset": 0, "limit": MessageThumbnail.limit + 1, "synchronous": true
                    ]), seconds: 15)
                    try Task.checkCancellation()
                    let url = try item.checkedFile(file, database: tdDB, media: tdFiles)
                    let image = try await MediaSafety.thumbnail(file: url)
                    try Task.checkCancellation()
                    guard client == session, currentChatID == chatID else { return nil }
                    thumbnails.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
                    return image
                } catch {
                    guard !Task.isCancelled, let embedded = item.embedded else { return nil }
                    return try? await MediaSafety.thumbnail(embedded)
                }
            }
            thumbnailTasks[id] = task
            return await task.value
        }
        return nil
    }

    private func clearAvatars() {
        for task in avatarDownloads.values { task.cancel() }
        avatarDownloads.removeAll()
        avatars.removeAllObjects()
    }

    func avatar(_ photo: AvatarPhoto) async -> CGImage? {
        guard preferences.avatars else { return nil }
        let id = photo.fileID
        let key = NSNumber(value: id)
        while !Task.isCancelled, isConnectedForUI, isReady, let session = client {
            if let cached = avatars.object(forKey: key) { return cached }
            if let existing = avatarDownloads[id] { return await existing.value }
            if avatarDownloads.count >= 4, let pending = avatarDownloads.values.first {
                _ = await pending.value
                continue
            }
            let task = Task<CGImage?, Never> {
                defer {
                    if client == session {
                        post(td("cancelDownloadFile", ["file_id": id, "only_if_pending": false]))
                        post(td("deleteFile", ["file_id": id]))
                    }
                    if !Task.isCancelled { avatarDownloads[id] = nil }
                }
                do {
                    let file = try await request(td("downloadFile", [
                        "file_id": id, "priority": 2, "offset": 0, "limit": AvatarPhoto.byteLimit + 1, "synchronous": true
                    ]), seconds: 20)
                    try Task.checkCancellation()
                    let url = try photo.checkedFile(file, database: tdDB, media: tdFiles)
                    let bitmap = try await MediaSafety.photo(url, avatar: true)
                    try Task.checkCancellation()
                    guard client == session else { return nil }
                    avatars.setObject(bitmap, forKey: key, cost: bitmap.bytesPerRow * bitmap.height)
                    return bitmap
                } catch { return nil }
            }
            avatarDownloads[id] = task
            return await task.value
        }
        return nil
    }

    func downloadMedia(_ media: DisplayMedia) async throws -> URL {
        let command = td("downloadFile", [
            "file_id": media.fileID, "priority": 16, "offset": 0, "limit": media.byteLimit + 1, "synchronous": true
        ])
        return try await withTaskCancellationHandler {
            let file = try await request(command, seconds: 90)
            try Task.checkCancellation()
            return try media.checkedFile(file, database: tdDB, media: tdFiles)
        } onCancel: { [weak self] in
            Task { @MainActor in
                self?.post(td("cancelDownloadFile", ["file_id": media.fileID, "only_if_pending": false]))
            }
        }
    }

    func releaseMedia(_ media: DisplayMedia) {
        post(td("cancelDownloadFile", ["file_id": media.fileID, "only_if_pending": false]))
        post(td("deleteFile", ["file_id": media.fileID]))
    }

    func privacyRules(_ setting: TelegramPrivacySetting) async throws -> [TelegramPrivacyRule] {
        let raw = try await request(td("getUserPrivacySettingRules", ["setting": setting.key]))
        return raw.objects("rules").map(TelegramPrivacyRule.init)
    }

    func setPrivacyRules(_ rules: [TelegramPrivacyRule], for setting: TelegramPrivacySetting) async throws {
        _ = try await request(td("setUserPrivacySettingRules", [
            "setting": setting.key, "rules": td("userPrivacySettingRules", ["rules": rules.map(\.request)])
        ]))
    }

    func readDatePrivacy() async throws -> Bool {
        try await request(td("getReadDatePrivacySettings")).bool("show_read_date")
    }

    func setReadDatePrivacy(_ value: Bool) async throws {
        _ = try await request(td("setReadDatePrivacySettings", [
            "settings": td("readDatePrivacySettings", ["show_read_date": value])
        ]))
    }

    func newChatPrivacy() async throws -> (allowUnknown: Bool, stars: Int64) {
        let raw = try await request(td("getNewChatPrivacySettings"))
        return (raw.bool("allow_new_chats_from_unknown_users"), raw.int("incoming_paid_message_star_count"))
    }

    func setNewChatPrivacy(allowUnknown: Bool, stars: Int64) async throws {
        _ = try await request(td("setNewChatPrivacySettings", ["settings": td("newChatPrivacySettings", [
            "allow_new_chats_from_unknown_users": allowUnknown,
            "incoming_paid_message_star_count": stars
        ])]))
    }

    func defaultDeleteDays() async throws -> Int {
        Int(try await request(td("getDefaultMessageAutoDeleteTime")).int("time") / 86_400)
    }

    func setDefaultDeleteDays(_ days: Int) async throws {
        _ = try await request(td("setDefaultMessageAutoDeleteTime", [
            "message_auto_delete_time": td("messageAutoDeleteTime", ["time": days * 86_400])
        ]))
    }

    func inactivityDays() async throws -> Int {
        Int(try await request(td("getAccountTtl")).int("days"))
    }

    func setInactivityDays(_ days: Int) async throws {
        _ = try await request(td("setAccountTtl", ["ttl": td("accountTtl", ["days": days])]))
    }

    func connections(websites: Bool) async throws -> [PrivacyConnection] {
        let raw = try await request(td(websites ? "getConnectedWebsites" : "getActiveSessions"))
        return raw.objects(websites ? "websites" : "sessions").compactMap(PrivacyConnection.init)
    }

    func removeConnection(_ connection: PrivacyConnection, website: Bool) async throws {
        guard !connection.current else { throw ClientError.unavailable }
        _ = try await request(td(website ? "disconnectWebsite" : "terminateSession", [
            (website ? "website_id" : "session_id"): connection.id
        ]))
    }

    func loginPasskeys() async throws -> [LoginPasskey] {
        try await request(td("getLoginPasskeys")).objects("passkeys").compactMap(LoginPasskey.init)
    }

    func removeLoginPasskey(_ passkey: LoginPasskey) async throws {
        _ = try await request(td("removeLoginPasskey", ["passkey_id": passkey.id]))
    }

    func terminateOtherSessions() async throws {
        _ = try await request(td("terminateAllOtherSessions"))
    }

    func blockedSenders(stories: Bool, offset: Int) async throws -> ([PrivacySender], Int64) {
        let raw = try await request(td("getBlockedMessageSenders", [
            "block_list": td(stories ? "blockListStories" : "blockListMain"), "offset": offset, "limit": 50
        ]))
        return (raw.objects("senders").compactMap(PrivacySender.init), raw.int("total_count"))
    }

    func setBlocked(_ sender: PrivacySender, stories: Bool, blocked: Bool) async throws {
        var params: TDObject = ["sender_id": sender.request]
        if blocked { params["block_list"] = td(stories ? "blockListStories" : "blockListMain") }
        _ = try await request(td("setMessageSenderBlockList", params))
    }

    func archivePrivacy() async throws -> ArchivePrivacySettings {
        try await ArchivePrivacySettings(request(td("getArchiveChatListSettings")))
    }

    func setArchivePrivacy(_ archive: ArchivePrivacySettings) async throws {
        _ = try await request(td("setArchiveChatListSettings", ["settings": archive.request]))
    }

    func passwordState() async throws -> TelegramPasswordState {
        try await TelegramPasswordState(request(td("getPasswordState")))
    }

    func changePassword(old: String, new: String, hint: String, email: String) async throws -> TelegramPasswordState {
        try await TelegramPasswordState(request(td("setPassword", [
            "old_password": old, "new_password": new, "new_hint": hint,
            "set_recovery_email_address": !email.isEmpty, "new_recovery_email_address": email
        ])))
    }

    func confirmRecoveryEmail(_ code: String) async throws -> TelegramPasswordState {
        try await TelegramPasswordState(request(td("checkRecoveryEmailAddressCode", ["code": code])))
    }

    private func start() {
        guard client == nil, !closeInProgress, !eraseOnClose, !sessionEnded else { return }
        authorization = "starting"
        connection = ""
        legacyProxyEnabled = false
        proxyTimedOut = false
        transportReady = false
        error = nil
        client = TDTransport.shared.connect { [weak self] object in self?.update(object) }
        // TDLib emits its configuration state after the first request.
        post(td("getAuthorizationState"))
        setNetwork(false)
    }

    private func configure() {
        var parameters = settings.device.parameters
        parameters.merge([
            "api_id": credentials.id, "api_hash": credentials.hash,
            "database_directory": tdDB.path, "files_directory": tdFiles.path,
            "database_encryption_key": key.base64EncodedString(),
            "use_file_database": true, "use_chat_info_database": true,
            "use_message_database": true, "use_secret_chats": false,
            "use_test_dc": false
        ]) { _, new in new }
        let safeOptions: [(String, Any)] = [
            ("disable_animated_emoji", true),
            ("disable_network_statistics", true),
            ("ignore_file_names", true),
            ("ignore_inline_thumbnails", true),
            ("use_pfs", true),
            ("use_storage_optimizer", true),
            // This option is in KiB. optimizeStorage.size and downloadFile.limit use bytes.
            ("storage_max_files_size", 8 * 1024),
            ("storage_max_file_count", 32),
            ("storage_immunity_delay", 120),
            ("storage_max_time_from_last_access", 3600),
            ("xgram_proxy_only", proxy != nil)
        ]
        for (name, value) in safeOptions { setOption(name, value) }
        guard let client else { return }
        let proxy = self.proxy
        Task { [weak self] in
            do {
                let transport = TDTransport.shared
                _ = try await transport.ask(client, td("setTdlibParameters", parameters))
                guard let self, self.client == client, !self.closeInProgress else { return }
                let usesLegacyProxy = try await self.configureProxy(proxy, on: client)
                guard self.client == client, !self.closeInProgress else { return }
                self.legacyProxyEnabled = usesLegacyProxy
                self.transportReady = true
                self.setNetwork(self.isConnectedForUI)
                self.updateProxyStatusTimer()
                if self.isReady { self.prepareAuthorizedAccount() }
            } catch {
                if let self, self.client == client, !self.closeInProgress {
                    if proxy != nil { self.proxyTimedOut = true }
                    self.error = proxy == nil ? error.localizedDescription : ClientError.proxyUnavailable.localizedDescription
                }
            }
        }
    }

    private func configureProxy(_ proxy: MTProtoProxy?, on client: Int32) async throws -> Bool {
        let transport = TDTransport.shared
        var currentProxyID: Int64?
        if let proxy {
            let policy = try await transport.ask(client, td("getOption", ["name": "xgram_proxy_only_enforced"]))
            guard policy.type == "optionValueBoolean", policy.bool("value") else { throw ClientError.proxyUnavailable }
            let added = try await transport.ask(client, proxy.addRequest)
            guard added.type == "addedProxy", added.bool("is_enabled"), added.int("id") > 0 else {
                throw ClientError.proxyUnavailable
            }
            currentProxyID = added.int("id")
        }
        let saved = try await transport.ask(client, td("getProxies"))
        let entries = saved.objects("proxies")
        for entry in entries where entry.string("comment") == MTProtoProxy.managedComment &&
            entry.int("id") != currentProxyID {
            _ = try await transport.ask(client, td("removeProxy", ["proxy_id": entry.int("id")]))
        }
        if let currentProxyID {
            guard entries.contains(where: { $0.int("id") == currentProxyID && $0.bool("is_enabled") }) else {
                throw ClientError.proxyUnavailable
            }
        }
        return proxy == nil && entries.contains { $0.string("comment") != MTProtoProxy.managedComment && $0.bool("is_enabled") }
    }

    private func updateProxyStatusTimer() {
        guard !sessionEnded, proxy != nil, isConnectedForUI,
              !transportReady || connection != "connectionStateReady" || closeInProgress else {
            proxyStatusTask?.cancel()
            proxyStatusTask = nil
            proxyTimedOut = false
            return
        }
        guard proxyStatusTask == nil, !proxyTimedOut else { return }
        proxyStatusTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) }
            catch { return }
            self?.proxyStatusTask = nil
            self?.proxyTimedOut = true
        }
    }

    private func prepareAuthorizedAccount() {
        guard isReady, isConnectedForUI else { return }
        setOption("online", false)
        if !didCleanMedia {
            didCleanMedia = true
            // Clear abandoned downloads once, keeping a grace period for in-flight work.
            post(td("optimizeStorage", [
                "size": 0, "ttl": 0, "count": 0, "immunity_delay": 180, "chat_limit": 0,
                "file_types": ["fileTypePhoto", "fileTypeVideo", "fileTypePhotoStory",
                               "fileTypeVideoStory", "fileTypeProfilePhoto"].map { td($0) }
            ]))
        }
        if needsSessionCheck {
            needsSessionCheck = false
            Task { [weak self] in
                guard let self, let session = try? await currentSession(), isReady else { return }
                let fresh = session.loginDate.map { abs($0.timeIntervalSinceNow) < 300 } ?? false
                if session.unconfirmed || (fresh && session.platformMismatch) {
                    var note = "Проверьте этот вход в разделе «Устройства» на уже авторизованном устройстве."
                    if session.unconfirmed { note += " На момент проверки вход ещё не подтверждён." }
                    if session.platformMismatch {
                        note += " Telegram указал Android для входа с \(ClientPlatform.device). Проверьте платформу зарегистрированного приложения на my.telegram.org."
                    }
                    error = note
                }
            }
        }
        guard me == nil, profileRequest == nil else { return }
        let token = UUID()
        profileRequest = token
        Task { [weak self] in
            guard let self else { return }
            defer { if profileRequest == token { profileRequest = nil } }
            guard let user = try? await self.request(td("getMe")), self.isReady, profileRequest == token else { return }
            self.myUserID = user.int("id")
            self.rememberUser(user)
        }
    }

    private func close() {
        guard client != nil, !closeInProgress else { return }
        closeInProgress = true
        offlineTask?.cancel()
        offlineTask = nil
        history.flushPending()
        drafts.flush()
        post(td("close"))
    }

    private func setOption(_ name: String, _ value: Any) {
        let kind = value is Bool ? "optionValueBoolean" : "optionValueInteger"
        post(td("setOption", ["name": name, "value": td(kind, ["value": value])]))
    }

    private func setNetwork(_ available: Bool) {
        post(td("setNetworkType", ["type": td(available ? "networkTypeOther" : "networkTypeNone")]))
    }

    private func returnOfflineIfNeeded() {
        offlineTask?.cancel()
        offlineTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) }
            catch { return }
            guard let self, self.isReady, self.isConnectedForUI else { return }
            self.setOption("online", false)
        }
    }

    private func storyFields(_ story: StoryKey) -> TDObject {
        ["story_poster_chat_id": story.chatID, "story_id": story.storyID]
    }

    private func send(_ content: TDObject, to chatID: Int64, replyTo: ReplyTarget? = nil, topic: Int64? = nil) async throws {
        guard chats[chatID]?.isSecret == false else { throw ClientError.protectedContent }
        var fields: TDObject = ["chat_id": chatID, "input_message_content": content]
        let destination = try ForumTopic.destination(chat: chatID, topic: topic, reply: replyTo)
        fields.merge(destination) { _, value in value }
        if let replyTo {
            do {
                let properties = try await request(td("getMessageProperties", [
                    "chat_id": chatID, "message_id": replyTo.messageID
                ]))
                guard properties.bool("can_be_replied") else { throw ClientError.replyUnavailable }
            } catch let error as TelegramError where error.code == 404 || error.token == "MESSAGE_ID_INVALID" {
                throw ClientError.replyUnavailable
            }
        }
        if let topic {
            guard currentChatID == chatID, currentTopicID == topic else { throw ClientError.unavailable }
        }
        let raw = try await request(td("sendMessage", fields))
        let message = ChatMessage(raw, chat: chats[chatID])
        if message.chatID == currentChatID && !awayFromLatest { merge([message]) }
        if let room = chats[chatID], archives(room) { history.ingest([message], chat: room) }
        if message.failed {
            throw TelegramError(raw.object("sending_state").object("error"))
        }
        returnOfflineIfNeeded()
    }

    private func request(_ body: TDObject, seconds: Int = 25) async throws -> TDObject {
        guard let client, !sessionEnded, isConnectedForUI, transportReady, !closeInProgress else {
            throw ClientError.unavailable
        }
        return try await TDTransport.shared.ask(client, body, seconds: seconds)
    }

    private func post(_ body: TDObject) {
        if let client { TDTransport.shared.post(client, body) }
    }

    private func merge(_ incoming: [ChatMessage], loadingOlder: Bool = false) {
        guard let currentChatID, !incoming.isEmpty else { return }
        let visible = currentTopicID.map { id in incoming.filter { $0.topic?.forumID == id } } ?? incoming
        guard !visible.isEmpty else { return }
        let trimmed = HistoryPage.merge(visible, into: &messages, chatID: currentChatID, older: loadingOlder)
        if trimmed && loadingOlder { awayFromLatest = true }
        if trimmed && !loadingOlder { hasOlder = true }
    }

    func update(_ object: TDObject) {
        let chat = object.int("chat_id")
        switch object.type {
        case "error":
            guard !eraseOnClose, let reason = SessionDiagnostics.knownCode(object.string("message")) else { return }
            sessionErrorCode = reason
            if sessionEnded, settings.lastDisconnect?.code == nil {
                settings.lastDisconnect?.code = reason
                try? LocalVault.save(settings, name: "settings.\(id.uuidString)")
            }
        case "updateAuthorizationState":
            onAuthorization(object.object("authorization_state"))
        case "updateConnectionState":
            connection = object.object("state").type
            updateProxyStatusTimer()
        case "updateNewChat":
            let value = ChatSummary(object.object("chat"))
            if !value.isSecret {
                chats[value.id] = value
                let last = object.object("chat").object("last_message")
                if !last.isEmpty, archives(value) { history.enqueue(ChatMessage(last, chat: value), chat: value) }
            }
        case "updateForumTopicInfo":
            let room = object.object("info").int("chat_id")
            if let group = chats[room]?.supergroupID { forumGroups.insert(group) }
        case "updateChatPhoto":
            chats[chat]?.avatar = AvatarPhoto(object.object("photo"))
        case "updateSavedMessagesTopic":
            savedTopics.update(object.object("topic"))
        case "updateSupergroup":
            let group = object.object("supergroup")
            if group.bool("is_forum") { forumGroups.insert(group.int("id")) }
            else { forumGroups.remove(group.int("id")) }
            let handles = group.object("usernames")["active_usernames"] as? [String]
            groupHandles[group.int("id")] = handles?.first.map(TextSafety.clean)
        case "updateChatViewAsTopics":
            chats[chat]?.viewAsTopics = object.bool("view_as_topics")
        case "updateChatNotificationSettings":
            chats[chat]?.updateMute(object.object("notification_settings"))
        case "updateSpeechRecognitionTrial":
            trial = SpeechTrial(object)
        case "updateChatTitle":
            chats[chat]?.title = TextSafety.clean(object.string("title"))
        case "updateChatPosition":
            chats[chat]?.setPosition(object.object("position"))
        case "updateChatAddedToList", "updateChatRemovedFromList":
            if object.type == "updateChatRemovedFromList", object.object("chat_list").type == "chatListMain" {
                chats[chat]?.order = 0
            }
            if object.object("chat_list").type == "chatListArchive" {
                chats[chat]?.listedInArchive = object.type == "updateChatAddedToList"
            }
        case "updateChatReadInbox":
            chats[chat]?.unread = object.int("unread_count")
            chats[chat]?.lastReadInbox = object.int("last_read_inbox_message_id")
            if let room = chats[chat] { history.inboxChanged(room) }
        case "updateChatReadOutbox":
            chats[chat]?.lastReadOutbox = object.int("last_read_outbox_message_id")
        case "updateChatReplyMarkup":
            let id = object.object("reply_markup_message").int("id")
            chats[chat]?.replyKeyboardMessageID = id > 0 ? id : nil
        case "updateChatIsMarkedAsUnread":
            chats[chat]?.markedUnread = object.bool("is_marked_as_unread")
        case "updateChatHasProtectedContent":
            invalidatePage(chat)
            chats[chat]?.protectedContent = object.bool("has_protected_content")
        case "updateChatMessageAutoDeleteTime":
            invalidatePage(chat)
            let ttl = object.int("message_auto_delete_time")
            chats[chat]?.autoDelete = ttl
            if ttl > 0 {
                history.flushPending()
                if chat == currentChatID {
                    historyRequest = nil
                    for index in messages.indices {
                        messages[index].autoDeleting = true
                        messages[index].allowsLinks = false
                        messages[index].botKeyboard = nil
                    }
                }
            }
        case "updateChatLastMessage":
            invalidatePage(chat)
            guard var summary = chats[chat] else { return }
            summary.order = 0
            summary.archivedOrder = 0
            for position in object.objects("positions") { summary.setPosition(position) }
            let value = object.object("last_message")
            summary.lastDate = value.isEmpty ? nil : value.int("date")
            summary.lastID = value.isEmpty ? nil : value.int("id")
            if value.isEmpty { history.flushPending() }
            let last = value.isEmpty ? nil : ChatMessage(value, chat: summary)
            summary.preview = last?.preview ?? ""
            if let last, archives(summary) { history.enqueue(last, chat: summary) }
            chats[chat] = summary
        case "updateNewMessage", "updateMessageSendSucceeded", "updateMessageSendFailed":
            let raw = object.object("message")
            guard let summary = chats[raw.int("chat_id")] else { return }
            var message = ChatMessage(raw, chat: summary)
            if object.type == "updateMessageSendFailed" {
                message.failureDescription = TelegramError(object.object("error")).errorDescription
            }
            if let index = messages.firstIndex(where: { $0.id == object.int("old_message_id") && $0.chatID == message.chatID }) {
                messages.remove(at: index)
            }
            invalidatePage(message.chatID)
            if message.chatID == currentChatID && !awayFromLatest { merge([message]) }
            if archives(summary) { history.ingest([message], chat: summary) }
            if object.type == "updateMessageSendFailed", message.chatID != currentChatID {
                error = message.failureDescription
            } else if object.type == "updateMessageSendSucceeded" {
                returnOfflineIfNeeded()
            }
        case "updateMessageInteractionInfo":
            invalidatePage(chat)
            if chat == currentChatID, let index = messages.firstIndex(where: { $0.id == object.int("message_id") }) {
                messages[index].reactions = BasicReaction.counts(object.object("interaction_info"))
            }
        case "updateMessageContent", "updateMessageEdited":
            invalidatePage(chat)
            let id = object.int("message_id")
            let content = object.object("new_content")
            let edit = object.type == "updateMessageEdited" ? object.int("edit_date") : nil
            if chat == currentChatID, let index = messages.firstIndex(where: { $0.id == id }) {
                if let edit {
                    messages[index].edit = max(messages[index].edit, edit)
                    messages[index].botKeyboard = messages[index].temporary ? nil : BotKeyboard(object.object("reply_markup"))
                } else { messages[index].apply(content) }
            }
            if chats[chat]?.autoDelete ?? 0 == 0, archiveSettings.includes(chat) { history.edited(chat: chat, id: id, content: content, edit: edit) }
        case "updateDeleteMessages":
            invalidatePage(chat)
            let ids = object.ids("message_ids")
            if object.bool("from_cache") { return }
            if chat == currentChatID || chat == myUserID {
                removal = RemovedMessages(chat: chat, ids: Set(ids))
            }
            if chat == currentChatID {
                historyRequest = nil
                let deleted = Set(ids)
                messages.removeAll { deleted.contains($0.id) }
            }
            if archiveSettings.includes(chat) && object.bool("is_permanent") { history.deleted(chat: chat, ids: ids) }
        case "updateChatActiveStories":
            let story = ActiveStories(object.object("active_stories"))
            if story.order == 0 || story.stories.isEmpty { activeStories.removeValue(forKey: story.id) }
            else { activeStories[story.id] = story }
        case "updateUserStatus":
            people[object.int("user_id")]?.updateStatus(object.object("status"))
        case "updateUser":
            rememberUser(object.object("user"))
        case "updateUserFullInfo":
            if object.int("user_id") == myUserID {
                bio = object.object("user_full_info").object("bio").plainText
            }
        case "updateOption":
            if object.string("name") == "my_id" {
                myUserID = object.object("value").int("value")
                displayName = me?.name ?? displayName
            }
        default:
            break
        }
    }

    private func rememberUser(_ user: TDObject) {
        let item = TelegramUser(user)
        guard item.id > 0 else { return }
        if people[item.id] != item { people[item.id] = item }
        if item.id == myUserID {
            displayName = item.name
            if settings.lastName != item.name || settings.lastHandle != item.username {
                settings.lastName = item.name
                settings.lastHandle = item.username
                try? LocalVault.save(settings, name: "settings.\(id.uuidString)")
            }
        }
        if didLoadContacts {
            if item.isContact && !contactIDs.contains(item.id) { contactIDs.insert(item.id) }
            if !item.isContact && contactIDs.contains(item.id) { contactIDs.remove(item.id) }
        }
    }

    private func onAuthorization(_ state: TDObject) {
        authorization = state.type
        authorizationDetail = ""
        switch state.type {
        case "authorizationStateWaitTdlibParameters":
            configure()
        case "authorizationStateWaitPassword":
            authorizationDetail = state.string("password_hint")
        case "authorizationStateWaitOtherDeviceConfirmation":
            authorizationDetail = state.string("link")
        case "authorizationStateReady":
            needsSessionCheck = true
            prepareAuthorizedAccount()
        case "authorizationStateLoggingOut":
            guard !eraseOnClose, !sessionEnded else { break }
            var update = settings
            update.sessionEnded = true
            update.lastDisconnect = SessionDiagnostics(previous: lastSessionCheck, loginDate: loginDate, code: sessionErrorCode)
            update.lastDisconnect?.disconnectedAt = Date()
            settings = update
            try? LocalVault.save(update, name: "settings.\(id.uuidString)")
            isRestarting = false
            history.flushPending()
            drafts.flush()
            updateProxyStatusTimer()
        case "authorizationStateClosed":
            clearTransientCaches()
            groupHandles = [:]
            loginDate = nil
            lastSessionCheck = nil
            sessionErrorCode = nil
            profileRequest = nil
            client = nil
            closeInProgress = false
            transportReady = false
            connection = ""
            currentChatID = nil
            currentTopicID = nil
            forumGroups = []
            savedTopics = SavedTopicIndex()
            removal = nil
            historyRequest = nil
            messages = []
            chats = [:]
            people = [:]
            contactIDs = []
            bio = ""
            activeStories = [:]
            mainPages = ChatListPager()
            archivePages = ChatListPager()
            didLoadContacts = false
            if eraseOnClose { onErase(id) }
            else if isRestarting && isConnectedForUI { start() }
            else if !isConnectedForUI { onIdle?() }
            isRestarting = false
        default:
            break
        }
    }

    enum LoginError: LocalizedError {
        case invalidPhone, invalidUsername
        var errorDescription: String? {
            switch self {
            case .invalidPhone: "Введите номер в международном формате, начиная с +."
            case .invalidUsername: "Введите имя Telegram, например @username."
            }
        }
    }
}


extension TelegramAccount {
    func changePreferences(_ change: (inout ChatPreferences) -> Void) throws {
        guard !preferencesUnreadable else { throw VaultError.storage }
        var copy = preferences
        change(&copy)
        guard copy != preferences else { return }
        try LocalVault.saveSealed(copy, in: preferencesFile, key: key)
        if (!copy.showThumbnails && preferences.showThumbnails) || (!copy.avatars && preferences.avatars) || (!copy.preload && preferences.preload) { clearTransientCaches() }
        preferences = copy
    }

    func restorePins() async {
        for id in preferences.pins where chats[id] == nil {
            guard isReady, !Task.isCancelled else { break }
            _ = try? await chatDetails(id)
        }
    }

    func moveChat(_ chat: ChatSummary) async throws {
        guard let live = chats[chat.id], live.isListed, live.inArchive == chat.inArchive else { throw ActionIssue.stale }
        let type = chat.inArchive ? "chatListMain" : "chatListArchive"
        let lists = try await request(td("getChatListsToAddChat", ["chat_id": chat.id]))
        guard lists.objects("chat_lists").contains(where: { $0.type == type }) else { throw ActionIssue.forbidden }
        _ = try await request(td("addChatToList", ["chat_id": chat.id, "chat_list": td(type)]))
        chats[chat.id]?.listedInArchive = !chat.inArchive
    }

    func muteChat(_ chat: ChatSummary, muted: Bool) async throws {
        let fresh = try await request(td("getChat", ["chat_id": chat.id]))
        guard fresh.int("id") == chat.id else { throw ActionIssue.stale }
        var options = fresh.object("notification_settings")
        guard options.type == "chatNotificationSettings" else { throw ClientError.invalidResponse }
        options["use_default_mute_for"] = false
        options["mute_for"] = muted ? Int32.max : 0
        _ = try await request(td("setChatNotificationSettings", ["chat_id": chat.id, "notification_settings": options]))
        chats[chat.id]?.updateMute(options)
    }

    func planRemoval(_ target: Removal.Target, chat: ChatSummary) async throws -> Removal {
        guard let live = chats[chat.id], !live.isSecret, live.type == chat.type else { throw ActionIssue.stale }
        var rights = [TDObject]()
        switch target {
        case .messages(let ids):
            guard currentChatID == live.id, (1...100).contains(ids.count) else { throw ActionIssue.stale }
            let available = Set(messages.filter { $0.chatID == live.id && !$0.pending }.map(\.id))
            for id in ids {
                guard available.contains(id), currentChatID == live.id else { throw ActionIssue.missingMessage }
                rights.append(try await request(td("getMessageProperties", ["chat_id": live.id, "message_id": id])))
            }
        case .chat, .clear, .leave:
            let raw = try await request(td("getChat", ["chat_id": live.id]))
            guard raw.int("id") == live.id, ChatSummary(raw).type == live.type else { throw ActionIssue.stale }
            rights = [raw]
        }
        try Task.checkCancellation()
        return try Removal(chat: live, target: target, rights: rights)
    }

    func performRemoval(_ plan: Removal, revoke: Bool) async throws {
        let id = plan.chatID
        guard let chat = chats[id] else { throw ActionIssue.stale }
        _ = try plan.request(revoke: revoke)
        let fresh = try await planRemoval(plan.target, chat: chat)
        guard fresh.title == plan.title else { throw ActionIssue.stale }
        let archiveBoundary = plan.target == .clear || plan.target == .chat ? try history.lastRow(in: id) : nil
        let result = try await request(fresh.request(revoke: revoke))
        guard result.type == "ok" else { throw ClientError.invalidResponse }
        invalidatePage(id)
        if currentChatID == id { historyRequest = nil }
        do {
            switch plan.target {
            case .messages(let ids):
                let deleted = Set(ids)
                if currentChatID == id { messages.removeAll { deleted.contains($0.id) } }
                history.deleted(chat: id, ids: ids)
            case .chat, .clear, .leave:
                if currentChatID == id {
                    messages = []
                    hasOlder = false
                    awayFromLatest = false
                }
                if plan.target != .clear {
                    chats[id]?.order = 0
                    chats[id]?.archivedOrder = 0
                    chats[id]?.listedInArchive = false
                }
                if plan.target != .leave {
                    chats[id]?.preview = ""
                    chats[id]?.lastDate = nil
                    chats[id]?.lastID = nil
                    chats[id]?.unread = 0
                    drafts.clear(chatID: id)
                    if let archiveBoundary { try history.markRemoved(in: id, through: archiveBoundary) }
                }
                if plan.target != .clear { try changePreferences { $0.pin(id, enabled: false) } }
                if drafts.hasStorageError { throw ActionIssue.localCleanup }
            }
        } catch { throw ActionIssue.localCleanup }
    }

    func transcribe(_ message: ChatMessage) async throws {
        guard let note = message.voice, !note.pending, note.transcript == nil, !message.temporary,
              !message.pending, !message.failed, currentChatID == message.chatID,
              let chat = chats[message.chatID], !chat.isSecret, !chat.protectedContent, chat.autoDelete == 0
        else { throw ActionIssue.forbidden }
        let fields: TDObject = ["chat_id": message.chatID, "message_id": message.id]
        let properties = try await request(td("getMessageProperties", fields))
        guard properties.bool("can_recognize_speech"),
              !properties.bool("has_protected_content_by_other_user"),
              !properties.bool("has_protected_content_by_current_user") else { throw ActionIssue.speechUnavailable }
        try Task.checkCancellation()
        guard currentChatID == chat.id, chats[chat.id]?.autoDelete == 0, chats[chat.id]?.protectedContent == false,
              messages.contains(where: { $0.id == message.id && $0.voice == note && !$0.ephemeral }) else { throw ActionIssue.stale }
        _ = try await request(td("recognizeSpeech", fields))
        // TDLib sends updateMessageContent asynchronously. Also cover an already cached result.
        if currentChatID == chat.id, let raw = try? await request(td("getMessage", fields)),
           raw.int("chat_id") == chat.id, raw.int("id") == message.id, currentChatID == chat.id,
           let index = messages.firstIndex(where: { $0.id == message.id && $0.voice == note && !$0.ephemeral }),
           let latest = ChatMessage(raw, chat: chats[chat.id]).voice, latest.fileID == note.fileID {
            messages[index].voice = latest
        }
    }

    func editText(_ original: ChatMessage, to input: String) async throws {
        let text = TextSafety.clean(input).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, original.canOfferEdit, original.chatID == currentChatID else { throw ActionIssue.noEdit }
        let properties = try await request(td("getMessageProperties", [
            "chat_id": original.chatID, "message_id": original.id
        ]))
        guard properties.bool("can_be_edited") else { throw ActionIssue.noEdit }
        guard currentChatID == original.chatID,
              messages.contains(where: { $0.id == original.id && $0.text == original.text && $0.edit == original.edit && $0.canOfferEdit })
        else { throw ActionIssue.missingMessage }
        let response = try await request(td("editMessageText", [
            "chat_id": original.chatID, "message_id": original.id,
            "input_message_content": td("inputMessageText", [
                "text": TDObject.formattedText(text), "link_preview_options": td("linkPreviewOptions", ["is_disabled": true])
            ])
        ]))
        guard response.type == "message", response.int("chat_id") == original.chatID,
              response.int("id") == original.id else { throw ClientError.invalidResponse }
        invalidatePage(original.chatID)
        let edited = ChatMessage(response, chat: chats[original.chatID])
        if let room = chats[original.chatID], archives(room) { history.ingest([edited], chat: room) }
        if original.chatID == currentChatID, messages.contains(where: { $0.id == original.id }) {
            merge([edited])
        }
        returnOfflineIfNeeded()
    }

    func setAvatar(_ avatar: PreparedAvatar) async throws {
        guard isReady, myUserID != 0, avatar.jpeg.count <= 4 * 1_048_576 else { throw ClientError.unavailable }
        let folder = try LocalVault.protectedDirectory(MediaSafety.videoDirectory)
        let file = folder.appending(path: "\(UUID()).jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        try avatar.jpeg.write(to: file, options: LocalVault.writeOptions)
        let result = try await request(avatar.uploadRequest(file: file), seconds: 90)
        guard result.type == "ok" else { throw ClientError.invalidResponse }
        clearAvatars()
        try? await refreshProfile()
    }

    func saveProfile(_ form: ProfileForm, original: ProfileForm) async throws {
        guard let user = me, profileLoaded, ProfileForm(user: user, bio: bio) == original else { throw ActionIssue.stale }
        let changes = try form.changes(from: original, limit: bioLimit)
        var saved = 0
        do {
            for change in changes {
                try Task.checkCancellation()
                guard myUserID == user.id else { throw ActionIssue.stale }
                let result = try await request(change)
                guard result.type == "ok" else { throw ClientError.invalidResponse }
                saved += 1
            }
            try await refreshProfile()
        } catch {
            if saved > 0 {
                try? await refreshProfile()
                throw ActionIssue.incompleteProfile
            }
            throw error
        }
    }
}

extension ChatMessage {
    var canOfferEdit: Bool {
        outgoing && !pending && !failed && !ephemeral && id > 0 && contentType == "messageText" && botKeyboard == nil
    }
}

extension TelegramAccount {
    func profilePhotos(user: Int64, offset: Int) async throws -> TDObject {
        guard user > 0, offset >= 0 else { throw ClientError.invalidResponse }
        return try await request(td("getUserProfilePhotos", ["user_id": user, "offset": offset, "limit": 40]))
    }

    func portrait(_ photo: ProfilePicture) async throws -> CGImage {
        guard let client else { throw ClientError.unavailable }
        defer {
            if self.client == client { post(td("deleteFile", ["file_id": photo.fileID])) }
        }
        let raw = try await request(td("downloadFile", [
            "file_id": photo.fileID, "priority": 12, "offset": 0, "limit": ProfilePicture.maxBytes + 1, "synchronous": true
        ]), seconds: 30)
        try Task.checkCancellation()
        guard self.client == client else { throw ClientError.unavailable }
        let url = try photo.checkedFile(raw, database: tdDB, media: tdFiles)
        return try await MediaSafety.photo(url, avatar: false)
    }
}

extension TelegramAccount {
    func groupDetails(_ room: ChatSummary) async throws -> GroupDetails {
        if let id = room.supergroupID, id > 0 {
            return try await GroupDetails(request(td("getSupergroupFullInfo", ["supergroup_id": id])))
        }
        guard let id = room.basicGroupID, id > 0 else { throw ClientError.invalidResponse }
        return try await GroupDetails(request(td("getBasicGroupFullInfo", ["basic_group_id": id])))
    }

    func savedTopic(for group: Int64) async throws -> Int64? {
        // TDLib sends the actual topic IDs in updates, not in the load response.
        while savedTopics.topics[group] == nil && !savedTopics.exhausted {
            try Task.checkCancellation()
            guard currentChatID == group, isReady else { throw ActionIssue.stale }
            do {
                _ = try await request(td("loadSavedMessagesTopics", ["limit": 100]))
                try await Task.sleep(for: .milliseconds(90))
            } catch let error as TelegramError where error.code == 404 {
                savedTopics.exhausted = true
            }
        }
        return savedTopics.topics[group]
    }

    func sharedPage(_ section: SharedSection, in room: ChatSummary, cursor: Int64,
                    savedTopic: Int64? = nil) async throws -> SharedPage {
        try Task.checkCancellation()
        guard room.isGroup, currentChatID == room.id else { throw ActionIssue.stale }
        let raw: TDObject
        let live: ChatSummary
        if section == .saved {
            guard let savedTopic, savedTopic == savedTopics.topics[room.id], myUserID > 0 else { throw ActionIssue.stale }
            raw = try await request(td("getSavedMessagesTopicHistory", [
                "saved_messages_topic_id": savedTopic, "from_message_id": cursor, "offset": 0, "limit": 80
            ]))
            live = chats[myUserID] ?? ChatSummary(td("chat", ["id": myUserID, "type": td("chatTypePrivate", ["user_id": myUserID])]))
        } else {
            raw = try await request(section.request(chat: room.id, cursor: cursor))
            live = chats[room.id] ?? room
        }
        try Task.checkCancellation()
        guard currentChatID == room.id else { throw ActionIssue.stale }
        let page = try SharedPage(raw, room: live, cursor: cursor, savedFrom: section == .saved ? room.id : nil)
        if section != .saved, archives(live) {
            history.ingest(page.items.map(\.message), chat: live)
        }
        return page
    }
}
