import SwiftUI

enum AppTheme: String, Codable, CaseIterable {
    case system, light, dark
    var title: String {
        switch self { case .system: "Как в \(ClientPlatform.system)"; case .light: "Светлая"; case .dark: "Тёмная" }
    }
    var scheme: ColorScheme? {
        switch self { case .system: nil; case .light: .light; case .dark: .dark }
    }
}

enum MessageSize: String, Codable, CaseIterable {
    case small, standard, large
    var title: String {
        switch self { case .small: "Меньше"; case .standard: "Обычный"; case .large: "Крупнее" }
    }
    var font: Font {
        switch self { case .small: .subheadline; case .standard: .body; case .large: .title3 }
    }
}

struct ChatPreferences: Codable, Equatable {
    var theme = AppTheme.system
    var size = MessageSize.standard
    var previews = true
    var compact = false
    var preload = true
    var avatars = true
    private var inlineMedia: Bool?
    var showThumbnails: Bool {
        get { inlineMedia ?? true }
        set { inlineMedia = newValue }
    }
    var stories = true
    var globalSearch = true
    private(set) var pins = [Int64]()
    mutating func pin(_ id: Int64, enabled: Bool) {
        pins.removeAll { $0 == id }
        if enabled && id != 0 { pins.insert(id, at: 0) }
    }
    func ordered(_ chats: [ChatSummary]) -> [ChatSummary] {
        let order = Dictionary(pins.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return chats.sorted { a, b in
            let left = order[a.id] ?? Int.max
            let right = order[b.id] ?? Int.max
            if left != right { return left < right }
            func rank(_ room: ChatSummary) -> Int64 {
                if room.localOnly == true { return min(Int64(Int32.max), max(0, room.lastDate ?? 0)) << 32 }
                return max(room.order, room.archivedOrder)
            }
            return (rank(a), a.id) > (rank(b), b.id)
        }
    }
}

enum ActionIssue: LocalizedError {
    case speechUnavailable, stale, forbidden, emptyName, invalidHandle, longBio, missingMessage, localCleanup, incompleteProfile, noEdit
    var errorDescription: String? {
        switch self {
        case .speechUnavailable: "Telegram не разрешает расшифровку. Проверьте длительность записи и доступные попытки."
        case .stale: "Данные изменились. Закройте этот экран и откройте его снова."
        case .forbidden: "Telegram не разрешает это действие. Проверьте права в чате."
        case .emptyName: "Введите имя. Имя и фамилия могут содержать до 64 символов каждое."
        case .invalidHandle: "Введите от 5 до 32 латинских букв, цифр или подчёркиваний. Начните с буквы."
        case .longBio: "Сократите текст «О себе» и уберите переносы строк."
        case .missingMessage: "Сообщение изменилось или уже удалено. Обновите переписку."
        case .localCleanup: "Telegram выполнил действие. Часть локальных данных осталась на \(ClientPlatform.device). Проверьте локальную историю и черновики."
        case .incompleteProfile: "Часть изменений сохранена. Проверьте профиль и повторите оставшиеся изменения."
        case .noEdit: "Изменить это сообщение уже нельзя."
        }
    }
}

struct ProfileForm: Equatable {
    var first: String
    var last: String
    var handle: String
    var bio: String

    init(user: TelegramUser, bio: String) {
        first = user.firstName
        last = user.lastName
        handle = user.editableUsername
        self.bio = bio
    }

    func changes(from old: Self, limit: Int) throws -> [TDObject] {
        func clean(_ s: String) -> String { TextSafety.clean(s).trimmingCharacters(in: .whitespacesAndNewlines) }
        var updates = [TDObject]()
        let name = clean(first)
        let family = clean(last)
        let username = String(clean(handle).trimmingPrefix("@"))
        let about = clean(bio)
        if first != old.first || last != old.last {
            guard (1...64).contains(name.unicodeScalars.count), family.unicodeScalars.count <= 64,
                  !(name + family).contains(where: \.isNewline) else { throw ActionIssue.emptyName }
            if name != old.first || family != old.last {
                updates.append(td("setName", ["first_name": name, "last_name": family]))
            }
        }
        if about != old.bio && bio != old.bio {
            guard !about.contains(where: \.isNewline), about.unicodeScalars.count <= limit else { throw ActionIssue.longBio }
            updates.append(td("setBio", ["bio": about]))
        }
        if handle != old.handle && username != old.handle {
            guard handle.isEmpty || ((5...32).contains(username.count) && username.first?.isLetter == true &&
                username.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }))
            else { throw ActionIssue.invalidHandle }
            updates.append(td("setUsername", ["username": username]))
        }
        return updates
    }
}

