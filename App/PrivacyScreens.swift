import SwiftUI

struct TelegramPrivacyScreen: View {
    let account: TelegramAccount

    var body: some View {
        List {
            Section("Безопасность") {
                NavigationLink("Ключи доступа") { LoginPasskeysScreen(account: account) }
                NavigationLink("Двухэтапная аутентификация") { TelegramPasswordScreen(account: account) }
                NavigationLink("Устройства") { PrivacyConnectionsScreen(account: account, websites: false) }
                NavigationLink("Подключённые сайты") { PrivacyConnectionsScreen(account: account, websites: true) }
                NavigationLink("Заблокированные") { BlockedSendersScreen(account: account) }
            }
            Section("Данные профиля и связь") {
                ForEach(TelegramPrivacySetting.allCases) { setting in
                    NavigationLink(setting.title) { PrivacyRulesScreen(account: account, setting: setting) }
                }
            }
            Section("Сообщения и данные") {
                NavigationLink("Новые чаты, прочтение и архив") { PrivacyMessagesScreen(account: account) }
                NavigationLink("Автоудаление и неактивность") { PrivacyRetentionScreen(account: account) }
            }
        }
        .screenBackground()
        .navigationTitle("Конфиденциальность")
        .inlineTitle()
    }
}

private struct PrivacyRulesScreen: View {
    let account: TelegramAccount
    let setting: TelegramPrivacySetting
    @State private var original: [TelegramPrivacyRule]?
    @State private var rules: [TelegramPrivacyRule] = []
    @State private var saving = false
    @State private var error: String?

    private var selected: PrivacyAudience? { rules.compactMap(\.audience).first }

