import XCTest
@testable import Arivelna

@MainActor
final class DetailsTests: XCTestCase {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let key = Data(repeating: 19, count: 32)

    func testArchivedConversationKeepsPeerForHeaderAfterRestart() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let chat = ChatSummary(td("chat", ["id": 41, "title": "Анна", "type": td("chatTypePrivate", ["user_id": 41])]))
        let message = ChatMessage(td("message", ["id": 13, "date": 125, "chat_id": 41, "is_outgoing": true,
            "sender_id": td("messageSenderUser", ["user_id": 8]), "content": td("messageText",
            ["text": TDObject.formattedText("Тест")])]), chat: chat)
        let history = try LocalHistory(directory: dir, key: key)
        history.ingest([message], chat: chat)
        history.deleted(chat: 41, ids: [13])
        history.closeForErasure()
        let restored = try LocalHistory(directory: dir, key: key)
        let copy = try XCTUnwrap(restored.localCopies(excluding: [:]).first)
        XCTAssertEqual(copy.peerID, 41)
        XCTAssertEqual(copy.type, "chatTypePrivate")
        XCTAssertFalse(copy.isListed)
    }

    func testLiveStatusUpdatesWhileViewingProfile() throws {
        let id = UUID()
        guard LocalVault.service.hasPrefix("local.arivelna.tests.") else { return XCTFail("Isolated vault required") }
        defer {
            try? LocalVault.remove("key.\(id.uuidString)")
            try? FileManager.default.removeItem(at: dir)
        }
        let credentials = try XCTUnwrap(TelegramCredentials(id: "1", hash: String(repeating: "0", count: 32)))
        let account = try TelegramAccount(id: id, credentials: credentials, directory: dir, proxy: nil) { _ in }
        defer { account.history.closeForErasure() }
        account.update(td("updateUser", ["user": td("user", ["id": 41, "first_name": "Анна",
            "status": td("userStatusRecently")])]))
        account.update(td("updateUserStatus", ["user_id": 41, "status": td("userStatusOnline")]))
        XCTAssertEqual(account.people[41]?.status, "В сети")
        XCTAssertEqual(account.people[41]?.name, "Анна")
    }
}

extension DetailsTests {
    func photo(_ id: String, date: Int) -> TDObject {
        func size(_ edge: Int, _ file: Int, _ bytes: Int) -> TDObject {
            td("photoSize", ["width": edge, "height": edge, "photo": td("file", ["id": file, "size": bytes])])
        }
        return td("chatPhoto", ["id": id, "added_date": date, "sizes": [
            size(160, 4, 512), size(640, 5, 65_000), size(1280, 6, 12_000_000)]])
    }

    func testGalleryKeepsDatesAndUsesServerOffsetAcrossDuplicates() throws {
        var gallery = PhotoCollection()
        let first = photo("89999999999999999", date: 1_700_000_000)
        try gallery.append(td("chatPhotos", ["total_count": 4, "photos": [first, first]]))
        XCTAssertEqual(gallery.items.count, 1)
        XCTAssertEqual(gallery.items.first?.date?.timeIntervalSince1970, 1_700_000_000)
        XCTAssertEqual(gallery.items.first?.fileID, 5)
        XCTAssertEqual(gallery.offset, 2)
        try gallery.append(td("chatPhotos", ["total_count": 4, "photos": [photo("8", date: 0), photo("7", date: 4)]]))
        XCTAssertEqual(gallery.items.map(\.id), [89999999999999999, 8, 7])
        XCTAssertNil(gallery.items[1].date)
        XCTAssertNil(gallery.offset)
    }

    func testFilteredPaginationKeepsOnlySourceChatAndUsesNextCursor() throws {
        let room = ChatSummary(td("chat", ["id": -27]))
        let query = SharedSection.links.request(chat: room.id, cursor: 120)
        XCTAssertEqual(query.type, "searchChatMessages")
        XCTAssertEqual(query.object("filter").type, "searchMessagesFilterUrl")
        XCTAssertEqual(query.int("from_message_id"), 120)
        let message = td("message", ["id": 120, "chat_id": -27, "content": td("messageText",
            ["text": TDObject.formattedText("https://example.org")])])
        var foreign = message
        foreign["chat_id"] = -28
        var temporary = message
        temporary["id"] = 119
        temporary["self_destruct_type"] = td("messageSelfDestructTypeImmediately")
        let page = try SharedPage(td("foundChatMessages", ["messages": [foreign, message, temporary, message],
            "next_from_message_id": 88]), room: room, cursor: 120)
        XCTAssertEqual(page.items.map(\.id), [120])
        XCTAssertEqual(page.next, 88)
        XCTAssertNil(try SharedPage(td("foundChatMessages", ["next_from_message_id": 88]), room: room, cursor: 88).next)
    }

