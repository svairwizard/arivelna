#if os(macOS)
import AppKit
import SwiftUI

@main
struct ArivelnaMacApp: App {
    @NSApplicationDelegateAdaptor(MacLifecycle.self) private var lifecycle
    @State private var hub = AccountHub()
    @State private var section = MacSection.chats
    @State private var adding = false
    @State private var proxy = false

    init() { MediaSafety.removeInterruptedExports() }

    var body: some Scene {
        Window("Arivelna", id: "main") {
            Group {
                if hub.needsRecovery {
                    StorageRecovery(hub: hub)
                } else if !hub.credentialsConfigured {
                    MacSetup(hub: hub, proxy: $proxy)
                } else {
                    MacWorkspace(hub: hub, section: $section, adding: $adding)
                        .environment(hub)
                        .sheet(isPresented: $adding) {
                            DeviceProfileSheet(profile: DeviceProfile(), title: "Новый аккаунт", action: "Продолжить") {
                                try hub.add(device: $0, label: $1)
                            }
                            .frame(width: 490, height: 465)
                            .modifier(MacPrivacyScreen())
                        }
                }
            }
            .frame(minWidth: 930, maxWidth: .infinity, minHeight: 590, maxHeight: .infinity)
            .sheet(isPresented: $proxy) { ProxyScreen(hub: hub).frame(width: 520, height: 510).modifier(MacPrivacyScreen()) }
            .tint(Color.arivelnaBlue)
            .formStyle(.grouped)
            .preferredColorScheme(hub.selected?.preferences.theme.scheme)
            .environment(\.openURL, OpenURLAction { _ in .discarded })
            .privacySensitive()
            .modifier(MacPrivacyScreen())
            .onAppear {
                lifecycle.hub = hub
                hub.setScene(active: NSApp.isActive, background: false)
            }
            .alert("Arivelna", isPresented: Binding(get: { hub.error != nil }, set: {
                if !$0 { hub.dismissError() }
            })) { Button("ОК", role: .cancel) { hub.dismissError() } }
                message: { Text(hub.error ?? "") }
        }
        .defaultSize(width: 1160, height: 760)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Настройки…") { section = .settings }
                    .keyboardShortcut(",")
                    .disabled(hub.needsRecovery || !hub.credentialsConfigured || adding || proxy)
            }
            CommandMenu("Аккаунты") {
                Button("Добавить аккаунт…") { adding = true }.keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(hub.needsRecovery || !hub.credentialsConfigured || proxy || adding)
                Button("Подключение…") { proxy = true }.disabled(hub.needsRecovery || adding || proxy)
            }
        }
    }
}

@MainActor
private final class MacLifecycle: NSObject, NSApplicationDelegate {
    weak var hub: AccountHub?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationWillResignActive(_ notification: Notification) {
        hub?.setScene(active: false, background: false)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        hub?.setScene(active: true, background: false)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        hub?.setScene(active: false, background: true)
        PrivateClipboard.clearIfUnchanged()
    }
}

// Cover the main content and every sheet independently, including a background launch.
// Keep their view trees mounted so a focus change never discards draft or login state.
struct MacPrivacyScreen: ViewModifier {
    @State private var active = NSApp.isActive

    func body(content: Content) -> some View {
        content
            .opacity(active ? 1 : 0)
            .accessibilityHidden(!active)
            .allowsHitTesting(active)
            .overlay {
                if !active {
                    Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
                        .overlay { Image(systemName: "lock.shield").font(.system(size: 38, weight: .light)) }
                }
            }
            .onAppear { active = NSApp.isActive }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                active = false
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                active = true
            }
    }
}

private struct MacSetup: View {
    let hub: AccountHub
    @Binding var proxy: Bool
    @State private var apiID = ""
    @State private var apiHash = ""
    @State private var error: String?

    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 100, height: 100)
                Text("Arivelna").font(.system(size: 32, weight: .bold))
                Text("Подключение к Telegram").font(.title3).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 12) {
                TextField("API ID", text: $apiID)
                SecureField("API hash", text: $apiHash)
                Text("Получите ключи на my.telegram.org/apps. Они сохранятся в связке ключей Mac для всех аккаунтов.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                Button {
                    do { try hub.configure(id: apiID, hash: apiHash) }
                    catch { self.error = error.localizedDescription }
                } label: { Text("Продолжить").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(apiID.isEmpty || apiHash.isEmpty)
            }
            .controlSize(.large).textFieldStyle(.roundedBorder)
            Button("Настроить MTProto-прокси", systemImage: "shield") { proxy = true }
                .buttonStyle(.link)
        }
        .frame(width: 340)
    }
}

enum MacSection: CaseIterable {
    case chats, contacts, profile, settings
    var title: String {
        switch self {
        case .chats: "Чаты"
        case .contacts: "Контакты"
        case .profile: "Мой профиль"
        case .settings: "Настройки"
        }
    }
    var symbol: String {
        switch self {
        case .chats: "bubble.left.and.bubble.right"
        case .contacts: "person.2"
        case .profile: "person.crop.circle"
        case .settings: "gearshape"
        }
    }
}

