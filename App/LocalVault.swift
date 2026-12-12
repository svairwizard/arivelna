import CryptoKit
import Foundation
import Observation
import Security

struct DeviceProfile: Codable, Equatable {
    var model = "iPhone 14 Pro Max"
    var system = "iOS 26.6"
    var client = "Arivelna 0.1.0"
    var language = "ru"

    mutating func updateLegacyClientName() -> Bool {
        guard ["QuietGram 0.1.0", "Xgram 0.1.0", "arivelna 0.1.0"].contains(client) else { return false }
        client = Self().client
        return true
    }

    var valid: Bool {
        [model, system, client].allSatisfy { field in
            !field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                field.utf8.count <= 96 &&
                !field.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        } && ["ru", "en"].contains(language)
    }

    var parameters: TDObject {
        [
            "device_model": model.trimmingCharacters(in: .whitespaces),
            "system_version": system.trimmingCharacters(in: .whitespaces),
            "application_version": client.trimmingCharacters(in: .whitespaces),
            "system_language_code": language
        ]
    }
}

struct TelegramCredentials: Codable {
    let id: Int32
    let hash: String

    init?(id: String, hash: String) {
        guard let number = Int32(id.trimmingCharacters(in: .whitespacesAndNewlines)),
              number > 0 else { return nil }
        let clean = hash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.utf8.count == 32, clean.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }
        self.id = number
        self.hash = clean.lowercased()
    }
}

struct GhostSettings: Codable, Equatable {
    var hideRead = true
    var hideStories = true
    var hideOnline = true
    var hideActions = true
    var returnOffline = true
    var warnBeforeStory = true
    var retainHistory = false

    var enabled: Bool { hideRead && hideStories && hideOnline && hideActions }

    mutating func enable() {
        hideRead = true
        hideStories = true
        hideOnline = true
        hideActions = true
        returnOffline = true
    }

    func permits(_ request: String) -> Bool {
        switch request {
        case "viewMessages", "openMessageContent", "sendMessageViewMetrics": !hideRead
        case "openStory", "closeStory": !hideStories
        case "sendChatAction": !hideActions
        default: true
        }
    }
}

struct AccountSettings: Codable {
    var device = DeviceProfile()
    var ghost = GhostSettings()
    var archive: ArchiveSettings?
    var sessionEnded: Bool?
    var lastDisconnect: SessionDiagnostics?

    var archiveSettings: ArchiveSettings {
        archive ?? ArchiveSettings(scope: ghost.retainHistory ? .all : .off,
                                   retention: ghost.retainHistory ? .forever : .month)
    }
}

@Observable @MainActor
final class LocalDrafts {
    private let file: URL
    private let key: Data
    private var texts: [Int64: String] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var dirty = false
    private(set) var hasStorageError = false

    init(file: URL, key: Data) {
        self.file = file
        self.key = key
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                texts = try LocalVault.openSealed([Int64: String].self, in: file, key: key)
            }
        } catch {
            hasStorageError = true
        }
    }

    func text(for chatID: Int64) -> String { texts[chatID] ?? "" }

    func set(_ text: String, for chatID: Int64) {
        guard text != self.text(for: chatID) else { return }
        texts[chatID] = text.isEmpty ? nil : text
        dirty = true
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) }
            catch { return }
            self?.flush()
        }
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard dirty else { return }
        do {
            if !texts.isEmpty {
                try LocalVault.saveSealed(texts, in: file, key: key)
            } else if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
            dirty = false
            hasStorageError = false
        } catch {
            hasStorageError = true
        }
    }
}

struct MTProtoProxy: Codable, Equatable {
    // Keep matching managed proxies already stored in existing TDLib databases.
    static let managedComment = "Xgram managed MTProto"
    let server: String
    let port: UInt16
    let secret: String

    init?(server: String, port: String, secret: String) {
        let host = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, host.utf8.count <= 253,
              host.utf8.allSatisfy({ (45...46).contains($0) || (48...58).contains($0) ||
                  (65...90).contains($0) || (97...122).contains($0) }),
              let number = UInt16(port.trimmingCharacters(in: .whitespacesAndNewlines)), number > 0,
              (16...512).contains(key.utf8.count),
              key.utf8.allSatisfy({ $0 == 43 || (45...57).contains($0) ||
                  (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 61 }) else { return nil }
        self.server = host
        self.port = number
        self.secret = key
    }

    var address: String { server.contains(":") ? "[\(server)]:\(port)" : "\(server):\(port)" }

    var addRequest: TDObject {
        let proxy = td("proxy", ["server": server, "port": port, "type": td("proxyTypeMtproto", ["secret": secret])])
        return td("addProxy", ["proxy": proxy, "enable": true, "comment": Self.managedComment])
    }
}

enum VaultError: LocalizedError {
    case keychain(OSStatus), invalidKey, storage

    var errorDescription: String? {
        switch self {
        case .keychain:
            "Хранилище ключей недоступно. Для входа нужен включённый код-пароль iPhone."
        case .invalidKey, .storage:
            "Не удалось открыть защищённое хранилище."
        }
    }
}

enum LocalVault {
    static func get<T: Decodable>(_ type: T.Type, name: String) throws -> T? {
        guard let data = try read(name) else { return nil }
        return try JSONDecoder().decode(type, from: data)
    }

    static func save(_ value: some Encodable, name: String) throws {
        try write(JSONEncoder().encode(value), name: name)
    }

    static func accountKey(_ id: UUID, create: Bool) throws -> Data {
        let name = "key.\(id.uuidString)"
        if let key = try read(name), key.count == 32 { return key }
        guard create else { throw VaultError.invalidKey }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try write(key, name: name)
        return key
    }

    private static func query(_ name: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.quietgram.vault",
            kSecAttrAccount as String: name,
            kSecAttrSynchronizable as String: false
        ]
    }

    private static func read(_ name: String) throws -> Data? {
        var query = query(name)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
        guard let data = item as? Data else { throw VaultError.invalidKey }
        return data
    }

    private static func write(_ data: Data, name: String) throws {
        let key = query(name)
        let values = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        ] as [String: Any]
        let update = SecItemUpdate(key as CFDictionary, values as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw VaultError.keychain(update) }
        let insert = SecItemAdd(key.merging(values) { _, value in value } as CFDictionary, nil)
        guard insert == errSecSuccess else { throw VaultError.keychain(insert) }
    }

    static func remove(_ name: String) throws {
        let status = SecItemDelete(query(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw VaultError.keychain(status)
        }
    }

    static func root() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        return try protectedDirectory(base.appending(path: "QuietGram", directoryHint: .isDirectory))
    }

    static func protectedDirectory(_ directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var directory = directory
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try directory.setResourceValues(resources)
        return directory
    }

    static func saveSealed(_ value: some Encodable, in file: URL, key: Data) throws {
        let raw = try JSONEncoder().encode(value)
        let sealed = try AES.GCM.seal(raw, using: SymmetricKey(data: key))
        guard let combined = sealed.combined else { throw VaultError.storage }
        try combined.write(to: file, options: [.atomic, .completeFileProtection])
    }

    static func openSealed<T: Decodable>(_ type: T.Type, in file: URL, key: Data) throws -> T {
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
        let raw = try AES.GCM.open(box, using: SymmetricKey(data: key))
        return try JSONDecoder().decode(type, from: raw)
    }
}
