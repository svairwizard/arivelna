import Foundation

struct BotCommand: Hashable {
    var text: String

    static func suggestions(_ commands: [BotCommand], for draft: String) -> [BotCommand] {
        guard draft.first == "/", draft.utf8.count <= 66,
              !draft.contains(where: \.isWhitespace) else { return [] }
        let prefix = draft.lowercased()
        return Array(commands.lazy.filter { $0.text.lowercased().hasPrefix(prefix) }.prefix(5))
    }
    let description: String

    init?(_ raw: TDObject) {
        let command = raw.string("command")
        guard !raw.bool("is_ephemeral"), (1...32).contains(command.utf8.count),
              command.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }) else { return nil }
        text = "/" + command
        description = TextSafety.clean(raw.string("description"))
    }

    static let start = BotCommand(td("botCommand", ["command": "start"]))!
}

struct BotButton: Hashable {
    enum Action: Hashable { case sendText, callback(String), telegram(TelegramLink) }

    let title: String
    let action: Action
}

struct BotKeyboard: Hashable {
    let rows: [[BotButton]]
    let isInline: Bool

    init?(_ markup: TDObject) {
        switch markup.type {
        case "replyMarkupInlineKeyboard": isInline = true
        case "replyMarkupShowKeyboard": isInline = false
        default: return nil
        }
        let supported = (markup["rows"] as? [[TDObject]] ?? []).prefix(20).compactMap { row -> [BotButton]? in
            let buttons = row.prefix(8).compactMap { item -> BotButton? in
                let title = TextSafety.clean(item.string("text")).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return nil }
                let type = item.object("type")
                switch type.type {
                case "keyboardButtonTypeText":
                    return BotButton(title: title, action: .sendText)
                case "inlineKeyboardButtonTypeUrl":
                    guard markup.type == "replyMarkupInlineKeyboard",
                          let link = TelegramLink(type.string("url")) else { return nil }
                    return BotButton(title: link.label, action: .telegram(link))
                case "inlineKeyboardButtonTypeCallback":
                    let data = type.string("data")
                    guard data.utf8.count <= 88, let decoded = Data(base64Encoded: data),
                          (1...64).contains(decoded.count) else { return nil }
                    return BotButton(title: title, action: .callback(data))
                default: return nil
                }
            }
            return buttons.isEmpty ? nil : buttons
        }
        guard !supported.isEmpty else { return nil }
        rows = supported
    }
}
