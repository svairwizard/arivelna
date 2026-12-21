import AVFoundation
import Foundation
import XCTest
import UIKit
@testable import Arivelna

@MainActor
final class ArivelnaTests: XCTestCase {
    func testFixedActivityPolicyAndEditableDeviceProfile() {
        for request in ["openStory", "closeStory", "viewMessages", "openMessageContent", "sendMessageViewMetrics",
                        "sendChatAction", "openChat", "readAllChatMentions", "readChatList", "toggleChatIsMarkedAsUnread"] {
            XCTAssertFalse(ActivityPolicy.allows(td(request)), request)
        }
        for request in ["getStory", "getChatHistory", "downloadFile", "searchPublicChat", "getMessageLinkInfo"] {
            XCTAssertTrue(ActivityPolicy.allows(td(request)), request)
        }
        for online in [false, true] {
            let option = td("optionValueBoolean", ["value": online])
            XCTAssertEqual(ActivityPolicy.allows(td("setOption", ["name": "online", "value": option])), !online)
        }
        XCTAssertFalse(ActivityPolicy.allows(td("setOption", ["name": "online"])))

        var profile = DeviceProfile()
        XCTAssertEqual(profile.parameters["device_model"] as? String, "iPhone 14 Pro Max")
        XCTAssertEqual(profile.parameters["application_version"] as? String, "Arivelna 0.1.0")
        XCTAssertEqual(Set(profile.parameters.keys), ["device_model", "system_version", "application_version", "system_language_code"])
        profile.system = "  "
        XCTAssertFalse(profile.valid)
    }

    func testRebrandMigratesPreviousClientNamesAndKeepsCustomProfile() {
        for previous in ["QuietGram 0.1.0", "Xgram 0.1.0", "arivelna 0.1.0"] {
            var profile = DeviceProfile(model: "iPhone", system: "iOS 27", client: previous)
            XCTAssertTrue(profile.updateLegacyClientName())
            XCTAssertEqual(profile.client, "Arivelna 0.1.0")
            XCTAssertEqual(profile.model, "iPhone")
            XCTAssertEqual(profile.system, "iOS 27")
        }
        var customized = DeviceProfile(client: "Custom Profile 1.0")
        XCTAssertFalse(customized.updateLegacyClientName())
        XCTAssertEqual(customized.client, "Custom Profile 1.0")
    }

    func testEndedSessionErrorAndServerMetadataAreDistinct() throws {
        for token in ["SESSION_REVOKED", "SESSION_EXPIRED", "AUTH_KEY_UNREGISTERED"] {
            let error = TelegramError(td("error", ["code": 401, "message": token]))
            XCTAssertTrue(try XCTUnwrap(error.errorDescription).contains("Устройства"))
        }
        let session = ActiveSession(td("session", [
            "application_name": "Developer registration", "application_version": "Arivelna 0.1.0",
            "platform": "Android", "system_version": "iOS 27", "location": "Lithuania"
        ]))
        XCTAssertEqual(session.application, "Developer registration")
        XCTAssertEqual(session.version, "Arivelna 0.1.0")
        XCTAssertEqual(session.platform, "Android")
        XCTAssertEqual(session.system, "iOS 27")
        XCTAssertEqual(session.location, "Lithuania")
    }

    func testMutualityAppearsOnlyForTelegramContacts() {
        let mutual = TelegramUser(td("user", ["id": 11, "is_contact": true, "is_mutual_contact": true]))
        let oneWay = TelegramUser(td("user", ["id": 12, "is_contact": true, "is_mutual_contact": false]))
        let stranger = TelegramUser(td("user", ["id": 13, "is_contact": false]))

        XCTAssertEqual(mutual.mutuality, "Взаимный контакт")
        XCTAssertEqual(oneWay.mutuality, "Нет взаимности")
        XCTAssertNil(stranger.mutuality)
    }

