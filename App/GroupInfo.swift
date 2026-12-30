import SwiftUI

struct GroupInfoScreen: View {
    @Environment(\.dismiss) private var dismiss
    let account: TelegramAccount
    let chat: ChatSummary
    let jump: (Int64) -> Void
    @State private var details: GroupDetails?
    @State private var selected = SharedSection.media
    @State private var media: MediaSource?
    @State private var savedTopic: Int64?
    @State private var bookmarks = Set<Int64>()
    @State private var refresh = 0
    @State private var savedFailed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    header
                    Section {
                        SharedResults(account: account, chat: chat, section: selected,
                                      savedTopic: savedTopic, bookmarks: bookmarks, media: $media, jump: jump)
                            .id(selected)
                    } header: { tabs }
                }
            }
            .screenBackground()
            .navigationTitle(chat.isChannel ? "Канал" : "Группа")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
            .clientSheet(item: $media) { source in
                MediaViewer(account: account, source: source, sharedGroup: chat.id)
            }
            .task { details = try? await account.groupDetails(chat) }
            .task(id: refresh) { await indexSaved() }
            .onChange(of: account.removal) { _, event in
                guard let event else { return }
                if case .message(let room, let id, _) = media, event.chat == room, event.ids.contains(id) {
                    media = nil
                }
                if event.chat == account.myUserID { refresh += 1 }
            }
        }
    }

    private var header: some View {
        VStack(spacing: 6) {
            AvatarView(account: account, title: chat.title, photo: chat.avatar, size: 78)
            Text(verbatim: chat.title).font(.title2.bold()).multilineTextAlignment(.center)
            if let count = details?.members, count > 0 {
                Text((chat.isChannel ? "Подписчики · " : "Участники · ") + count.formatted())
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if let name = account.username(of: chat) {
                Text(verbatim: "@\(name)").foregroundStyle(Color.arivelnaBlue).textSelection(.enabled)
            }
            if let about = details?.about, !about.isEmpty {
                TelegramLinkText(about).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
            if savedFailed {
                Button("Обновить отметки избранного", systemImage: "arrow.clockwise") { refresh += 1 }
                    .font(.footnote).buttonStyle(.borderless)
            }
        }
        .padding(18)
    }

    private var tabs: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 18) {
                ForEach(SharedSection.allCases) { tab in
                    if tab != .saved || savedTopic != nil {
                        Button { selected = tab } label: {
                            Text(tab.rawValue).font(.subheadline.weight(.semibold))
                                .foregroundStyle(selected == tab ? Color.arivelnaBlue : .secondary)
                                .padding(.vertical, 13)
                                .overlay(alignment: .bottom) {
                                    if selected == tab { Capsule().fill(Color.arivelnaBlue).frame(height: 3) }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected == tab ? .isSelected : [])
                    }
                }
            }.padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .background { ChatBarBackground() }
        .overlay(alignment: .bottom) { Divider() }
    }

    private func indexSaved() async {
        savedFailed = false
        do {
            let topic = try await account.savedTopic(for: chat.id)
            try Task.checkCancellation()
            var found = false
            var ids = Set<Int64>()
            if let topic {
                var cursor: Int64? = 0
                while let offset = cursor {
                    let page = try await account.sharedPage(.saved, in: chat, cursor: offset, savedTopic: topic)
                    try Task.checkCancellation()
                    if !page.items.isEmpty {
                        found = true
                        savedTopic = topic
                        ids.formUnion(page.items.compactMap(\.originalID))
                        bookmarks = ids
                    }
                    cursor = page.next
                    if cursor != nil { try await Task.sleep(for: .milliseconds(200)) }
                }
            }
            if !found {
                if selected == .saved { selected = .media }
                savedTopic = nil
                bookmarks = []
            }
        } catch {
            if !Task.isCancelled { savedFailed = true }
        }
    }
}

private struct SharedResults: View {
    let account: TelegramAccount
    let chat: ChatSummary
    let section: SharedSection
    let savedTopic: Int64?
    let bookmarks: Set<Int64>
    @Binding var media: MediaSource?
    let jump: (Int64) -> Void
    @State private var items = [SharedItem]()
    @State private var seen = Set<Int64>()
    @State private var next: Int64? = 0
    @State private var loading = false
    @State private var failure: String?

