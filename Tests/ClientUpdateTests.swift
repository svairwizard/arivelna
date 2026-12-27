import XCTest
@testable import Arivelna

@MainActor
final class ClientUpdateTests: XCTestCase {
    let chat = ChatSummary(td("chat", ["id": 11, "title": "Sample"]))
    let key = Data(repeating: 72, count: 32)
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    func text(_ value: String) -> TDObject {
        td("messageText", ["text": TDObject.formattedText(value)])
    }

    func raw(_ id: Int, _ value: String) -> TDObject {
        td("message", ["id": id, "chat_id": 11, "date": 1000 + id, "content": text(value)])
    }

    func testReadAutoDeletingChatWithoutKeepingIt() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var room = chat
        room.autoDelete = 3600
        var item = raw(4, "До завтра")
        item["auto_delete_in"] = 20
        let live = ChatMessage(item, chat: room)
        XCTAssertEqual(live.preview, "До завтра")
        XCTAssertFalse(live.storable)
        XCTAssertFalse(live.canArchive)
        let summary = ChatSummary(td("chat", ["id": 11, "message_auto_delete_time": 3600, "last_message": item]))
        XCTAssertEqual(summary.preview, live.preview)
        let history = try LocalHistory(directory: folder, key: key)
        history.enqueue(live, chat: room)
        history.ingest([live], chat: chat)
        XCTAssertEqual(history.count, 0)
        var pages = RecentPages()
        pages.insert([live], for: chat)
        XCTAssertTrue(pages.get(11)?.isEmpty ?? true)
        item["self_destruct_type"] = td("messageSelfDestructTypeImmediately")
        XCTAssertNotEqual(ChatMessage(item, chat: room).preview, "До завтра")
    }

    func testPrivateLabelsAndOnDemandRestore() async throws {
        let suite = LocalVault.service
        guard suite.hasPrefix("local.arivelna.tests.") else { return XCTFail("Isolated vault required") }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = try LocalVault.root()
        defer {
            for id in defaults.stringArray(forKey: "account.ids") ?? [] {
                try? LocalVault.remove("settings.\(id)")
                try? LocalVault.remove("key.\(id)")
            }
            defaults.removePersistentDomain(forName: suite)
            try? LocalVault.remove("telegram.api")
            try? FileManager.default.removeItem(at: root)
        }
        let hub = AccountHub(defaults: defaults)
        try hub.configure(id: "1", hash: String(repeating: "0", count: 32))
        hub.syncAll = false
        for i in 1...20 {
            try hub.add(device: DeviceProfile(), label: "  Тест   \(i)   ")
            XCTAssertEqual(hub.accounts.count, 1)
        }
        XCTAssertEqual(hub.profiles.count, 20)
        let profile = hub.profiles[2]
        XCTAssertTrue(profile.matches("тест 3", index: 2))
        hub.select(profile.id)
        let session = try XCTUnwrap(hub.selected)
        let fields = session.settings.device.parameters as NSDictionary
        try session.setLocalLabel("Студия\u{202e}\nСевер")
        XCTAssertEqual(profile.label, "Студия Север")
        XCTAssertEqual(fields, session.settings.device.parameters as NSDictionary)
        XCTAssertFalse(defaults.dictionaryRepresentation().description.contains("Студия Север"))
        hub.select(hub.profiles[0].id)
        let restored = AccountHub(defaults: defaults)
        XCTAssertFalse(restored.needsRecovery)
        XCTAssertEqual(restored.accounts.count, 1)
        XCTAssertNil(restored.profiles[2].session)
        XCTAssertEqual(restored.profiles[2].label, "Студия Север")
        restored.select(profile.id)
        XCTAssertEqual(restored.selected?.localTitle, "Студия Север")
        try restored.selected?.setLocalLabel("  ")
        XCTAssertNil(restored.profiles[2].label)
        for item in hub.accounts + restored.accounts { item.history.closeForErasure() }
    }

    func testAccountReceivesForumEditsAndDeletionsOutsideOpenChat() throws {
        guard LocalVault.service.hasPrefix("local.arivelna.tests.") else { return XCTFail("Isolated vault required") }
        let id = UUID()
        defer {
            try? LocalVault.remove("key.\(id.uuidString)")
            try? FileManager.default.removeItem(at: folder)
        }
        let credentials = try XCTUnwrap(TelegramCredentials(id: "1", hash: String(repeating: "0", count: 32)))
        let account = try TelegramAccount(id: id, credentials: credentials, directory: folder, proxy: nil) { _ in }
        defer { account.history.closeForErasure() }
        account.update(td("updateSupergroup", ["supergroup": td("supergroup", ["id": 55, "is_forum": true])]))
        let group = td("chat", ["id": 11, "title": "Forum", "type": td("chatTypeSupergroup", ["supergroup_id": 55]),
                                "last_message": raw(7, "Начало")])
        account.update(td("updateNewChat", ["chat": group]))
        XCTAssertTrue(account.hasTopics(try XCTUnwrap(account.chats[11])))
        account.update(td("updateMessageContent", ["chat_id": 11, "message_id": 7, "new_content": text("Правка")]))
        account.update(td("updateMessageEdited", ["chat_id": 11, "message_id": 7, "edit_date": 23]))
        account.update(td("updateDeleteMessages", ["chat_id": 11, "message_ids": [7], "from_cache": true]))
        XCTAssertEqual(account.history.items().first?.removed, false)
        account.update(td("updateDeleteMessages", ["chat_id": 11, "message_ids": [7], "is_permanent": true]))
        let entry = try XCTUnwrap(account.history.items(changesOnly: true).first)
        XCTAssertEqual(entry.versions, ["Начало"])
        XCTAssertEqual(entry.message.text, "Правка")
        XCTAssertTrue(entry.removed)
        account.update(td("updateChatMessageAutoDeleteTime", ["chat_id": 11, "message_auto_delete_time": 30]))
        account.update(td("updateNewMessage", ["message": raw(8, "Временное")]))
        XCTAssertEqual(account.history.count, 1)
    }

    func testForumRoutingAndPaging() throws {
        let forum = td("forumTopic", ["info": td("forumTopicInfo", ["chat_id": 11, "forum_topic_id": 72, "name": "Новости"])])
        XCTAssertNil(ForumTopic(forum, chatID: 12))
        let topic = try XCTUnwrap(ForumTopic(forum, chatID: 11))
        let request = ForumTopic.history(chat: 11, topic: topic.id, cursor: 15, count: 40)
        XCTAssertEqual(request.type, "getForumTopicHistory")
        XCTAssertEqual(request.int("forum_topic_id"), 72)
        XCTAssertEqual(request.int("from_message_id"), 15)
        XCTAssertEqual(request.int("limit"), 41)
        XCTAssertEqual(ForumTopic.history(chat: 11, topic: nil, cursor: 0, count: 40).type, "getChatHistory")
        var data = raw(15, "Готово")
        data["topic_id"] = td("messageTopicForum", ["forum_topic_id": 72])
        let target = try XCTUnwrap(ReplyTarget(ChatMessage(data, chat: chat)))
        let destination = try ForumTopic.destination(chat: 11, topic: 72, reply: nil)
        XCTAssertEqual(destination.object("topic_id").int("forum_topic_id"), 72)
        XCTAssertEqual(try ForumTopic.destination(chat: 11, topic: 72, reply: target).object("reply_to").int("message_id"), 15)
        XCTAssertThrowsError(try ForumTopic.destination(chat: 11, topic: 7, reply: target))
        let page = td("forumTopics", ["topics": [forum], "next_offset_date": 10, "next_offset_message_id": 16, "next_offset_forum_topic_id": 72])
        let cursor = try XCTUnwrap(TopicCursor().next(page))
        XCTAssertNil(cursor.next(page))
        XCTAssertEqual(cursor.request(chat: 11, query: "нов").int("offset_message_id"), 16)
        XCTAssertTrue(ActivityPolicy.allows(request))
    }

    func testTopicDraftsUpgradeAndIsolation() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try LocalVault.protectedDirectory(folder).appending(path: "drafts.sealed")
        try LocalVault.saveSealed([Int64(11): "Общий"], in: file, key: key)
        let drafts = LocalDrafts(file: file, key: key)
        drafts.set("Первая тема", for: 11, topic: 1)
        drafts.set("Вторая тема", for: 11, topic: 2)
        drafts.set("Другая группа", for: 22, topic: 1)
        drafts.flush()
        let restored = LocalDrafts(file: file, key: key)
        XCTAssertEqual(restored.text(for: 11), "Общий")
        XCTAssertEqual(restored.text(for: 11, topic: 1), "Первая тема")
        XCTAssertEqual(restored.text(for: 11, topic: 2), "Вторая тема")
        restored.clear(chatID: 11)
        XCTAssertEqual(restored.text(for: 11, topic: 1), "")
        XCTAssertEqual(restored.text(for: 22, topic: 1), "Другая группа")
    }

    func testClearingTelegramPreservesPreviousVersionsAndNewArrivals() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = try LocalHistory(directory: folder, key: key)
        history.ingest((1...155).map { ChatMessage(raw($0, "старое"), chat: chat) }, chat: chat)
        history.edited(chat: 11, id: 1, content: text("новое"))
        let boundary = try history.lastRow(in: 11)
        history.ingest([ChatMessage(raw(156, "получено позже"), chat: chat)], chat: chat)
        try history.markRemoved(in: 11, through: boundary)
        let records = history.items(in: 11, changesOnly: true, limit: 200)
        XCTAssertEqual(records.count, 155)
        XCTAssertTrue(records.allSatisfy(\.removed))
        XCTAssertEqual(records.last?.versions, ["старое"])
        XCTAssertEqual(history.items().first?.removed, false)
        try history.clear(chat: 11)
        XCTAssertEqual(history.count, 0)
    }

    func testSavedMessagesRecognition() {
        let item = ChatSummary(td("chat", ["id": 42,"type": td("chatTypePrivate", ["user_id": 42]),"title":"Анна"]))
        XCTAssertEqual(item.presented(for: 42).title, "Избранное")
        XCTAssertEqual(item.presented(for: 41).title, "Анна")
        XCTAssertFalse(item.isSaved(by: 0))
        var data = raw(5, "Фото")
        data["forward_info"] = td("messageForwardInfo", ["origin": td("messageOriginChannel", ["chat_id": 25])])
        var message = ChatMessage(data, chat: item)
        XCTAssertEqual(message.forwardedChat, 25)
        message.discardPresentationData()
        XCTAssertNil(message.forwardedChat)
    }
}