    func testPrivacyRestrictionExplainedInFailedMessage() throws {
        let failure = td("error", ["code": 406, "message": "PRIVACY_PREMIUM_REQUIRED"])
        let description = try XCTUnwrap(TelegramError(failure).errorDescription)
        XCTAssertTrue(description.contains("контактов"))
        XCTAssertTrue(description.contains("Telegram Premium"))
        XCTAssertFalse(description.contains("PRIVACY_PREMIUM_REQUIRED"))

        let failed = ChatMessage(td("message", [
            "id": 17, "chat_id": 11, "date": 103, "is_outgoing": true,
            "content": td("messageText", ["text": TDObject.formattedText("Привет")]),
            "sending_state": td("messageSendingStateFailed", ["error": failure])
        ]), chat: nil)
        XCTAssertTrue(failed.failed)
        XCTAssertEqual(failed.failureDescription, description)
    }

    func testReplySendsOnlyAnIdentifierInTheOriginalChatAndTopic() throws {
        var original = td("message", [
            "id": 71, "chat_id": -11, "date": 103,
            "topic_id": td("messageTopicForum", ["forum_topic_id": 4]),
            "content": td("messageText", ["text": TDObject.formattedText("Личный текст")])
        ])
        let target = try XCTUnwrap(ReplyTarget(ChatMessage(original, chat: nil)))
        let fields = try target.fields(for: -11)
        XCTAssertEqual(Set(fields.keys), ["reply_to", "topic_id"])
        XCTAssertEqual(fields.object("reply_to").type, "inputMessageReplyToMessage")
        XCTAssertEqual(fields.object("reply_to").int("message_id"), 71)
        XCTAssertEqual(Set(fields.object("reply_to").keys), ["@type", "message_id"])
        XCTAssertEqual(fields.object("topic_id").int("forum_topic_id"), 4)
        XCTAssertThrowsError(try target.fields(for: -22))

        original["self_destruct_type"] = td("messageSelfDestructTypeImmediately")
        XCTAssertNil(ReplyTarget(ChatMessage(original, chat: nil)))
    }

