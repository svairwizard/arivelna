import SwiftUI
import XCTest
@testable import Arivelna

@MainActor
final class PaginationTests: XCTestCase {
    func testListEndsOnlyAt404AndArchiveIsIndependent() async {
        let main = ChatListPager()
        let archive = ChatListPager()
        await main.load {
            XCTAssertTrue(main.loading)
            await main.load { XCTFail("Overlapping requests") }
        }
        XCTAssertEqual(main.page, 1)
        XCTAssertFalse(main.finished)
        await main.load { throw ClientError.timeout }
        XCTAssertNotNil(main.failure)
        XCTAssertFalse(main.loading)
        await main.load {}
        XCTAssertNil(main.failure)
        XCTAssertEqual(main.page, 2)
        await main.load { throw TelegramError(td("error", ["code": 404])) }
        XCTAssertTrue(main.finished)
        await main.load { XCTFail("Read past 404") }
        await archive.load {}
        XCTAssertEqual(archive.page, 1)
        XCTAssertFalse(archive.finished)
    }

    func testLocalHistoryScrollSurvivesNewArrivals() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = try LocalHistory(directory: folder, key: Data(repeating: 9, count: 32))
        let chat = ChatSummary(td("chat", ["id": 42]))
        func message(_ id: Int) -> ChatMessage {
            ChatMessage(td("message", [
                "id": id, "date": 1000 + id, "chat_id": 42,
                "content": td("messageText", ["text": TDObject.formattedText("Item")])
            ]), chat: chat)
        }
        history.ingest((1...110).map(message), chat: chat)
        var window = HistoryWindow()
        window.reload(history, chatID: 42, changesOnly: false)
        XCTAssertEqual(window.records.count, 50)
        history.ingest([message(111)], chat: chat)
        window.append(history, chatID: 42, changesOnly: false)
        XCTAssertEqual(window.records.count, 100)
        XCTAssertTrue(window.hasMore)
        window.append(history, chatID: 42, changesOnly: false)
        XCTAssertEqual(window.records.map(\.id), Array((Int64(1)...111).reversed()))
        XCTAssertFalse(window.hasMore)
        window.reload(history, chatID: 42, changesOnly: true)
        XCTAssertTrue(window.records.isEmpty)
    }

    #if os(macOS)
    func testSplitFillsWindowWithNoChatSelected() async throws {
        guard LocalVault.service.hasPrefix("local.arivelna.tests.") else { return XCTFail("Isolated vault required") }
        let name = LocalVault.service
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let hub = AccountHub(defaults: defaults)
        let root = try LocalVault.root()
        defer {
            for item in hub.accounts {
                item.history.closeForErasure()
                try? LocalVault.remove("key.\(item.id.uuidString)")
                try? LocalVault.remove("settings.\(item.id.uuidString)")
            }
            try? LocalVault.remove("telegram.api")
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: name)
        }
        try hub.configure(id: "1", hash: String(repeating: "0", count: 32))
        try hub.add(device: DeviceProfile())
        let account = try XCTUnwrap(hub.selected)
        let screen = MacConversationArea(account: account, hub: hub, section: .chats).environment(hub)
        let host = NSHostingView(rootView: screen)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        for height: CGFloat in [650, 860] {
            window.setContentSize(NSSize(width: 900, height: height))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            host.layoutSubtreeIfNeeded()
            let split = try XCTUnwrap(descendants(host).compactMap { $0 as? NSSplitView }.first)
            XCTAssertEqual(split.bounds.height, height, accuracy: 2)
            XCTAssertEqual(split.arrangedSubviews.count, 2)
            let list = try XCTUnwrap(descendants(split).compactMap { $0 as? NSTableView }.first)
            XCTAssertGreaterThan(try XCTUnwrap(list.enclosingScrollView).frame.height, height - 110)
            for pane in split.arrangedSubviews {
                XCTAssertEqual(pane.bounds.height, height, accuracy: 2)
            }
        }
        window.contentView = nil
        try await account.logout()
        try hub.forgetAPICredentials()
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    func testBoundaryFillsShortListAndStopsOffscreen() async throws {
        let progress = ChatListPager()
        let host = NSHostingView(rootView: PagingFixture(progress: progress))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 420),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        for _ in 0..<20 where progress.page < 2 { try await Task.sleep(for: .milliseconds(75)) }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(progress.page, 2)
        let list = try XCTUnwrap(descendants(host).compactMap { $0 as? NSTableView }.first)
        list.scrollRowToVisible(list.numberOfRows - 1)
        for _ in 0..<20 where progress.page < 3 { try await Task.sleep(for: .milliseconds(75)) }
        XCTAssertEqual(progress.page, 3)
        window.contentView = nil
    }
    #endif
}

#if os(macOS)
private struct PagingFixture: View {
    let progress: ChatListPager
    var body: some View {
        List {
            ForEach(0..<(progress.page >= 2 ? 40 * progress.page : progress.page), id: \.self) { i in
                Text("Test row \(i)").frame(height: 60)
            }
            PageBoundary(cursor: progress.page, loading: progress.loading) {
                await progress.load {}
            }
        }
    }
}
#endif
