import SwiftUI

#if os(iOS)
@main
struct ArivelnaApp: App {
    @State private var hub = AccountHub()
    @Environment(\.scenePhase) private var phase
    @State private var curtain = PrivacyCurtain()

    init() { MediaSafety.removeInterruptedExports() }

    var body: some Scene {
        WindowGroup {
            Group {
                if hub.unlocked {
                    HomeScreen(hub: hub)
                } else {
                    VStack(spacing: 20) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 44, weight: .light))
                        Text("Arivelna").font(.title.bold())
                        Button("Разблокировать") { Task { await hub.unlock() } }
                            .buttonStyle(.borderedProminent)
                            .disabled(hub.authenticating)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .tint(Color.accentColor)
            .preferredColorScheme(hub.selected?.preferences.theme.scheme)
            .privacySensitive()
            .environment(\.openURL, OpenURLAction { _ in .discarded })
            .overlay {
                if phase != .active {
                    Rectangle().fill(.background)
                        .overlay { Image(systemName: "lock.shield").font(.largeTitle).accessibilityHidden(true) }
                        .ignoresSafeArea()
                }
            }
            .onChange(of: phase, initial: true) { _, phase in
                curtain.setVisible(phase != .active)
                hub.setScene(active: phase == .active, background: phase == .background)
            }
            .alert("Arivelna", isPresented: Binding(get: { hub.error != nil }, set: { if !$0 { hub.dismissError() } })) {
                Button("ОК", role: .cancel) { hub.dismissError() }
            } message: {
                Text(hub.error ?? "")
            }
        }
    }
}

struct HomeScreen: View {
    @Bindable var hub: AccountHub
    @State private var addAccount = false
    @State private var openPreferences = false
    @State private var network = false

    var body: some View {
        Group {
            if let account = hub.selected, account.isReady {
                AccountTabs(hub: hub, account: account) { addAccount = true }
                    .environment(hub)
                    .id(account.id)
            } else {
                NavigationStack {
                    Group {
                        if !hub.credentialsConfigured {
                            APISetupScreen(hub: hub)
                        } else if let account = hub.selected {
                            LoginScreen(account: account).id(account.id)
                        } else {
                            ContentUnavailableView {
                                Label("Добавьте аккаунт", systemImage: "person.crop.circle.badge.plus")
                            } description: {
                                Text("Войдите по номеру телефона. Можно добавить сколько угодно аккаунтов.")
                            } actions: {
                                Button("Добавить аккаунт") { addAccount = true }.buttonStyle(.borderedProminent)
                            }
                        }
                    }
                    .navigationTitle("Arivelna")
                    .inlineTitle()
                    .toolbar {
                        if hub.credentialsConfigured {
                            ToolbarItem(placement: .topBarLeading) {
                                AccountSwitcher(hub: hub) { addAccount = true }
                            }
                        }
                        ToolbarItem(placement: .primaryAction) {
                            Button("Подключение", systemImage: "shield") { network = true }
                        }
                        if hub.credentialsConfigured {
                            ToolbarItem(placement: .primaryAction) {
                                Button("Настройки", systemImage: "gearshape") { openPreferences = true }
                            }
                        }
                    }
                }
            }
        }
        .clientSheet(isPresented: $addAccount) {
            DeviceProfileSheet(profile: DeviceProfile(), title: "Новый аккаунт", action: "Продолжить") {
                try hub.add(device: $0)
            }
        }
        .clientSheet(isPresented: $openPreferences) {
            SettingsScreen(hub: hub, account: hub.selected, showsDone: true)
        }
        .clientSheet(isPresented: $network) { ProxyScreen(hub: hub) }
    }
}

private struct AccountTabs: View {
    var hub: AccountHub
    let account: TelegramAccount
    let addAccount: () -> Void
    @State private var tab = Tab.chats

