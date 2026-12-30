import SwiftUI

struct StorageRecovery: View {
    let hub: AccountHub
    var body: some View {
        ContentUnavailableView {
            Label("Данные недоступны", systemImage: "externaldrive.badge.exclamationmark")
        } description: {
            Text("Проверьте доступ к связке ключей. Данные аккаунтов сохранены.")
        } actions: {
            Button("Повторить") { hub.restore() }.buttonStyle(.borderedProminent)
        }
    }
}

extension TelegramAccount {
    var localTitle: String {
        settings.localLabel ?? (displayName.isEmpty ? "Аккаунт" : displayName)
    }
}

struct AccountRow: View {
    @Environment(\.colorScheme) private var scheme
    let profile: AccountProfile
    let index: Int
    let selected: Bool

    var body: some View {
        let title = profile.title(index)
        HStack(spacing: 10) {
            if let account = profile.session {
                AvatarView(account: account, title: title, photo: account.me?.avatar, size: size)
            } else {
                Monogram(title: title, size: size)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(profile.ended ? "Сессия завершена" : detail)
                    .font(.caption).foregroundStyle(scheme == .dark ? Color.white.opacity(0.68) : Color.black.opacity(0.58))
            }.lineLimit(1)
            Spacer(minLength: 0)
            if selected {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.arivelnaBlue)
                    .accessibilityLabel("Выбран")
            }
        }.contentShape(Rectangle())
    }

    private var size: CGFloat {
        #if os(macOS)
        32
        #else
        42
        #endif
    }

    private var detail: String {
        if profile.label != nil && !profile.name.isEmpty { return profile.name }
        return profile.handle.map { "@\($0)" } ?? "№ \(index + 1)"
    }
}

struct LabelEditor: View {
    @Environment(\.dismiss) private var dismiss
    let account: TelegramAccount
    @State private var text: String
    @State private var error: String?

    init(account: TelegramAccount) {
        self.account = account
        _text = State(initialValue: account.settings.localLabel ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Например, Работа", text: $text)
                        .autocorrectionDisabled().literalInput()
                        .onChange(of: text) { _, value in text = String(value.prefix(48)) }
                    if !text.isEmpty { Button("Убрать подпись") { text = "" } }
                } header: {
                    Text(account.displayName.isEmpty ? "Аккаунт" : account.displayName)
                } footer: {
                    Text("Подпись видна только на этом устройстве. Ваше имя в Telegram останется прежним.")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .screenBackground()
            .navigationTitle("Личная подпись")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        do { try account.setLocalLabel(text); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
        }
    }
}
