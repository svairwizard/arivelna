import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

struct PreparedAvatar: Transferable, Sendable {
    let jpeg: Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            try await load(received.file)
        }
    }

    @concurrent static func load(_ file: URL) async throws -> PreparedAvatar {
        try Task.checkCancellation()
        let maxBytes = 20 * 1_048_576
        let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard file.isFileURL, info.isRegularFile == true, let size = info.fileSize,
              size > 0, size <= maxBytes else { throw ClientError.oversized }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard bytes.count == size,
              let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?,
              [UTType.jpeg.identifier, UTType.png.identifier, UTType.heic.identifier].contains(type),
              CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              (32...10000).contains(w), (32...10000).contains(h), w * h <= 50_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048
              ] as CFDictionary) else { throw ClientError.unsupportedMedia }
        try Task.checkCancellation()
        let side = min(800, image.width, image.height)
        guard side >= 32, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ClientError.unsupportedMedia }
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        let scale = CGFloat(side) / CGFloat(min(image.width, image.height))
        let width = CGFloat(image.width) * scale
        let height = CGFloat(image.height) * scale
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height))
        let output = NSMutableData()
        guard let bitmap = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ClientError.unsupportedMedia }
        CGImageDestinationAddImage(destination, bitmap, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ClientError.unsupportedMedia }
        return try PreparedAvatar(jpeg: MediaSafety.stripJPEGMetadata(output as Data))
    }

    func uploadRequest(file: URL) -> TDObject {
        td("setProfilePhoto", [
            "is_public": false, "photo": td("inputChatPhotoStatic", ["photo": td("inputFileLocal", ["path": file.path])])
        ])
    }
}

struct ProfilePhotoEditor: View {
    let account: TelegramAccount
    @Binding var busy: Bool
    @State private var selection: PhotosPickerItem?
    @State private var preview: PreparedAvatar?
    @State private var error: String?
    @State private var loading = false
    @State private var success = false

    var body: some View {
        VStack(spacing: 10) {
            if let preview, let source = CGImageSourceCreateWithData(preview.jpeg as CFData, nil),
               let bitmap = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                Image(decorative: bitmap, scale: 1).resizable().scaledToFill().frame(width: 92, height: 92).clipShape(Circle())
                HStack(spacing: 16) {
                    Button("Отмена") { self.preview = nil; selection = nil }
                    Button("Установить фото") { upload(preview) }.bold()
                }.buttonStyle(.borderless)
                Text("Фото обрезано по центру. Видимость определяют настройки профиля.")
                    .multilineTextAlignment(.center).font(.footnote).foregroundStyle(.secondary)
            } else {
                if let me = account.me { AvatarView(account: account, title: me.name, photo: me.avatar, size: 72) }
                if loading { ProgressView() }
                else {
                    let title = success ? "Фото обновлено · Изменить" : "Изменить фото"
                    PhotosPicker(selection: $selection, matching: .images, preferredItemEncoding: .compatible) {
                        Text(title)
                    }.buttonStyle(.borderless)
                }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 4)
        .task(id: selection) {
            guard let selection else { return }
            loading = true
            success = false
            error = nil
            defer { if !Task.isCancelled { loading = false } }
            do {
                guard let photo = try await selection.loadTransferable(type: PreparedAvatar.self)
                else { throw ClientError.unsupportedMedia }
                try Task.checkCancellation()
                preview = photo
            } catch {
                if !Task.isCancelled {
                    self.error = "Выберите неподвижное фото JPEG, HEIC или PNG до 20 МБ."
                    self.loading = false
                    self.selection = nil
                }
            }
        }
    }

    private func upload(_ photo: PreparedAvatar) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await account.setAvatar(photo)
                success = true
                preview = nil
                selection = nil
            } catch { self.error = error.localizedDescription }
        }
    }
}
