import Foundation
import CryptoKit
import SQLite3

/// One connection per account, confined to LocalHistory on the main actor.
/// SQL only sees opaque keys, timestamps, lengths and change flags.
final class ArchiveDatabase {
    enum Value {
        case number(Int64), bytes(Data)
    }

    private var db: OpaquePointer?
    private let key: SymmetricKey
    private let indexKey: SymmetricKey

    init(directory: URL, secret: Data) throws {
        key = SymmetricKey(data: secret)
        indexKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: Data("Arivelna archive index".utf8), outputByteCount: 32)
        let url = directory.appending(path: "archive.sqlite")
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let handle else {
            sqlite3_close(handle)
            throw VaultError.storage
        }
        db = handle
        try FileManager.default.setAttributes(LocalVault.fileAttributes, ofItemAtPath: url.path)
        try execute("PRAGMA auto_vacuum=FULL")
        try execute("PRAGMA temp_store=MEMORY")
        try execute("PRAGMA cache_size=-512")
        try execute("PRAGMA secure_delete=ON")
        try execute("""
            CREATE TABLE IF NOT EXISTS state (id INTEGER PRIMARY KEY, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS entries (
                id BLOB PRIMARY KEY, room BLOB NOT NULL, stamp INTEGER NOT NULL,
                changed INTEGER NOT NULL, payload BLOB NOT NULL, media BLOB, mediaSize INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS byTime ON entries(stamp);
            CREATE INDEX IF NOT EXISTS byRoom ON entries(room, stamp);
            CREATE INDEX IF NOT EXISTS byMedia ON entries(media) WHERE media IS NOT NULL;
            CREATE TABLE IF NOT EXISTS usage (id INTEGER PRIMARY KEY, size INTEGER NOT NULL);
            INSERT OR IGNORE INTO usage VALUES(1,0);
            CREATE TABLE IF NOT EXISTS trash (media BLOB PRIMARY KEY);
            CREATE TRIGGER IF NOT EXISTS addSize AFTER INSERT ON entries BEGIN
                UPDATE usage SET size=size+length(new.payload)+new.mediaSize;
            END;
            CREATE TRIGGER IF NOT EXISTS updateSize AFTER UPDATE ON entries BEGIN
                UPDATE usage SET size=size+length(new.payload)+new.mediaSize-length(old.payload)-old.mediaSize;
                INSERT OR IGNORE INTO trash SELECT old.media WHERE old.media IS NOT NULL AND old.media IS NOT new.media;
            END;
            CREATE TRIGGER IF NOT EXISTS removeSize AFTER DELETE ON entries BEGIN
                UPDATE usage SET size=size-length(old.payload)-old.mediaSize;
                INSERT OR IGNORE INTO trash SELECT old.media WHERE old.media IS NOT NULL;
            END;
            """)
    }

    deinit { close() }

    // A view can still hold the account after logout has removed its directory.
    func close() {
        guard let db else { return }
        sqlite3_close_v2(db)
        self.db = nil
    }

    func index(_ name: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(name.utf8), using: indexKey))
    }

    func seal<T: Encodable>(_ value: T, id: Data) throws -> Data {
        let data = try JSONEncoder().encode(value)
        guard let encrypted = try AES.GCM.seal(data, using: key, authenticating: id).combined else { throw VaultError.storage }
        return encrypted
    }

    func open<T: Decodable>(_ type: T.Type, data: Data, id: Data) throws -> T {
        let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: id)
        return try JSONDecoder().decode(type, from: clear)
    }

    private func execute(_ sql: String) throws {
        guard let db, sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw VaultError.storage }
    }

    func transaction(_ changes: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try changes()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func run(_ sql: String, _ values: [Value] = [], row: (OpaquePointer) throws -> Void = { _ in }) throws {
        var handle: OpaquePointer?
        guard let db, sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK, let statement = handle else {
            throw VaultError.storage
        }
        defer { sqlite3_finalize(statement) }
        for (i, value) in values.enumerated() {
            let at = Int32(i + 1)
            let result: Int32
            switch value {
            case .number(let n): result = sqlite3_bind_int64(statement, at, n)
            case .bytes(let data):
                result = data.withUnsafeBytes {
                    sqlite3_bind_blob(statement, at, $0.baseAddress, Int32($0.count),
                                      unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                }
            }
            guard result == SQLITE_OK else { throw VaultError.storage }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try row(statement)
            case SQLITE_DONE: return
            default: throw VaultError.storage
            }
        }
    }

    func data(_ row: OpaquePointer, _ column: Int32 = 0) throws -> Data {
        guard let pointer = sqlite3_column_blob(row, column) else { throw VaultError.storage }
        return Data(bytes: pointer, count: Int(sqlite3_column_bytes(row, column)))
    }

    func number(_ query: String, _ values: [Value] = []) throws -> Int64 {
        var result: Int64 = 0
        try run(query, values) { result = sqlite3_column_int64($0, 0) }
        return result
    }

    func trim(to limit: Int64) throws {
        guard limit > 0 else { return }
        var excess = try number("SELECT size FROM usage") - limit
        while excess > 0 {
            var last: (Int64, Int64)?
            try run("SELECT stamp,rowid,length(payload)+mediaSize FROM entries ORDER BY stamp,rowid LIMIT 512") {
                guard excess > 0 else { return }
                excess -= sqlite3_column_int64($0, 2)
                last = (sqlite3_column_int64($0, 0), sqlite3_column_int64($0, 1))
            }
            guard let last else { throw VaultError.storage }
            try run("DELETE FROM entries WHERE (stamp,rowid) <= (?,?)", [.number(last.0), .number(last.1)])
        }
    }
}