private struct MacWorkspace: View {
    @Environment(\.colorScheme) private var scheme
    let hub: AccountHub
    @Binding var section: MacSection
    @Binding var adding: Bool
    @State private var filter = ""
    @State private var naming: TelegramAccount?

    var body: some View {
        NavigationSplitView {
            List {
                ForEach(MacSection.allCases, id: \.self) { item in
                    if item == .settings || hub.selected?.isReady == true {
                        Button { section = item } label: {
                            Label { Text(item.title) } icon: {
                                Image(systemName: item.symbol).foregroundStyle(Color.arivelnaBlue)
                            }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(7).contentShape(Rectangle())
                                .background(section == item ? Color.arivelnaBlue.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7))
                        }.buttonStyle(.plain)
                    }
                }
                Section("Аккаунты · \(hub.profiles.count)") {
                    if hub.profiles.count > 5 {
                        TextField("Поиск аккаунта", text: $filter).textFieldStyle(.roundedBorder)
                    }
                    ForEach(hub.profiles.enumerated(), id: \.element.id) { index, profile in
                        if profile.matches(filter, index: index) {
                            Button {
                                hub.select(profile.id)
                                section = .chats
                            } label: {
                                AccountRow(profile: profile, index: index, selected: hub.selectedID == profile.id)
                                    .padding(6)
                                    .background(hub.selectedID == profile.id ? Color.arivelnaBlue.opacity(0.16) : .clear,
                                                in: RoundedRectangle(cornerRadius: 9))
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Личная подпись", systemImage: "pencil") {
                                    hub.select(profile.id)
                                    naming = profile.session
                                }
                            }
                        }
                    }
                }
            }
            .screenBackground()
            .listStyle(.sidebar)
            .foregroundStyle(scheme == .dark ? Color.white : Color.black)
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Button("Добавить аккаунт", systemImage: "plus") { adding = true }
                    Spacer()
                    Button("Личная подпись", systemImage: "pencil") { naming = hub.selected }
                        .labelStyle(.iconOnly).disabled(hub.selected == nil)
                }.buttonStyle(.borderless).padding(14).background { ChatBarBackground() }
            }
            .navigationSplitViewColumnWidth(min: 205, ideal: 225, max: 300)
        } detail: {
            Group {
                if section == .settings {
                    SettingsScreen(hub: hub, account: hub.selected)
                } else if let account = hub.selected {
                    if account.isReady {
                        MacConversationArea(account: account, hub: hub, section: section)
                    } else {
                        LoginScreen(account: account).frame(maxWidth: 520)
                    }
                } else {
                    ContentUnavailableView {
                        Label("Добавьте аккаунт", systemImage: "person.crop.circle.badge.plus")
                    } description: {
                        Text("Войдите по номеру телефона. Количество аккаунтов в Arivelna не ограничено.")
                    } actions: {
                        Button("Добавить аккаунт") { adding = true }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .id(hub.selectedID)
        }
        .clientSheet(item: $naming) { LabelEditor(account: $0) }
        .onChange(of: hub.selectedID) { _, _ in filter = ""; section = .chats }
        .onChange(of: hub.profiles.count) { _, count in if count <= 5 { filter = "" } }
    }

}

struct MacConversationArea: View {
    let account: TelegramAccount
    let hub: AccountHub
    let section: MacSection
    @State private var destination: TelegramDestination?

    var body: some View {
        Group {
            if section == .profile {
                NavigationStack { MyProfileScreen(account: account) }
            } else {
                GeometryReader { area in
                    HSplitView {
                        NavigationStack {
                            if section == .contacts {
                                ContactsScreen(account: account) { destination = .chat($0, messageID: nil) }
                            } else {
                                ChatListScreen(account: account, hub: hub)
                                    .environment(\.macDestination, $destination)
                            }
                        }
                        .frame(minWidth: 265, idealWidth: 320, maxWidth: 385, maxHeight: .infinity, alignment: .top)
                        NavigationStack {
                            switch destination {
                            case .chat(let chat, let messageID):
                                ChatScreen(account: account, initialChat: chat, linkedMessageID: messageID,
                                           onRemoved: { destination = nil })
                            case .story(let key):
                                MediaViewer(account: account, source: .story(key), pushed: true)
                            case nil:
                                ZStack {
                                    ConversationBackdrop()
                                    Text("Выберите чат")
                                        .font(.callout.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 14).padding(.vertical, 7)
                                        .background(.primary.opacity(0.06), in: Capsule())
                                }
                            }
                        }
                        .id(destination)
                        .frame(minWidth: 390, maxWidth: .infinity, maxHeight: .infinity)
                    }
                    // NSSplitView otherwise adopts the fitting height of its shortest empty pane.
                    .frame(width: area.size.width, height: area.size.height, alignment: .top)
                }
            }
        }
        .alert("Arivelna", isPresented: Binding(get: { account.error != nil }, set: {
            if !$0 { account.clearError() }
        })) { Button("ОК", role: .cancel) { account.clearError() } }
            message: { Text(account.error ?? "") }
    }
}

extension EnvironmentValues {
    @Entry var macDestination: Binding<TelegramDestination?>?
}
#endif