struct Removal: Identifiable {
    enum Target: Equatable {
        case messages([Int64]), chat, clear, leave
    }
    let id = UUID()
    let chatID: Int64
    let title: String
    let target: Target
    let justMe: Bool
    let everyone: Bool

    init(chat: ChatSummary, target: Target, rights: [TDObject]) throws {
        guard chat.id != 0, !chat.isSecret else { throw ActionIssue.forbidden }
        self.chatID = chat.id
        self.target = target
        title = chat.title
        switch target {
        case .messages(let ids):
            guard !ids.isEmpty, ids.count <= 100, ids.count == rights.count,
                  Set(ids).count == ids.count, ids.allSatisfy({ $0 > 0 }),
                  rights.allSatisfy({ $0.type == "messageProperties" }) else { throw ActionIssue.missingMessage }
            justMe = chat.type != "chatTypeSupergroup" && rights.allSatisfy { $0.bool("can_be_deleted_only_for_self") }
            everyone = rights.allSatisfy { $0.bool("can_be_deleted_for_all_users") }
        case .leave:
            guard chat.isGroup else { throw ActionIssue.forbidden }
            justMe = true
            everyone = false
        case .chat, .clear:
            guard let raw = rights.first, raw.type == "chat", raw.int("id") == chat.id,
                  raw.object("type").type == chat.type, target != .chat || chat.type == "chatTypePrivate"
            else { throw ActionIssue.forbidden }
            justMe = raw.bool("can_be_deleted_only_for_self")
            everyone = chat.type == "chatTypePrivate" && raw.bool("can_be_deleted_for_all_users")
        }
        guard justMe || everyone else { throw ActionIssue.forbidden }
    }

    func request(revoke: Bool) throws -> TDObject {
        guard revoke ? everyone : justMe else { throw ActionIssue.forbidden }
        switch target {
        case .messages(let ids):
            return td("deleteMessages", ["chat_id": chatID, "message_ids": ids, "revoke": revoke])
        case .chat, .clear:
            return td("deleteChatHistory", ["chat_id": chatID, "remove_from_chat_list": target == .chat, "revoke": revoke])
        case .leave:
            return td("leaveChat", ["chat_id": chatID])
        }
    }

    var question: String {
        switch target {
        case .messages(let ids): ids.count == 1 ? "Удалить сообщение?" : "Удалить выбранные сообщения (\(ids.count))?"
        case .chat: "Удалить чат «\(title)»?"
        case .clear: "Очистить переписку в «\(title)»?"
        case .leave: "Покинуть «\(title)»?"
        }
    }
}

struct SpeechTrial: Equatable {
    let count: Int
    let left: Int
    let maximum: Int
    let reset: Date?
    init(_ raw: TDObject) {
        count = max(0, Int(raw.int("weekly_count")))
        left = max(0, Int(raw.int("left_count")))
        maximum = max(0, Int(raw.int("max_media_duration")))
        let next = raw.int("next_reset_date")
        reset = next > 0 ? Date(timeIntervalSince1970: Double(next)) : nil
    }
    var summary: String {
        if count == 0 { return "Telegram не предоставил бесплатных попыток." }
        var result = "Бесплатных попыток на неделю осталось \(left) из \(count)."
        if maximum > 0 { result += " До \(maximum) с на запись." }
        if left == 0, let reset { result += " Обновление \(reset.formatted(date: .abbreviated, time: .shortened))." }
        return result
    }
}

