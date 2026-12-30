import Foundation
import Observation

// A saved identity need not keep a TDLib instance or an open SQLite database.
@Observable @MainActor
final class AccountProfile: Identifiable {
    let id: UUID
    var session: TelegramAccount?
    @ObservationIgnored private lazy var cached = try? LocalVault.get(AccountSettings.self, name: "settings.\(id.uuidString)")

    init(_ id: UUID, session: TelegramAccount? = nil) {
        self.id = id
        self.session = session
    }

    private var settings: AccountSettings? { session?.settings ?? cached }
    var name: String { session?.displayName.nonempty ?? settings?.lastName ?? "" }
    var label: String? { settings?.localLabel }
    var handle: String? { session?.me?.username ?? settings?.lastHandle }
    var ended: Bool { settings?.sessionEnded == true }
    func title(_ index: Int) -> String { label ?? name.nonempty ?? "Аккаунт \(index + 1)" }

    func matches(_ text: String, index: Int) -> Bool {
        guard !text.isEmpty else { return true }
        return title(index).localizedStandardContains(text) || name.localizedStandardContains(text)
            || (handle.map { "@\($0)".localizedStandardContains(text) } ?? false)
            || String(index + 1) == text
    }

    func unload() {
        cached = session?.settings
        session = nil
    }
}

private extension String {
    var nonempty: String? { isEmpty ? nil : self }
}

@Observable @MainActor
final class AccountHub {
    private let defaults: UserDefaults
    private var root: URL?
    private(set) var credentialsConfigured = false
    private(set) var profiles: [AccountProfile] = []
    private(set) var selectedID: UUID?
    private(set) var foreground = false
    private(set) var error: String?
    private(set) var proxy: MTProtoProxy?
    private var networkSettingsAvailable = false
    private var credentials: TelegramCredentials?
    private var byID: [UUID: AccountProfile] = [:]
    @ObservationIgnored private var startSessions: Task<Void, Never>?
    var accounts: [TelegramAccount] { profiles.compactMap(\.session) }
    var selected: TelegramAccount? { selectedID.flatMap { byID[$0]?.session } }
    var selectedProfile: AccountProfile? { selectedID.flatMap { byID[$0] } }
    var needsRecovery: Bool { !networkSettingsAvailable || (!profiles.isEmpty && selected == nil) }