    var body: some View {
        List {
            if original != nil {
                Section("Кому разрешено") {
                    ForEach(setting.audiences, id: \.self) { audience in
                        Button {
                            rules = TelegramPrivacyRule.replacingAudience(rules, with: audience)
                        } label: {
                            HStack {
                                Text(audience.title)
                                Spacer()
                                if selected == audience { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    if selected == nil { Text("Заданы специальные правила").foregroundStyle(.secondary) }
                }
                if setting != .findByPhone {
                    Section("Исключения") {
                        exceptionLink("Всегда разрешать людям", allow: true, chats: false)
                        exceptionLink("Не разрешать людям", allow: false, chats: false)
                        exceptionLink("Всегда разрешать участникам групп", allow: true, chats: true)
                        exceptionLink("Не разрешать участникам групп", allow: false, chats: true)
                        ForEach(Array(rules.compactMap(\.detail).enumerated()), id: \.offset) { _, detail in
                            Text(detail).foregroundStyle(.secondary)
                        }
                    }
                }
            } else if error == nil {
                ProgressView()
            } else {
                Button("Повторить") { Task { await load() } }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
        }
        .screenBackground()
        .disabled(saving)
        .navigationTitle(setting.title)
        .inlineTitle()
        .toolbar {
            if original != nil, original != rules {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") { Task { await save() } }.disabled(saving)
                }
            }
        }
        .task { if original == nil { await load() } }
    }

    private func exceptionLink(_ title: String, allow: Bool, chats: Bool) -> some View {
        let type = "userPrivacySettingRule" + (allow ? "Allow" : "Restrict") + (chats ? "ChatMembers" : "Users")
        let current = Set(rules.filter { $0.type == type }.flatMap(\.ids))
        let known: [Int64: String]
        if chats {
            known = account.chats.filter { ["chatTypeBasicGroup", "chatTypeSupergroup"].contains($0.value.type) }
                .mapValues(\.title)
        } else {
            known = account.people.filter { $0.key != account.myUserID }.mapValues(\.name)
        }
        return NavigationLink {
            PrivacyExceptionsScreen(title: title, ids: current, known: known) { chosen in
                rules = TelegramPrivacyRule.editingExceptions(rules, allow: allow, chats: chats, ids: chosen)
            }
        } label: {
            LabeledContent(title, value: current.count.formatted())
        }
    }

    private func load() async {
        do {
            let result = try await account.privacyRules(setting)
            rules = result
            original = result
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func save() async {
        guard let original, !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let latest = try await account.privacyRules(setting)
            guard latest == original else {
                rules = latest
                self.original = latest
                error = "Правила изменились в другой сессии. Проверьте обновлённые настройки."
                return
            }
            try await account.setPrivacyRules(rules, for: setting)
            await load()
        } catch { self.error = error.localizedDescription }
    }
}

private struct PrivacyExceptionsScreen: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let known: [Int64: String]
    let apply: (Set<Int64>) -> Void
    @State var ids: Set<Int64>
    @State private var search = ""

    init(title: String, ids: Set<Int64>, known: [Int64: String], apply: @escaping (Set<Int64>) -> Void) {
        self.title = title
        self.ids = ids
        self.known = known
        self.apply = apply
    }

    var body: some View {
        let entries = Set(known.keys).union(ids).sorted { label($0).localizedCompare(label($1)) == .orderedAscending }
        List {
            ForEach(entries.filter { search.isEmpty || label($0).localizedCaseInsensitiveContains(search) }, id: \.self) { id in
                Toggle(label(id), isOn: Binding(get: { ids.contains(id) }, set: { enabled in
                    if enabled { ids.insert(id) } else { ids.remove(id) }
                }))
            }
            if entries.isEmpty { Text("Подходящие контакты и чаты пока не загружены").foregroundStyle(.secondary) }
        }
        .screenBackground()
        .searchable(text: $search)
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Применить") { apply(ids); dismiss() }
            }
        }
    }

    private func label(_ id: Int64) -> String { known[id] ?? "ID \(id)" }
}

private struct PrivacyMessagesScreen: View {
    let account: TelegramAccount
    @State private var readDate: Bool?
    @State private var unknown: Bool?
    @State private var stars: Int64 = 0
    @State private var archive: ArchivePrivacySettings?
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        Form {
            if let readDate {
                Section("Личные сообщения") {
                    Toggle("Показывать время прочтения", isOn: Binding(get: { readDate }, set: { value in
                        Task { await change { try await account.setReadDatePrivacy(value); self.readDate = value } }
                    }))
                }
            }
            if let unknown {
                Section("Новые чаты") {
                    Toggle("Разрешать сообщения от незнакомых", isOn: Binding(get: { unknown }, set: { value in
                        Task { await change {
                            try await account.setNewChatPrivacy(allowUnknown: value, stars: value ? stars : 0)
                            self.unknown = value
                            if !value { stars = 0 }
                        } }
                    }))
                    if stars > 0 { LabeledContent("Оплата личного сообщения", value: "\(stars) звёзд") }
                    Text("Ограничение определяется тарифом аккаунта. Пользователи Premium могут писать первыми.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let archive {
                Section("Архив") {
                    archiveToggle("Архивировать и заглушать незнакомых", archive, \.archiveUnknown)
                    archiveToggle("Оставлять незаглушённые чаты", archive, \.keepUnmuted)
                    archiveToggle("Оставлять чаты из папок", archive, \.keepFolders)
                }
            }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .screenBackground()
        .disabled(saving)
        .navigationTitle("Сообщения и архив")
        .task { await change { readDate = try await account.readDatePrivacy() } }
        .task {
            do {
                let value = try await account.newChatPrivacy()
                unknown = value.allowUnknown
                stars = value.stars
            } catch { self.error = error.localizedDescription }
        }
        .task {
            do { archive = try await account.archivePrivacy() }
            catch { self.error = error.localizedDescription }
        }
    }

    private func archiveToggle(_ title: String, _ original: ArchivePrivacySettings, _ path: WritableKeyPath<ArchivePrivacySettings, Bool>) -> some View {
        Toggle(title, isOn: Binding(get: { original[keyPath: path] }, set: { value in
            var updated = original
            updated[keyPath: path] = value
            Task { await change { try await account.setArchivePrivacy(updated); archive = updated } }
        }))
    }

    private func change(_ update: () async throws -> Void) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do { try await update(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

private struct PrivacyRetentionScreen: View {
    let account: TelegramAccount
    @State private var deleteDays: Int?
    @State private var ttl: Int?
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        Form {
            Section("Автоудаление в новых чатах") {
                if let deleteDays {
                    Stepper(deleteDays == 0 ? "Выключено" : "Через \(deleteDays) дн.", value: Binding(
                        get: { deleteDays }, set: { self.deleteDays = $0 }
                    ), in: 0...365)
                    Button("Сохранить срок сообщений") {
                        Task { await save { try await account.setDefaultDeleteDays(deleteDays) } }
                    }
                }
            }
            Section("Удаление аккаунта при неактивности") {
                if let ttl {
                    Picker("Срок", selection: Binding(get: { ttl }, set: { self.ttl = $0 })) {
                        ForEach(Set([30, 90, 180, 365, 548, 730, ttl]).sorted(), id: \.self) { days in
                            Text("\(days) дн.").tag(days)
                        }
                    }
                    Button("Сохранить срок аккаунта") {
                        Task { await save { try await account.setInactivityDays(ttl) } }
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .screenBackground()
        .disabled(saving)
        .navigationTitle("Срок хранения")
        .task {
            do { deleteDays = try await account.defaultDeleteDays() }
            catch { self.error = error.localizedDescription }
        }
        .task {
            do { ttl = try await account.inactivityDays() }
            catch { self.error = error.localizedDescription }
        }
    }

    private func save(_ action: () async throws -> Void) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do { try await action(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

private struct PrivacyConnectionsScreen: View {
    let account: TelegramAccount
    let websites: Bool
    @State private var entries: [PrivacyConnection] = []
    @State private var selected: PrivacyConnection?
    @State private var confirming = false
    @State private var confirmingAll = false
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        List {
            ForEach(entries) { connection in
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: connection.title.isEmpty ? "Сессия" : connection.title)
                    if !connection.device.isEmpty { Text(verbatim: connection.device).font(.footnote).foregroundStyle(.secondary) }
                    if !connection.address.isEmpty { Text(verbatim: connection.address).font(.footnote).foregroundStyle(.secondary) }
                    if connection.current { Text("Эта сессия").font(.caption) }
                    else {
                        Button(websites ? "Отключить" : "Завершить сеанс", role: .destructive) {
                            selected = connection
                            confirming = true
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            if !websites, entries.contains(where: { !$0.current }) {
                Button("Завершить все другие сеансы", role: .destructive) { confirmingAll = true }
            }
            if loading { ProgressView() }
            else if entries.isEmpty && error == nil { Text("Нет подключений").foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .screenBackground()
        .navigationTitle(websites ? "Подключённые сайты" : "Устройства")
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog("Завершить все другие сеансы?", isPresented: $confirmingAll, titleVisibility: .visible) {
            Button("Завершить другие сеансы", role: .destructive) {
                Task {
                    do { try await account.terminateOtherSessions(); await load() }
                    catch { self.error = error.localizedDescription }
                }
            }
        }
        .confirmationDialog(websites ? "Отключить сайт?" : "Завершить сеанс?", isPresented: $confirming, titleVisibility: .visible) {
            Button(websites ? "Отключить сайт" : "Завершить сеанс", role: .destructive) {
                guard let selected else { return }
                Task {
                    do { try await account.removeConnection(selected, website: websites); await load() }
                    catch { self.error = error.localizedDescription }
                }
            }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do { entries = try await account.connections(websites: websites); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

private struct BlockedSendersScreen: View {
    let account: TelegramAccount
    @State private var stories = false
    @State private var senders: [PrivacySender] = []
    @State private var nextOffset: Int?
    @State private var requestID = UUID()
    @State private var loading = false
    @State private var selected: PrivacySender?
    @State private var confirming = false
    @State private var adding = false
    @State private var error: String?

    var body: some View {
        List {
            Picker("Список", selection: $stories) {
                Text("Аккаунты").tag(false)
                Text("Только истории").tag(true)
            }
            .pickerStyle(.segmented)
            ForEach(senders) { sender in
                HStack {
                    Text(verbatim: name(sender))
                    Spacer()
                    Button("Разблокировать") { selected = sender; confirming = true }
                        .buttonStyle(.borderless)
                }
            }
            if let nextOffset {
                PageBoundary(cursor: nextOffset, loading: loading) { await load(more: true) }
            } else if loading { ProgressView() }
            else if senders.isEmpty && error == nil { Text("Список пуст").foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .screenBackground()
        .navigationTitle("Заблокированные")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Добавить", systemImage: "plus") { adding = true }
            }
        }
        .task(id: stories) { await load(more: false) }
        .clientSheet(isPresented: $adding) {
            NavigationStack {
                List {
                    ForEach(account.people.values.filter { $0.isContact && $0.id != account.myUserID }.sorted { $0.name < $1.name }) { user in
                        Button {
                            guard let sender = PrivacySender(td("messageSenderUser", ["user_id": user.id])) else { return }
                            let list = stories
                            Task {
                                do { try await account.setBlocked(sender, stories: list, blocked: true); adding = false; await load(more: false) }
                                catch { self.error = error.localizedDescription; adding = false }
                            }
                        } label: { Text(verbatim: user.name) }
                    }
                }
                .screenBackground()
                .navigationTitle("Заблокировать контакт")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { adding = false } } }
                .task { try? await account.loadContacts() }
            }
        }
        .confirmationDialog("Разблокировать отправителя?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Разблокировать") {
                guard let selected else { return }
                let list = stories
                Task {
                    do { try await account.setBlocked(selected, stories: list, blocked: false); await load(more: false) }
                    catch { self.error = error.localizedDescription }
                }
            }
        }
    }

    private func name(_ sender: PrivacySender) -> String {
        (sender.isUser ? account.people[sender.value]?.name : account.chats[sender.value]?.title) ?? "ID \(sender.value)"
    }

    private func load(more: Bool) async {
        let list = stories
        if more && (nextOffset == nil || loading) { return }
        if !more { senders = []; nextOffset = nil }
        let offset = nextOffset ?? 0
        let token = UUID()
        requestID = token
        loading = true
        defer { if token == requestID { loading = false } }
        do {
            let (page, count) = try await account.blockedSenders(stories: list, offset: offset)
            try Task.checkCancellation()
            guard stories == list, token == requestID else { return }
            var known = Set(senders.map(\.id))
            senders.append(contentsOf: page.filter { known.insert($0.id).inserted })
            let next = offset + page.count
            nextOffset = !page.isEmpty && next < count ? next : nil
            error = nil
        } catch is CancellationError {
        } catch {
            if token == requestID { self.error = error.localizedDescription }
        }
    }
}

private struct TelegramPasswordScreen: View {
    let account: TelegramAccount
    @State private var state: TelegramPasswordState?
    @State private var current = ""
    @State private var password = ""
    @State private var repeatPassword = ""
    @State private var hint = ""
    @State private var email = ""
    @State private var code = ""
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        Form {
            if let state {
                Section("Пароль Telegram") {
                    LabeledContent("Двухэтапная аутентификация", value: state.isEnabled ? "Включена" : "Выключена")
                    LabeledContent("Почта для восстановления", value: state.hasRecoveryEmail ? "Подтверждена" : "Не подтверждена")
                    if state.isEnabled { SecureField("Текущий пароль", text: $current).textContentType(.password) }
                    SecureField("Новый пароль", text: $password).textContentType(.newPassword)
                    SecureField("Повторите пароль", text: $repeatPassword).textContentType(.newPassword)
                    TextField("Подсказка", text: $hint)
                    TextField("Почта для восстановления", text: $email)
                        #if os(iOS)
                        .keyboardType(.emailAddress)
                        #endif
                        .literalInput().autocorrectionDisabled()
                    Button("Сохранить пароль") {
                        Task { await update { try await account.changePassword(old: current, new: password, hint: hint, email: email) } }
                    }
                    .disabled(password.isEmpty || password != repeatPassword || (state.isEnabled && current.isEmpty))
                }
                if !state.emailConfirmation.isEmpty {
                    Section("Подтверждение почты") {
                        Text(verbatim: state.emailConfirmation)
                        TextField("Код из письма", text: $code).textContentType(.oneTimeCode)
                        Button("Подтвердить") { Task { await update { try await account.confirmRecoveryEmail(code) } } }
                            .disabled(code.isEmpty)
                    }
                }
            } else if error == nil { ProgressView() }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .screenBackground()
        .disabled(saving)
        .navigationTitle("Двухэтапная аутентификация")
        .task { await update { try await account.passwordState() } }
    }

    private func update(_ action: () async throws -> TelegramPasswordState) async {
        saving = true
        defer { saving = false }
        do {
            state = try await action()
            current = ""; password = ""; repeatPassword = ""; code = ""; hint = ""; email = ""
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

private struct LoginPasskeysScreen: View {
    let account: TelegramAccount
    @State private var passkeys: [LoginPasskey] = []
    @State private var selected: LoginPasskey?
    @State private var confirming = false
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        List {
            ForEach(passkeys) { passkey in
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: passkey.name.isEmpty ? "Ключ доступа" : passkey.name)
                    if let added = passkey.added {
                        LabeledContent("Добавлен", value: added.formatted(.dateTime.day().month().year()))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let used = passkey.lastUsed {
                        LabeledContent("Последний вход", value: used.formatted(.dateTime.day().month().year()))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("Удалить ключ", role: .destructive) { selected = passkey; confirming = true }
                        .buttonStyle(.borderless)
                }
            }
            if loading { ProgressView() }
            else if passkeys.isEmpty && error == nil { Text("Ключей доступа пока нет").foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .screenBackground()
        .navigationTitle("Ключи доступа")
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog("Удалить ключ доступа?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Удалить ключ", role: .destructive) {
                guard let selected else { return }
                Task {
                    do { try await account.removeLoginPasskey(selected); await load() }
                    catch { self.error = error.localizedDescription }
                }
            }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do { passkeys = try await account.loginPasskeys(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}