struct VoiceNote: Hashable {
    let fileID: Int64
    let duration: Int64
    let transcript: String?
    let pending: Bool
    let failed: Bool

    init?(_ content: TDObject) {
        guard content.type == "messageVoiceNote" else { return nil }
        let note = content.object("voice_note")
        let file = note.object("voice")
        guard file.type == "file", file.int("id") > 0 else { return nil }
        fileID = file.int("id")
        duration = min(max(0, note.int("duration")), 86400)
        let result = note.object("speech_recognition_result")
        pending = result.type == "speechRecognitionResultPending"
        failed = result.type == "speechRecognitionResultError"
        let text = result.type == "speechRecognitionResultText" ? result.string("text")
            : (pending ? result.string("partial_text") : "")
        transcript = text.isEmpty ? nil : TextSafety.clean(String(text.prefix(16384)))
    }

    var time: String { String(format: "%lld:%02lld", duration / 60, duration % 60) }
}

struct VoiceRow: View {
    let account: TelegramAccount
    let message: ChatMessage
    let note: VoiceNote
    @State private var confirm = false
    @State private var running = false
    @State private var error: String?
    private var trial: String {
        if account.me?.isPremium == true { return "" }
        return account.trial?.summary ?? "Доступность бесплатной расшифровки определяет Telegram."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "waveform").font(.title3)
                Text(note.time).monospacedDigit()
                if running || note.pending {
                    ProgressView().controlSize(.small)
                } else if note.transcript == nil {
                    Button(note.failed ? "Повторить" : "В текст") { confirm = true }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
            }
            .font(.subheadline)
            if let text = note.transcript {
                Text(verbatim: text).font(account.preferences.size.font).textSelection(.enabled)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            else if note.failed { Text("Не удалось распознать речь.").font(.footnote).foregroundStyle(.secondary) }
        }
        .confirmationDialog("Расшифровать это голосовое?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Расшифровать в Telegram") {
                guard !running else { return }
                running = true
                error = nil
                let approved = message
                Task {
                    defer { running = false }
                    do { try await account.transcribe(approved) }
                    catch is CancellationError {}
                    catch { self.error = error.localizedDescription }
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Telegram может передать аудио Google для распознавания. Разрешение действует только для этой записи. \(trial)")
        }
    }
}

struct ChatSettingsScreen: View {
    let account: TelegramAccount
    @State private var error: String?
    @State private var cleared = false

    private func setting<T>(_ key: WritableKeyPath<ChatPreferences,T>) -> Binding<T> {
        Binding(get: { account.preferences[keyPath: key] }, set: { value in
            do { try account.changePreferences { $0[keyPath: key] = value } }
            catch { self.error = error.localizedDescription }
        })
    }

