import Foundation
import Observation
import CryptoKit
import ImageIO
import SQLite3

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
    var limitMiB: Int?
    var previewMiB: Int?
    var previewBudget: Int { min(24, max(2, previewMiB ?? 2)) * 1_048_576 }
    var keepMedia: Bool?
    var byteLimit: Int64 { Int64(min(1_048_576, max(0, limitMiB ?? 0))) * 1_048_576 }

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
    var mediaHasAudio: Bool?
    var mediaIdentity: String?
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
    private let database: ArchiveDatabase
    @ObservationIgnored private var copies: [Int64: ChatSummary]?
    @ObservationIgnored private var dirtyRooms = Set<Int64>()
    @ObservationIgnored private var reading = [Int64: ReadProgress]()
    private(set) var readRevision: UInt64 = 0
    private let key: Data
    @ObservationIgnored private var pending = [(ChatSummary, ChatMessage)]()
    @ObservationIgnored private var batchTask: Task<Void, Never>?
    private var contents: ArchiveContents
    private var byteLimit: Int64
    private(set) var retention: ArchiveSettings.Retention
    private(set) var hasStorageError = false
    private(set) var revision: UInt64 = 0

    init(directory: URL, key: Data, retention: ArchiveSettings.Retention = .forever, limit: Int64 = 0) throws {
        self.directory = try LocalVault.protectedDirectory(directory)
        self.key = key
        self.retention = retention
        byteLimit = limit
        database = try ArchiveDatabase(directory: directory, secret: key)
        contents = ArchiveContents()
        let manifest = directory.appending(path: "history.sealed")
        let manager = FileManager.default
        if try database.number("SELECT count(*) FROM state") == 0 {
            let legacy = manager.fileExists(atPath: manifest.path)
                ? try LocalVault.openSealed(ArchiveContents.self, in: manifest, key: key) : ArchiveContents()
            contents = legacy
            contents.records = [:]
            try database.transaction {
                for record in legacy.records.values where record.message.storable { try store(record) }
                try saveState(contents)
            }
        } else {
            try database.run("SELECT payload FROM state WHERE id=1") {
                contents = try database.open(ArchiveContents.self, data: database.data($0), id: database.index("state"))
            }
        }
        // A crash after the transaction cannot cause legacy entries to be imported twice.
        if manager.fileExists(atPath: manifest.path) { try manager.removeItem(at: manifest) }
        pruneExpired()
        try emptyTrash()
        // A crash between writing a sealed attachment and committing its reference can leave an orphan.
        var files = Set(try manager.contentsOfDirectory(atPath: directory.path).filter { UUID(uuidString: $0) != nil })
        if !files.isEmpty {
            try database.run("SELECT media FROM entries WHERE media IS NOT NULL") {
                files.remove(String(decoding: try database.data($0), as: UTF8.self))
            }
            for name in files { try manager.removeItem(at: directory.appending(path: name)) }
        }
    }

    var storedBytes: Int64 {
        _ = revision
        return (try? database.number("SELECT size FROM usage")) ?? 0
    }
    var count: Int64 {
        _ = revision
        return (try? database.number("SELECT count(*) FROM entries")) ?? 0
    }

    private func saveState(_ value: ArchiveContents) throws {
        let data = try database.seal(value, id: database.index("state"))
        try database.run("INSERT OR REPLACE INTO state VALUES(1,?)", [.bytes(data)])
    }

    private func recordID(_ chat: Int64, _ id: Int64) -> Data { database.index("\(chat)/\(id)") }
    private func roomID(_ chat: Int64) -> ArchiveDatabase.Value { .bytes(database.index("chat/\(chat)")) }

    private func read(_ chat: Int64, _ id: Int64) throws -> HistoryRecord? {
        let key = recordID(chat, id)
        var record: HistoryRecord?
        try database.run("SELECT payload FROM entries WHERE id=?", [.bytes(key)]) {
            record = try database.open(HistoryRecord.self, data: database.data($0), id: key)
        }
        return record
    }

    func items(in chatID: Int64? = nil, changesOnly: Bool = false, limit: Int = 100, offset: Int = 0) -> [HistoryRecord] {
        _ = revision
        var rows = [HistoryRecord]()
        var query = "SELECT id,payload FROM entries WHERE stamp >= ?"
        var params: [ArchiveDatabase.Value] = [.number(Int64(retention.cutoff(at: .now)?.timeIntervalSince1970.rounded(.up) ?? 0))]
        if let chatID { query += " AND room=?"; params.append(roomID(chatID)) }
        if changesOnly { query += " AND changed=1" }
        query += " ORDER BY stamp DESC,rowid DESC LIMIT ? OFFSET ?"
        params += [.number(Int64(max(1,limit))), .number(Int64(max(0,offset)))]
        do {
            try database.run(query, params) {
                let key = try database.data($0)
                let record = try database.open(HistoryRecord.self, data: database.data($0, 1), id: key)
                guard chatID == nil || record.message.chatID == chatID else { throw VaultError.storage }
                rows.append(record)
            }
        } catch { hasStorageError = true }
        return rows
    }

    private func store(_ record: HistoryRecord, mediaSize: Int64? = nil) throws {
        let message = record.message
        let key = recordID(message.chatID, message.id)
        let changed = record.removed || message.edit > 0 || !record.versions.isEmpty
        if copies != nil { dirtyRooms.insert(message.chatID) }
        let bytes = try database.seal(record, id: key)
        try database.run("""
            INSERT INTO entries(id,room,stamp,changed,payload,media,mediaSize)
            VALUES(?,?,?,?,?,NULLIF(?,X''),?)
            ON CONFLICT(id) DO UPDATE SET changed=excluded.changed,payload=excluded.payload,
                media=excluded.media,mediaSize=CASE WHEN entries.media IS excluded.media THEN entries.mediaSize ELSE excluded.mediaSize END
            """, [.bytes(key), roomID(message.chatID), .number(message.timestamp), .number(changed ? 1 : 0),
                  .bytes(bytes), .bytes(Data((record.media ?? "").utf8)), .number(mediaSize ?? 0)])
    }

    private func emptyTrash() throws {
        var names = [String]()
        try database.run("SELECT media FROM trash") { names.append(String(decoding: try database.data($0), as: UTF8.self)) }
        for name in names where UUID(uuidString: name) != nil {
            let file = directory.appending(path: name)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
        if !names.isEmpty { try database.run("DELETE FROM trash") }
    }

    private func commit(_ body: () throws -> Bool) throws {
        var changed = false
        do {
            try database.transaction {
                changed = try body()
            }
        } catch {
            hasStorageError = true
            throw error
        }
        if changed {
            revision &+= 1
            do { try emptyTrash(); hasStorageError = false }
            catch { hasStorageError = true }
        }
    }

    // TDLib often delivers a burst of chat summaries on connection. Coalesce only these
    // snapshots. A later edit, removal or change of policy always drains them first.
    func enqueue(_ message: ChatMessage, chat: ChatSummary) {
        guard message.storable, !chat.isSecret, chat.autoDelete == 0, message.chatID == chat.id else { return }
        if let last = pending.last, last.0.id == chat.id, last.0.title == chat.title,
           last.1 == message { return }
        pending.append((chat, message))
        if pending.count >= 40 { flushPending(); return }
        guard batchTask == nil else { return }
        batchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            self?.flushPending()
        }
    }

    func closeForErasure() {
        batchTask?.cancel()
        pending.removeAll()
        database.close()
    }

    func flushPending() {
        batchTask?.cancel()
        batchTask = nil
        guard !pending.isEmpty else { return }
        let rows = pending
        pending = []
        saveBatch(rows)
    }

    func ingest(_ messages: [ChatMessage], chat: ChatSummary) {
        flushPending()
        guard !chat.isSecret, chat.autoDelete == 0, !messages.isEmpty else { return }
        saveBatch(messages.map { (chat, $0) })
    }

    private func saveBatch(_ batch: [(ChatSummary, ChatMessage)]) {
        let cutoff = retention.cutoff(at: .now) ?? .distantPast
        try? commit {
            var changed = false
            for (chat, incoming) in batch where incoming.chatID == chat.id && incoming.storable &&
                incoming.date >= cutoff && !contents.wasCleared(incoming) {
                var message = incoming
                let identity = message.attachment.map { fingerprint($0) }
                message.discardPresentationData()
                let existing = try read(chat.id, message.id)
                var record = existing ?? HistoryRecord(chatTitle: chat.title, message: message)
                if record.removed || message.edit < record.message.edit { continue }
                if existing != nil, record.message == message, record.mediaIdentity == identity, record.chatTitle == chat.title { continue }
                record.chatTitle = chat.title
                try update(message, identity: identity, record: record)
                changed = true
            }
            return changed
        }
    }

    private func fingerprint(_ media: DisplayMedia) -> String {
        database.index("media/" + media.identity).base64EncodedString()
    }

    private func update(_ message: ChatMessage, identity: String?, record: HistoryRecord) throws {
        var record = record
        if record.message.text != message.text, record.versions.last != record.message.text {
            record.versions.append(record.message.text)
        }
        if record.mediaIdentity != identity || record.message.contentType != message.contentType {
            record.media = nil
            record.mediaHasAudio = nil
        }
        record.mediaIdentity = identity
        record.message = message
        try store(record)
    }

    func edited(chat: Int64, id: Int64, content: TDObject, edit: Int64? = nil) {
        flushPending()
        try? commit {
            guard let record = try read(chat, id), !record.removed else { return false }
            var message = record.message
            if let edit {
                guard edit > message.edit else { return false }
                message.edit = edit
            } else { message.apply(content) }
            let identity = edit != nil ? record.mediaIdentity : message.attachment.map { fingerprint($0) }
            message.discardPresentationData()
            if message == record.message && identity == record.mediaIdentity { return false }
            if message.storable {
                try update(message, identity: identity, record: record)
            } else {
                dirtyRooms.insert(chat)
                try database.run("DELETE FROM entries WHERE id=?", [.bytes(recordID(chat, id))])
            }
            return true
        }
    }

    func deleted(chat: Int64, ids: [Int64]) {
        flushPending()
        try? commit {
            var changed = false
            for id in ids {
                if var record = try read(chat, id), !record.removed {
                    record.removed = true
                    try store(record)
                    changed = true
                }
            }
            return changed
        }
    }

    func forgetMessages(chat: Int64, ids: Set<Int64>) throws {
        flushPending()
        try commit {
            dirtyRooms.insert(chat)
            for id in ids { try database.run("DELETE FROM entries WHERE id=?", [.bytes(recordID(chat, id))]) }
            return !ids.isEmpty
        }
    }

    func forgetChat(_ chat: Int64) {
        do { try clear(chat: chat) } catch { hasStorageError = true }
    }

    // Capture a boundary before requesting a chat clear. Arrivals during the request stay live.
    func lastRow(in chat: Int64) throws -> Int64 {
        flushPending()
        return try database.number("SELECT coalesce(max(rowid),0) FROM entries WHERE room=?", [roomID(chat)])
    }

    func markRemoved(in chat: Int64, through boundary: Int64) throws {
        try commit {
            var cursor: Int64 = 0
            var changed = false
            while cursor < boundary {
                var batch = [HistoryRecord]()
                let previous = cursor
                try database.run("SELECT rowid,id,payload FROM entries WHERE room=? AND rowid>? AND rowid<=? ORDER BY rowid LIMIT 128",
                                 [roomID(chat), .number(cursor), .number(boundary)]) {
                    cursor = sqlite3_column_int64($0, 0)
                    var record = try database.open(HistoryRecord.self, data: database.data($0, 2), id: database.data($0, 1))
                    guard record.message.chatID == chat else { throw VaultError.storage }
                    if !record.removed { record.removed = true; batch.append(record) }
                }
                if previous == cursor { break }
                for record in batch { try store(record); changed = true }
            }
            return changed
        }
    }

    var mediaBytes: Int64 {
        _ = revision
        return (try? database.number("SELECT coalesce(sum(mediaSize),0) FROM entries WHERE media IS NOT NULL")) ?? 0
    }

    // Only attachments compete for the media budget. Re-seal the payload without
    // the evicted reference so existing versions and deletion flags survive.
    private func trimMedia() throws {
        guard byteLimit > 0 else { return }
        var excess = try database.number("SELECT coalesce(sum(mediaSize),0) FROM entries WHERE media IS NOT NULL") - byteLimit
        while excess > 0 {
            var batch = [HistoryRecord]()
            try database.run("SELECT id,payload,mediaSize FROM entries WHERE media IS NOT NULL ORDER BY stamp,rowid LIMIT 64") {
                guard excess > 0 else { return }
                var item = try database.open(HistoryRecord.self, data: database.data($0, 1), id: database.data($0))
                item.media = nil
                item.mediaHasAudio = nil
                batch.append(item)
                excess -= sqlite3_column_int64($0, 2)
            }
            guard !batch.isEmpty else { throw VaultError.storage }
            for item in batch { try store(item) }
        }
    }

    func setRetention(_ retention: ArchiveSettings.Retention, limit: Int64? = nil) {
        flushPending()
        if let limit { byteLimit = limit }
        self.retention = retention
        pruneExpired()
    }

    func pruneExpired(at now: Date = .now) {
        let cutoff = retention.cutoff(at: now)
        guard cutoff != nil || byteLimit > 0 else { return }
        try? commit {
            try trimMedia()
            if let cutoff {
                copies = nil
                try database.run("DELETE FROM entries WHERE stamp < ?", [.number(Int64(cutoff.timeIntervalSince1970.rounded(.up)))])
            }
            return true
        }
    }

    func clear(chat: Int64? = nil) throws {
        flushPending()
        var next = contents
        next.noteClear(chat: chat, at: .now)
        try commit {
            if let chat { try database.run("DELETE FROM entries WHERE room=?", [roomID(chat)]) }
            else { try database.run("DELETE FROM entries") }
            try saveState(next)
            return true
        }
        contents = next
        copies = nil
        dirtyRooms.removeAll()
    }

}

