import XCTest
import ImageIO
@testable import Arivelna

@MainActor
final class ArchiveAndChatTests: XCTestCase {
    let chat = ChatSummary(td("chat", ["id": 11, "title": "Собеседник"]))
    let key = Data(repeating: 71, count: 32)
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    private func message(_ id: Int64, content: TDObject? = nil) -> ChatMessage {
        let text = td("messageText", ["text": TDObject.formattedText("Тест архива \(id)")])
        return ChatMessage(td("message", [
            "id": id, "chat_id": 11, "date": 1000 + id, "content": content ?? text
        ]), chat: chat)
    }

    private func photo(_ id: Int64, spoiler: Bool = false) -> ChatMessage {
        let sizes = [160, 320, 1200].map { size in
            td("photoSize", ["photo": td("file", ["id": size, "size": size * 100]), "width": size, "height": size])
        }
        return message(id, content: td("messagePhoto", ["photo": td("photo", ["sizes": sizes]), "has_spoiler": spoiler]))
    }

    func testLegacySettingsAndPins() throws {
        var settings = AccountSettings()
        XCTAssertEqual(settings.archiveSettings.scope, .all)
        XCTAssertEqual(settings.archiveSettings.retention, .forever)
        XCTAssertEqual(settings.archiveSettings.byteLimit, 0)
        settings.archive = ArchiveSettings(scope: .off, retention: .month)
        let copy = try JSONDecoder().decode(AccountSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(copy.archiveSettings.scope, .all)
        XCTAssertEqual(copy.archiveSettings.retention, .forever)
        var prefs = ChatPreferences()
        prefs.pin(42, enabled: true)
        let legacy = try JSONEncoder().encode(prefs)
        XCTAssertNil(legacy.range(of: Data("inlineMedia".utf8)))
        let decoded = try JSONDecoder().decode(ChatPreferences.self, from: legacy)
        XCTAssertTrue(decoded.showThumbnails)
        XCTAssertEqual(decoded.pins, [42])
        XCTAssertGreaterThan(StorageMeasurement.footprint() ?? 0, 0)
    }

    func testArchiveBeyondOldLimitAndQuota() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = try LocalHistory(directory: folder, key: key)
        let messages = (1...2040).map { message(Int64($0)) }
        for start in stride(from: 0, to: messages.count, by: 40) {
            history.ingest(Array(messages[start..<start+40]), chat: chat)
        }
        XCTAssertFalse(history.hasStorageError)
        XCTAssertEqual(history.count, 2040)
        XCTAssertEqual(history.items(limit: 40, offset: 2000).last?.id, 1)
        let initialSize = history.storedBytes
        history.ingest(messages, chat: chat)
        XCTAssertEqual(history.storedBytes, initialSize)
        for i in 1...12 {
            history.edited(chat: 11, id: 2040, content: td("messageText", ["text": TDObject.formattedText("Правка \(i)")]))
        }
        history.deleted(chat: 11, ids: [2040])
        let reopened = try LocalHistory(directory: folder, key: key)
        XCTAssertEqual(reopened.items(changesOnly: true).first?.versions.count, 12)
        let data = try Data(contentsOf: folder.appending(path: "archive.sqlite"))
        XCTAssertNil(data.range(of: Data("Тест архива".utf8)))
        XCTAssertNil(data.range(of: Data(chat.title.utf8)))
        XCTAssertThrowsError(try LocalHistory(directory: folder, key: Data(repeating: 17, count: 32)))
        reopened.setRetention(.forever, limit: initialSize / 4)
        XCTAssertEqual(reopened.count, 2040)
        XCTAssertEqual(reopened.items(changesOnly: true).first?.versions.count, 12)
        XCTAssertEqual(reopened.items().first?.id, 2040)
        try reopened.clear()
        XCTAssertEqual(reopened.storedBytes, 0)
    }

    func testOnlySeparateSmallJPEGPreviews() throws {
        XCTAssertEqual(photo(1).attachment?.fileID, 1200)
        XCTAssertEqual(photo(1).thumbnail?.fileID, 320)
        XCTAssertNil(photo(2, spoiler: true).thumbnail)
        func video(_ format: String, _ size: Int, id: Int = 6) -> ChatMessage {
            let thumb = td("thumbnail", ["format": td(format), "width": 320, "height": 180,
                                         "file": td("file", ["id": id, "size": size])])
            return message(3, content: td("messageVideo", ["video": td("video", [
                "video": td("file", ["id": 42]), "duration": 12, "thumbnail": thumb
            ])]))
        }
        XCTAssertEqual(video("thumbnailFormatJpeg", 1024).thumbnail?.duration, 12)
        XCTAssertNil(video("thumbnailFormatWebp", 1024).thumbnail)
        XCTAssertNil(video("thumbnailFormatJpeg", 262145).thumbnail)
        XCTAssertNil(video("thumbnailFormatJpeg", 1024, id: 42).thumbnail)
    }

