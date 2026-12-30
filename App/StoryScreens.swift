import AVFoundation
import AVKit
import ImageIO
import SwiftUI

struct StoryViewer: View {
    let account: TelegramAccount
    let source: ActiveStories
    @State private var index = 0
    @State private var sound = VideoSound()
    @State private var expanded: ActiveStories?
    @State private var loading = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    private var page: ActiveStories { expanded ?? source }
    private var hasNext: Bool { index + 1 < page.stories.count || page.nextPostedID != nil }

    var body: some View {
        Group {
            if page.stories.indices.contains(index) {
                let key = page.stories[index]
                MediaViewer(account: account, source: .story(key), sound: sound)
                    .id(key)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if page.stories.count > 1 || hasNext {
                            HStack {
                                Button("Предыдущая история", systemImage: "chevron.left") { index -= 1 }
                                    .disabled(index == 0 || loading)
                                Spacer()
                                if loading { ProgressView() }
                                else { Text("\(index + 1) / \(page.stories.count)").monospacedDigit().font(.footnote) }
                                Spacer()
                                Button("Следующая история", systemImage: "chevron.right") { next() }
                                    .disabled(!hasNext || loading)
                            }
                            .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle)
                            .padding(.horizontal, 22).padding(.bottom, 8)
                        }
                    }
                    .simultaneousGesture(DragGesture(minimumDistance: 55).onEnded { value in
                        let delta = value.translation
                        guard !loading, abs(delta.width) > abs(delta.height) * 2 else { return }
                        if delta.width < 0 { next() }
                        else if index > 0 { index -= 1 }
                    })
            } else {
                ContentUnavailableView("Нет доступных историй", systemImage: "circle.dashed")
            }
        }
        .task(id: loading) {
            guard loading else { return }
            defer { loading = false }
            do {
                let more = try await account.addingPostedStories(to: page)
                try Task.checkCancellation()
                expanded = more
                if index + 1 < more.stories.count { index += 1 }
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
        }
        .alert("Истории", isPresented: isPresent($error)) { Button("ОК", role: .cancel) {} }
            message: { Text(error ?? "") }
    }

    private func next() {
        guard !loading else { return }
        if index + 1 < page.stories.count { index += 1 }
        else if page.nextPostedID != nil { loading = true }
        else { dismiss() }
    }
}

enum MediaSource: Identifiable {
    case story(StoryKey)
    case stored(HistoryRecord)
    case message(chat: Int64, message: Int64, media: DisplayMedia)

    var id: String {
        switch self {
        case .stored(let record): "stored/\(record.message.chatID)/\(record.id)"
        case .story(let key): "story/\(key.id)"
        case .message(let chat, let message, _): "message/\(chat)/\(message)"
        }
    }
}

@Observable @MainActor
final class VideoSound {
    // The audio session belongs to the app. A disappearing story must not stop its successor.
    private static weak var owner: AVPlayer?
    private static let queue = DispatchQueue(label: "local.arivelna.video-audio", qos: .userInitiated)
    private(set) var muted = false
    private(set) var unavailable = false

