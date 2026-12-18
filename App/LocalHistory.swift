import Foundation
import Observation

struct ArchiveSettings: Codable, Equatable {
    enum Scope: String, CaseIterable, Codable {
        case off, selected, all

        var title: String {
            switch self {
            case .off: "Выключено"
            case .selected: "Выбранные чаты"
            case .all: "Все чаты"
            }
        }
    }

    enum Retention: String, CaseIterable, Codable {
        case week, month, threeMonths, forever

        var title: String {
            switch self {
            case .week: "7 дней"
            case .month: "30 дней"
            case .threeMonths: "90 дней"
            case .forever: "Бессрочно"
            }
        }

        func cutoff(at now: Date) -> Date? {
            let days: Double
            switch self {
            case .week: days = 7
            case .month: days = 30
            case .threeMonths: days = 90
            case .forever: return nil
            }
            return now.addingTimeInterval(-days * 86_400)
        }
    }

    var scope: Scope
    var retention: Retention
    var selectedChats: Set<Int64> = []

    func includes(_ chat: ChatSummary) -> Bool {
        guard !chat.isSecret, chat.autoDelete == 0 else { return false }
        return includes(chat.id)
    }

    func includes(_ chatID: Int64) -> Bool {
        switch scope {
        case .off: return false
        case .selected: return selectedChats.contains(chatID)
        case .all: return true
        }
    }
}

struct HistoryRecord: Codable, Identifiable {
    var chatTitle: String
    var message: ChatMessage
    var versions: [String] = []
    var removed = false
    var media: String?
    var id: Int64 { message.id }
}

private struct ArchiveContents: Codable {
    var records: [String: HistoryRecord] = [:]
    var clearedThrough: Int64 = 0
    var clearedChats: [Int64: Int64] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.records) {
            records = try container.decode([String: HistoryRecord].self, forKey: .records)
            clearedThrough = try container.decode(Int64.self, forKey: .clearedThrough)
            clearedChats = try container.decode([Int64: Int64].self, forKey: .clearedChats)
        } else {
            records = try decoder.singleValueContainer().decode([String: HistoryRecord].self)
        }
    }

    func wasCleared(_ message: ChatMessage) -> Bool {
        message.timestamp <= max(clearedThrough, clearedChats[message.chatID] ?? 0)
    }

    mutating func noteClear(chat: Int64?, at now: Date) {
        let timestamp = Int64(now.timeIntervalSince1970)
        if let chat {
            clearedChats[chat] = max(timestamp, clearedChats[chat] ?? 0)
        } else {
            clearedThrough = max(timestamp, clearedThrough)
            clearedChats = clearedChats.filter { $0.value > clearedThrough }
        }
    }
}

@Observable @MainActor
final class LocalHistory {
    private let directory: URL
    private let manifest: URL
    private let key: Data
    private var contents: ArchiveContents
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    private(set) var retention: ArchiveSettings.Retention
    private(set) var hasStorageError = false

    init(directory: URL, key: Data, retention: ArchiveSettings.Retention = .forever) throws {
        self.directory = try LocalVault.protectedDirectory(directory)
        self.key = key
        self.retention = retention
        manifest = directory.appending(path: "history.sealed")
        if FileManager.default.fileExists(atPath: manifest.path) {
            contents = try LocalVault.openSealed(ArchiveContents.self, in: manifest, key: key)
        } else {
            contents = ArchiveContents()
        }
        pruneExpired()
        do { try removeUnreferencedMedia() }
        catch { hasStorageError = true }
    }

    func items(in chatID: Int64? = nil, changesOnly: Bool = false) -> [HistoryRecord] {
        let cutoff = retention.cutoff(at: .now)
        return contents.records.values.filter {
            isWithinRetention($0.message, cutoff: cutoff) &&
                (chatID == nil || $0.message.chatID == chatID) && (!changesOnly || $0.removed || !$0.versions.isEmpty)
        }.sorted { ($0.message.timestamp, $0.id) > ($1.message.timestamp, $1.id) }
    }

    func ingest(_ messages: [ChatMessage], chat: ChatSummary) {
        guard !chat.isSecret && chat.autoDelete == 0 else { return }
        let cutoff = retention.cutoff(at: .now)
        var changed = false
        for message in messages where message.chatID == chat.id && message.canArchive && isWithinRetention(message, cutoff: cutoff) {
            guard !contents.wasCleared(message) else { continue }
            var message = message
            message.discardPresentationData()
            let key = recordID(message)
            if let existing = contents.records[key] {
                guard !existing.removed && message.edit >= existing.message.edit && message != existing.message else { continue }
                update(message, record: existing, key: key)
            } else {
                contents.records[key] = HistoryRecord(chatTitle: chat.title, message: message)
            }
            changed = true
        }
        if changed { scheduleSave() }
    }

