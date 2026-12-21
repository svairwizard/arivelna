import AVFoundation
import XCTest
@testable import Arivelna

@MainActor
final class ChatContentTests: XCTestCase {
    func testInternalTelegramDestinations() {
        XCTAssertEqual(TelegramLink("@someone_else"), .chat("someone_else"))
        XCTAssertEqual(TelegramLink("HTTPS://T.ME/Example/"), .chat("Example"))
        XCTAssertEqual(TelegramLink("t.me/ExampleBot?start=tag_42"), .parameterized("ExampleBot"))
        XCTAssertEqual(TelegramLink("http://t.me/s/channel/132?single"), .post("https://t.me/channel/132"))
        XCTAssertEqual(TelegramLink("t.me/c/481/23"), .post("https://t.me/c/481/23"))
        XCTAssertEqual(TelegramLink("t.me/c/3012345678/42/63"), .post("https://t.me/c/3012345678/42/63"))
        XCTAssertEqual(TelegramLink("t.me/example/13?comment=22"), .post("https://t.me/example/13?comment=22"))
        XCTAssertNil(TelegramLink("t.me/example/13?comment=22&url=https://example.org"))
        XCTAssertEqual(TelegramLink("t.me/channel/s/12"), .story("channel", 12))
        XCTAssertEqual(TelegramLink("t.me/joinchat/invite-code"), .invite("https://t.me/+invite-code"))
    }

    func testUnsafeAddressesCannotCreateNavigation() {
        for input in ["", "@", "name@example.com", "@123", "@foo@bar", "https://t.me.example.org/user",
                      "t.me:443/user", "t.me@evil.test/account", "https://evil.test/?next=t.me/user",
                      "https://evil.test/?a=@someone", "//t.me/example", "http://www.t.me/example",
                      "t.me/exam%70le", "t.me//example", "t.me/example#fragment", "t.me/abc/0",
                      "t.me/channel/99999999999999", "t.me/abc?start=https://evil.test", "t.me/foo/bar",
                      "t.me/login/123", "t.me/oauth?startapp=secret", "t.me/proxy?server=example", "t.me/+12345",
                      "t.me/share/url", "t.me/iv", "t.mе/example", "t.me/\u{202e}name",
                      "mailto:person@company", "tg://resolve?domain=user", "file:///t.me/user",
                      "javascript:alert(1)", "arivelna-internal:0", "[test](https://t.me/user)"] {
            XCTAssertNil(TelegramLink(input), input)
            XCTAssertTrue(TelegramLinkText(input).targets.isEmpty, input)
        }
    }

    func testDisplayedLinksIgnoreHiddenTargetsAndPreserveStyles() throws {
        let input = "👩‍💻 (@Alice), «t.me/Example/17». mail@example.org https://example.com"
        var styled = AttributedString(input)
        let range = try XCTUnwrap(styled.range(of: "@Alice"))
        styled[range].inlinePresentationIntent = .stronglyEmphasized
        styled.link = URL(string: "https://unrelated.example")
        let view = TelegramLinkText(input, formatted: styled)
        XCTAssertEqual(String(view.text.characters), input)
        XCTAssertEqual(Set(view.targets.values), [.chat("Alice"), .post("https://t.me/Example/17")])
        XCTAssertTrue(view.text.runs.compactMap(\.link).allSatisfy { $0.scheme == "arivelna-internal" })
        let mention = try XCTUnwrap(view.text.range(of: "@Alice"))
        XCTAssertEqual(view.text[mention].inlinePresentationIntent, .stronglyEmphasized)
        let code = AttributedString("@alice", attributes: AttributeContainer().inlinePresentationIntent(.code))
        XCTAssertTrue(TelegramLinkText("@alice", formatted: code).targets.isEmpty)
        let many = String(repeating: "@someone ", count: 100)
        XCTAssertEqual(TelegramLinkText(many).targets.count, 48)
    }

    func testFilteredOrExpiringMessagesDoNotActivateLinks() {
        for (text, expiring) in [("@example", true), ("t.me/exam\u{200B}ple", false), ("@example", false)] {
            var raw = td("message", ["content": td("messageText", ["text": TDObject.formattedText(text)])])
            if expiring { raw["auto_delete_in"] = 60 }
            let message = ChatMessage(raw, chat: nil)
            XCTAssertEqual(message.allowsLinks, !expiring && text == "@example")
        }
    }

    func testBotLinkButtonsOnlyExposeActualInternalDestination() throws {
        let buttons = ["https://t.me/example?start=token", "https://unrelated.example", "tg://login"].map {
            td("inlineKeyboardButton", ["text": "Подпись", "type": td("inlineKeyboardButtonTypeUrl", ["url": $0])])
        }
        let keyboard = try XCTUnwrap(BotKeyboard(td("replyMarkupInlineKeyboard", ["rows": [buttons]])))
        XCTAssertEqual(keyboard.rows, [[BotButton(title: "@example", action: .telegram(.parameterized("example")))]])
    }

