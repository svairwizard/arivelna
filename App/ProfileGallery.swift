import SwiftUI

struct ProfilePicture: Identifiable, Hashable {
    let id: Int64
    let fileID: Int64
    let date: Date?
    static let maxBytes: Int64 = 10 * 1_048_576

    init?(_ raw: TDObject) {
        id = raw.int("id")
        let stamp = raw.int("added_date")
        date = stamp > 0 ? Date(timeIntervalSince1970: TimeInterval(stamp)) : nil
        guard raw.type == "chatPhoto", id != 0 else { return nil }
        let sizes = raw.objects("sizes").filter {
            let file = $0.object("photo")
            return file.type == "file" && (1...Int64(Int32.max)).contains(file.int("id")) &&
                (1...2048).contains($0.int("width")) && (1...2048).contains($0.int("height")) &&
                (0...Self.maxBytes).contains(max(file.int("size"), file.int("expected_size")))
        }
        guard let best = sizes.max(by: { $0.int("width") < $1.int("width") }) else { return nil }
        fileID = best.object("photo").int("id")
    }

    init?(current raw: TDObject) {
        let file = raw.object("big")
        id = raw.int("id")
        fileID = file.int("id")
        date = nil
        guard raw.type == "profilePhoto", id != 0, file.type == "file",
              (1...Int64(Int32.max)).contains(fileID),
              (0...Self.maxBytes).contains(max(file.int("size"), file.int("expected_size"))) else { return nil }
    }

    func checkedFile(_ file: TDObject, database: URL, media: URL) throws -> URL {
        let directory: MediaDirectory = URL(fileURLWithPath: file.object("local").string("path"))
            .deletingLastPathComponent().lastPathComponent == "photos" ? .photos : .avatars
        return try directory.checkedFile(file, id: fileID, limit: Self.maxBytes, database: database, media: media)
    }
}

struct PhotoCollection {
    private(set) var items = [ProfilePicture]()
    private var seen = Set<Int64>()
    private(set) var offset: Int? = 0

    mutating func add(_ photos: [ProfilePicture]) {
        for photo in photos {
            if seen.insert(photo.id).inserted { items.append(photo) }
            else if photo.date != nil, let i = items.firstIndex(where: { $0.id == photo.id }), items[i].date == nil {
                items[i] = photo
            }
        }
    }

    mutating func append(_ page: TDObject) throws {
        guard let offset, page.type == "chatPhotos" else { throw ClientError.invalidResponse }
        let raw = page.objects("photos")
        add(raw.compactMap { ProfilePicture($0) })
        let next = offset + raw.count
        self.offset = !raw.isEmpty && next < page.int("total_count") ? next : nil
    }
}

struct ProfileGallery: View {
    @Environment(\.dismiss) private var dismiss
    let account: TelegramAccount
    let userID: Int64
    let extra: [ProfilePicture]
    @State private var photos = PhotoCollection()
    @State private var current: Int? = 0
    @State private var failure: String?

    private var index: Int { current ?? 0 }
    private var cursor: Int? { index + 4 >= photos.items.count && failure == nil ? photos.offset : nil }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if photos.items.isEmpty {
                    if failure == nil, photos.offset == nil {
                        ContentUnavailableView("Нет доступных фотографий", systemImage: "photo")
                    } else if failure == nil { ProgressView() }
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 0) {
                            ForEach(Array(photos.items.enumerated()), id: \.element.id) { i, photo in
                                Portrait(account: account, photo: photo)
                                    .containerRelativeFrame(.horizontal)
                                    .frame(maxHeight: .infinity)
                                    .id(i)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollIndicators(.hidden)
                    .scrollPosition(id: $current, anchor: .center)
                    if photos.items.indices.contains(index) {
                        HStack {
                            Button("Предыдущее фото", systemImage: "chevron.left") { move(-1) }
                                .disabled(index == 0)
                            Spacer()
                            VStack(spacing: 3) {
                                if let date = photos.items[index].date {
                                    Text(date, format: .dateTime.day().month(.wide).year()).font(.headline)
                                    Text(date, style: .time).font(.footnote).foregroundStyle(.secondary)
                                } else { Text("Дата неизвестна").font(.footnote).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Button("Следующее фото", systemImage: "chevron.right") { move(1) }
                                .disabled(index + 1 >= photos.items.count)
                        }
                        .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle)
                        .padding(.horizontal, 22)
                    }
                }
                if let failure {
                    Text(failure).font(.footnote).foregroundStyle(.secondary)
                    Button("Повторить") { self.failure = nil }
                }
            }
            .padding(.vertical, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.ignoresSafeArea())
            .environment(\.colorScheme, .dark)
            .navigationTitle(photos.items.isEmpty ? "Фото профиля" :
                (photos.offset == nil ? "\(index + 1) из \(photos.items.count)" : "Фото \(index + 1)"))
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
            .onChange(of: extra) { _, more in photos.add(more) }
            .task(id: cursor) {
                guard let cursor else { return }
                if cursor == 0 { photos.add(extra) }
                do {
                    let page = try await account.profilePhotos(user: userID, offset: cursor)
                    try Task.checkCancellation()
                    try photos.append(page)
                } catch {
                    if !Task.isCancelled { failure = error.localizedDescription }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func move(_ step: Int) {
        guard photos.items.indices.contains(index + step) else { return }
        withAnimation(.easeOut(duration: 0.2)) { current = index + step }
    }

    private struct Portrait: View {
        let account: TelegramAccount
        let photo: ProfilePicture
        @State private var image: CGImage?
        @State private var failure: String?
        @State private var retry = 0

        var body: some View {
            Group {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit().accessibilityLabel("Фото профиля")
                } else if let failure {
                    VStack {
                        Text(failure).font(.callout)
                        Button("Повторить") { self.failure = nil; retry += 1 }
                    }
                } else { ProgressView() }
            }
            .task(id: retry) {
                do {
                    try await Task.sleep(for: .milliseconds(90))
                    let pixels = try await account.portrait(photo)
                    try Task.checkCancellation()
                    image = pixels
                } catch {
                    if !Task.isCancelled { failure = error.localizedDescription }
                }
            }
            .onDisappear { image = nil }
        }
    }
}
