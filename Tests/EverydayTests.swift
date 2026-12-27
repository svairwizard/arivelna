import XCTest
import ImageIO
@testable import Arivelna

@MainActor
final class EverydayTests: XCTestCase {
    private func chat(_ id: Int64 = 20, type: String = "chatTypePrivate", order: Int64 = 10) -> ChatSummary {
        ChatSummary(td("chat", ["id": id, "type": td(type), "title": "Чат",
                                "positions": [td("chatPosition", ["list": td("chatListMain"), "order": order])]]))
    }

    private func properties(_ justMe: Bool, _ everyone: Bool) -> TDObject {
        td("messageProperties", ["can_be_deleted_only_for_self": justMe, "can_be_deleted_for_all_users": everyone])
    }

    private func message(_ id: Int64, chatID: Int64 = 20, time: Int64 = 3600, text: String = "Текст") -> ChatMessage {
        ChatMessage(td("message", [
            "id": id, "chat_id": chatID, "date": time, "is_outgoing": true,
            "content": td("messageText", ["text": TDObject.formattedText(text)])
        ]), chat: chat(chatID))
    }

    func testBulkDeleteUsesIntersectionAndNeverWidensRights() throws {
        let plan = try Removal(chat: chat(), target: .messages([1, 2]), rights: [properties(true, true), properties(true, false)])
        XCTAssertTrue(plan.justMe)
        XCTAssertFalse(plan.everyone)
        XCTAssertThrowsError(try plan.request(revoke: true))
        let request = try plan.request(revoke: false)
        XCTAssertEqual(request.type, "deleteMessages")
        XCTAssertEqual(request["message_ids"] as? [Int64], [1, 2])
        XCTAssertEqual(request["revoke"] as? Bool, false)
        XCTAssertEqual(request.int("chat_id"), 20)
        XCTAssertThrowsError(try Removal(chat: chat(), target: .messages([1, 2]), rights: [properties(true, true)]))
        XCTAssertThrowsError(try Removal(chat: chat(), target: .messages([1, 1]), rights: [properties(true, true), properties(true, true)]))
        XCTAssertThrowsError(try Removal(chat: chat(), target: .messages([1]), rights: [properties(false, false)]))
        XCTAssertThrowsError(try Removal(chat: chat(type: "chatTypeSecret"), target: .messages([1]), rights: [properties(true, true)]))
    }

    func testNeverDeletesCommunityOrRevokesItsEntireHistory() throws {
        for kind in ["chatTypeSupergroup", "chatTypeBasicGroup"] {
            let group = chat(type: kind)
            let raw = td("chat", ["id": group.id, "type": td(kind), "can_be_deleted_for_all_users": true])
            XCTAssertThrowsError(try Removal(chat: group, target: .chat, rights: [raw]))
            XCTAssertThrowsError(try Removal(chat: group, target: .clear, rights: [raw]))
            let plan = try Removal(chat: group, target: .leave, rights: [raw])
            XCTAssertEqual(try plan.request(revoke: false).type, "leaveChat")
            XCTAssertThrowsError(try plan.request(revoke: true))
        }
        let channel = try Removal(chat: chat(type: "chatTypeSupergroup"), target: .messages([10]), rights: [properties(true,true)])
        XCTAssertFalse(channel.justMe)
        XCTAssertTrue(try channel.request(revoke: true).bool("revoke"))
        XCTAssertThrowsError(try Removal(chat: chat(), target: .leave, rights: []))
    }

    func testPrivateHistoryAndRemoveHaveDistinctFlags() throws {
        let raw = td("chat", ["id": 20, "type": td("chatTypePrivate"),
                              "can_be_deleted_only_for_self": true, "can_be_deleted_for_all_users": true])
        for target in [Removal.Target.clear, .chat] {
            let plan = try Removal(chat: chat(), target: target, rights: [raw])
            for revoke in [true, false] {
                let request = try plan.request(revoke: revoke)
                XCTAssertEqual(request.type, "deleteChatHistory")
                XCTAssertEqual(request.bool("revoke"), revoke)
                XCTAssertEqual(request.bool("remove_from_chat_list"), target == .chat)
            }
        }
        XCTAssertThrowsError(try Removal(chat: chat(51), target: .chat, rights: [raw]))
    }

