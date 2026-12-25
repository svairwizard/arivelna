import SwiftUI

enum TelegramLink: Hashable {
    case chat(String)
    case parameterized(String)
    case post(String)
    case story(String, Int64)
    case invite(String)

    var needsWarning: Bool {
        if case .parameterized = self { return true }
        return false
    }

    var label: String {
        switch self {
        case .chat(let name), .parameterized(let name): "@\(name)"
        case .story(let name, let id): "t.me/\(name)/s/\(id)"
        case .post(let url), .invite(let url): String(url.dropFirst("https://".count))
        }
    }

    // Service paths must never be treated as users or sent to a web browser.
    private static let services: Set<String> = [
        "addemoji", "addlist", "addstickers", "addtheme", "apps", "auth", "bg",
        "boost", "c", "call", "confirmphone", "contact", "giftcode", "invoice", "iv", "joinchat",
        "login", "oauth", "m", "msg", "msg_url", "nft", "passport", "proxy", "s", "setlanguage",
        "share", "socks", "stars", "tonsite", "web", "addstory", "settings", "resolve"
    ]

    init?(_ literal: String) {
        guard !literal.isEmpty, literal.utf8.count <= 256, literal.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        if literal.first == "@" {
            let name = String(literal.dropFirst())
            guard Self.validName(name) else { return nil }
            self = .chat(name)
            return
        }
        let lower = literal.lowercased()
        guard let prefix = ["https://t.me/", "http://t.me/", "t.me/"].first(where: { lower.hasPrefix($0) }) else { return nil }
        let parts = literal.dropFirst(prefix.count).split(separator: "?", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let query = parts.count == 2 ? String(parts[1]) : nil
        var path = parts[0].split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if path.last == "" { path.removeLast() }
        guard let first = path.first, !path.contains("") else { return nil }
        if first.hasPrefix("+") || first == "joinchat" {
            guard query == nil, path.count == (first == "joinchat" ? 2 : 1) else { return nil }
            let hash = first == "joinchat" ? path[1] : String(first.dropFirst())
            guard Self.validToken(hash), !hash.allSatisfy(\.isNumber) else { return nil }
            self = .invite("https://t.me/+" + hash)
            return
        }
        if first == "s", path.count >= 2 { path.removeFirst() }
        let name = path[0]
        if name == "c" {
            guard (3...4).contains(path.count), let channel = Int64(path[1]),
                  (1...4_503_599_627_370_495).contains(channel), String(channel) == path[1],
                  path.dropFirst(2).allSatisfy({ Self.positive($0) != nil }) else { return nil }
        } else {
            guard Self.validName(name), !Self.services.contains(name.lowercased()) else { return nil }
            // Retain only the destination. Even unknown commands require a warning.
            let appPath = path.count == 2 && Self.validName(path[1]) &&
                (name.lowercased().hasSuffix("bot") || query != nil)
            if path.count == 1 || appPath {
                if let query {
                    guard !query.isEmpty, query.utf8.allSatisfy({
                        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                            || "_-=&+.%".utf8.contains($0)
                    }) else { return nil }
                }
                self = query == nil && !appPath ? .chat(name) : .parameterized(name)
                return
            }
            if path.count == 3, path[1] == "s", let id = Self.positive(path[2]), query == nil {
                self = .story(name, id)
                return
            }
            guard (2...3).contains(path.count), path.dropFirst().allSatisfy({ Self.positive($0) != nil }) else { return nil }
        }
        var canonical = "https://t.me/" + path.joined(separator: "/")
        if let query {
            var parameters = [String]()
            var keys = Set<String>()
            for field in query.split(separator: "&", omittingEmptySubsequences: false) {
                if field == "single" { continue }
                let pair = field.split(separator: "=", omittingEmptySubsequences: false)
                guard pair.count == 2, ["thread", "comment"].contains(String(pair[0])),
                      keys.insert(String(pair[0])).inserted, Self.positive(String(pair[1])) != nil else { return nil }
                parameters.append(String(field))
            }
            if !parameters.isEmpty { canonical += "?" + parameters.joined(separator: "&") }
        }
        self = .post(canonical)
    }

    private static func validName(_ s: String) -> Bool {
        s.count <= 32 && s.first?.isLetter == true && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func validToken(_ s: String) -> Bool {
        (1...128).contains(s.count) && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
    }

    private static func positive(_ s: String) -> Int64? {
        guard s.first != "0", s.allSatisfy(\.isNumber), let n = Int32(s), n > 0 else { return nil }
        return Int64(n)
    }
}

struct TelegramLinkButton: View {
    @Environment(\.openTelegramLink) private var open
    let link: TelegramLink

    var body: some View {
        Button { open.wrappedValue = link } label: {
            Label(link.needsWarning ? "\(link.label) · С параметрами" : link.label,
                  systemImage: link.needsWarning ? "exclamationmark.triangle.fill" : "arrow.forward.circle")
        }
    }
}

struct TelegramLinkText: View {
    @Environment(\.openTelegramLink) private var open
    let text: AttributedString
    let targets: [URL: TelegramLink]

    init(_ plain: String, formatted: AttributedString? = nil, enabled: Bool = true) {
        var output = formatted ?? AttributedString(plain)
        output.link = nil
        let visible = formatted == nil ? plain : String(output.characters)
        var links = [URL: TelegramLink]()
        if enabled, visible.utf8.count <= 16_384, visible.contains("@") || visible.localizedCaseInsensitiveContains("t.me/") {
            for word in visible.split(whereSeparator: \.isWhitespace) {
                if links.count >= 48 { break }
                var token = word
                while let c = token.first, "([«“\"‘".contains(c) { token.removeFirst() }
                while let c = token.last, ")]»”\"’.,!;:…".contains(c) { token.removeLast() }
                guard let link = TelegramLink(String(token)),
                      let range = Range(token.startIndex..<token.endIndex, in: output),
                      !output[range].runs.contains(where: { $0.inlinePresentationIntent?.contains(.code) == true }),
                      let url = URL(string: "arivelna-internal:\(links.count)") else { continue }
                links[url] = link
                output[range].link = url
                output[range].underlineStyle = .single
                if link.needsWarning {
                    output[range].backgroundColor = Color.primary.opacity(0.14)
                }
            }
        }
        text = output
        targets = links
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if targets.values.contains(where: \.needsWarning) {
                Label("Возможная реферальная ссылка", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.medium))
            }
            Text(text)
        }
            .environment(\.openURL, OpenURLAction { url in
                guard let link = targets[url] else { return .discarded }
                open.wrappedValue = link
                return .handled
            })
    }
}

