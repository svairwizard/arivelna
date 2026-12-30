import XCTest
@testable import Arivelna

@MainActor
final class ConversationTests: XCTestCase {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let key = Data(repeating: 31, count: 32)

    func row(_ id: Int, edit: Int = 0, sender: TDObject = [:]) -> TDObject {
        td("message", ["id": id, "chat_id": 41, "date": 500 + id, "edit_date": edit, "sender_id": sender,
                       "content": td("messageText", ["text": TDObject.formattedText("Текст \(id)")])])
    }

    var room: ChatSummary {
        ChatSummary(td("chat", ["id": 41, "type": td("chatTypePrivate", ["user_id": 41]), "title": "Анна",
                                "last_message": row(9), "unread_count": 8, "last_read_inbox_message_id": 1]))
    }

    func testEditedBeforeFirstDeliveryAppearsInChanges() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = try LocalHistory(directory: directory, key: key)
        history.ingest([ChatMessage(row(9, edit: 600), chat: room)], chat: room)
        XCTAssertEqual(history.items(in: 41, changesOnly: true).map(\.id), [9])
    }

    func testOlderSwipeCannotTriggerReplyOnDiagonalScroll() {
        XCTAssertFalse(ReplySwipe.canBegin(CGSize(width: -18, height: 11), startX: 120, width: 390))
    }

    func testSenderChatNeverOpensAsUser() {
        let data = row(9, sender: td("messageSenderChat", ["chat_id": -31, "user_id": 74]))
        XCTAssertEqual(ChatMessage(data, chat: room).senderID, 0)
    }
}