    var body: some View {
        Group {
            if section == .media {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 2)], spacing: 2) {
                    ForEach(items) { item in
                        Button { open(item) } label: {
                            MediaTile(account: account, chat: chat, message: item.message,
                                      saved: bookmarks.contains(item.id))
                        }
                        .buttonStyle(.plain)
                        .contextMenu { jumpButton(item) }
                    }
                }
            } else {
                ForEach(items) { item in
                    row(item)
                    Divider().padding(.leading, 60)
                }
            }
            if let failure {
                Text(failure).foregroundStyle(.secondary).padding()
                Button("Повторить") { self.failure = nil }
            } else if let next {
                PageBoundary(cursor: next, loading: loading) { await load(next) }.padding(.vertical)
            } else if items.isEmpty {
                ContentUnavailableView("Здесь пока пусто", systemImage: section.symbol)
            }
        }
        .onChange(of: account.removal) { _, event in
            guard let event, event.chat == (section == .saved ? account.myUserID : chat.id) else { return }
            items.removeAll { event.ids.contains($0.id) }
        }
    }

    private func load(_ cursor: Int64) async {
        guard !loading, cursor == next else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await account.sharedPage(section, in: chat, cursor: cursor, savedTopic: savedTopic)
            try Task.checkCancellation()
            for item in page.items where seen.insert(item.id).inserted { items.append(item) }
            next = page.next
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func open(_ item: SharedItem) {
        if let file = item.message.attachment {
            media = .message(chat: item.message.chatID, message: item.id, media: file)
        } else if section != .saved { jump(item.id) }
        else if let id = item.originalID { jump(id) }
    }

    @ViewBuilder private func jumpButton(_ item: SharedItem) -> some View {
        if let id = section == .saved ? item.originalID : item.id {
            Button("К сообщению", systemImage: "arrow.turn.up.right") { jump(id) }
        }
    }

    private func row(_ item: SharedItem) -> some View {
        let message = item.message
        return HStack(alignment: .top, spacing: 12) {
            if message.attachment != nil {
                Button { open(item) } label: {
                    MediaTile(account: account, chat: chat, message: message, saved: false)
                        .frame(width: 60, height: 60).clipShape(RoundedRectangle(cornerRadius: 9))
                }.buttonStyle(.plain)
            } else {
                Image(systemName: section.symbol).foregroundStyle(Color.arivelnaBlue)
                    .frame(width: 36, height: 36).background(Color.arivelnaBlue.opacity(0.13), in: Circle())
            }
            VStack(alignment: .leading, spacing: 6) {
                if !item.title.isEmpty {
                    Text(verbatim: item.title)
                        .lineLimit(section == .saved ? nil : 3)
                }
                if (section == .saved || section == .links) && !item.caption.isEmpty {
                    Text(verbatim: item.caption)
                }
                ForEach(item.links, id: \.self) { link in
                    HStack {
                        TelegramLinkText(link.value, enabled: !link.hidden && message.allowsLinks)
                            .font(.callout).foregroundStyle(Color.arivelnaBlue)
                        if !chat.protectedContent && !message.temporary {
                            Button("Скопировать адрес", systemImage: "doc.on.doc") { PrivateClipboard.copy(link.value) }
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                    }
                }
                HStack {
                    if section != .saved && bookmarks.contains(item.id) {
                        Image(systemName: "bookmark.fill").foregroundStyle(Color.arivelnaBlue).accessibilityLabel("В избранном")
                    }
                    Text(message.date, style: .date)
                        .foregroundStyle(.secondary)
                    Spacer()
                    jumpButton(item).buttonStyle(.borderless)
                }.font(.caption)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }
}

private struct MediaTile: View {
    let account: TelegramAccount
    let chat: ChatSummary
    let message: ChatMessage
    let saved: Bool
    @State private var image: CGImage?

    var body: some View {
        let video = message.contentType == "messageVideo"
        Color.secondary.opacity(0.14).aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Image(systemName: message.attachment?.spoiler == true ? "eye.slash" : video ? "video.fill" : "photo")
                        .foregroundStyle(.secondary)
                }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                if video { Image(systemName: "play.fill").font(.caption).foregroundStyle(.white).shadow(radius: 2).padding(7) }
            }
            .overlay(alignment: .topTrailing) {
                if saved {
                    Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(.white)
                        .padding(6).background(Color.black.opacity(0.52), in: Circle()).padding(5)
                }
            }
            .contentShape(Rectangle())
            .accessibilityLabel((video ? "Видео" : "Фото") + (saved ? ", в избранном" : ""))
            .task(id: account.preferences.showThumbnails) {
                guard !chat.protectedContent, account.preferences.showThumbnails,
                      let preview = message.thumbnail else { image = nil; return }
                let bitmap = await account.thumbnail(preview, chatID: chat.id)
                if !Task.isCancelled { image = bitmap }
            }
            .onDisappear { image = nil }
    }
}