extension EnvironmentValues {
    @Entry var openTelegramLink: Binding<TelegramLink?> = .constant(nil)
}

enum TelegramDestination: Hashable {
    case chat(ChatSummary, messageID: Int64?)
    case story(StoryKey)
}

private struct TelegramNavigation: ViewModifier {
    let account: TelegramAccount
    let prepare: () -> Void
    @State private var pending: TelegramLink?
    @State private var warning: String?
    #if os(macOS)
    @Environment(\.macDestination) private var macDestination
    #endif
    @State private var destination: TelegramDestination?
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .environment(\.openTelegramLink, $pending)
            .overlay(alignment: .top) {
                if pending != nil { ProgressView().padding(10).background(.regularMaterial, in: Circle()) }
            }
            .task(id: pending) {
                guard let pending else { return }
                if case .parameterized(let name) = pending {
                    self.pending = nil
                    warning = name
                    return
                }
                prepare()
                defer { if !Task.isCancelled { self.pending = nil } }
                do {
                    let result = try await account.resolve(pending)
                    try Task.checkCancellation()
                    guard account.isReady else { return }
                    #if os(macOS)
                    if let macDestination, case .chat = result {
                        macDestination.wrappedValue = result
                        return
                    }
                    #endif
                    destination = result
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
            .navigationDestination(item: $destination) { target in
                switch target {
                case .chat(let chat, let id):
                    ChatScreen(account: account, initialChat: chat, linkedMessageID: id)
                case .story(let key):
                    MediaViewer(account: account, source: .story(key), pushed: true)
                }
            }
            .alert("Ссылка с параметрами", isPresented: isPresent($warning), presenting: warning) { name in
                Button("Открыть без параметров") { pending = .chat(name) }
                Button("Отмена", role: .cancel) {}
            } message: { name in
                Text("Ссылка на @\(name) может содержать команду или реферальный код. Откроется только чат. Команда и код не отправятся.")
            }
            .alert("Не удалось открыть ссылку", isPresented: isPresent($error)) {
                Button("ОК", role: .cancel) {}
            } message: { Text(verbatim: error ?? "") }
    }
}

extension View {
    func telegramNavigation(account: TelegramAccount, prepare: @escaping () -> Void = {}) -> some View {
        modifier(TelegramNavigation(account: account, prepare: prepare))
    }
}
