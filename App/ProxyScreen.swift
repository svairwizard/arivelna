import SwiftUI

struct ProxyScreen: View {
    @Environment(\.dismiss) private var dismiss
    var hub: AccountHub
    @State private var server = ""
    @State private var port = "443"
    @State private var secret = ""
    @State private var legacy: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Режим", value: hub.proxy == nil ? "Обычное подключение" : "Только через прокси")
                    if let account = hub.selected {
                        LabeledContent("Сейчас", value: account.connectionStatus.title)
                    }
                    if let proxy = hub.proxy {
                        LabeledContent("Сервер", value: proxy.address)
                        Button("Разрешить прямое подключение") { save(nil) }
                    }
                } footer: {
                    Text("В режиме «Только через прокси» Arivelna использует выбранный сервер для всех аккаунтов, в том числе при входе. Если прокси недоступен, приложение останется без связи.")
                }
                Section {
                    TextField("Адрес сервера", text: $server)
                    #if os(iOS)
                    .keyboardType(.URL)
                    #endif
                    TextField("Порт", text: $port)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    SecureField("Секрет MTProto", text: $secret)
                    Button(hub.proxy == nil ? "Включить прокси" : "Обновить прокси") {
                        guard let proxy = MTProtoProxy(server: server, port: port, secret: secret) else {
                            error = "Проверьте адрес сервера, порт и секрет MTProto."
                            return
                        }
                        save(proxy)
                    }
                    .disabled(server.isEmpty || port.isEmpty || secret.isEmpty)
                } header: {
                    Text("Настройка MTProto")
                } footer: {
                    Text("Telegram видит адрес выхода прокси. Оператор прокси видит ваш IP, поэтому выбирайте сервер, которому доверяете.")
                }
                if let legacy {
                    Section("Прокси выбранного аккаунта") {
                        LabeledContent("Ранее настроен", value: legacy)
                        Button("Отключить старый прокси") {
                            Task {
                                do { try await hub.selected?.disableLegacyProxy(); self.legacy = nil }
                                catch { self.error = error.localizedDescription }
                            }
                        }
                    }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .screenBackground()
            .autocorrectionDisabled()
            .literalInput()
            .navigationTitle("Подключение")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
            .task {
                if let proxy = hub.proxy {
                    server = proxy.server
                    port = String(proxy.port)
                } else if let account = hub.selected, account.transportReady {
                    legacy = try? await account.legacyProxyAddress()
                }
            }
        }
    }

    private func save(_ proxy: MTProtoProxy?) {
        do {
            try hub.changeProxy(proxy)
            secret = ""
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