extension ConversationTests {
    func testRemoteRemovalSurvivesRestartWithoutRevivingTelegramChat() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = try LocalHistory(directory: directory, key: key)
        history.enqueue(ChatMessage(row(9), chat: room), chat: room)
        history.edited(chat: 41, id: 9, content: td("messageText", ["text": TDObject.formattedText("Позже")]))
        history.deleted(chat: 41, ids: [9])
        history.closeForErasure()
        let reopened = try LocalHistory(directory: directory, key: key)
        let copy = try XCTUnwrap(reopened.localCopies(excluding: [:]).first)
        XCTAssertEqual(copy.title, "Анна")
        XCTAssertTrue(copy.localOnly == true)
        XCTAssertFalse(copy.isListed)
        var live = room
        live.order = 1
        XCTAssertTrue(reopened.localCopies(excluding: [41: live]).isEmpty)
        let changes = reopened.timelineChanges(in: 41, since: 0, topic: nil)
        XCTAssertEqual(changes[9]?.versions, ["Текст 9"])
        XCTAssertTrue(changes[9]?.removed == true)
        XCTAssertEqual(changes[9]?.message.text, "Позже")
        try reopened.clear(chat: 41)
        XCTAssertTrue(reopened.localCopies(excluding: [:]).isEmpty)
    }

    func testReadCounterSurvivesRestartAndOtherDeviceCatchingUp() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = try LocalHistory(directory: directory, key: key)
        XCTAssertEqual(history.unread(room), 8)
        history.markSeen(room, through: 9, remaining: 0)
        XCTAssertEqual(history.unread(room), 0)
        history.closeForErasure()
        let reopened = try LocalHistory(directory: directory, key: key)
        var next = room
        next.lastID = 10
        next.unread = 9
        XCTAssertEqual(reopened.unread(next), 1)
        next.lastReadInbox = 9
        next.unread = 1
        XCTAssertEqual(reopened.unread(next), 1)
        next.lastReadInbox = 10
        next.unread = 0
        XCTAssertEqual(reopened.unread(next), 0)
    }

    func testPartialReadDoesNotResetOtherTopics() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = try LocalHistory(directory: directory, key: key)
        let topic = try XCTUnwrap(ForumTopic(td("forumTopic", ["info": td("forumTopicInfo",
            ["chat_id": 41,"forum_topic_id": 1]), "last_message": row(9), "unread_count": 3]), chatID: 41))
        history.markSeen(room, through: 9, remaining: 0, topic: topic)
        XCTAssertEqual(history.unread(room, topic: topic), 0)
        XCTAssertEqual(history.unread(room), 5)
        history.markSeen(room, through: 8, remaining: 1)
        XCTAssertEqual(history.unread(room), 1)
        history.markSeen(room, through: 7, remaining: 2)
        XCTAssertEqual(history.unread(room), 1)
    }

    func testPagingDownSelectsClosestNewerMessagesAndPreservesTopic() {
        let request = ForumTopic.newer(chat: 41, topic: 3, after: 12, count: 40)
        XCTAssertEqual(request.type, "getForumTopicHistory")
        XCTAssertEqual(request.int("forum_topic_id"), 3)
        XCTAssertEqual(request.int("from_message_id"), 12)
        XCTAssertEqual(request.int("offset"), -40)
        let messages = HistoryPage.newer([row(15), row(14), row(14), row(13), row(12), row(11)],
                                          chat: room, after: 12, count: 2)
        XCTAssertEqual(messages.map(\.id), [13,14])
    }

    func testGroupAuthorCanBeOpenedBeforeUserCacheLoads() {
        let group = ChatSummary(td("chat", ["id": 41,"type": td("chatTypeSupergroup", ["supergroup_id": 8])]))
        let message = ChatMessage(row(1, sender: td("messageSenderUser", ["user_id": 87])), chat: group)
        XCTAssertEqual(message.profileID(in: group), 87)
        XCTAssertNil(message.profileID(in: room))
    }

    func testLateSessionErrorRecordedOnlyForRevokedSession() throws {
        guard LocalVault.service.hasPrefix("local.arivelna.tests.") else { return XCTFail("Isolated vault required") }
        let id = UUID()
        defer {
            try? LocalVault.remove("settings.\(id.uuidString)")
            try? LocalVault.remove("key.\(id.uuidString)")
            try? FileManager.default.removeItem(at: directory)
        }
        let credentials = try XCTUnwrap(TelegramCredentials(id: "1", hash: String(repeating: "0", count: 32)))
        let account = try TelegramAccount(id: id, credentials: credentials, directory: directory, proxy: nil) { _ in }
        defer { account.history.closeForErasure() }
        account.update(td("updateAuthorizationState", ["authorization_state": td("authorizationStateClosing")]))
        XCTAssertFalse(account.sessionEnded)
        account.update(td("updateAuthorizationState", ["authorization_state": td("authorizationStateLoggingOut")]))
        account.update(td("error", ["code": 401, "message": "SESSION_REVOKED"]))
        account.update(td("error", ["code": 401, "message": "private text"]))
        XCTAssertEqual(account.settings.lastDisconnect?.code, "SESSION_REVOKED")
        let restored = try LocalVault.get(AccountSettings.self, name: "settings.\(id.uuidString)")
        XCTAssertEqual(restored?.lastDisconnect?.code, "SESSION_REVOKED")
    }
}

extension ConversationTests {
    func testReadCounterDoesNotHideFirstArrivalAfterRemoteRead() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = try LocalHistory(directory: directory, key: key)
        var next = room
        history.markSeen(next, through: 9, remaining: 0)
        next.lastReadInbox = 6
        next.unread = 3
        history.inboxChanged(next)
        XCTAssertEqual(history.unread(next), 0)
        next.lastID = 10
        next.unread = 4
        XCTAssertEqual(history.unread(next), 1)
    }

    func testUnlistedPrivateChatWithStalePreviewIsStillReachable() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = try LocalHistory(directory: directory, key: key)
        history.ingest([ChatMessage(row(9), chat: room)], chat: room)
        history.deleted(chat: 41, ids: [9])
        XCTAssertEqual(history.localCopies(excluding: [41: room]).map(\.id), [41])
        XCTAssertTrue(history.localCopies(excluding: [41: room]).first?.preview.contains("Удалено") == true)
        var archived = room
        archived.listedInArchive = true
        XCTAssertTrue(history.localCopies(excluding: [41: archived]).isEmpty)
    }
}