    func testSavedMessagesBelongToTheirOriginalGroupOnly() {
        var index = SavedTopicIndex()
        let source = td("savedMessagesTopicTypeSavedFromChat", ["chat_id": -31])
        index.update(td("savedMessagesTopic", ["type": source, "id": -345, "order": "900"]))
        XCTAssertEqual(index.topics[-31], -345)
        XCTAssertNil(index.topics[-32])
        let raw = td("message", ["chat_id": 17, "id": 91, "forward_info": td("messageForwardInfo",
            ["source": td("forwardSource", ["chat_id": -31, "message_id": 42])])])
        XCTAssertEqual(SharedItem.sourceID(raw, group: -31, owner: 17), 42)
        XCTAssertNil(SharedItem.sourceID(raw, group: -32, owner: 17))
        XCTAssertNil(SharedItem.sourceID(raw, group: -31, owner: 18))
        index.update(td("savedMessagesTopic", ["type": source, "id": -345, "order": "0"]))
        XCTAssertNil(index.topics[-31])
    }

    func testURLListRespectsUTF16OffsetsAndDoesNotActivateHiddenTargets() {
        let data = td("formattedText", ["text": "📎 example.org текст", "entities": [
            td("textEntity", ["offset": 3, "length": 11, "type": td("textEntityTypeUrl")]),
            td("textEntity", ["offset": 15, "length": 5, "type": td("textEntityTypeTextUrl", ["url": "https://example.net"])]),
            td("textEntity", ["offset": 500, "length": 70, "type": td("textEntityTypeUrl")])
        ]])
        let links = SharedLink.extract(data)
        XCTAssertEqual(links.map(\.value), ["example.org","https://example.net"])
        XCTAssertEqual(links.map(\.hidden), [false, true])
        XCTAssertEqual(SharedLink.caption("Книга месяца 📚\nexample.org", excluding: links), "Книга месяца 📚")
        XCTAssertEqual(SharedLink.caption("https://example.net", excluding: links), "https://example.net")
    }
}

extension DetailsTests {
    func testGalleryReplacesUndatedCurrentPhotoWhenHistoryArrives() throws {
        let user = TelegramUser(td("user", ["id": 41, "profile_photo": td("profilePhoto", [
            "id": "93", "big": td("file", ["id": 5, "size": 20_000])])]))
        var gallery = PhotoCollection()
        gallery.add([try XCTUnwrap(user.portrait)])
        XCTAssertNil(gallery.items.first?.date)
        try gallery.append(td("chatPhotos", ["total_count": 1, "photos": [photo("93", date: 57)]]))
        XCTAssertEqual(gallery.items.count, 1)
        XCTAssertEqual(gallery.items.first?.date?.timeIntervalSince1970, 57)
    }

    func testSavedPageDropsRepeatedAnchorAndRetainsDocumentName() throws {
        let room = ChatSummary(td("chat", ["id": 17]))
        func row(_ id: Int) -> TDObject {
            td("message", ["chat_id": 17, "id": id, "forward_info": td("messageForwardInfo",
                ["origin": td("messageOriginChannel", ["chat_id": -31, "message_id": 42])]),
                "content": td("messageDocument", ["document": td("document", ["file_name": "План.pdf"])])])
        }
        let page = try SharedPage(td("messages", ["messages": [row(100), row(90)]]),
                                  room: room, cursor: 100, savedFrom: -31)
        XCTAssertEqual(page.next, 90)
        XCTAssertEqual(page.items.map(\.originalID), [42])
        XCTAssertEqual(page.items.first?.title, "План.pdf")
        let end = try SharedPage(td("messages", ["messages": [row(90)]]),
                                 room: room, cursor: 90, savedFrom: -31)
        XCTAssertTrue(end.items.isEmpty)
        XCTAssertNil(end.next)
    }

    func testProtectedMediaAndSpoilersDoNotRevealPreviewOrLinks() throws {
        let room = ChatSummary(td("chat", ["id": -27]))
        let text = td("formattedText", ["text": "example.org", "entities": [
            td("textEntity", ["offset": 0, "length": 11, "type": td("textEntityTypeUrl")])]])
        var row = td("message", ["chat_id": -27, "id": 5, "content": td("messagePhoto",
            ["has_spoiler": true, "caption": text])])
        let item = try XCTUnwrap(SharedItem(row, room: room))
        XCTAssertNil(item.message.thumbnail)
        XCTAssertTrue(item.links.isEmpty)
        XCTAssertEqual(item.title, "Фото")
        row["content"] = td("messagePaidMedia", ["caption": text])
        XCTAssertNil(SharedItem(row, room: room))
    }
}
