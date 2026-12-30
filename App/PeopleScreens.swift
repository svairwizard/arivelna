import SwiftUI

struct ContactsScreen: View {
    let account: TelegramAccount
    var onChoose: ((ChatSummary) -> Void)? = nil
    @State private var search = ""
    @State private var mutualOnly = false
    @State private var loading = true
    @State private var openingUserID: Int64?
    @State private var openedChat: ChatSummary?
    @State private var error: String?

    private var contacts: [TelegramUser] {
        account.contactIDs.compactMap { account.people[$0] }
            .filter { user in
                user.id != account.myUserID && (!mutualOnly || user.isMutualContact) &&
                    (search.isEmpty || user.name.localizedCaseInsensitiveContains(search) ||
                        user.username?.localizedCaseInsensitiveContains(search.trimmingPrefix("@")) == true)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        List {
            Section {
                Picker("Контакты", selection: $mutualOnly) {
                    Text("Все").tag(false)
                    Text("Взаимные").tag(true)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Список из Telegram. Взаимность означает, что вы добавили друг друга.")
            }
            Section {
                ForEach(contacts) { user in
                    Button { open(user) } label: {
                        HStack(spacing: 12) {
                            AvatarView(account: account, title: user.name, photo: user.avatar)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(user.name).foregroundStyle(.primary)
                                if let mutuality = user.mutuality {
                                    Label(mutuality, systemImage: user.isMutualContact ? "person.2" : "person")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 4)
                            if openingUserID == user.id { ProgressView() }
                            else { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)
                    .disabled(openingUserID != nil)
                }
                if loading && contacts.isEmpty {
                    ProgressView().frame(maxWidth: .infinity)
                } else if contacts.isEmpty {
                    Text(search.isEmpty ? (mutualOnly ? "Взаимных контактов нет" : "Контактов пока нет") : "Контакты не найдены")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .screenBackground()
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
        .navigationTitle(onChoose == nil ? "Контакты" : "Новое сообщение")
        .inlineTitle()
        .searchable(text: $search, prompt: "Имя или @username")
        .autocorrectionDisabled().literalInput()
        .navigationDestination(item: $openedChat) { ChatScreen(account: account, initialChat: $0) }
        .task { await load(refresh: false) }
        .refreshable { await load(refresh: true) }
        .alert("Контакты", isPresented: isPresent($error)) { Button("ОК", role: .cancel) {} } message: { Text(error ?? "") }
    }

    private func load(refresh: Bool) async {
        defer { loading = false }
        do { try await account.loadContacts(refresh: refresh) }
        catch is CancellationError {}
        catch { self.error = error.localizedDescription }
    }

    private func open(_ user: TelegramUser) {
        openingUserID = user.id
        Task {
            defer { openingUserID = nil }
            do {
                let chat = try await account.privateChat(with: user.id)
                if let onChoose { onChoose(chat) }
                else { openedChat = chat }
            }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct MyProfileScreen: View {
    let account: TelegramAccount
    @State private var saved: ChatSummary?
    @State private var session: ActiveSession?
    @State private var checkingSession = false
    @State private var editingProfile = false
    @State private var error: String?

    var body: some View {
        List {
            if let user = account.me {
                Section {
                    VStack(spacing: 8) {
                        AvatarView(account: account, title: user.name, photo: user.avatar, size: 64)
                        Text(user.name).font(.title2.weight(.semibold))
                        if let username = user.username {
                            TelegramLinkText("@\(username)").foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                Section("Аккаунт") {
                    if let phone = user.phone {
                        LabeledContent("Номер телефона", value: phone).textSelection(.enabled)
                    }
                    LabeledContent("Telegram ID", value: String(user.id)).textSelection(.enabled)
                    if user.isPremium { Label("Telegram Premium", systemImage: "star") }
                    if !account.bio.isEmpty {
                        LabeledContent("О себе") { TelegramLinkText(account.bio) }.textSelection(.enabled)
                    }
                }
                Section {
                    Button("Избранное", systemImage: "bookmark") {
                        Task { await run { saved = try await account.privateChat(with: user.id) } }
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
            Section {
                Button {
                    checkingSession = true
                    Task {
                        defer { checkingSession = false }
                        await run { session = try await account.currentSession() }
                    }
                } label: {
                    Label("Проверить данные сессии", systemImage: "shield")
                }
                .disabled(checkingSession)
                if let session {
                    if session.unconfirmed { Label("Вход ожидает подтверждения", systemImage: "exclamationmark.shield") }
                    if session.platformMismatch { Text("Telegram определил платформу как Android. Проверьте регистрацию приложения на my.telegram.org.") }
                    LabeledContent("IP при входе", value: session.address.isEmpty ? "Недоступен" : session.address)
                        .textSelection(.enabled)
                    if !session.location.isEmpty { LabeledContent("Место по IP", value: session.location) }
                    if !session.application.isEmpty { LabeledContent("Название в Telegram", value: session.application) }
                    if !session.model.isEmpty { LabeledContent("Устройство", value: session.model) }
                    if !session.platform.isEmpty { LabeledContent("Платформа в Telegram", value: session.platform) }
                    if !session.system.isEmpty { LabeledContent("Система", value: session.system) }
                    if !session.version.isEmpty { LabeledContent("Версия клиента", value: session.version) }
                }
            } header: {
                Text("Текущая сессия")
            } footer: {
                if session != nil {
                    Text("Telegram показывает IP, с которого была создана сессия.")
                }
            }
        }
        .screenBackground()
        .navigationTitle("Мой профиль")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button("Изменить") { editingProfile = true }
                    .disabled(!account.profileLoaded || account.me == nil)
            }
        }
        .clientSheet(isPresented: $editingProfile) {
            if let user = account.me {
                EditProfileScreen(account: account, original: ProfileForm(user: user, bio: account.bio))
                    .presentationDetents([.large])
            }
        }
        .inlineTitle()
        .telegramNavigation(account: account)
        .navigationDestination(item: $saved) { ChatScreen(account: account, initialChat: $0) }
        .task { await run { try await account.refreshProfile() } }
        .refreshable { await run { try await account.refreshProfile() } }
        .alert("Мой профиль", isPresented: isPresent($error)) { Button("ОК", role: .cancel) {} } message: { Text(error ?? "") }
    }

    private func run(_ action: () async throws -> Void) async {
        do { try await action() }
        catch is CancellationError {}
        catch { self.error = error.localizedDescription }
    }
}

struct InterlocutorProfileScreen: View {
    @Environment(\.dismiss) private var dismiss
    let account: TelegramAccount
    let userID: Int64
    var fallbackName: String? = nil
    let openChannel: (ChatSummary) -> Void
    @State private var details: ProfileDetails?
    @State private var channel: ChatSummary?
    @State private var gifts: [ProfileGift] = []
    @State private var nextGift = ""
    @State private var music: [ProfileAudio] = []
    @State private var nextAudio = 0
    @State private var loadingGift = false
    @State private var loadingMusic = false
    @State private var profileError: String?
    @State private var gallery = false
    @State private var stars = false
    @State private var giftError: String?
    @State private var stories: ActiveStories?
    @State private var loadingStories = false
    @State private var storyError: String?

    private var user: TelegramUser? { account.people[userID] }

    var body: some View {
        NavigationStack {
            List {
                if let user {
                    Section {
                        VStack(spacing: 8) {
                            Button { gallery = true } label: {
                                AvatarView(account: account, title: user.name, photo: user.avatar, size: 86)
                                    .overlay(alignment: .bottomTrailing) {
                                        Image(systemName: "photo.stack.fill").font(.caption.bold()).foregroundStyle(.white)
                                            .padding(6).background(Color.arivelnaBlue, in: Circle())
                                    }
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain).accessibilityLabel("Все фото профиля")
                            HStack(spacing: 7) {
                                Text(verbatim: user.name).font(.title2.weight(.semibold))
                                if let level = details?.rating, level != 0 {
                                    Button { stars = true } label: {
                                        HStack(spacing: 3) {
                                            Image(systemName: "star.fill").foregroundStyle(.orange)
                                            Text(level.formatted())
                                        }
                                        .font(.caption.bold()).fixedSize()
                                        .padding(.horizontal, 7).padding(.vertical, 4)
                                        .background(.orange.opacity(0.13), in: Capsule())
                                    }
                                    .buttonStyle(.plain).accessibilityLabel("Уровень Telegram Stars · \(level)")
                                }
                            }
                            if !user.status.isEmpty {
                                Text(verbatim: user.status).font(.subheadline)
                                    .foregroundStyle(user.status == "В сети" ? Color.arivelnaBlue : .secondary)
                            }
                            ForEach(user.usernames, id: \.self) { TelegramLinkText("@\($0)").foregroundStyle(.secondary) }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    if !user.isBot {
                        Section {
                            Button { loadingStories = true } label: {
                                HStack {
                                    Label("Истории", systemImage: "circle.dashed")
                                    Spacer()
                                    if loadingStories { ProgressView() }
                                    else { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                                }
                            }
                            .disabled(loadingStories)
                            if let storyError { Text(storyError).font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                    Section("Об аккаунте") {
                        LabeledContent("Telegram ID", value: String(user.id)).textSelection(.enabled)
                        if let phone = user.phone { LabeledContent("Номер телефона", value: phone).textSelection(.enabled) }
                        if let mutuality = user.mutuality { LabeledContent("Контакт", value: mutuality) }
                        if let verification = user.verification { Text(verification) }
                        if user.isBot { Label("Бот", systemImage: "gearshape") }
                        if user.isPremium { Label("Telegram Premium", systemImage: "star") }
                        if let detail = details {
                            if let birthday = detail.birthdayLabel { LabeledContent("День рождения", value: birthday) }
                            if detail.groupsInCommon > 0 { LabeledContent("Общие группы", value: detail.groupsInCommon.formatted()) }
                            if detail.restrictsVoiceNotes { Text("Приём голосовых ограничен") }
                            if detail.usesUnofficialApp { Text("Telegram отмечает использование стороннего клиента") }
                        }
                    }
                }
                if let detail = details {
                    if !detail.bio.isEmpty {
                        Section("О себе") { TelegramLinkText(detail.bio).textSelection(.enabled) }
                    }
                    if detail.personalChatID != 0 {
                        Section("Личный канал") {
                            if let channel {
                                Button { openChannel(channel) } label: {
                                    HStack {
                                        AvatarView(account: account, title: channel.title, photo: account.chats[channel.id]?.avatar, size: 32)
                                        Text(verbatim: channel.title)
                                        Spacer()
                                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("Открывает канал")
                                LabeledContent("ID канала", value: String(channel.id)).textSelection(.enabled)
                                if !channel.preview.isEmpty { Text(verbatim: channel.preview).foregroundStyle(.secondary) }
                            } else {
                                LabeledContent("ID канала", value: String(detail.personalChatID)).textSelection(.enabled)
                            }
                        }
                    }
                }
                if !music.isEmpty || details?.primaryAudio != nil {
                    Section("Музыка в профиле") {
                        ForEach(Array((music.isEmpty ? [details?.primaryAudio].compactMap { $0 } : music).enumerated()), id: \.offset) { _, audio in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: audio.title.isEmpty ? "Без названия" : audio.title)
                                HStack {
                                    if !audio.performer.isEmpty { Text(verbatim: audio.performer) }
                                    if audio.seconds > 0 { Text(audio.duration) }
                                }
                                .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        if nextAudio > 0 {
                            PageBoundary(cursor: nextAudio, loading: loadingMusic) { await loadMusic() }
                        }
                    }
                }
                if !gifts.isEmpty || (details?.gifts ?? 0) > 0 || giftError != nil {
                    Section("Подарки") {
                        ForEach(gifts) { gift in
                            NavigationLink {
                                GiftDetailsScreen(gift: gift)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: gift.edition > 0 ? "\(gift.title) #\(gift.edition)" : gift.title)
                                    if let sender = gift.sender ?? gift.originalSender {
                                        Text(verbatim: sender).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        if !nextGift.isEmpty {
                            PageBoundary(cursor: nextGift, loading: loadingGift) { await loadGifts() }
                        } else if loadingGift { ProgressView() }
                        if let giftError { Text(giftError).foregroundStyle(.secondary) }
                    }
                }
                if user == nil, let fallbackName {
                    Text(verbatim: fallbackName).font(.headline)
                    LabeledContent("Telegram ID", value: String(userID)).textSelection(.enabled)
                }
                if let profileError { Text(profileError).foregroundStyle(.secondary) }
                else if details == nil { ProgressView().frame(maxWidth: .infinity) }
            }
            .screenBackground()
            .navigationTitle("Профиль")
            .clientSheet(isPresented: $gallery) {
                ProfileGallery(account: account, userID: userID,
                               extra: (details?.photos ?? []) + [user?.portrait].compactMap { $0 })
            }
            .alert("Уровень Telegram Stars", isPresented: $stars) {
                Button("Понятно") {}
            } message: {
                Text("Покупки подарков и платные сообщения повышают уровень, возвраты могут его снизить. Уровень не гарантирует надёжность человека.")
            }
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
            .clientSheet(item: $stories) { StoryViewer(account: account, source: $0) }
            .task(id: loadingStories) {
                guard loadingStories else { return }
                defer { loadingStories = false }
                storyError = nil
                do {
                    let chat = try await account.privateChat(with: userID)
                    try Task.checkCancellation()
                    let result = try await account.stories(in: chat.id)
                    try Task.checkCancellation()
                    if result.stories.isEmpty { storyError = "Нет доступных историй" }
                    else { stories = result }
                } catch is CancellationError {
                } catch { storyError = error.localizedDescription }
            }
            .task(id: userID) {
                do {
                    let result = try await account.profileDetails(for: userID)
                    try Task.checkCancellation()
                    details = result
                    if result.personalChatID != 0 { channel = try? await account.chatDetails(result.personalChatID) }
                } catch is CancellationError {
                } catch { profileError = error.localizedDescription }
            }
            .task(id: details?.gifts) {
                if gifts.isEmpty && (details?.gifts ?? 0) > 0 { await loadGifts() }
            }
            .task(id: details?.primaryAudio) {
                if music.isEmpty && details?.primaryAudio != nil { await loadMusic() }
            }
        }
    }

    private func loadGifts() async {
        guard !loadingGift else { return }
        loadingGift = true
        defer { loadingGift = false }
        do {
            let (page, cursor) = try await account.profileGifts(for: userID, after: nextGift)
            try Task.checkCancellation()
            gifts.append(contentsOf: page)
            nextGift = page.isEmpty || cursor == nextGift ? "" : cursor
            giftError = nil
        } catch is CancellationError {
        } catch { giftError = error.localizedDescription }
    }

    private func loadMusic() async {
        guard !loadingMusic else { return }
        loadingMusic = true
        defer { loadingMusic = false }
        do {
            let (page, cursor) = try await account.profileAudio(for: userID, offset: nextAudio)
            try Task.checkCancellation()
            music.append(contentsOf: page)
            nextAudio = cursor
        } catch {}
    }
}

private struct GiftDetailsScreen: View {
    let gift: ProfileGift

    var body: some View {
        List {
            Section("Сведения") {
                if gift.giftID != "0" { LabeledContent("ID подарка", value: gift.giftID).textSelection(.enabled) }
                if gift.edition > 0 { LabeledContent("Номер", value: gift.edition.formatted()) }
                LabeledContent("Отправитель", value: gift.sender ?? "Telegram не показывает").textSelection(.enabled)
                if let date = gift.date { LabeledContent("Получен", value: date.formatted(.dateTime.day().month().year().hour().minute())) }
                if !gift.text.isEmpty { TelegramLinkText(gift.text).textSelection(.enabled) }
                if gift.price > 0 { LabeledContent("Цена", value: "\(gift.price) звёзд Telegram") }
                if gift.publishedBy != 0 { LabeledContent("ID канала-издателя", value: String(gift.publishedBy)).textSelection(.enabled) }
                if gift.pinned { Label("Закреплён в профиле", systemImage: "pin") }
                if gift.onChain { Label("Выпущен в блокчейне", systemImage: "link") }
            }
            if !gift.model.isEmpty || !gift.symbol.isEmpty || !gift.backdrop.isEmpty {
                Section("Коллекционные свойства") {
                    if !gift.model.isEmpty { LabeledContent("Модель", value: gift.model) }
                    if !gift.symbol.isEmpty { LabeledContent("Символ", value: gift.symbol) }
                    if !gift.backdrop.isEmpty { LabeledContent("Фон", value: gift.backdrop) }
                    if gift.maximumUpgraded > 0 { LabeledContent("Тираж", value: "\(gift.totalUpgraded) из \(gift.maximumUpgraded)") }
                }
            }
            if gift.originalSender != nil || gift.originalReceiver != nil || gift.originalDate != nil || !gift.originalMessage.isEmpty {
                Section("Первое дарение") {
                    if let sender = gift.originalSender { LabeledContent("Отправитель", value: sender).textSelection(.enabled) }
                    if let receiver = gift.originalReceiver { LabeledContent("Получатель", value: receiver).textSelection(.enabled) }
                    if let date = gift.originalDate { Text(date, format: .dateTime.day().month().year()) }
                    if !gift.originalMessage.isEmpty { TelegramLinkText(gift.originalMessage).textSelection(.enabled) }
                }
            }
        }
        .screenBackground()
        .navigationTitle(gift.title)
        .inlineTitle()
    }
}