enum CleanAttachment: Sendable {
    case photo(CGImage)
    case video(URL, audio: Bool)

    @concurrent func save(to file: URL, key: Data, binding: Data) async throws -> Int64 {
        try Task.checkCancellation()
        let raw: Data
        switch self {
        case .photo(let pixels):
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)
            else { throw VaultError.storage }
            CGImageDestinationAddImage(destination, pixels, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw VaultError.storage }
            raw = try MediaSafety.stripJPEGMetadata(output as Data)
        case .video(let file, _):
            raw = try Data(contentsOf: file, options: .mappedIfSafe)
        }
        guard !raw.isEmpty, raw.count <= 30 * 1_048_576,
              let data = try AES.GCM.seal(raw, using: SymmetricKey(data: key), authenticating: binding).combined
        else { throw VaultError.storage }
        try Task.checkCancellation()
        try data.write(to: file, options: LocalVault.writeOptions)
        return Int64(data.count)
    }

    @concurrent static func load(from file: URL, key: Data, binding: Data, audio: Bool?) async throws -> CleanAttachment {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 30 * 1_048_576 + 28 else { throw VaultError.storage }
        let encrypted = try Data(contentsOf: file, options: .mappedIfSafe)
        let raw = try AES.GCM.open(AES.GCM.SealedBox(combined: encrypted), using: SymmetricKey(data: key), authenticating: binding)
        try Task.checkCancellation()
        guard let audio else { return .photo(try MediaSafety.decode(raw, maxDimension: 1600, target: 1600)) }
        let folder = try LocalVault.protectedDirectory(MediaSafety.videoDirectory)
        let url = folder.appending(path: "\(UUID()).mp4")
        do {
            try raw.write(to: url, options: LocalVault.writeOptions)
            try await MediaSafety.validateMP4(url)
            try Task.checkCancellation()
            return .video(url, audio: audio)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}

extension LocalHistory {
    func saveAttachment(_ media: CleanAttachment, message: ChatMessage, chat: ChatSummary) async {
        flushPending()
        guard message.storable, !chat.protectedContent, !chat.isSecret, chat.autoDelete == 0,
              let source = message.attachment, !source.spoiler, !source.isStory,
              let initial = try? read(chat.id, message.id), initial.media == nil,
              initial.mediaIdentity == fingerprint(source), !initial.removed else { return }
        let name = UUID().uuidString
        let file = directory.appending(path: name)
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: file) } }
        do {
            let size = try await media.save(to: file, key: key, binding: database.index(name))
            try Task.checkCancellation()
            guard byteLimit == 0 || size < byteLimit,
                  var record = try read(chat.id, message.id), !record.removed, record.media == nil,
                  record.mediaIdentity == fingerprint(source), record.message.edit == message.edit else { return }
            record.media = name
            if case .video(_, let audio) = media { record.mediaHasAudio = audio }
            try commit {
                try store(record, mediaSize: size)
                try trimMedia()
                return true
            }
            committed = true
        } catch is CancellationError {
        } catch { hasStorageError = true }
    }

    func attachment(_ record: HistoryRecord) async throws -> CleanAttachment {
        guard let name = record.media, UUID(uuidString: name) != nil,
              try read(record.message.chatID, record.id)?.media == name else { throw VaultError.storage }
        return try await CleanAttachment.load(from: directory.appending(path: name), key: key,
                                              binding: database.index(name), audio: record.mediaHasAudio)
    }
}