    func configure(_ player: AVPlayer, muted: Bool) async {
        self.muted = muted
        unavailable = false
        player.isMuted = true
        guard !muted else { return }
        Self.owner = player
        #if os(iOS)
        // Keep activation and cleanup ordered, even during rapid swipes.
        let activated = await withCheckedContinuation { continuation in
            Self.queue.async {
                let session = AVAudioSession.sharedInstance()
                do {
                    if session.category != .playback || session.mode != .moviePlayback {
                        try session.setCategory(.playback, mode: .moviePlayback)
                    }
                    try session.setActive(true)
                    continuation.resume(returning: true)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
        #else
        let activated = true
        #endif
        guard Self.owner === player, !self.muted, !Task.isCancelled else { return }
        unavailable = !activated
        player.volume = 1
        player.isMuted = !activated
    }

    func release(_ player: AVPlayer) {
        guard Self.owner === player else { return }
        Self.owner = nil
        #if os(iOS)
        Self.queue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
    }
}

struct MediaViewer: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let account: TelegramAccount
    let source: MediaSource
    var pushed = false
    var sharedGroup: Int64? = nil
    @State var sound = VideoSound()
    @State private var hasAudio = false
    @State private var verifiedMessage: ChatMessage?
    @State private var caption = ""
    @State private var image: CGImage?
    @State private var player: AVPlayer?
    @State private var playbackFile: URL?
    @State private var error: String?
    @State private var visible = true

    private var title: String {
        switch source {
        case .stored(let record): record.message.contentType == "messagePhoto" ? "Фото" : "Видео"
        case .story(let key): account.chats[key.chatID]?.title ?? account.people[key.chatID]?.name ?? "История"
        case .message(_, _, let media): media.kind == .photo ? "Фото" : "Видео"
        }
    }

    private var valid: Bool {
        if case .stored = source { return true }
        guard account.isReady else { return false }
        if case .message(let chat, let id, let media) = source {
            if let sharedGroup {
                return account.currentChatID == sharedGroup && (chat == sharedGroup || chat == account.myUserID)
            }
            return account.currentChatID == chat && account.messages.contains {
                $0.id == id && $0.chatID == chat && !$0.ephemeral && $0.attachment == media
            }
        }
        return true
    }

    var body: some View {
        if pushed {
            viewer.telegramNavigation(account: account)
        } else {
            NavigationStack { viewer }
        }
    }

    private var viewer: some View {
        VStack {
            if let error {
                ContentUnavailableView("Не удалось открыть", systemImage: "exclamationmark.circle", description: Text(error))
            } else if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit().accessibilityLabel("Фото")
            } else if let player {
                VideoPlayer(player: player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification,
                                                                    object: player.currentItem)) { _ in
                        error = "Не удалось воспроизвести видео."
                        stop()
                    }
            } else {
                ProgressView("Проверка и подготовка файла")
            }
            if !caption.isEmpty {
                ScrollView { TelegramLinkText(caption).frame(maxWidth: .infinity, alignment: .leading).padding() }
                    .frame(maxHeight: 140)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 8)
        .navigationTitle(title)
        .inlineTitle()
        .toolbar {
            if let player {
                ToolbarItem(placement: .primaryAction) {
                    if hasAudio {
                        let silent = sound.muted || sound.unavailable
                        Button(silent ? "Включить звук" : "Выключить звук",
                               systemImage: silent ? "speaker.slash" : "speaker.wave.2") {
                            Task {
                                guard self.player === player, visible else { return }
                                await sound.configure(player, muted: !silent)
                            }
                        }
                    } else {
                        Image(systemName: "speaker.slash").foregroundStyle(.secondary)
                            .accessibilityLabel("В видео нет звуковой дорожки")
                    }
                }
            }
            ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
        }
        .safeAreaInset(edge: .bottom) {
            if player != nil && hasAudio && sound.unavailable {
                Text("Звук недоступен. Нажмите на динамик, чтобы повторить.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .task {
            visible = true
            error = nil
            await prepare()
        }
        .onChange(of: valid) { _, available in
            if !available { stop(); dismiss() }
        }
        .onChange(of: phase) { _, next in
            if next != .active { player?.pause() }
            if next == .background { stop(); dismiss() }
        }
        .onDisappear { stop() }
    }

    private func stop() {
        visible = false
        if let player {
            player.pause()
            player.replaceCurrentItem(with: nil)
            sound.release(player)
        }
        hasAudio = false
        player = nil
        image = nil
        if let playbackFile { try? FileManager.default.removeItem(at: playbackFile) }
        playbackFile = nil
    }

    private func keep(_ attachment: CleanAttachment) async {
        guard case .message(let chatID, let id, let media) = source,
              account.archiveSettings.keepMedia != false, let chat = account.chats[chatID], account.archives(chat),
              let message = sharedGroup == chatID ? verifiedMessage : account.messages.first(where: {
                  $0.chatID == chatID && $0.id == id && $0.attachment == media
              }), message.chatID == chatID, message.id == id, message.attachment == media
        else { return }
        await account.history.saveAttachment(attachment, message: message, chat: chat)
    }

    private func play(_ playback: URL, audioPresent: Bool) async {
        guard !Task.isCancelled, valid, visible, phase == .active else {
            try? FileManager.default.removeItem(at: playback)
            if !Task.isCancelled && visible { dismiss() }
            return
        }
        playbackFile = playback
        let video = AVPlayer(url: playback)
        video.allowsExternalPlayback = false
        hasAudio = audioPresent
        player = video
        if audioPresent { await sound.configure(video, muted: sound.muted) }
        guard player === video, visible, valid, !Task.isCancelled, phase == .active else { return }
        video.play()
    }

    private func prepare() async {
        do {
            let media: DisplayMedia
            switch source {
            case .stored(let record):
                let saved = try await account.history.attachment(record)
                switch saved {
                case .photo(let pixels):
                    if visible && !Task.isCancelled { image = pixels }
                case .video(let file, let audio): await play(file, audioPresent: audio)
                }
                return
            case .story(let key):
                let result = try await account.story(key)
                guard let file = result.media, file.isStory else { throw ClientError.unsupportedMedia }
                caption = result.caption
                media = file
            case .message(let chat, let id, let file):
                guard !file.isStory, valid else { throw ClientError.unsupportedMedia }
                _ = try await account.checkAttachment(file, message: id, chat: chat, sharedGroup: sharedGroup)
                media = file
            }
            try Task.checkCancellation()
            guard valid, visible else { return }
            defer { account.releaseMedia(media) }
            let file = try await account.downloadMedia(media)
            if let sharedGroup, case .message(let chat, let id, _) = source {
                verifiedMessage = try await account.checkAttachment(media, message: id, chat: chat, sharedGroup: sharedGroup)
                try Task.checkCancellation()
                guard valid, visible else { return }
            }
            switch media.kind {
            case .photo:
                let bitmap = try await MediaSafety.photo(file, avatar: false)
                try Task.checkCancellation()
                guard valid, visible else { return }
                image = bitmap
                await keep(.photo(bitmap))
            case .video:
                let (playback, audioPresent) = try await MediaSafety.video(file, story: media.isStory)
                await play(playback, audioPresent: audioPresent)
                if visible, playbackFile == playback { await keep(.video(playback, audio: audioPresent)) }
            }
        } catch is CancellationError {
        } catch let failure as ClientError {
            error = failure.localizedDescription
        } catch let failure as TelegramError {
            error = failure.localizedDescription
        } catch {
            self.error = "Не удалось проверить или очистить файл. Показ заблокирован."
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
        return try decode(bytes, maxDimension: avatar ? 640 : 8192, target: avatar ? 160 : 1600)
    }

    @concurrent static func thumbnail(_ data: Data) async throws -> CGImage {
        guard data.count <= MessageThumbnail.limit else { throw ClientError.oversized }
        return try decode(data, maxDimension: 640, target: 480)
    }

    @concurrent static func thumbnail(file: URL) async throws -> CGImage {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return try await thumbnail(handle.read(upToCount: Int(MessageThumbnail.limit) + 1) ?? Data())
    }

    static func decode(_ bytes: Data, maxDimension: Int, target: Int) throws -> CGImage {
        try Task.checkCancellation()
        let data = try stripJPEGMetadata(bytes)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...maxDimension).contains(width), (1...maxDimension).contains(height), width * height <= 25_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: target,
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

    static let videoDirectory = FileManager.default.temporaryDirectory.appending(path: "ArivelnaPlayback", directoryHint: .isDirectory)

    static func removeInterruptedExports() {
        let manager = FileManager.default
        let paths = (try? manager.contentsOfDirectory(at: videoDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in paths where ["mp4", "jpg"].contains(url.pathExtension) && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil {
            try? manager.removeItem(at: url)
        }
    }

    // Bound the walk and reject unrelated containers or appended bytes before handing off to AVFoundation.
    @concurrent static func validateMP4(_ url: URL) async throws {
        guard url.isFileURL, let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (12...30 * 1_048_576).contains(bytes) else { throw ClientError.oversized }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var offset = 0
        var sawMovie = false
        var sawData = false
        for _ in 0..<512 {
            try Task.checkCancellation()
            guard bytes - offset >= 8 else { break }
            try handle.seek(toOffset: UInt64(offset))
            let header = try handle.read(upToCount: 16) ?? Data()
            guard header.count >= 8 else { throw ClientError.unsupportedMedia }
            let name = String(decoding: header[4..<8], as: UTF8.self)
            var size = header.prefix(4).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            if size == 1 {
                guard header.count == 16 else { throw ClientError.unsupportedMedia }
                size = header[8..<16].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                guard size >= 16 else { throw ClientError.unsupportedMedia }
            } else if size == 0 && name == "mdat" { size = UInt64(bytes - offset) }
            guard size >= 8, size <= UInt64(bytes - offset), (offset == 0) == (name == "ftyp") else {
                throw ClientError.unsupportedMedia
            }
            switch name {
            case "ftyp": guard size >= 16 else { throw ClientError.unsupportedMedia }
            case "moov": guard !sawMovie else { throw ClientError.unsupportedMedia }; sawMovie = true
            case "mdat": sawData = true
            case "free", "skip", "wide", "moof", "mfra", "sidx", "styp", "pdin": break
            default: throw ClientError.unsupportedMedia
            }
            offset += Int(size)
        }
        guard offset == bytes, sawMovie, sawData else { throw ClientError.unsupportedMedia }
    }

    @MainActor static func video(_ url: URL, story: Bool = true) async throws -> (url: URL, hasAudio: Bool) {
        try await validateMP4(url)
        let original = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ])
        let duration = try await original.load(.duration)
        guard duration.seconds.isFinite, (0.01...(story ? 65 : 180)).contains(duration.seconds),
              let sourceVideo = try await original.loadTracks(withMediaType: .video).first else {
            throw ClientError.unsupportedMedia
        }
        let dimensions = try await sourceVideo.load(.naturalSize)
        let formats = try await sourceVideo.load(.formatDescriptions)
        let frameRate = try await sourceVideo.load(.nominalFrameRate)
        guard frameRate.isFinite, (0...120).contains(frameRate), (1...4096).contains(dimensions.width), (1...4096).contains(dimensions.height),
              dimensions.width * dimensions.height <= 9_000_000,
              !formats.isEmpty, formats.allSatisfy({
                  let pixels = CMVideoFormatDescriptionGetDimensions($0)
                  return (1...4096).contains(pixels.width) && (1...4096).contains(pixels.height) &&
                      Int64(pixels.width) * Int64(pixels.height) <= 9_000_000 &&
                      [kCMVideoCodecType_H264, kCMVideoCodecType_HEVC].contains(CMFormatDescriptionGetMediaSubType($0))
              }) else {
            throw ClientError.unsupportedMedia
        }
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ClientError.unsupportedMedia
        }
        let range = try await sourceVideo.load(.timeRange)
        let transform = try await sourceVideo.load(.preferredTransform)
        guard range.duration.seconds > 0, range.duration.seconds <= duration.seconds + 0.1,
              [transform.a, transform.b, transform.c, transform.d].allSatisfy({ abs($0) <= 1.01 }),
              abs(transform.tx) <= 4096, abs(transform.ty) <= 4096,
              abs(transform.a * transform.d - transform.b * transform.c) > 0.98 else { throw ClientError.unsupportedMedia }
        try video.insertTimeRange(range, of: sourceVideo, at: .zero)
        video.preferredTransform = transform
        let sourceAudio = try await original.loadTracks(withMediaType: .audio).first
        if let sourceAudio {
            let audioFormats = try await sourceAudio.load(.formatDescriptions)
            guard !audioFormats.isEmpty, audioFormats.allSatisfy({
                CMFormatDescriptionGetMediaSubType($0) == kAudioFormatMPEG4AAC
            }) else { throw ClientError.unsupportedMedia }
            let audioRange = CMTimeRangeGetIntersection(try await sourceAudio.load(.timeRange), otherRange: range)
            guard audioRange.duration.seconds > 0,
                  let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw ClientError.unsupportedMedia }
            try audio.insertTimeRange(audioRange, of: sourceAudio, at: audioRange.start - range.start)
            audio.preferredVolume = 1
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPreset1280x720) else {
            throw ClientError.unsupportedMedia
        }
        export.metadata = []
        export.fileLengthLimit = 30 * 1_048_576
        let folder = try LocalVault.protectedDirectory(videoDirectory)
        let target = folder.appending(path: "\(UUID()).mp4")
        do {
            try await export.export(to: target, as: .mp4)
            try Task.checkCancellation()
            try await validateMP4(target)
            let output = AVURLAsset(url: target, options: [
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
            ])
            let tracks = try await output.load(.tracks)
            guard try await output.load(.isPlayable),
                  let size = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= 30 * 1_048_576,
                  tracks.filter({ $0.mediaType == .video }).count == 1,
                  tracks.filter({ $0.mediaType == .audio }).count == (sourceAudio == nil ? 0 : 1),
                  tracks.allSatisfy({ $0.mediaType == .video || $0.mediaType == .audio }),
                  try await output.load(.metadata).isEmpty else { throw ClientError.unsupportedMedia }
            for track in tracks {
                guard try await track.load(.metadata).isEmpty else { throw ClientError.unsupportedMedia }
            }
            try Task.checkCancellation()
            try FileManager.default.setAttributes(LocalVault.fileAttributes, ofItemAtPath: target.path)
            return (target, sourceAudio != nil)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }
}