    private enum Tab { case contacts, chats, profile, settings }

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                ContactsScreen(account: account)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            AccountSwitcher(hub: hub, addAccount: addAccount)
                        }
                    }
            }
            .tabItem { Label("Контакты", systemImage: "person.2") }
            .tag(Tab.contacts)

            NavigationStack {
                ChatListScreen(account: account, hub: hub)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            AccountSwitcher(hub: hub, addAccount: addAccount)
                        }
                    }
            }
            .tabItem { Label("Чаты", systemImage: "bubble.left.and.bubble.right") }
            .tag(Tab.chats)

            NavigationStack {
                MyProfileScreen(account: account)
                    .toolbar {
                        ToolbarItem(placement: .primaryAction) {
                            AccountSwitcher(hub: hub, addAccount: addAccount)
                        }
                    }
            }
            .tabItem { Label("Мой профиль", systemImage: "person.crop.circle") }
            .tag(Tab.profile)

            SettingsScreen(hub: hub, account: account)
                .tabItem { Label("Настройки", systemImage: "gearshape") }
                .tag(Tab.settings)
        }
        .alert("Arivelna", isPresented: Binding(get: { account.error != nil }, set: {
            if !$0 { account.clearError() }
        })) {
            Button("ОК", role: .cancel) { account.clearError() }
        } message: {
            Text(account.error ?? "")
        }
    }
}

private struct AccountSwitcher: View {
    var hub: AccountHub
    let addAccount: () -> Void

    var body: some View {
        Menu {
            ForEach(Array(hub.accounts.enumerated()), id: \.element.id) { index, account in
                Button {
                    hub.select(account.id)
                } label: {
                    Label(account.displayName.isEmpty ? "Аккаунт \(index + 1)" : account.displayName,
                          systemImage: account.sessionEnded ? "exclamationmark.shield" : (hub.selectedID == account.id ? "checkmark" : "person"))
                }
            }
            Button("Добавить аккаунт", systemImage: "person.badge.plus", action: addAccount)
        } label: {
            Label("Аккаунты", systemImage: "person.crop.circle")
        }
    }
}

#endif

struct APISetupScreen: View {
    var hub: AccountHub
    @State private var apiID = ""
    @State private var apiHash = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("API ID", text: $apiID)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                SecureField("API hash", text: $apiHash)
                    .literalInput().autocorrectionDisabled()
                Text(verbatim: "Получить ключи можно на my.telegram.org/apps").font(.footnote).foregroundStyle(.secondary)
            } header: {
                Text("Приложение Telegram")
            } footer: {
                Text("Введите ключи приложения один раз. Они хранятся в связке ключей \(ClientPlatform.device).")
            }
            Section {
                Button("Сохранить") {
                    do {
                        try hub.configure(id: apiID, hash: apiHash)
                        apiID = ""
                        apiHash = ""
                    } catch { self.error = error.localizedDescription }
                }
                .disabled(apiID.isEmpty || apiHash.isEmpty)
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }
        }
    }
}

struct DeviceProfileSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var profile: DeviceProfile
    let title: String
    let action: String
    let save: (DeviceProfile) throws -> Void
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Модель", text: $profile.model)
                    TextField("Версия системы", text: $profile.system)
                    TextField("Версия клиента", text: $profile.client)
                    Picker("Язык", selection: $profile.language) {
                        Text("Русский").tag("ru")
                        Text("English").tag("en")
                    }
                } header: {
                    Text("Данные для Telegram")
                } footer: {
                    Text("Этот профиль будет использован при подключении аккаунта. Укажите корректную платформу и версию приложения.")
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }
            .literalInput()
            .autocorrectionDisabled()
            .navigationTitle(title)
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action) {
                        do { try save(profile); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }.disabled(!profile.valid)
                }
            }
        }
    }
}