// The Telegram read cursor and the on-device cursor advance independently.
private struct ReadProgress: Codable, Equatable {
    struct Mark: Codable, Equatable {
        var through: Int64 = 0
        var deducted: Int64 = 0

        func count(_ total: Int64, server: Int64, latest: Int64) -> Int64 {
            guard through > server else { return total }
            if latest > 0 && latest <= through { return 0 }
            return max(0, total - deducted)
        }
    }

    var chat = Mark()
    var topics = [Int64: Mark]()
    var topicCredit: Int64 = 0

    func unread(_ room: ChatSummary, topic: ForumTopic?) -> Int64 {
        if let topic {
            let mark = topics[topic.id] ?? Mark()
            if chat.through >= topic.lastID, topic.lastID > 0 { return 0 }
            return mark.count(topic.unread, server: topic.readInbox, latest: topic.lastID)
        }
        let count = chat.count(room.unread, server: room.lastReadInbox ?? 0, latest: room.lastID ?? 0)
        return max(0, count - topicCredit)
    }
}

extension LocalHistory {
    private func progress(_ chat: Int64) -> ReadProgress {
        if let value = reading[chat] { return value }
        var result = ReadProgress()
        let key = database.index("read/\(chat)")
        do {
            try database.run("SELECT payload FROM reading WHERE room=?", [.bytes(key)]) {
                result = try database.open(ReadProgress.self, data: database.data($0), id: key)
            }
            reading[chat] = result
        } catch { hasStorageError = true }
        return result
    }