    func testExplicitDeleteClearsPriorVersionsOnlyForChosenChatAndIDs() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let key = Data(repeating: 4, count: 32)
        let history = try LocalHistory(directory: url, key: key)
        history.ingest([message(1), message(2)], chat: chat())
        history.ingest([message(1, chatID: 21)], chat: chat(21))
        var changed = message(1, text: "Исправлено")
        changed.edit = 3650
        history.ingest([changed], chat: chat())
        history.deleted(chat: 20, ids: [1])
        XCTAssertEqual(history.items(in: 20, changesOnly: true).first?.versions, ["Текст"])
        try history.forgetMessages(chat: 20, ids: [1])
        let restored = try LocalHistory(directory: url, key: key)
        XCTAssertEqual(restored.items(in: 20).map(\.id), [2])
        XCTAssertEqual(restored.items(in: 21).map(\.id), [1])
    }

    func testEncryptedPinsSurviveRestartAndDoNotHaveServerLimit() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var state = ChatPreferences()
        for id in 1...250 { state.pin(Int64(id), enabled: true) }
        state.pin(1, enabled: true)
        state.pin(0, enabled: true)
        XCTAssertEqual(state.pins.count, 250)
        state.globalSearch = false
        let key = Data(repeating: 7, count: 32)
        try LocalVault.saveSealed(state, in: url, key: key)
        let restored = try LocalVault.openSealed(ChatPreferences.self, in: url, key: key)
        XCTAssertEqual(restored, state)
        XCTAssertThrowsError(try LocalVault.openSealed(ChatPreferences.self, in: url, key: Data(repeating: 8, count: 32)))
        let chats = [chat(500, order: 999), chat(25), chat(250), chat(1)]
        XCTAssertEqual(restored.ordered(chats).map(\.id), [1, 250, 25, 500])
        state.pin(25, enabled: false)
        XCTAssertEqual(state.ordered(chats).map(\.id), [1, 250, 500, 25])
    }

    func testEditableUsernameNeverReplacesCollectibleAndValidationPrecedesSaving() throws {
        let user = TelegramUser(td("user", ["first_name": "Ира", "last_name": "П.",
            "usernames": td("usernames", ["active_usernames": ["alias", "example"], "editable_username": "example"])]))
        let old = ProfileForm(user: user, bio: "Привет")
        XCTAssertEqual(old.handle, "example")
        XCTAssertTrue(try old.changes(from: old, limit: 70).isEmpty)
        var form = old
        form.first = " И\u{202e}рина "
        form.bio = "Новый текст"
        form.handle = "@example_2"
        let changes = try form.changes(from: old, limit: 70)
        XCTAssertEqual(changes.map(\.type), ["setName", "setBio", "setUsername"])
        XCTAssertEqual(changes.first?.string("first_name"), "Ирина")
        XCTAssertEqual(changes.last?.string("username"), "example_2")
        XCTAssertThrowsError(try form.changes(from: old, limit: 3))
        form.handle = "другой"
        XCTAssertThrowsError(try form.changes(from: old, limit: 70))
        form.handle = ""
        XCTAssertEqual(try form.changes(from: old, limit: 70).last?.string("username"), "")
        form.first = " "
        XCTAssertThrowsError(try form.changes(from: old, limit: 70))
    }

    func testAvatarProducesFreshSquareJPEGWithoutTagsAndNeverSetsPublicFallback() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let input = try TestImage.jpeg(width: 124, height: 85)
        let marker = Data("private-tag".utf8)
        var tagged = Data([0xff, 0xd8, 0xff, 0xfe, 0, UInt8(marker.count + 2)])
        tagged.append(marker)
        tagged.append(input.dropFirst(2))
        tagged.append(marker)
        try tagged.write(to: url)
        let prepared = try await PreparedAvatar.load(url)
        XCTAssertNil(prepared.jpeg.range(of: marker))
        XCTAssertEqual(try MediaSafety.stripJPEGMetadata(prepared.jpeg), prepared.jpeg)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(prepared.jpeg as CFData, nil))
        let result = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(result.width, result.height)
        let request = prepared.uploadRequest(file: url)
        XCTAssertEqual(request.type, "setProfilePhoto")
        XCTAssertEqual(request["is_public"] as? Bool, false)
        XCTAssertEqual(request.object("photo").type, "inputChatPhotoStatic")
    }

    func testVoiceIsDisplayOnlyForAutoDeletingChat() throws {
        let note = td("voiceNote", ["duration": 83, "voice": td("file", ["id": 10]),
            "speech_recognition_result": td("speechRecognitionResultText", ["text": "при\u{202e}вет"])])
        var raw = td("message", ["id": 2, "chat_id": 20, "content": td("messageVoiceNote", ["voice_note": note])])
        var value = ChatMessage(raw, chat: chat())
        XCTAssertEqual(value.voice?.time, "1:23")
        XCTAssertEqual(value.voice?.transcript, "привет")
        XCTAssertNil(try JSONEncoder().encode(value).range(of: Data("привет".utf8)))
        value.discardPresentationData()
        XCTAssertNil(value.voice)
        raw["auto_delete_in"] = 20
        XCTAssertNotNil(ChatMessage(raw, chat: chat()).voice)
        XCTAssertFalse(ChatMessage(raw, chat: chat()).storable)
        raw["self_destruct_type"] = td("messageSelfDestructTypeImmediately")
        XCTAssertNil(ChatMessage(raw, chat: chat()).voice)
        let trial = SpeechTrial(td("updateSpeechRecognitionTrial", ["weekly_count": 3, "left_count": 1, "max_media_duration": 45]))
        XCTAssertEqual(trial.left, 1)
        XCTAssertEqual(trial.maximum, 45)
        for action in ["deleteChat", "recognizeSpeechInFile", "openMessageContent", "viewMessages", "sendChatAction", "openStory"] {
            XCTAssertFalse(ActivityPolicy.allows(td(action)))
        }
    }

    func testDateHeadersAndEditRestrictions() {
        let messages = [message(1), message(2, time: 3610), message(3, time: 100000)]
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        XCTAssertEqual(Set(ChatDates.headers(messages, calendar: utc).keys), [1,3])
        XCTAssertTrue(messages[0].canOfferEdit)
        var sent = messages[0]
        sent.pending = true
        XCTAssertFalse(sent.canOfferEdit)
        sent.pending = false
        sent.ephemeral = true
        XCTAssertFalse(sent.canOfferEdit)
    }
}