    func testReplyPreviewKeepsOnlySameChatReferenceAndReadsOldArchive() throws {
        var raw = td("message", ["id": 101, "chat_id": 11, "date": 103])
        raw["reply_to"] = td("messageReplyToMessage", [
            "chat_id": 11, "message_id": 71,
            "quote": td("textQuote", ["text": TDObject.formattedText("Старая цитата")])
        ])
        let message = ChatMessage(raw, chat: nil)
        XCTAssertEqual(message.reply?.sameChatMessageID, 71)
        let saved = try JSONEncoder().encode(message)
        XCTAssertNil(saved.range(of: Data("Старая цитата".utf8)))

        raw["reply_to"] = td("messageReplyToMessage", ["chat_id": 12, "message_id": 71])
        XCTAssertNil(ChatMessage(raw, chat: nil).reply?.sameChatMessageID)

        var previous = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? TDObject)
        previous["reply"] = nil
        previous["topic"] = nil
        let legacy = try JSONDecoder().decode(ChatMessage.self, from: JSONSerialization.data(withJSONObject: previous))
        XCTAssertEqual(legacy.id, 101)
        XCTAssertNil(legacy.reply)
    }

    func testFourIndependentRealTDLibInstances() async throws {
        try await checkFourClients(rounds: 1)
    }

    func testFourClientsRemainIndependentBeyondTwoMinutesOffline() async throws {
        try await checkFourClients(rounds: 14)
    }

    private func checkFourClients(rounds: Int) async throws {
        XCTAssertEqual(AccountHub.maximumAccounts, 4)
        let transport = TDTransport.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        _ = try LocalVault.protectedDirectory(root)
        var closed = Set<Int32>()
        let clients = (0..<4).map { _ in
            transport.connect {
                if $0.object("authorization_state").type == "authorizationStateClosed",
                   let client = Int32(exactly: $0.int("@client_id")) { closed.insert(client) }
            }
        }
        defer {
            for client in clients where !closed.contains(client) { transport.post(client, td("close")) }
            if closed.count == clients.count { try? FileManager.default.removeItem(at: root) }
        }
        XCTAssertEqual(Set(clients).count, 4)
        for (index, client) in clients.enumerated() {
            let state = try await transport.ask(client, td("getAuthorizationState"))
            XCTAssertEqual(state.type, "authorizationStateWaitTdlibParameters")
            let storage = try LocalVault.protectedDirectory(root.appending(path: String(index)))
            var settings = DeviceProfile().parameters
            settings.merge([
                "api_id": 1, "api_hash": String(repeating: "0", count: 32),
                "use_test_dc": true,
                "database_directory": storage.path,
                "files_directory": storage.path,
                "database_encryption_key": Data(repeating: UInt8(index + 1), count: 32).base64EncodedString(),
                "use_file_database": true, "use_chat_info_database": true, "use_message_database": true
            ]) { _, new in new }
            transport.post(client, td("setNetworkType", ["type": td("networkTypeNone")]))
            if index == 0 {
                transport.post(client, td("setOption", ["name": "xgram_proxy_only", "value": td("optionValueBoolean", ["value": true])]))
            }
            _ = try await transport.ask(client, td("setTdlibParameters", settings))
            _ = try await transport.ask(client, td("setNetworkType", ["type": td("networkTypeNone")]))
            let configured = try await transport.ask(client, td("getAuthorizationState"))
            XCTAssertEqual(configured.type, "authorizationStateWaitPhoneNumber")
            if index == 0 {
                let policy = try await transport.ask(client, td("getOption", ["name": "xgram_proxy_only_enforced"]))
                XCTAssertEqual(policy.type, "optionValueBoolean")
                XCTAssertTrue(policy.bool("value"))
                let proxy = try XCTUnwrap(MTProtoProxy(server: "127.0.0.1", port: "443", secret: String(repeating: "1", count: 32)))
                let added = try await transport.ask(client, proxy.addRequest)
                XCTAssertTrue(added.bool("is_enabled"))
                XCTAssertEqual(added.string("comment"), MTProtoProxy.managedComment)
            }
        }
        for round in 0..<rounds {
            if round > 0 { try await Task.sleep(for: .seconds(10)) }
            for client in clients {
                let state = try await transport.ask(client, td("getAuthorizationState"))
                XCTAssertEqual(state.type, "authorizationStateWaitPhoneNumber")
            }
            XCTAssertTrue(closed.isEmpty)
        }
        for client in clients { transport.post(client, td("close")) }
        for _ in 0..<50 where closed.count != clients.count { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(closed.count, clients.count)
    }

    func testEncryptedArchiveKeepsEditsAndDeletionsAcrossLaunches() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 91, count: 32)
        let chat = ChatSummary(td("chat", ["id": 11, "title": "Собеседник", "type": td("chatTypePrivate", ["user_id": 11])]))
        let text = td("messageText", ["text": TDObject.formattedText("first private version")])
        let first = ChatMessage(td("message", [
            "id": 7, "chat_id": 11, "date": 101, "content": text
        ]), chat: chat)
        let temporary = ChatMessage(td("message", [
            "id": 8, "chat_id": 11, "date": 102, "auto_delete_in": 0.1, "content": text
        ]), chat: chat)
        var archive = try LocalHistory(directory: directory, key: key)
        archive.ingest([first, temporary], chat: chat)
        archive.edited(chat: 11, id: 7, content: td("messageText", ["text": TDObject.formattedText("edited")]))
        archive.deleted(chat: 11, ids: [7])
        archive.flushPending()

        let sealed = try Data(contentsOf: directory.appending(path: "archive.sqlite"))
        XCTAssertNil(sealed.range(of: Data("first private version".utf8)))
        XCTAssertThrowsError(try LocalHistory(directory: directory, key: Data(repeating: 42, count: 32)))
        archive = try LocalHistory(directory: directory, key: key)
        XCTAssertEqual(archive.items(in: 11).count, 1)
        XCTAssertEqual(archive.items(in: 11).first?.message.text, "edited")
        XCTAssertEqual(archive.items(in: 11).first?.versions, ["first private version"])
        XCTAssertTrue(try XCTUnwrap(archive.items(in: 11).first).removed)
    }

    func testArchiveReadsOldManifestAndAppliesRetentionAndScopedClear() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Data(repeating: 91, count: 32)
        let now = Int64(Date.now.timeIntervalSince1970)
        let first = ChatSummary(td("chat", ["id": 11, "title": "Первый чат"]))
        let second = ChatSummary(td("chat", ["id": 12, "title": "Второй чат"]))
        let oldText = td("messageText", ["text": TDObject.formattedText("Старая версия")])
        let document = td("messageDocument", ["caption": TDObject.formattedText("Подпись старого вложения")])
        let old = ChatMessage(td("message", [
            "id": 1, "chat_id": first.id, "date": now - 8 * 86_400, "content": oldText
        ]), chat: first)
        let recent = ChatMessage(td("message", [
            "id": 2, "chat_id": first.id, "date": now - 60, "content": document
        ]), chat: first)
        let other = ChatMessage(td("message", [
            "id": 2, "chat_id": second.id, "date": now - 60, "content": oldText
        ]), chat: second)
        _ = try LocalVault.protectedDirectory(directory)
        let mediaName = UUID().uuidString
        let savedMedia = directory.appending(path: mediaName)
        try Data([1]).write(to: savedMedia)
        try LocalVault.saveSealed([
            "11/1": HistoryRecord(chatTitle: first.title, message: old),
            "11/2": HistoryRecord(chatTitle: first.title, message: recent, media: mediaName)
        ], in: directory.appending(path: "history.sealed"), key: key)
        let archive = try LocalHistory(directory: directory, key: key)
        XCTAssertEqual(archive.items().map(\.id), [recent.id, old.id])
        archive.ingest([other], chat: second)

        archive.setRetention(.week)
        XCTAssertEqual(archive.items(in: first.id).map(\.id), [recent.id])
        try archive.clear(chat: first.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: savedMedia.path))

        let restored = try LocalHistory(directory: directory, key: key, retention: .week)
        restored.ingest([old, recent], chat: first)
        XCTAssertTrue(restored.items(in: first.id).isEmpty)
        XCTAssertEqual(restored.items(in: second.id).map(\.id), [other.id])
        let newer = ChatMessage(td("message", [
            "id": 3, "chat_id": first.id, "date": now + 60, "content": oldText
        ]), chat: first)
        restored.ingest([newer], chat: first)
        XCTAssertEqual(restored.items(in: first.id).map(\.id), [newer.id])
        restored.flushPending()
    }

    func testLegacyArchiveSettingsAndSelectedChatScope() throws {
        var old = AccountSettings()
        old.ghost.retainHistory = true
        let decoded = try JSONDecoder().decode(AccountSettings.self, from: JSONEncoder().encode(old))
        XCTAssertEqual(decoded.archiveSettings.scope, .all)
        XCTAssertEqual(decoded.archiveSettings.retention, .forever)
        XCTAssertEqual(AccountSettings().archiveSettings.scope, .all)

        let archive = ArchiveSettings(scope: .selected, retention: .month, selectedChats: [11, 12, 13])
        XCTAssertTrue(archive.includes(ChatSummary(td("chat", ["id": 11]))))
        XCTAssertFalse(archive.includes(ChatSummary(td("chat", ["id": 14]))))
        XCTAssertFalse(archive.includes(ChatSummary(td("chat", ["id": 12, "message_auto_delete_time": 60]))))
        XCTAssertFalse(archive.includes(ChatSummary(td("chat", ["id": 13, "type": td("chatTypeSecret")]))))
    }

    func testDraftsAreEncryptedAndSeparatedByAccountAndChat() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try LocalVault.protectedDirectory(directory)
        let firstFile = directory.appending(path: "first.sealed")
        let secondFile = directory.appending(path: "second.sealed")
        let firstKey = Data(repeating: 41, count: 32)
        let secondKey = Data(repeating: 62, count: 32)
        let first = LocalDrafts(file: firstFile, key: firstKey)
        let second = LocalDrafts(file: secondFile, key: secondKey)
        first.set("личный черновик", for: 11)
        first.set("другой чат", for: 12)
        second.set("другой аккаунт", for: 11)
        first.flush()
        second.flush()

        XCTAssertNil(try Data(contentsOf: firstFile).range(of: Data("личный черновик".utf8)))
        let restored = LocalDrafts(file: firstFile, key: firstKey)
        XCTAssertEqual(restored.text(for: 11), "личный черновик")
        XCTAssertEqual(restored.text(for: 12), "другой чат")
        XCTAssertEqual(LocalDrafts(file: secondFile, key: secondKey).text(for: 11), "другой аккаунт")
        XCTAssertTrue(LocalDrafts(file: firstFile, key: secondKey).hasStorageError)
        restored.set("", for: 11)
        restored.set("", for: 12)
        restored.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstFile.path))
    }

    func testLocalSearchAvoidsEphemeralContent() {
        var raw = td("message", [
            "id": 10, "chat_id": 11, "date": 103,
            "content": td("messageText", ["text": TDObject.formattedText("Старое Сообщение")])
        ])
        let ordinary = ChatMessage(raw, chat: nil)
        XCTAssertTrue(ordinary.matchesLocalSearch("сообщение"))
        raw["self_destruct_type"] = td("messageSelfDestructTypeImmediately")
        let ephemeral = ChatMessage(raw, chat: nil)
        XCTAssertFalse(ephemeral.matchesLocalSearch("сообщение"))
    }

    func testTextAndBotActionsKeepUnicodeButIgnoreCustomEmojiAndWebApps() throws {
        let normal = "Привет 👩‍💻"
        XCTAssertEqual(TextSafety.clean("Пр\u{202E}ивет 👩‍💻\u{200B}"), normal)
        let formatted = td("formattedText", [
            "text": "a🙂c",
            "entities": [td("textEntity", ["offset": 1, "length": 2, "type": td("textEntityTypeCustomEmoji")])]
        ])
        XCTAssertEqual(formatted.plainText, "ac")
        let keyboard = try XCTUnwrap(BotKeyboard(td("replyMarkupInlineKeyboard", ["rows": [[
            td("inlineKeyboardButton", ["text": "Подтвердить", "type": td("inlineKeyboardButtonTypeCallback", ["data": "YWJj"])]),
            td("inlineKeyboardButton", ["text": "Web App", "type": td("inlineKeyboardButtonTypeWebApp")]),
            td("inlineKeyboardButton", ["text": "Пароль", "type": td("inlineKeyboardButtonTypeCallbackWithPassword")])
        ]]])))
        XCTAssertEqual(keyboard.rows.flatMap { $0 }.map(\.title), ["Подтвердить"])
        XCTAssertTrue(keyboard.isInline)
    }

    func testUnifiedSearchKeepsArchiveAndRanksExactMatchesOnce() {
        let term = ChatSearch.term("  @exa\u{202E}mple  ")
        XCTAssertEqual(term, ChatSearch.term("example"))
        XCTAssertTrue(ChatSearch.term(" @ ").isEmpty)
        let local = ChatSummary(td("chat", ["id": 1, "title": "Local", "chat_lists": [td("chatListArchive")]]))
        let duplicate = ChatSummary(td("chat", ["id": 1, "title": "Duplicate"]))
        let exact = ChatSummary(td("chat", ["id": -4, "type": td("chatTypeSupergroup", ["supergroup_id": 8])]))
        let remote = ChatSummary(td("chat", ["id": 5]))
        let secret = ChatSummary(td("chat", ["id": 6, "type": td("chatTypeSecret")]))
        let result = ChatSearch.merge([[local], [duplicate], [remote, exact, secret, duplicate]], term: term) {
            $0.supergroupID == 8 ? "Example" : nil
        }
        XCTAssertEqual(result.map(\.id), [-4, 1, 5])
        XCTAssertTrue(result[1].inArchive)
    }

    func testPostedStoriesMergeWithActiveAndStayInSameProfile() throws {
        var list = ActiveStories(td("chatActiveStories", [
            "chat_id": 13, "stories": [td("storyInfo", ["story_id": 2])]
        ]))
        try list.appendPosted(td("stories", ["total_count": 3, "stories": [
            td("story", ["poster_chat_id": 13, "id": 2]), td("story", ["poster_chat_id": 13, "id": 1])
        ]]))
        XCTAssertEqual(list.stories.map(\.storyID), [2, 1])
        XCTAssertEqual(list.nextPostedID, 1)
        try list.appendPosted(td("stories", ["total_count": 3, "stories": [
            td("story", ["poster_chat_id": 14, "id": 99])
        ]]))
        XCTAssertEqual(list.stories.map(\.storyID), [2, 1])
        XCTAssertNil(list.nextPostedID)
    }

    func testLegacyAccountKeepsArchiveButDropsActivitySwitches() throws {
        let data = try JSONEncoder().encode(AccountSettings())
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? TDObject)
        old["ghost"] = ["hideStories": false, "hideOnline": false, "hideTyping": false,
                        "hideRead": false, "retainHistory": true]
        let restored = try JSONDecoder().decode(AccountSettings.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(restored.archiveSettings.scope, .all)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(restored)) as? TDObject)
        XCTAssertEqual(saved["ghost"] as? [String: Bool], ["retainHistory": true])
    }

    func testAvatarReadsOnlySmallProfileAndChatPhotos() {
        let photo: TDObject = ["small": td("file", ["id": 41]), "big": td("file", ["id": 42]), "has_animation": true]
        let user = TelegramUser(td("user", ["profile_photo": td("profilePhoto", photo)]))
        let chat = ChatSummary(td("chat", ["photo": td("chatPhotoInfo", photo)]))
        XCTAssertEqual(user.avatar?.fileID, 41)
        XCTAssertEqual(chat.avatar, user.avatar)
        XCTAssertNil(AvatarPhoto(td("photo", photo)))
        XCTAssertNil(AvatarPhoto(td("profilePhoto", ["big": td("file", ["id": 123])])))
        XCTAssertNil(AvatarPhoto(td("profilePhoto", ["small": td("file", ["id": 8, "expected_size": AvatarPhoto.byteLimit + 1])])))
    }

    func testAvatarRejectsIncompleteOversizedAndWrongAccountFiles() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appending(path: "session")
        let cache = root.appending(path: "media")
        let folder = try LocalVault.protectedDirectory(cache.appending(path: "profile_photos"))
        let path = folder.appending(path: "small.jpg")
        try Data([1]).write(to: path)
        let other = try LocalVault.protectedDirectory(root.appending(path: "other/profile_photos")).appending(path: "small.jpg")
        try Data([1]).write(to: other)
        let link = folder.appending(path: "link.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        let photo = try XCTUnwrap(AvatarPhoto(td("chatPhotoInfo", ["small": td("file", ["id": 6])])))
        func check(_ url: URL, id: Int = 6, complete: Bool = true, size: Int64 = 1) throws -> URL {
            let local = td("localFile", ["path": url.path, "is_downloading_completed": complete])
            return try photo.checkedFile(td("file", ["id": id, "size": size, "local": local]), database: database, media: cache)
        }
        XCTAssertEqual(try check(path), path.resolvingSymlinksInPath())
        XCTAssertThrowsError(try check(path, id: 7))
        XCTAssertThrowsError(try check(path, complete: false))
        XCTAssertThrowsError(try check(path, size: AvatarPhoto.byteLimit + 1))
        XCTAssertThrowsError(try check(other))
        XCTAssertThrowsError(try check(link))
    }

    func testAvatarAndStoryReturnPixelsOnlyFromTaggedJPEG() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 240), format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        }
        let jpeg = try XCTUnwrap(image.jpegData(compressionQuality: 0.8))
        let tag = Data("private comment".utf8)
        var input = Data([0xFF, 0xD8])
        for marker: UInt8 in [0xE1, 0xE2, 0xED, 0xFE] {
            input.append(contentsOf: [0xFF, marker, 0, UInt8(tag.count + 2)])
            input.append(tag)
        }
        input.append(jpeg.dropFirst(2))
        input.append(tag)
        try input.write(to: url)
        XCTAssertNil(try MediaSafety.stripJPEGMetadata(input).range(of: tag))
        for avatar in [true, false] {
            let pixels = try await MediaSafety.photo(url, avatar: avatar)
            XCTAssertEqual(pixels.width, avatar ? 160 : 320)
            let raw = try XCTUnwrap(pixels.dataProvider?.data) as Data
            XCTAssertEqual(raw.count, pixels.height * pixels.bytesPerRow)
            XCTAssertNil(raw.range(of: tag))
        }
        try Data("not a photo".utf8).write(to: url)
        do {
            _ = try await MediaSafety.photo(url, avatar: true)
            XCTFail("Unexpectedly decoded invalid photo")
        } catch ClientError.unsupportedMedia {}
    }

    func testStoryDownloadAcceptsSecureStoryPathOnly() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appending(path: "session")
        let cache = root.appending(path: "media")
        let stories = try LocalVault.protectedDirectory(database.appending(path: "stories"))
        let path = stories.appending(path: "sample.jpg")
        try Data([1, 2, 3]).write(to: path)
        let media = try XCTUnwrap(DisplayMedia(td("storyContentPhoto", [
            "photo": td("photo", ["sizes": [td("photoSize", ["width": 720, "height": 1280, "photo": td("file", ["id": 21])])]])
        ])))
        let local = td("localFile", ["path": path.path, "is_downloading_completed": true])
        let file = td("file", ["id": 21, "size": 3, "local": local])
        XCTAssertEqual(try media.checkedFile(file, database: database, media: cache), path.resolvingSymlinksInPath())
        let elsewhere = database.appending(path: "elsewhere.jpg")
        try Data([1]).write(to: elsewhere)
        XCTAssertThrowsError(try media.checkedFile(td("file", [
            "id": 21, "local": td("localFile", ["path": elsewhere.path, "is_downloading_completed": true])
        ]), database: database, media: cache))
    }

    func testJPEGMetadataAndTrailingDataAreRemoved() throws {
        let source = Data([0xFF, 0xD8, 0xFF, 0xE1, 0x00, 0x04, 0x11, 0x22,
                           0xFF, 0xDA, 0x00, 0x02, 0x33, 0xFF, 0x00, 0x38, 0xFF, 0xD9, 0xFF])
        XCTAssertEqual(try MediaSafety.stripJPEGMetadata(source),
                       Data([0xFF, 0xD8, 0xFF, 0xDA, 0x00, 0x02, 0x33, 0xFF, 0x00, 0x38, 0xFF, 0xD9]))
        XCTAssertThrowsError(try MediaSafety.stripJPEGMetadata(source.dropLast(3)))
    }

    func testStoryAudioSessionAndMuteAcrossSwipes() async {
        let sound = VideoSound()
        let first = AVPlayer()
        let next = AVPlayer()
        defer { sound.release(first); sound.release(next) }
        await sound.configure(first, muted: false)
        XCTAssertEqual(AVAudioSession.sharedInstance().category, .playback)
        XCTAssertEqual(AVAudioSession.sharedInstance().mode, .moviePlayback)
        XCTAssertFalse(sound.unavailable)
        XCTAssertFalse(first.isMuted)
        XCTAssertEqual(first.volume, 1)
        await sound.configure(first, muted: true)
        XCTAssertTrue(first.isMuted)
        await sound.configure(next, muted: sound.muted)
        XCTAssertTrue(next.isMuted)
        await sound.configure(next, muted: false)
        sound.release(first)
        XCTAssertFalse(next.isMuted)
        XCTAssertFalse(sound.unavailable)
    }

    func testCleanedStoryContainsAudibleSamples() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "rotated-story", withExtension: "mp4"))
        let (url, hasAudio) = try await MediaSafety.video(fixture)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(hasAudio)
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ])
        let samples = reader.outputProvider(for: output)
        try reader.start()
        var audible = 0
        while let sample = try await samples.next() {
            audible += try sample.withUnsafeSampleBuffer { buffer in
                let block = try XCTUnwrap(buffer.dataBuffer)
                let length = CMBlockBufferGetDataLength(block)
                guard length >= 2 else { return 0 }
                var values = [Int16](repeating: 0, count: length / 2)
                let result = values.withUnsafeMutableBytes { bytes in
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
                }
                XCTAssertEqual(result, kCMBlockBufferNoErr)
                return values.reduce(0) { $0 + (abs(Int($1)) > 512 ? 1 : 0) }
            }
        }
        XCTAssertGreaterThan(audible, 10_000)
    }

    func testRotatedVideoStoryKeepsPortraitAudioAndChangingFrames() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "rotated-story", withExtension: "mp4"))
        let (path, hasAudio) = try await MediaSafety.video(fixture)
        XCTAssertTrue(hasAudio)
        defer { try? FileManager.default.removeItem(at: path) }
        let output = AVURLAsset(url: path)
        let tracks = try await output.load(.tracks)
        XCTAssertEqual(tracks.filter { $0.mediaType == .audio }.count, 1)
        XCTAssertEqual(tracks.filter { $0.mediaType == .video }.count, 1)
        let duration = try await output.load(.duration)
        XCTAssertEqual(duration.seconds, 2, accuracy: 0.1)
        let generator = AVAssetImageGenerator(asset: output)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 20)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 20)
        for i in [1, 3] {
            let frame = try await generator.image(at: CMTime(value: Int64(i), timescale: 2)).image
            XCTAssertGreaterThan(frame.height, frame.width)
            XCTAssertEqual(Double(frame.width) / Double(frame.height), 9.0 / 16.0, accuracy: 0.02)
            let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(frame, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let pixel = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            XCTAssertGreaterThan(pixel[i == 1 ? 0 : 2], 180)
            XCTAssertLessThan(pixel[i == 1 ? 2 : 0], 70)
        }
        XCTAssertNil(try Data(contentsOf: path).range(of: Data("ArivelnaPrivateTag".utf8)))
    }

    func testStoryVideoIsPlayableWithoutSourceTags() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "story-metadata", withExtension: "mp4"))
        let tag = Data("ArivelnaPrivateTag".utf8)
        XCTAssertNotNil(try Data(contentsOf: fixture).range(of: tag))
        let (result, hasAudio) = try await MediaSafety.video(fixture)
        XCTAssertFalse(hasAudio)
        defer { try? FileManager.default.removeItem(at: result) }
        XCTAssertNil(try Data(contentsOf: result).range(of: tag))
        let asset = AVURLAsset(url: result)
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)
    }

    func testPrivacyChangesPreserveExceptionsAndArchiveMembership() {
        let restrict = TelegramPrivacyRule(type: "userPrivacySettingRuleRestrictUsers", ids: [8, 9])
        let audience = PrivacyAudience.everyone.rule
        let rules = [restrict, TelegramPrivacyRule(type: audience)]
        let changed = TelegramPrivacyRule.replacingAudience(rules, with: .contacts)
        XCTAssertEqual(changed.first, restrict)
        XCTAssertEqual(changed.last?.audience, .contacts)
        let exceptions = TelegramPrivacyRule.editingExceptions(changed, allow: true, chats: false, ids: [9])
        XCTAssertEqual(exceptions.map(\.ids), [[9], [8], []])
        let chat = ChatSummary(td("chat", ["id": 11, "chat_lists": [td("chatListArchive")]]))
        XCTAssertTrue(chat.inArchive)
    }

    func testGiftDoesNotInventUnavailableSender() {
        let gift = ProfileGift(td("receivedGift", ["gift": td("sentGiftRegular", ["gift": td("gift", ["id": "30"])])]))
        XCTAssertEqual(gift.giftID, "30")
        XCTAssertNil(gift.sender)
        XCTAssertNil(gift.originalSender)
    }
}