    var body: some View {
        Form {
            Section("Оформление") {
                Picker("Тема", selection: setting(\.theme)) {
                    ForEach(AppTheme.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Текст сообщений", selection: setting(\.size)) {
                    ForEach(MessageSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Text("Так выглядит текст в переписке")
                    .font(account.preferences.size.font).padding(.horizontal, 12).padding(.vertical, 9)
                    .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            Section("Список чатов") {
                Toggle("Компактный вид", isOn: setting(\.compact))
                Toggle("Текст последних сообщений", isOn: setting(\.previews))
                Toggle("Лента историй", isOn: setting(\.stories))
            }
            Section {
                Toggle("Глобальный поиск", isOn: setting(\.globalSearch))
                Toggle("Превью фото и видео", isOn: setting(\.showThumbnails))
                Toggle("Загружать аватарки", isOn: setting(\.avatars))
                Toggle("Предзагрузка переписки", isOn: setting(\.preload))
                Button(cleared ? "Кэш в памяти очищен" : "Очистить кэш в памяти") {
                    account.clearTransientCaches()
                    cleared = true
                }
            } header: { Text("Данные") } footer: {
                Text("Глобальный поиск отправляет запросы в Telegram. Предзагрузка запрашивает последние сообщения первых трёх чатов. Превью используют миниатюры до 256 КиБ. Очистка освобождает кэш превью, аватарок и страниц в памяти, сохраняя историю и черновики.")
            }
            Section {
                LabeledContent("Закреплённые чаты", value: account.preferences.pins.count.formatted())
            } footer: {
                Text("Закрепить чат можно в его контекстном меню. Порядок и настройки действуют для этого аккаунта на этом \(ClientPlatform.device).")
            }
        }
        .screenBackground()
        .tint(Color.accentColor)
        .navigationTitle("Чаты и оформление")
        .inlineTitle()
        .alert("Настройки", isPresented: isPresent($error)) { Button("OK") {} } message: { Text(error ?? "") }
    }
}

struct EditProfileScreen: View {
    let account: TelegramAccount
    @State private var original: ProfileForm
    @State private var form: ProfileForm
    @State private var busy = false
    @State private var confirm = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(account: TelegramAccount, original: ProfileForm) {
        self.account = account
        _original = State(initialValue: original)
        _form = State(initialValue: original)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { ProfilePhotoEditor(account: account, busy: $busy) }
                Section("Имя") {
                    TextField("Имя", text: $form.first)
                    TextField("Фамилия", text: $form.last)
                }
                Section {
                    HStack {
                        Text("@").foregroundStyle(.secondary)
                        TextField("Имя пользователя", text: $form.handle)
                            .literalInput().autocorrectionDisabled()
                            #if os(iOS)
                            .keyboardType(.asciiCapable)
                            #endif
                    }
                } footer: { Text("Это публичное имя. Чтобы убрать его, оставьте поле пустым.") }
                Section {
                    TextField("Расскажите о себе", text: $form.bio, axis: .vertical)
                        .lineLimit(2...5)
                } header: { Text("О себе") } footer: {
                    Text("\(form.bio.unicodeScalars.count) из \(account.bioLimit)").monospacedDigit()
                }
                if let error { Text(error).font(.footnote) }
            }
            .screenBackground()
            .autocorrectionDisabled()
            .disabled(busy)
            .navigationTitle("Изменить профиль")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() }
                    else {
                        Button("Сохранить") {
                            if !original.handle.isEmpty && form.handle != original.handle { confirm = true }
                            else { save() }
                        }.disabled(form == original)
                    }
                }
            }
            .confirmationDialog("Изменить @\(original.handle)?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Сохранить", role: .destructive) { save() }
            } message: { Text("Прежнее имя пользователя может занять другой человек.") }
            .interactiveDismissDisabled(busy)
        }
    }

    private func save() {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await account.saveProfile(form, original: original); dismiss() }
            catch {
                self.error = error.localizedDescription
                if let user = account.me { original = ProfileForm(user: user, bio: account.bio) }
            }
        }
    }
}

struct EditMessageScreen: View {
    let account: TelegramAccount
    let original: ChatMessage
    @State private var text: String
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(account: TelegramAccount, message: ChatMessage) {
        self.account = account
        original = message
        _text = State(initialValue: message.displayText)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Текст", text: $text, axis: .vertical).focused($focused)
                        .lineLimit(3...12).autocorrectionDisabled()
                } footer: { Text("Изменения будут отправлены обычным текстом без исходного форматирования.") }
                if let error { Text(error).font(.footnote) }
            }
            .screenBackground()
            .disabled(saving)
            .navigationTitle("Изменить сообщение").inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        saving = true
                        Task {
                            defer { saving = false }
                            do { try await account.editText(original, to: text); dismiss() }
                            catch { self.error = error.localizedDescription }
                        }
                    }.disabled(saving || text == original.displayText || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .interactiveDismissDisabled(saving)
            .onAppear { focused = true }
        }
    }
}

@Observable @MainActor
final class RemovalFlow {
    var plan: Removal?
    var error: String?
    var busy = false

    func prepare(_ account: TelegramAccount, chat: ChatSummary, target: Removal.Target) {
        guard !busy, plan == nil else { return }
        busy = true
        Task {
            defer { busy = false }
            do { plan = try await account.planRemoval(target, chat: chat) }
            catch { self.error = error.localizedDescription }
        }
    }

