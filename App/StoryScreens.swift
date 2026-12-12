import AVFoundation
import AVKit
import ImageIO
import SwiftUI

struct StoryChooser: View {
    @Environment(\.dismiss) private var dismiss
    let account: TelegramAccount
    let source: ActiveStories
    var viewing: StoryViewing = .accountDefault
    @State private var selected: StoryKey?
    @State private var pending: StoryKey?
    @State private var confirmStory = false
    @State private var expanded: ActiveStories?
    @State private var loadingMore = false
    @State private var pageError: String?
    private var page: ActiveStories { expanded ?? source }

    var body: some View {
        NavigationStack {
            List {
                if viewing == .hidden {
                    Label("Скрытый просмотр", systemImage: "eye.slash")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(Array(page.stories.enumerated()), id: \.element.id) { index, story in
                    Button("История \(index + 1)", systemImage: "circle.dashed") {
                        if !viewing.hidesView(account.settings.ghost) && account.settings.ghost.warnBeforeStory {
                            pending = story
                            confirmStory = true
                        } else {
                            selected = story
                        }
                    }
                }
                if page.nextPostedID != nil {
                    Button("Ещё истории") { loadingMore = true }.disabled(loadingMore)
                    if loadingMore { ProgressView() }
                    if let pageError { Text(pageError).font(.footnote).foregroundStyle(.secondary) }
                }
                if page.stories.isEmpty { Text("Нет доступных историй").foregroundStyle(.secondary) }
            }
            .task(id: loadingMore) {
                guard loadingMore else { return }
                defer { loadingMore = false }
                pageError = nil
                do { expanded = try await account.addingPostedStories(to: page) }
                catch is CancellationError {}
                catch { pageError = error.localizedDescription }
            }
            .navigationTitle(account.chats[source.id]?.title ?? "Истории")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
            .sheet(item: $selected) { StoryScreen(account: account, key: $0, viewing: viewing) }
            .confirmationDialog("Просмотр будет виден автору. Включить Ghost Mode?", isPresented: $confirmStory, titleVisibility: .visible) {
                Button("Включить и открыть") {
                    let story = pending
                    var ghost = account.settings.ghost
                    ghost.enable()
                    if (try? account.changeGhost(ghost)) != nil { selected = story }
                    pending = nil
                }
                Button("Открыть с отметкой") { selected = pending; pending = nil }
                Button("Отмена", role: .cancel) { pending = nil }
            }
        }
    }
}

private struct StoryScreen: View {
    @Environment(\.dismiss) private var dismiss
    let account: TelegramAccount
    let key: StoryKey
    let viewing: StoryViewing
    @State private var story: StoryViewData?
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var playbackFile: URL?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().accessibilityLabel("Фото истории")
                } else if let player {
                    VideoPlayer(player: player)
                } else if let error {
                    ContentUnavailableView("История недоступна", systemImage: "exclamationmark.circle", description: Text(error))
                } else {
                    ProgressView("Загрузка истории")
                }
                if let caption = story?.caption, !caption.isEmpty {
                    ScrollView { Text(verbatim: caption).frame(maxWidth: .infinity, alignment: .leading).padding() }
                        .frame(maxHeight: 140)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
            .navigationTitle(viewing.hidesView(account.settings.ghost) ? "История · Режим призрака" : "История")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
            .task { await prepare() }
            .onDisappear {
                if viewing == .accountDefault { account.endStory() }
                player?.pause()
                player?.replaceCurrentItem(with: nil)
                player = nil
                if let playbackFile { try? FileManager.default.removeItem(at: playbackFile) }
                playbackFile = nil
            }
        }
    }

    private func prepare() async {
        do {
            let result = try await account.story(key)
            try Task.checkCancellation()
            story = result
            guard let media = result.media else { throw ClientError.unsupportedMedia }
            defer { account.releaseStory(media) }
            let source = try await account.downloadStory(media)
            switch media.kind {
            case .photo:
                let bitmap = try await MediaSafety.photo(source, avatar: false)
                try Task.checkCancellation()
                image = UIImage(cgImage: bitmap)
            case .video:
                let playback = try await MediaSafety.video(source)
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: playback)
                    return
                }
                playbackFile = playback
                let video = AVPlayer(url: playback)
                video.allowsExternalPlayback = false
                player = video
            }
            try Task.checkCancellation()
            account.storyDisplayed(key, viewing: viewing)
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