    func testBasicReactionsOnlyAndNoRecentList() throws {
        let thumb = td("reactionTypeEmoji", ["emoji": "👍"])
        let choices = td("availableReactions", ["popular_reactions": [
            td("availableReaction", ["type": thumb]), td("availableReaction", ["type": thumb]),
            td("availableReaction", ["type": td("reactionTypeEmoji", ["emoji": "🔥"]), "needs_premium": true]),
            td("availableReaction", ["type": td("reactionTypeCustomEmoji")]),
            td("availableReaction", ["type": td("reactionTypePaid")])
        ]])
        XCTAssertEqual(BasicReaction.available(choices), ["👍"])
        var blocked = choices
        blocked["unavailability_reason"] = td("reactionUnavailabilityReasonRestricted")
        XCTAssertTrue(BasicReaction.available(blocked).isEmpty)
        let info = td("messageInteractionInfo", ["reactions": td("messageReactions", ["reactions": [
            td("messageReaction", ["type": thumb, "total_count": 3, "is_chosen": true]),
            td("messageReaction", ["type": td("reactionTypePaid"), "total_count": 12])
        ]])])
        let message = ChatMessage(td("message", ["chat_id": 8, "id": 13, "interaction_info": info]), chat: nil)
        XCTAssertEqual(message.reactions, [BasicReaction(id: "👍", count: 3, selected: true)])
        let add = try BasicReaction.request(for: message, emoji: "👍", remove: false)
        XCTAssertEqual(add.type, "addMessageReaction")
        XCTAssertEqual(add.object("reaction_type").type, "reactionTypeEmoji")
        XCTAssertEqual(add["update_recent_reactions"] as? Bool, false)
        XCTAssertEqual(try BasicReaction.request(for: message, emoji: "👍", remove: true).type, "removeMessageReaction")
        XCTAssertThrowsError(try BasicReaction.request(for: message, emoji: "arbitrary", remove: false))
        XCTAssertNil(try JSONEncoder().encode(message).range(of: Data("reactions".utf8)))
    }

    func testInertFormattingPreservesUnicodeAndIgnoresLinks() throws {
        let text = "🙂 пример"
        let raw = td("formattedText", ["text": text, "entities": [
            td("textEntity", ["type": td("textEntityTypeBold"), "offset": 3, "length": 6]),
            td("textEntity", ["type": td("textEntityTypeItalic"), "offset": 3, "length": 6]),
            td("textEntity", ["type": td("textEntityTypeTextUrl", ["url": "https://example.invalid/"]), "offset": 0, "length": 2]),
            td("textEntity", ["type": td("textEntityTypeCode"), "offset": 1, "length": Int64.max])
        ]])
        let result = try XCTUnwrap(SafeFormatting.render(raw, text: text))
        XCTAssertEqual(String(result.characters), text)
        XCTAssertTrue(result.runs.allSatisfy { $0.link == nil })
        XCTAssertTrue(result.runs.contains { $0.inlinePresentationIntent == [.stronglyEmphasized, .emphasized] })
        let source = "**жирный** _курсив_ ~~зачёркнутый~~ \u{60}код\u{60} [сайт](https://example.invalid/) <b>текст</b>"
        let output = try XCTUnwrap(SafeFormatting.render(TDObject.formattedText(source), text: source))
        XCTAssertEqual(String(output.characters), "жирный курсив зачёркнутый код [сайт](https://example.invalid/) <b>текст</b>")
        XCTAssertTrue(output.runs.allSatisfy { $0.link == nil })
        XCTAssertNil(SafeFormatting.render(raw, text: "пример"))
        XCTAssertNil(SafeFormatting.render([:], text: String(repeating: "*", count: 20000)))
    }

    func testHistoryBoundariesAndShortLivedPageCache() throws {
        let chat = ChatSummary(td("chat", ["id": 1]))
        func row(_ id: Int, _ chat: Int = 1) -> TDObject { td("message", ["id": id, "chat_id": chat]) }
        let older = HistoryPage.decode([row(41), row(40), row(40), row(39, 2), row(38), row(0)], chat: chat, before: 41, count: 40)
        XCTAssertEqual(older.map(\.id), [40, 38])
        var pages = RecentPages()
        let start = ContinuousClock.now
        pages.insert(older, for: chat, now: start)
        XCTAssertEqual(pages.get(1, now: start)?.map(\.id), [38, 40])
        XCTAssertNil(pages.get(1, now: start.advanced(by: .seconds(45))))
        for id in 2...4 {
            pages.insert([ChatMessage(row(7, id), chat: nil)], for: ChatSummary(td("chat", ["id": id])))
        }
        XCTAssertNil(pages.get(1))
        var ephemeral = older[0]
        ephemeral.ephemeral = true
        pages.insert([ephemeral], for: chat)
        XCTAssertNil(pages.get(1))
        var protected = chat
        protected.protectedContent = true
        pages.insert(older, for: protected)
        XCTAssertNil(pages.get(1))
        pages.insert(older, for: chat)
        pages.remove(1)
        XCTAssertNil(pages.get(1))
    }

