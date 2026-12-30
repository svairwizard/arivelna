import SwiftUI

enum BotPanel: String, Identifiable {
    case commands, keyboard
    var id: String { rawValue }
}

struct BotKeyboardRows: View {
    let keyboard: BotKeyboard
    let choose: (BotButton) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(keyboard.rows.enumerated()), id: \.offset) { _, row in
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, button in
                            if case .telegram(let link) = button.action {
                                TelegramLinkButton(link: link).buttonStyle(.bordered)
                            } else {
                                Button { choose(button) } label: { Text(verbatim: button.title).lineLimit(2) }
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

struct BotPanelScreen: View {
    @Environment(\.dismiss) private var dismiss
    let account: TelegramAccount
    let chat: ChatSummary
    let panel: BotPanel
    let choose: (String) -> Void
    @State private var commands: [BotCommand] = []
    @State private var keyboard: BotKeyboard?
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if loading {
                    ProgressView()
                } else if let error {
                    Text(error).foregroundStyle(.secondary)
                } else {
                    switch panel {
                    case .commands:
                        ForEach(commands, id: \.text) { command in
                            Button {
                                choose(command.text)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: command.text).font(.body.monospaced())
                                    if !command.description.isEmpty {
                                        Text(verbatim: command.description).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        if commands.isEmpty { Text("Нет доступных команд").foregroundStyle(.secondary) }
                    case .keyboard:
                        if let keyboard {
                            BotKeyboardRows(keyboard: keyboard) { button in
                                if button.action == .sendText { choose(button.title) }
                            }
                        } else {
                            Text("Нет доступных текстовых кнопок").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .screenBackground()
            .navigationTitle(panel == .commands ? "Команды бота" : "Кнопки бота")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
            .task {
                defer { loading = false }
                do {
                    switch panel {
                    case .commands: commands = try await account.botCommands(in: chat)
                    case .keyboard: keyboard = try await account.replyKeyboard(in: chat)
                    }
                } catch is CancellationError {
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
    }
}

struct CommandSuggestions: View {
    let commands: [BotCommand]
    let draft: String
    let choose: (String) -> Void

    var body: some View {
        let options = BotCommand.suggestions(commands, for: draft.isEmpty ? "/" : draft)
        if !options.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(options, id: \.text) { command in
                        Button { choose(command.text) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: command.text).font(.subheadline.weight(.medium))
                                if !command.description.isEmpty {
                                    Text(verbatim: command.description).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .lineLimit(1).frame(maxWidth: 210, alignment: .leading)
                            .padding(.horizontal, 12).frame(minHeight: 44)
                            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 13))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Вставляет команду в поле сообщения")
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }
}
