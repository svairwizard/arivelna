import SwiftUI

/// A list footer gets mounted lazily. Recheck its position after each page, even if
/// the page was too short to move the footer out of the viewport.
struct PageBoundary<Cursor: Hashable>: View {
    let cursor: Cursor
    var loading = false
    let load: @MainActor () async -> Void
    @State private var close = false

    var body: some View {
        Color.clear.frame(height: 22)
            .overlay {
                if loading { ProgressView().controlSize(.small).accessibilityLabel("Загрузка") }
            }
            .onGeometryChange(for: Bool.self) { proxy in
                // Some platform List implementations expose only the mounted cells.
                guard let viewport = proxy.bounds(of: .scrollView) else { return true }
                return viewport.maxY >= -420 && viewport.minY <= proxy.size.height + 420
            } action: { close = $0 }
            .task(id: close ? cursor : nil) {
                guard close else { return }
                // Allow list layout to settle before repeating a short page.
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
                await load()
            }
            .listRowSeparator(.hidden)
    }
}

/// TDLib delivers chats through updates, not as the result of loadChats.
/// A successful request can add zero visible rows. Only 404 means the list is complete.
@Observable @MainActor
final class ChatListPager {
    private(set) var page = 0
    private(set) var finished = false
    private(set) var loading = false
    private(set) var failure: String?

    func load(_ request: @escaping @MainActor () async throws -> Void) async {
        guard !loading, !finished, !Task.isCancelled else { return }
        loading = true
        defer { loading = false }
        do {
            // A cell can leave the viewport while TDLib is still sending updates.
            // Let this one request finish so another trigger cannot overlap it.
            try await Task { @MainActor in try await request() }.value
            failure = nil
            page += 1
        } catch let error as TelegramError where error.code == 404 {
            finished = true
            failure = nil
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
    }
}
