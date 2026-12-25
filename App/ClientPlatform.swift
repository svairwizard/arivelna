import SwiftUI

enum ClientPlatform {
    #if os(macOS)
    static let device = "Mac"
    static let system = "macOS"
    #else
    static let device = "iPhone"
    static let system = "iOS"
    #endif
}

extension View {
    // A List or a video without an intrinsic size can otherwise open as a tiny sheet on Mac.
    private func sheetSize() -> some View {
        #if os(macOS)
        frame(minWidth: 460, idealWidth: 540, minHeight: 370, idealHeight: 540)
            .formStyle(.grouped)
            .modifier(MacPrivacyScreen())
        #else
        self
        #endif
    }

    func clientSheet<Content: View>(isPresented: Binding<Bool>,
                                     @ViewBuilder content: @escaping () -> Content) -> some View {
        sheet(isPresented: isPresented) { content().sheetSize() }
    }

    func clientSheet<Item: Identifiable, Content: View>(item: Binding<Item?>,
                                                        @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        sheet(item: item) { content($0).sheetSize() }
    }

    func inlineTitle() -> some View {
        #if os(macOS)
        self
        #else
        navigationBarTitleDisplayMode(.inline)
        #endif
    }

    func literalInput() -> some View {
        #if os(macOS)
        self
        #else
        textInputAutocapitalization(.never)
        #endif
    }
}

extension Color {
    #if os(macOS)
    static let chatBackground = Color(nsColor: .windowBackgroundColor)
    static let incomingBubble = Color(nsColor: .controlBackgroundColor)
    #else
    static let chatBackground = Color(uiColor: .systemBackground)
    static let incomingBubble = Color(uiColor: .secondarySystemBackground)
    #endif
}

@MainActor
enum PrivateClipboard {
    #if os(macOS)
    private static var copiedChange: Int?

    static func clearIfUnchanged() {
        guard let copiedChange else { return }
        let board = NSPasteboard.general
        if board.changeCount == copiedChange { board.clearContents() }
        self.copiedChange = nil
    }
    #endif

    static func copy(_ text: String) {
        #if os(macOS)
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        guard board.setString(text, forType: .string) else { return }
        let change = board.changeCount
        copiedChange = change
        Task {
            try? await Task.sleep(for: .seconds(60))
            if copiedChange == change { clearIfUnchanged() }
        }
        #else
        UIPasteboard.general.setItems([["public.utf8-plain-text": text]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
        #endif
    }
}