    func unread(_ room: ChatSummary, topic: ForumTopic? = nil) -> Int64 {
        _ = readRevision
        guard (topic?.unread ?? room.unread) > 0 else { return 0 }
        return progress(room.id).unread(room, topic: topic)
    }

    func markSeen(_ room: ChatSummary, through id: Int64, remaining: Int64, topic: ForumTopic? = nil) {
        guard id > 0, !room.isSecret, room.localOnly != true else { return }
        let old = progress(room.id)
        var next = old
        if let topic {
            guard id >= (old.topics[topic.id]?.through ?? 0) else { return }
            let delta = max(0, old.unread(room, topic: topic) - remaining)
            next.topics[topic.id] = .init(through: id, deducted: max(0, topic.unread - remaining))
            next.topicCredit = min(room.unread, old.topicCredit + delta)
        } else {
            guard id >= old.chat.through else { return }
            next.chat = .init(through: id, deducted: max(0, room.unread - remaining))
            next.topicCredit = 0
            next.topics = next.topics.filter { $0.value.through > id }
        }
        guard next != old else { return }
        saveProgress(next, in: room)
    }

    func inboxChanged(_ room: ChatSummary) {
        let old = progress(room.id)
        var next = old
        // Reads on another device can shrink the part of the server count seen here.
        if (room.lastReadInbox ?? 0) >= old.chat.through || room.unread == 0 {
            next.chat.deducted = 0
        } else {
            next.chat.deducted = min(room.unread, old.chat.deducted)
        }
        next.topicCredit = min(old.topicCredit, max(0, room.unread - next.chat.deducted))
        if next != old { saveProgress(next, in: room) }
    }

