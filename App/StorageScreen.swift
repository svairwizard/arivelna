import SwiftUI
import Darwin

enum StorageMeasurement {
    static func footprint() -> Int64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS, info.phys_footprint > 0 else { return nil }
        return Int64(info.phys_footprint)
    }

    @concurrent static func occupied(_ directory: URL) async -> Int64? {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard let iterator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys)) else { return nil }
        var result: Int64 = 0
        while let url = iterator.nextObject() as? URL {
            if Task.isCancelled { return nil }
            guard let file = try? url.resourceValues(forKeys: keys), file.isRegularFile == true else { continue }
            result += Int64(file.totalFileAllocatedSize ?? file.fileAllocatedSize ?? 0)
        }
        return result
    }
}

struct StorageScreen: View {
    let account: TelegramAccount
    @State private var memory: Int64?
    @State private var occupied: Int64?
    @State private var refresh = 0
    @State private var error: String?
    @State private var pending: Int?
    @State private var confirm = false

    private func bytes(_ value: Int64?) -> String {
        guard let value else { return "—" }
        return ByteCountFormatter.string(fromByteCount: value, countStyle: .binary)
    }

    private func change(_ update: (inout ArchiveSettings) -> Void) {
        var settings = account.archiveSettings
        update(&settings)
        do {
            try account.changeArchive(settings)
            refresh += 1
        } catch { self.error = error.localizedDescription }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("На диске", value: bytes(occupied))
                LabeledContent("Из них копии", value: bytes(account.history.storedBytes))
                LabeledContent("Сообщения", value: account.history.count.formatted())
            } header: { Text("Этот аккаунт") } footer: {
                Text("На диске учитываются сеанс, база Telegram, черновики, локальная история и временные файлы.")
            }
            Section {
                Picker("Лимит копий", selection: Binding(get: { account.archiveSettings.limitMiB ?? 0 }, set: { value in
                    if value > 0 && Int64(value) * 1_048_576 < account.history.storedBytes {
                        pending = value
                        confirm = true
                    } else { change { $0.limitMiB = value } }
                })) {
                    Text("Без лимита").tag(0)
                    ForEach([64, 256, 512, 1024, 2048, 5120, 10240], id: \.self) { value in
                        Text(value < 1024 ? "\(value) МиБ" : "\(value / 1024) ГиБ").tag(value)
                    }
                }
                Toggle("Хранить открытые фото и видео", isOn: Binding(get: {
                    account.archiveSettings.keepMedia != false
                }, set: { value in change { $0.keepMedia = value } }))
                .disabled(account.archiveSettings.scope == .off)
                if account.history.hasStorageError {
                    Label("Не удалось обновить архив", systemImage: "exclamationmark.triangle")
                }
            } header: { Text("Локальная история") } footer: {
                Text("При заполнении удаляются самые старые копии вместе с вложениями. Лимит учитывает зашифрованные записи и очищенные медиа. Индексы и база Telegram занимают дополнительное место. Отключение сохранения не стирает прежние копии.")
            }
            Section {
                Picker("Кэш миниатюр", selection: Binding(get: { account.archiveSettings.previewMiB ?? 6 }, set: { value in
                    change { $0.previewMiB = value }
                })) {
                    ForEach([2, 6, 12, 24], id: \.self) { value in Text("\(value) МиБ").tag(value) }
                }
                LabeledContent("Arivelna в памяти", value: bytes(memory))
                Button("Обновить показатели", systemImage: "arrow.clockwise") { refresh += 1 }
                Button("Освободить кэш", systemImage: "trash") {
                    account.clearTransientCaches()
                    refresh += 1
                }
            } header: { Text("Оперативная память") } footer: {
                Text("Расход измеряется для всего приложения в момент обновления. Указанный размер кэша относится к миниатюрам этого аккаунта. При нехватке памяти iOS может очистить кэш раньше.")
            }
        }
        .tint(.primary)
        .navigationTitle("Память и данные")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: refresh) {
            memory = StorageMeasurement.footprint()
            let size = await StorageMeasurement.occupied(account.storageDirectory)
            if !Task.isCancelled { occupied = size }
        }
        .confirmationDialog("Удалить старые копии сверх лимита?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Уменьшить лимит", role: .destructive) {
                if let pending { change { $0.limitMiB = pending } }
            }
            Button("Отмена", role: .cancel) {}
        } message: { Text("Отменить очистку локальных копий не получится. Сообщения в Telegram останутся на месте.") }
        .alert("Память и данные", isPresented: isPresent($error)) { Button("ОК", role: .cancel) {} }
            message: { Text(error ?? "") }
    }
}