enum MediaSafety {
    @concurrent static func photo(_ url: URL, avatar: Bool) async throws -> CGImage {
        try Task.checkCancellation()
        let maxBytes = avatar ? Int(AvatarPhoto.byteLimit) : 10 * 1_048_576
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard bytes.count <= maxBytes else { throw ClientError.oversized }
        let data = try stripJPEGMetadata(bytes)
        let maxDimension = avatar ? 640 : 8192
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...maxDimension).contains(width), (1...maxDimension).contains(height), width * height <= 25_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: avatar ? 160 : 1600,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw ClientError.unsupportedMedia }
        // The display and cache receive only a fresh pixel buffer, never the JPEG provider.
        try Task.checkCancellation()
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ClientError.unsupportedMedia
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let bitmap = context.makeImage() else { throw ClientError.unsupportedMedia }
        return bitmap
    }

    static func stripJPEGMetadata(_ data: Data) throws -> Data {
        guard data.starts(with: [0xFF, 0xD8]) else { throw ClientError.unsupportedMedia }
        let bytes = [UInt8](data)
        var output = Data([0xFF, 0xD8])
        var index = 2
        var sawScan = false
        while index < bytes.count {
            let markerOffset = index
            guard bytes[index] == 0xFF else { throw ClientError.unsupportedMedia }
            while index < bytes.count, bytes[index] == 0xFF { index += 1 }
            guard index < bytes.count else { throw ClientError.unsupportedMedia }
            let marker = bytes[index]
            index += 1
            if marker == 0xD9, sawScan {
                output.append(contentsOf: [0xFF, 0xD9])
                return output
            }
            guard bytes.count - index >= 2 else { throw ClientError.unsupportedMedia }
            let length = Int(bytes[index]) * 256 + Int(bytes[index + 1])
            guard length >= 2, length <= bytes.count - index else { throw ClientError.unsupportedMedia }
            let end = index + length
            switch marker {
            case 0xE0...0xEF, 0xFE: break
            case 0xC0...0xC2, 0xC4, 0xDA, 0xDB, 0xDD: output.append(contentsOf: bytes[markerOffset..<end])
            default: throw ClientError.unsupportedMedia
            }
            index = end
            if marker == 0xDA {
                sawScan = true
                let scanStart = index
                index = scanEnd(in: bytes, from: index)
                output.append(contentsOf: bytes[scanStart..<index])
            }
        }
        throw ClientError.unsupportedMedia
    }

    private static func scanEnd(in bytes: [UInt8], from start: Int) -> Int {
        var index = start
        while index < bytes.count {
            if bytes[index] != 0xFF {
                index += 1
                continue
            }
            let marker = index
            repeat { index += 1 } while index < bytes.count && bytes[index] == 0xFF
            guard index < bytes.count else { return bytes.count }
            let value = bytes[index]
            if value != 0x00 && !(0xD0...0xD7).contains(value) { return marker }
            index += 1
        }
        return index
    }

    @MainActor static func video(_ url: URL) async throws -> URL {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 12) ?? Data()
        guard header.count >= 8, header[4..<8].elementsEqual("ftyp".utf8) else { throw ClientError.unsupportedMedia }
        let original = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ])
        let duration = try await original.load(.duration)
        guard duration.seconds.isFinite, (0.01...65).contains(duration.seconds),
              let sourceVideo = try await original.loadTracks(withMediaType: .video).first else {
            throw ClientError.unsupportedMedia
        }
        let dimensions = try await sourceVideo.load(.naturalSize)
        guard abs(dimensions.width) <= 4096, abs(dimensions.height) <= 4096 else {
            throw ClientError.unsupportedMedia
        }
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ClientError.unsupportedMedia
        }
        let range = try await sourceVideo.load(.timeRange)
        try video.insertTimeRange(range, of: sourceVideo, at: range.start)
        video.preferredTransform = try await sourceVideo.load(.preferredTransform)
        if let sourceAudio = try await original.loadTracks(withMediaType: .audio).first,
           let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let audioRange = try await sourceAudio.load(.timeRange)
            try audio.insertTimeRange(audioRange, of: sourceAudio, at: audioRange.start)
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPreset1280x720) else {
            throw ClientError.unsupportedMedia
        }
        export.metadata = []
        export.fileLengthLimit = 30 * 1_048_576
        let target = FileManager.default.temporaryDirectory.appending(path: "arivelna-story-\(UUID()).mp4")
        do {
            try await export.export(to: target, as: .mp4)
            try Task.checkCancellation()
            let output = AVURLAsset(url: target, options: [
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
            ])
            let tracks = try await output.load(.tracks)
            guard tracks.filter({ $0.mediaType == .video }).count == 1,
                  tracks.filter({ $0.mediaType == .audio }).count <= 1,
                  tracks.allSatisfy({ $0.mediaType == .video || $0.mediaType == .audio }),
                  try await output.load(.metadata).isEmpty else { throw ClientError.unsupportedMedia }
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
            return target
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }
}