struct LoginScreen: View {
    var account: TelegramAccount
    @State private var input = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                switch account.sessionEnded ? "sessionEnded" : account.authorization {
                case "sessionEnded":
                    Label("Telegram завершил эту сессию.", systemImage: "exclamationmark.shield")
                    if let info = account.settings.lastDisconnect {
                        if let elapsed = info.elapsedSeconds {
                            LabeledContent("Время с момента входа", value: Duration.seconds(elapsed).formatted(.units(allowed: [.hours, .minutes, .seconds])))
                        }
                        if let code = info.code { LabeledContent("Ответ Telegram", value: code) }
                        else { Text("Telegram не передал точную причину отключения клиенту.").font(.footnote) }
                        if info.unconfirmed == true { Text("При последней проверке сессия ожидала подтверждения.") }
                        if info.platformMismatch == true { Text("При последней проверке Telegram указал Android для \(ClientPlatform.device). Проверьте настройки приложения на my.telegram.org.") }
                    }
                    Text("Проверьте раздел «Устройства» в официальном Telegram. Если отключение было ошибочным, сообщите об этом через уведомление Telegram или обратитесь в поддержку.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text(verbatim: "telegram.org/support").font(.footnote).foregroundStyle(.secondary)
                case "authorizationStateWaitPhoneNumber":
                    TextField("+", text: $input)
                    #if os(iOS)
                    .keyboardType(.phonePad)
                    #endif
                    .textContentType(.telephoneNumber)
                        .accessibilityLabel("Номер телефона с кодом страны")
                case "authorizationStateWaitCode", "authorizationStateWaitEmailCode":
                    TextField("Код", text: $input)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .textContentType(.oneTimeCode)
                case "authorizationStateWaitPassword":
                    SecureField("Пароль 2FA", text: $input)
                    if !account.authorizationDetail.isEmpty { Text(account.authorizationDetail).font(.footnote).foregroundStyle(.secondary) }
                case "authorizationStateWaitEmailAddress":
                    TextField("Электронная почта", text: $input)
                    #if os(iOS)
                    .keyboardType(.emailAddress)
                    #endif
                    .textContentType(.emailAddress)
                        .literalInput().autocorrectionDisabled()
                case "authorizationStateWaitOtherDeviceConfirmation":
                    Text("Подтвердите вход в Telegram на другом устройстве.")
                case "authorizationStateWaitPremiumPurchase":
                    Text("Telegram требует платную проверку для этого входа. Покупки в Arivelna недоступны.")
                case "authorizationStateWaitRegistration":
                    Text("Для входа нужен существующий аккаунт Telegram.")
                default:
                    if account.error == nil { ProgressView() }
                }
                if let error = error ?? account.error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            } header: {
                Text(title)
            }
            if canSubmit {
                Button("Продолжить") {
                    let value = input
                    busy = true
                    error = nil
                    Task {
                        defer { busy = false }
                        do { try await account.authenticate(value); input = "" }
                        catch { self.error = error.localizedDescription }
                    }
                }
                .disabled(busy || input.isEmpty || !account.transportReady)
            }
            if account.authorization == "authorizationStateWaitCode" {
                Button("Запросить новый код") {
                    busy = true
                    error = nil
                    Task {
                        defer { busy = false }
                        do { try await account.resendCode() }
                        catch { self.error = error.localizedDescription }
                    }
                }
                .disabled(busy || !account.transportReady)
            }
        }
        .onChange(of: account.authorization) { _, _ in input = ""; error = nil }
    }

    private var title: String {
        if account.sessionEnded { return "Сессия завершена" }
        switch account.authorization {
        case "authorizationStateWaitPhoneNumber": return "Номер телефона"
        case "authorizationStateWaitCode": return "Код входа"
        case "authorizationStateWaitPassword": return "Двухэтапная аутентификация"
        case "authorizationStateWaitEmailAddress": return "Telegram запрашивает почту"
        case "authorizationStateWaitEmailCode": return "Код из письма"
        default: return "Вход в Telegram"
        }
    }

    private var canSubmit: Bool {
        !account.sessionEnded && ["authorizationStateWaitPhoneNumber", "authorizationStateWaitCode", "authorizationStateWaitPassword",
         "authorizationStateWaitEmailAddress", "authorizationStateWaitEmailCode"].contains(account.authorization)
    }
}