    func testMediaBudgetKeepsTextAndVersions() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = try LocalHistory(directory: folder, key: key)
        let picture = photo(1)
        history.ingest([picture, message(2)], chat: chat)
        history.edited(chat: chat.id, id: 2, content: td("messageText", ["text": TDObject.formattedText("Новое")]))
        history.deleted(chat: chat.id, ids: [2])
        let pixels = try TestImage.pixels(width: 20, height: 20)
        await history.saveAttachment(.photo(pixels), message: picture, chat: chat)
        XCTAssertGreaterThan(history.mediaBytes, 1)
        history.setRetention(.forever, limit: 1)
        XCTAssertEqual(history.mediaBytes, 0)
        XCTAssertEqual(history.count, 2)
        XCTAssertTrue(history.items().first?.removed == true)
        XCTAssertEqual(history.items().first?.versions, ["Тест архива 2"])
        XCTAssertNil(history.items().last?.media)
        XCTAssertFalse(history.hasStorageError)
    }

    func testSealedPhotoRoundTripAndErase() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = try LocalHistory(directory: folder, key: key)
        let picture = photo(1)
        let pixels = try TestImage.pixels(width: 20, height: 20)
        history.ingest([picture], chat: chat)
        let bytes = history.storedBytes
        await history.saveAttachment(.photo(pixels), message: picture, chat: chat)
        let record = try XCTUnwrap(history.items().first)
        let file = folder.appending(path: try XCTUnwrap(record.media))
        XCTAssertGreaterThan(history.storedBytes, bytes)
        XCTAssertFalse(try Data(contentsOf: file).starts(with: [0xff, 0xd8]))
        let restored = try LocalHistory(directory: folder, key: key)
        guard case .photo(let result) = try await restored.attachment(record) else { return XCTFail("Missing photo") }
        XCTAssertEqual(result.width, pixels.width)
        restored.deleted(chat: chat.id, ids: [1])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        try restored.forgetMessages(chat: chat.id, ids: [1])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(restored.storedBytes, 0)
    }

    func testParameterWarningsNeverRetainCommandOrPayload() throws {
        for suffix in ["?start=abc", "?startgroup=abc&admin=invite_users", "?startapp", "/shop?startapp=abc",
                       "?ref=abc", "?unknown=abc", "?text=abc%20xyz", "/app"] {
            let text = "https://t.me/ExampleBot" + suffix
            let link = try XCTUnwrap(TelegramLink(text))
            XCTAssertEqual(link, .parameterized("ExampleBot"))
            XCTAssertTrue(link.needsWarning)
            XCTAssertEqual(link.label, "@ExampleBot")
            let rendered = TelegramLinkText("Ссылка \(text).")
            XCTAssertEqual(rendered.targets.values.first, link)
        }
        let entity = td("textEntity", ["offset": 0, "length": 4,
            "type": td("textEntityTypeTextUrl", ["url": "https://t.me/ExampleBot?start=abc"])])
        let formatted = td("formattedText", ["text": "Test", "entities": [entity]])
        let item = message(5, content: td("messageText", ["text": formatted]))
        XCTAssertTrue(item.hiddenCommand)
        XCTAssertTrue(TelegramLinkText(item.text, formatted: item.formatted).targets.isEmpty)
        XCTAssertEqual(TelegramLink("t.me/ExampleBot"), .chat("ExampleBot"))
    }

    func testSuggestedCommandsOnlyMatchCommandPrefix() throws {
        let help = try XCTUnwrap(BotCommand(td("botCommand", ["command": "help"])))
        let commands = [BotCommand.start, help]
        XCTAssertEqual(BotCommand.suggestions(commands, for: "/"), commands)
        XCTAssertEqual(BotCommand.suggestions(commands, for: "/H"), [help])
        XCTAssertTrue(BotCommand.suggestions(commands, for: "help").isEmpty)
        XCTAssertTrue(BotCommand.suggestions(commands, for: "/help arg").isEmpty)
        XCTAssertTrue(BotCommand.suggestions(commands, for: "/start\n").isEmpty)
    }

    func testSnapshotBatchPreservesOrderOfEditsAndClear() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = try LocalHistory(directory: folder, key: key)
        history.enqueue(message(1), chat: chat)
        history.edited(chat: 11, id: 1, content: td("messageText", ["text": TDObject.formattedText("edited")]))
        XCTAssertEqual(history.items().first?.versions, ["Тест архива 1"])
        history.enqueue(message(2), chat: chat)
        try history.clear()
        history.enqueue(message(2), chat: chat)
        history.flushPending()
        XCTAssertTrue(history.items().isEmpty)
    }

    func testStoredVideoAndThumbnailValidation() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = try LocalHistory(directory: folder, key: key)
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "rotated-story", withExtension: "mp4"))
        let (file, audio) = try await MediaSafety.video(fixture, story: false)
        defer { try? FileManager.default.removeItem(at: file) }
        let item = message(3, content: td("messageVideo", ["video": td("video", [
            "video": td("file", ["id": 42]), "duration": 12
        ])]))
        history.ingest([item], chat: chat)
        await history.saveAttachment(.video(file, audio: audio), message: item, chat: chat)
        let record = try XCTUnwrap(history.items().first)
        guard case .video(let playback, let savedAudio) = try await history.attachment(record) else { return XCTFail("Missing video") }
        defer { try? FileManager.default.removeItem(at: playback) }
        XCTAssertEqual(savedAudio, audio)
        XCTAssertEqual(try Data(contentsOf: file), try Data(contentsOf: playback))
        let thumb = try TestImage.jpeg(width: 64, height: 48)
        let bitmap = try await MediaSafety.thumbnail(thumb)
        XCTAssertLessThanOrEqual(bitmap.width, 480)
        do {
            _ = try await MediaSafety.thumbnail(Data(repeating: 1, count: 262145))
            XCTFail("Oversized thumbnail accepted")
        } catch ClientError.oversized {}
    }
}