    func testMessageWindowKeepsScrollDirectionAndEdits() {
        func row(_ id: Int, chat: Int = 1, edit: Int = 0) -> ChatMessage {
            ChatMessage(td("message", ["id": id, "chat_id": chat, "edit_date": edit]), chat: nil)
        }
        var messages = (41...440).map { row($0) }
        let previous = (1...40).reversed().map { row($0) }
        XCTAssertTrue(HistoryPage.merge(previous, into: &messages, chatID: 1, older: true))
        XCTAssertEqual(messages.map(\.id), (1...400).map(Int64.init))
        XCTAssertTrue(HistoryPage.merge([row(401)], into: &messages, chatID: 1, older: false))
        XCTAssertEqual(messages.first?.id, 2)
        XCTAssertEqual(messages.last?.id, 401)
        let edits = [row(100, edit: 10), row(100, edit: 2), row(1234, chat: 2)]
        XCTAssertFalse(HistoryPage.merge(edits, into: &messages, chatID: 1, older: false))
        XCTAssertEqual(messages.first { $0.id == 100 }?.edit, 10)
        XCTAssertEqual(messages.last?.id, 401)
    }

    func testDiagnosticsExcludeSessionSecretsAndUnknownErrors() throws {
        let session = ActiveSession(td("session", ["log_in_date": 1000, "platform": "Android", "is_unconfirmed": true,
            "device_model": "private", "ip_address": "192.0.2.1", "application_name": "private"]))
        let previous = SessionDiagnostics(session: session, code: nil)
        let info = SessionDiagnostics(previous: previous, loginDate: session.loginDate, code: "SESSION_REVOKED",
            now: Date(timeIntervalSince1970: 1123))
        XCTAssertEqual(info.elapsedSeconds, 123)
        XCTAssertEqual(info.code, "SESSION_REVOKED")
        XCTAssertEqual(info.platformMismatch, true)
        XCTAssertEqual(info.unconfirmed, true)
        XCTAssertNil(SessionDiagnostics.knownCode("private"))
        let data = try JSONEncoder().encode(info)
        for forbidden in ["private", "192.0.2.1", "Android", "1000"] {
            XCTAssertNil(data.range(of: Data(forbidden.utf8)))
        }
    }

    func testChatMediaRulesAndNoFileReferencesInArchive() throws {
        let video = td("messageVideo", ["video": td("video", ["video": td("file", ["id": 42]), "duration": 8])])
        var raw = td("message", ["id": 7, "chat_id": 4, "content": video])
        let message = ChatMessage(raw, chat: nil)
        let file = try XCTUnwrap(message.attachment)
        XCTAssertFalse(file.isStory)
        XCTAssertEqual(file.fileID, 42)
        let archived = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertNil(archived.attachment)
        raw["self_destruct_type"] = td("messageSelfDestructTypeImmediately")
        XCTAssertNil(ChatMessage(raw, chat: nil).attachment)
        XCTAssertNil(DisplayMedia(td("messageAnimation", ["video": video])))
        XCTAssertNil(DisplayMedia(td("messageVideo", ["video": td("video", ["video": td("file", ["id": 5]), "duration": 190])])))
        let photo = td("messagePhoto", ["photo": td("photo", ["sizes": [
            td("photoSize", ["photo": td("file", ["id": 6]), "width": 720, "height": 720])
        ]])])
        let image = try XCTUnwrap(DisplayMedia(photo))
        XCTAssertEqual(image.fileID, 6)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let videos = try LocalVault.protectedDirectory(root.appending(path: "videos"))
        let url = videos.appending(path: "fixture.mp4")
        try Data([1]).write(to: url)
        let local = td("localFile", ["path": url.path, "is_downloading_completed": true])
        XCTAssertNoThrow(try file.checkedFile(td("file", ["id": 42, "local": local]), database: root, media: root))
        XCTAssertThrowsError(try image.checkedFile(td("file", ["id": 6, "local": local]), database: root, media: root))
    }

    func testCorruptOrAppendedVideoIsRejected() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let valid = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "rotated-story", withExtension: "mp4"))
        let source = try Data(contentsOf: valid)
        for payload in [source + Data("junk".utf8), Data(source.dropLast(10)), Data(repeating: 0xff, count: 65)] {
            try payload.write(to: url)
            do {
                try await MediaSafety.validateMP4(url)
                XCTFail("Accepted invalid container")
            } catch ClientError.unsupportedMedia {}
        }
    }

    func testPlayerAdvancesOnSanitizedChatVideo() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "rotated-story", withExtension: "mp4"))
        let (url, hasAudio) = try await MediaSafety.video(fixture, story: false)
        XCTAssertTrue(hasAudio)
        let player = AVPlayer(url: url)
        player.isMuted = true
        player.allowsExternalPlayback = false
        defer {
            player.pause()
            player.replaceCurrentItem(with: nil)
            try? FileManager.default.removeItem(at: url)
        }
        player.play()
        for _ in 0..<100 {
            if player.currentTime().seconds > 0.25 { break }
            try await Task.sleep(for: .milliseconds(80))
        }
        XCTAssertEqual(player.currentItem?.status, .readyToPlay)
        XCTAssertGreaterThan(player.currentTime().seconds, 0.25)
    }
}