struct SettingsScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var hub: AccountHub
    let account: TelegramAccount?
    var showsDone = false
    @State private var error: String?
    @State private var profile = false
    @State private var proxy = false
    @State private var eraseArchive = false
    @State private var logout = false

    var body: some View {
        NavigationStack {
            Form {
                if let account {
                    if account.isReady {
                        Section {
                            NavigationLink {
                                ChatSettingsScreen(account: account)
                            } label: {
                                Label("Чаты и оформление", systemImage: "textformat.size")
                            }
                            NavigationLink {
                                TelegramPrivacyScreen(account: account, lockApp: hub.lock)
                            } label: {
                                Label("Конфиденциальность", systemImage: "lock.shield")
                            }
                        }
                    }
                    Section {
                        NavigationLink {
                            StorageScreen(account: account)
                        } label: { Label("Память и данные", systemImage: "internaldrive") }
                        Picker("Сохранять", selection: Binding(get: { account.archiveSettings.scope }, set: { scope in
                            var archive = account.archiveSettings
                            archive.scope = scope
                            perform { try account.changeArchive(archive) }
                        })) {
                            ForEach(ArchiveSettings.Scope.allCases, id: \.self) { scope in
                                Text(scope.title).tag(scope)
                            }
                        }
                        Picker("Хранить", selection: Binding(get: { account.archiveSettings.retention }, set: { retention in
                            var archive = account.archiveSettings
                            archive.retention = retention
                            perform { try account.changeArchive(archive) }
                        })) {
                            ForEach(ArchiveSettings.Retention.allCases, id: \.self) { retention in
                                Text(retention.title).tag(retention)
                            }
                        }
                        Button("Очистить локальную историю", role: .destructive) { eraseArchive = true }
                        if account.history.hasStorageError {
                            Text("Локальная история не сохранилась.").font(.footnote).foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Локальная история")
                    } footer: {
                        Text("Копии хранятся на этом \(ClientPlatform.device). Срок считается от даты сообщения. Секретные чаты, автоудаление и временные сообщения исключены. Отключение останавливает сохранение новых копий.")
                    }
                    Section("Аккаунт") {
                        Button {
                            profile = true
                        } label: {
                            LabeledContent("Профиль устройства", value: account.settings.device.model)
                        }
                        Button(account.sessionEnded ? "Удалить локальные данные" : "Выйти из аккаунта", role: .destructive) { logout = true }
                    }
                }
                Section("Подключение") {
                    Button { proxy = true } label: {
                        LabeledContent("MTProto-прокси", value: hub.proxy == nil ? "Настроить" : "Только через прокси")
                    }
                }
                Section("Приложение") {
                    Toggle("Синхронизировать все аккаунты", isOn: $hub.syncAll)
                    if !hub.accounts.isEmpty {
                        Button("Заблокировать", systemImage: "lock") { hub.lock() }
                    } else {
                        Button("Удалить API ID и API hash", role: .destructive) {
                            perform { try hub.forgetAPICredentials(); dismiss() }
                        }
                    }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }
            .navigationTitle("Настройки")
            .inlineTitle()
            .toolbar {
                if showsDone {
                    ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
                }
            }
            .clientSheet(isPresented: $profile) {
                if let account {
                    DeviceProfileSheet(profile: account.settings.device, title: "Профиль устройства", action: "Сохранить") {
                        try account.changeDevice($0)
                    }
                }
            }
            .clientSheet(isPresented: $proxy) { ProxyScreen(hub: hub) }
            .confirmationDialog("Удалить локальную историю этого аккаунта?", isPresented: $eraseArchive, titleVisibility: .visible) {
                Button("Удалить историю", role: .destructive) {
                    perform { try account?.history.clear() }
                }
            }
            .confirmationDialog(account?.sessionEnded == true ? "Удалить данные этого аккаунта с \(ClientPlatform.device)?" : "Завершить сессию и удалить данные аккаунта с этого \(ClientPlatform.device)?", isPresented: $logout, titleVisibility: .visible) {
                Button(account?.sessionEnded == true ? "Удалить данные" : "Выйти", role: .destructive) {
                    Task {
                        do {
                            try await account?.logout()
                            if showsDone { dismiss() }
                        }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}