    func edited(chat: Int64, id: Int64, content: TDObject, edit: Int64? = nil) {
        let key = recordID(chat, id)
        guard let record = contents.records[key], !record.removed else { return }
        var message = record.message
        if let edit { message.edit = edit }
        else { message.apply(content) }
        message.discardPresentationData()
        if message.canArchive {
            update(message, record: record, key: key)
        } else {
            discard(key)
        }
        scheduleSave()
    }

    func deleted(chat: Int64, ids: [Int64]) {
        var changed = false
        for id in ids {
            let key = recordID(chat, id)
            if var record = contents.records[key], !record.removed {
                record.removed = true
                contents.records[key] = record
                changed = true
            }
        }
        if changed { scheduleSave() }
    }

    func forgetMessages(chat: Int64, ids: Set<Int64>) throws {
        try removeRecords { $0.message.chatID == chat && ids.contains($0.message.id) }
    }

    func forgetChat(_ chat: Int64) {
        guard contents.records.values.contains(where: { $0.message.chatID == chat }) else { return }
        do { try clear(chat: chat) }
        catch { hasStorageError = true }
    }

    func setRetention(_ retention: ArchiveSettings.Retention) {
        self.retention = retention
        pruneExpired()
    }

    func pruneExpired(at now: Date = .now) {
        guard let cutoff = retention.cutoff(at: now) else { return }
        do { try removeRecords { !isWithinRetention($0.message, cutoff: cutoff) } }
        catch { hasStorageError = true }
    }

    func clear(chat: Int64? = nil) throws {
        var cleared = contents
        cleared.noteClear(chat: chat, at: .now)
        cleared.records = contents.records.filter { chat != nil && $0.value.message.chatID != chat }
        do {
            try commit(cleared)
            try removeUnreferencedMedia()
        } catch {
            hasStorageError = true
            throw error
        }
    }

    func flushPending() {
        if saveTask != nil { flush() }
    }

    private func flush() {
        saveTask?.cancel()
        saveTask = nil
        do {
            try LocalVault.saveSealed(contents, in: manifest, key: key)
            hasStorageError = false
        } catch {
            hasStorageError = true
        }
    }

    private func isWithinRetention(_ message: ChatMessage, cutoff: Date?) -> Bool {
        cutoff.map { message.date >= $0 } ?? true
    }

    private func storedMediaURL(for record: HistoryRecord) -> URL? {
        guard let path = record.media, let component = UUID(uuidString: path) else { return nil }
        let url = directory.appending(path: component.uuidString)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func removeRecords(where shouldRemove: (HistoryRecord) -> Bool) throws {
        var remaining = contents
        remaining.records = contents.records.filter { !shouldRemove($0.value) }
        guard remaining.records.count != contents.records.count else { return }
        try commit(remaining)
        try removeUnreferencedMedia()
    }

    private func commit(_ updated: ArchiveContents) throws {
        try LocalVault.saveSealed(updated, in: manifest, key: key)
        contents = updated
        saveTask?.cancel()
        saveTask = nil
        hasStorageError = false
    }

    private func removeUnreferencedMedia() throws {
        let active = Set(contents.records.values.compactMap(\.media))
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for file in files where UUID(uuidString: file.lastPathComponent) != nil && !active.contains(file.lastPathComponent) {
            try FileManager.default.removeItem(at: file)
        }
    }

    private func recordID(_ message: ChatMessage) -> String { recordID(message.chatID, message.id) }
    private func recordID(_ chat: Int64, _ message: Int64) -> String { "\(chat)/\(message)" }

    private func update(_ message: ChatMessage, record: HistoryRecord, key: String) {
        var record = record
        if record.message.text != message.text, record.versions.last != record.message.text {
            record.versions.append(record.message.text)
            record.versions = Array(record.versions.suffix(8))
        }
        record.message = message
        contents.records[key] = record
    }

    private func discard(_ key: String) {
        guard let record = contents.records[key] else { return }
        if let file = storedMediaURL(for: record) { try? FileManager.default.removeItem(at: file) }
        contents.records.removeValue(forKey: key)
    }

    private func scheduleSave() {
        if contents.records.count > 2_000 {
            let ordered = contents.records.values.sorted { ($0.message.timestamp, $0.id) > ($1.message.timestamp, $1.id) }
            for record in ordered.dropFirst(2_000) { discard(recordID(record.message)) }
        }
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) }
            catch { return }
            self?.pruneExpired()
            guard self?.saveTask != nil else { return }
            self?.flush()
        }
    }
}