    func apply(_ plan: Removal, account: TelegramAccount, revoke: Bool, done: @escaping (Removal.Target) -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await account.performRemoval(plan, revoke: revoke)
                done(plan.target)
            } catch ActionIssue.localCleanup {
                done(plan.target)
                self.error = ActionIssue.localCleanup.localizedDescription
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct RemovalPrompt: ViewModifier {
    let account: TelegramAccount
    @Bindable var flow: RemovalFlow
    var done: (Removal.Target) -> Void = { _ in }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if flow.busy { ProgressView().padding(10).background(.regularMaterial, in: Circle()) }
            }
            .confirmationDialog(flow.plan?.question ?? "Удаление", isPresented: Binding(
                get: { flow.plan != nil }, set: { if !$0 { flow.plan = nil } }
            ), titleVisibility: .visible, presenting: flow.plan) { plan in
                if plan.justMe {
                    Button(plan.target == .leave ? "Покинуть" : "Удалить у меня", role: .destructive) {
                        flow.apply(plan, account: account, revoke: false, done: done)
                    }
                }
                if plan.everyone {
                    Button("Удалить у всех", role: .destructive) {
                        flow.apply(plan, account: account, revoke: true, done: done)
                    }
                }
                Button("Отмена", role: .cancel) {}
            } message: { plan in
                if plan.target == .leave {
                    Text("Для возвращения может потребоваться приглашение. Сохранённая локальная история останется на \(ClientPlatform.device).")
                } else {
                    Text("Полученные сообщения и их правки останутся в локальной истории. Очистить её можно отдельно.")
                }
            }
            .alert("Удаление", isPresented: isPresent($flow.error)) {
                Button("ОК", role: .cancel) {}
            } message: { Text(flow.error ?? "") }
    }
}

struct ChatMenuActions: View {
    let account: TelegramAccount
    let chat: ChatSummary
    let removal: RemovalFlow
    @Binding var error: String?
    var only: Part = .all
    enum Part { case leading, trailing, all }

    var body: some View {
        if chat.isListed {
            if only != .trailing {
                let pinned = account.preferences.pins.contains(chat.id)
                Button(pinned ? "Открепить" : "Закрепить", systemImage: pinned ? "pin.slash" : "pin") {
                    do { try account.changePreferences { $0.pin(chat.id, enabled: !pinned) } }
                    catch { self.error = error.localizedDescription }
                }
                Button(chat.isMuted ? "Включить уведомления" : "Без звука", systemImage: chat.isMuted ? "bell" : "bell.slash") {
                    perform { try await account.muteChat(chat, muted: !chat.isMuted) }
                }
            }
            if only != .leading {
                Button(chat.inArchive ? "Вернуть из архива" : "В архив", systemImage: chat.inArchive ? "tray.and.arrow.up" : "archivebox") {
                    perform { try await account.moveChat(chat) }
                }
                if only == .all && !chat.isChannel {
                    Button("Очистить переписку", systemImage: "eraser", role: .destructive) {
                        removal.prepare(account, chat: chat, target: .clear)
                    }
                }
                if chat.isGroup || chat.type == "chatTypePrivate" {
                    Button(chat.isGroup ? "Покинуть" : "Удалить чат", systemImage: chat.isGroup ? "rectangle.portrait.and.arrow.right" : "trash", role: .destructive) {
                        removal.prepare(account, chat: chat, target: chat.isGroup ? .leave : .chat)
                    }
                }
            }
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await action() }
            catch { self.error = error.localizedDescription }
        }
    }
}

enum ChatDates {
    static func headers(_ messages: [ChatMessage], calendar: Calendar = .current) -> [Int64: Date] {
        var days = [Int64: Date]()
        var previous: DateInterval?
        for message in messages where message.timestamp > 0 {
            let time = message.date
            if let previous, time >= previous.start && time < previous.end { continue }
            previous = calendar.dateInterval(of: .day, for: time)
            days[message.id] = time
        }
        return days
    }
}