    private func saveProgress(_ next: ReadProgress, in room: ChatSummary) {
        let key = database.index("read/\(room.id)")
        do {
            let payload = try database.seal(next, id: key)
            try database.run("INSERT OR REPLACE INTO reading VALUES(?,?)", [.bytes(key), .bytes(payload)])
            reading[room.id] = next
            readRevision &+= 1
        } catch { hasStorageError = true }
    }

    // One encrypted row per room on first access, then refresh just the affected rooms.
    func localCopies(excluding live: [Int64: ChatSummary]) -> [ChatSummary] {
        _ = revision
        func summary(_ row: HistoryRecord) -> ChatSummary {
            let message = row.message
            // Private TDLib chat IDs equal the peer's ID. This also covers old
            // archives containing only outgoing messages from the account owner.
            var fields: TDObject = ["id": message.chatID, "title": row.chatTitle]
            if message.chatID > 0 { fields["type"] = td("chatTypePrivate", ["user_id": message.chatID]) }
            var chat = ChatSummary(td("chat", fields))
            chat.localOnly = true
            chat.lastDate = message.timestamp
            chat.lastID = message.id
            chat.preview = (row.removed ? "Удалено · " : "") + String(message.preview.prefix(160))
            return chat
        }
        if copies == nil {
            var result = [Int64: ChatSummary]()
            do {
                try database.run("""
                    SELECT id,payload FROM entries WHERE rowid IN
                    (SELECT (SELECT rowid FROM entries e WHERE e.room=r.room ORDER BY stamp DESC,rowid DESC LIMIT 1)
                     FROM (SELECT DISTINCT room FROM entries) r)
                    """) {
                    let row = try database.open(HistoryRecord.self, data: database.data($0, 1), id: database.data($0))
                    result[row.message.chatID] = summary(row)
                }
                copies = result
            } catch { hasStorageError = true }
        } else {
            for id in dirtyRooms {
                copies?[id] = items(in: id, limit: 1).first.map(summary)
            }
        }
        dirtyRooms.removeAll()
        return (copies ?? [:]).values.filter { copy in
            guard let room = live[copy.id] else { return copy.id > 0 }
            return !room.isListed && !room.isSecret && (room.type == "chatTypePrivate" || room.lastDate == nil)
        }
    }

    func timelineChanges(in chat: Int64, since stamp: Int64, topic: Int64?) -> [Int64: HistoryRecord] {
        var output = [Int64: HistoryRecord]()
        do {
            try database.run("""
                SELECT id,payload FROM entries WHERE room=? AND changed=1 AND stamp>=?
                ORDER BY stamp DESC,rowid DESC LIMIT 400
                """, [roomID(chat), .number(stamp)]) {
                let row = try database.open(HistoryRecord.self, data: database.data($0, 1), id: database.data($0))
                guard row.message.chatID == chat else { throw VaultError.storage }
                if topic == nil || row.message.topic?.forumID == topic { output[row.id] = row }
            }
        } catch { hasStorageError = true }
        return output
    }
}
