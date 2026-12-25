import Foundation
import LocalAuthentication
import Observation

@Observable @MainActor
final class AccountHub {
    private let defaults: UserDefaults
    private var root: URL?
    private(set) var credentialsConfigured = false
    private(set) var accounts: [TelegramAccount] = []
    private(set) var selectedID: UUID?
    private(set) var unlocked = false
    private(set) var foreground = false
    private(set) var authenticating = false
    private(set) var error: String?
    private(set) var proxy: MTProtoProxy?
    private var networkSettingsAvailable = false
    var syncAll: Bool {
        didSet {
            defaults.set(syncAll, forKey: "foregroundSyncAll")
            updateConnections()
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        syncAll = defaults.object(forKey: "foregroundSyncAll") as? Bool ?? true
        selectedID = defaults.string(forKey: "account.selected").flatMap(UUID.init(uuidString:))
        do {
            root = try LocalVault.root()
            proxy = try LocalVault.get(MTProtoProxy.self, name: "network.mtproto")
            networkSettingsAvailable = true
            credentialsConfigured = try LocalVault.get(TelegramCredentials.self, name: "telegram.api") != nil
        } catch {
            self.error = error.localizedDescription
        }
        unlocked = accountIDs.isEmpty
    }

    var selected: TelegramAccount? {
        accounts.first { $0.id == selectedID }
    }

    private var accountIDs: [UUID] {
        (defaults.stringArray(forKey: "account.ids") ?? []).compactMap(UUID.init(uuidString:))
    }

    func setScene(active: Bool, background: Bool) {
        foreground = active
        if background {
            unlocked = accountIDs.isEmpty
        }
        updateConnections()
    }

    func unlock() async {
        guard !authenticating else { return }
        authenticating = true
        defer { authenticating = false }
        let context = LAContext()
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Разблокировать Arivelna") else { return }
            if !networkSettingsAvailable {
                proxy = try LocalVault.get(MTProtoProxy.self, name: "network.mtproto")
                networkSettingsAvailable = true
            }
            if accounts.isEmpty && !accountIDs.isEmpty { try restore() }
            unlocked = true
            updateConnections()
        } catch let failure as LAError {
            if failure.code != .userCancel && failure.code != .appCancel && failure.code != .systemCancel {
                #if os(macOS)
                error = "Разблокируйте Arivelna с помощью Touch ID или пароля Mac."
                #else
                error = "Разблокируйте Arivelna с помощью Face ID или кода iPhone."
                #endif
            }
        } catch {
            self.error = error.localizedDescription
        }
        context.invalidate()
    }

    func lock() {
        unlocked = false
        updateConnections()
    }

    func configure(id: String, hash: String) throws {
        guard accountIDs.isEmpty, let credentials = TelegramCredentials(id: id, hash: hash) else {
            throw SetupError.invalidCredentials
        }
        try LocalVault.save(credentials, name: "telegram.api")
        credentialsConfigured = true
    }

    func add(device: DeviceProfile) throws {
        guard unlocked, let root,
              let credentials = try LocalVault.get(TelegramCredentials.self, name: "telegram.api") else {
            throw SetupError.noSlot
        }
        guard device.valid else { throw SetupError.invalidProfile }
        let id = UUID()
        let settings = AccountSettings(device: device)
        try LocalVault.save(settings, name: settingsName(id))
        let account: TelegramAccount
        do {
            account = try makeAccount(id, credentials, root)
        } catch {
            try? LocalVault.remove(settingsName(id))
            try? LocalVault.remove(keyName(id))
            let directory = root.appending(path: id.uuidString)
            if FileManager.default.fileExists(atPath: directory.path) { try? FileManager.default.removeItem(at: directory) }
            throw error
        }
        accounts.append(account)
        defaults.set((accountIDs + [id]).map(\.uuidString), forKey: "account.ids")
        select(id)
    }

    func select(_ id: UUID) {
        guard accounts.contains(where: { $0.id == id }) else { return }
        if selectedID != id {
            selected?.drafts.flush()
            selected?.clearTransientCaches()
        }
        selectedID = id
        defaults.set(id.uuidString, forKey: "account.selected")
        updateConnections()
    }

    func changeProxy(_ proxy: MTProtoProxy?) throws {
        if let proxy { try LocalVault.save(proxy, name: "network.mtproto") }
        else { try LocalVault.remove("network.mtproto") }
        self.proxy = proxy
        networkSettingsAvailable = true
        for account in accounts { account.changeProxy(proxy) }
        updateConnections()
    }

    func forgetAPICredentials() throws {
        guard accountIDs.isEmpty else { throw SetupError.noSlot }
        try LocalVault.remove("telegram.api")
        credentialsConfigured = false
    }

    func dismissError() { error = nil }

    private func restore() throws {
        guard let root, let credentials = try LocalVault.get(TelegramCredentials.self, name: "telegram.api") else {
            throw SetupError.invalidCredentials
        }
        credentialsConfigured = true
        accounts = try accountIDs.map { try makeAccount($0, credentials, root) }
        if selected == nil, let first = accounts.first { select(first.id) }
    }

    private func makeAccount(_ id: UUID, _ credentials: TelegramCredentials, _ root: URL) throws -> TelegramAccount {
        try TelegramAccount(id: id, credentials: credentials, directory: root.appending(path: id.uuidString), proxy: proxy) { [weak self] id in
            self?.erase(id)
        }
    }

    private func erase(_ id: UUID) {
        if let account = accounts.first(where: { $0.id == id }) {
            account.drafts.flush()
            account.history.closeForErasure()
        }
        do {
            try LocalVault.remove(keyName(id))
            try LocalVault.remove(settingsName(id))
            if let directory = root?.appending(path: id.uuidString),
               FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        } catch {
            self.error = "Часть локальных данных не удалось удалить. \(error.localizedDescription)"
        }
        accounts.removeAll { $0.id == id }
        defaults.set(accountIDs.filter { $0 != id }.map(\.uuidString), forKey: "account.ids")
        if selectedID == id { selectedID = nil }
        if let next = accounts.first, selectedID == nil { select(next.id) }
        if accounts.isEmpty { defaults.removeObject(forKey: "account.selected") }
    }

    private func updateConnections() {
        for account in accounts {
            let included = syncAll || account.id == selectedID
            account.setForeground(networkSettingsAvailable && unlocked && foreground && included)
            if !included { account.releaseInactiveSession() }
        }
    }

    private func settingsName(_ id: UUID) -> String { "settings.\(id.uuidString)" }
    private func keyName(_ id: UUID) -> String { "key.\(id.uuidString)" }

    enum SetupError: LocalizedError {
        case invalidCredentials, noSlot, invalidProfile
        var errorDescription: String? {
            switch self {
            case .invalidCredentials: "Проверьте API ID и API hash из настроек приложения Telegram."
            case .noSlot: "Сейчас невозможно добавить аккаунт."
            case .invalidProfile: "Укажите модель и версии. Максимум 96 байт в каждом поле."
            }
        }
    }
}