    var syncAll: Bool {
        didSet {
            defaults.set(syncAll, forKey: "foregroundSyncAll")
            updateConnections()
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        syncAll = defaults.object(forKey: "foregroundSyncAll") as? Bool ?? true
        let saved = defaults.string(forKey: "account.selected").flatMap(UUID.init(uuidString:))
        var seen = Set<UUID>()
        for value in defaults.stringArray(forKey: "account.ids") ?? [] {
            guard let id = UUID(uuidString: value), seen.insert(id).inserted else { continue }
            let profile = AccountProfile(id)
            profiles.append(profile)
            byID[id] = profile
        }
        selectedID = saved.flatMap { byID[$0]?.id } ?? profiles.first?.id
        restore()
    }

    func restore() {
        do {
            root = try LocalVault.root()
            proxy = try LocalVault.get(MTProtoProxy.self, name: "network.mtproto")
            credentials = try LocalVault.get(TelegramCredentials.self, name: "telegram.api")
            credentialsConfigured = credentials != nil
            networkSettingsAvailable = true
            if let profile = selectedProfile { try load(profile) }
            error = nil
            updateConnections()
        } catch { self.error = error.localizedDescription }
    }

    func setScene(active: Bool, background: Bool) {
        guard active != foreground else { return }
        foreground = active
        if active && needsRecovery { restore() }
        else { updateConnections() }
    }

    private func persistIDs() {
        defaults.set(profiles.map { $0.id.uuidString }, forKey: "account.ids")
    }

    private func load(_ profile: AccountProfile) throws {
        guard profile.session == nil else { return }
        guard let credentials, let root else { throw SetupError.invalidCredentials }
        profile.session = try makeAccount(profile.id, credentials, root)
    }

    func configure(id: String, hash: String) throws {
        guard profiles.isEmpty, let credentials = TelegramCredentials(id: id, hash: hash) else {
            throw SetupError.invalidCredentials
        }
        try LocalVault.save(credentials, name: "telegram.api")
        self.credentials = credentials
        credentialsConfigured = true
    }

    func add(device: DeviceProfile, label: String = "") throws {
        guard networkSettingsAvailable, let root, let credentials else { throw SetupError.noSlot }
        guard device.valid else { throw SetupError.invalidProfile }
        let id = UUID()
        let settings = AccountSettings(device: device, localLabel: AccountSettings.label(label))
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
        let profile = AccountProfile(id, session: account)
        profiles.append(profile)
        byID[id] = profile
        persistIDs()
        select(id)
    }

    func select(_ id: UUID) {
        guard let profile = byID[id] else { return }
        do { try load(profile) }
        catch { self.error = error.localizedDescription; return }
        let previous = selectedProfile
        if previous !== profile {
            previous?.session?.drafts.flush()
            previous?.session?.clearTransientCaches()
        }
        selectedID = id
        defaults.set(id.uuidString, forKey: "account.selected")
        if !syncAll, let previous, previous !== profile { deactivate(previous) }
        profile.session?.setForeground(networkSettingsAvailable && foreground)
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
        guard profiles.isEmpty else { throw SetupError.noSlot }
        try LocalVault.remove("telegram.api")
        credentials = nil
        credentialsConfigured = false
    }

    func dismissError() { error = nil }

    private func makeAccount(_ id: UUID, _ credentials: TelegramCredentials, _ root: URL) throws -> TelegramAccount {
        let session = try TelegramAccount(id: id, credentials: credentials, directory: root.appending(path: id.uuidString), proxy: proxy) { [weak self] id in
            self?.erase(id)
        }
        session.onIdle = { [weak self] in
            guard let self, !self.syncAll, self.selectedID != id else { return }
            self.byID[id]?.unload()
        }
        return session
    }

    private func erase(_ id: UUID) {
        if let account = byID[id]?.session {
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
        byID[id] = nil
        profiles.removeAll { $0.id == id }
        persistIDs()
        if selectedID == id { selectedID = nil }
        if let next = profiles.first, selectedID == nil { select(next.id) }
        if profiles.isEmpty { defaults.removeObject(forKey: "account.selected") }
    }

    private func deactivate(_ profile: AccountProfile) {
        guard let session = profile.session else { return }
        session.setForeground(false)
        session.releaseInactiveSession()
    }

    private func updateConnections() {
        startSessions?.cancel()
        startSessions = nil
        let active = networkSettingsAvailable && foreground
        selected?.setForeground(active)
        guard active && syncAll else {
            for profile in profiles where profile.id != selectedID {
                if syncAll { profile.session?.setForeground(false) }
                else { deactivate(profile) }
            }
            return
        }
        // Keep the selected chat responsive while restoring a long account list.
        startSessions = Task { [weak self] in
            guard let self else { return }
            var preceding = selected
            for profile in profiles {
                guard !Task.isCancelled, foreground, syncAll else { break }
                guard profile.id != selectedID, byID[profile.id] === profile, !profile.ended else { continue }
                // Bound startup contention. A stuck transport must not block other accounts.
                if let session = preceding, session.isConnectedForUI, !session.sessionEnded {
                    for _ in 0..<20 {
                        if session.transportReady || session.error != nil || !session.isConnectedForUI { break }
                        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    }
                }
                guard !Task.isCancelled, foreground, syncAll, byID[profile.id] === profile else { continue }
                if profile.id == selectedID { continue }
                do { try load(profile) }
                catch { self.error = error.localizedDescription; continue }
                profile.session?.setForeground(true)
                preceding = profile.session
                await Task.yield()
            }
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
