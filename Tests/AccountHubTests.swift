import XCTest
@testable import Arivelna

@MainActor
final class AccountHubTests: XCTestCase {
    func testAddingSwitchingAndRemovingAccountsOffline() async throws {
        guard LocalVault.service.hasPrefix("local.arivelna.tests.") else {
            return XCTFail("Isolated Keychain service required")
        }
        let name = LocalVault.service
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let root = try LocalVault.root()
        let hub = AccountHub(defaults: defaults)
        defer {
            for account in hub.accounts {
                try? LocalVault.remove("settings.\(account.id.uuidString)")
                try? LocalVault.remove("key.\(account.id.uuidString)")
            }
            try? LocalVault.remove("telegram.api")
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: name)
        }
        XCTAssertFalse(hub.foreground)
        try hub.configure(id: "1", hash: String(repeating: "0", count: 32))
        for index in 1...12 {
            try hub.add(device: DeviceProfile(model: "Device \(index)"))
            let account = try XCTUnwrap(hub.selected)
            account.drafts.set("draft \(index)", for: 17)
            XCTAssertEqual(hub.accounts.count, index)
            XCTAssertEqual(hub.selectedID, hub.accounts.last?.id)
        }
        XCTAssertEqual(Set(hub.accounts.map(\.storageDirectory)).count, 12)
        XCTAssertEqual(Set(try hub.accounts.map { try LocalVault.accountKey($0.id, create: false) }).count, 12)
        XCTAssertEqual(defaults.stringArray(forKey: "account.ids"), hub.accounts.map { $0.id.uuidString })
        for (index, account) in hub.accounts.enumerated() {
            hub.select(account.id)
            XCTAssertEqual(hub.selected?.drafts.text(for: 17), "draft \(index + 1)")
            let key = try LocalVault.accountKey(account.id, create: false)
            let file = account.storageDirectory.appending(path: "drafts.sealed")
            let restored = LocalDrafts(file: file, key: key)
            XCTAssertEqual(restored.text(for: 17), "draft \(index + 1)")
        }
        let fifth = hub.accounts[4]
        hub.select(fifth.id)
        try await fifth.logout()
        XCTAssertEqual(hub.accounts.count, 11)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fifth.storageDirectory.path))
        XCTAssertThrowsError(try LocalVault.accountKey(fifth.id, create: false))
        XCTAssertEqual(hub.selected?.id, hub.accounts.first?.id)
        for account in hub.accounts { try await account.logout() }
        XCTAssertNil(hub.selectedID)
        XCTAssertEqual(defaults.stringArray(forKey: "account.ids"), [])
        try hub.forgetAPICredentials()
    }
}
