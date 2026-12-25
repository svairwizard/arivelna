import SwiftUI

struct SwipeToReply: ViewModifier {
    let enabled: Bool
    let reply: () -> Void
    #if os(iOS)
    @State private var offset: CGFloat = 0
    #else
    @GestureState private var offset: CGFloat = 0
    #endif

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .overlay(alignment: .trailing) {
                if offset < -28 {
                    Image(systemName: "arrowshape.turn.up.left")
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 9)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            #if os(iOS)
            .gesture(ReplyPan(enabled: enabled, offset: $offset, reply: reply))
            #else
            .simultaneousGesture(
                DragGesture(minimumDistance: 15, coordinateSpace: .global)
                    .updating($offset) { value, offset, _ in
                        if ReplySwipe.isLeftward(value.translation) { offset = max(-58, value.translation.width) }
                    }
                    .onEnded { value in
                        if ReplySwipe.commits(value.translation) { reply() }
                    },
                isEnabled: enabled
            )
            #endif
    }
}

enum ReplySwipe {
    static func canBegin(_ translation: CGSize, startX: CGFloat, width: CGFloat) -> Bool {
        startX >= 24 && startX <= width - 24 && isLeftward(translation)
    }

    static func commits(_ translation: CGSize) -> Bool {
        translation.width <= -50 && isLeftward(translation)
    }

    static func isLeftward(_ translation: CGSize) -> Bool {
        -translation.width > abs(translation.height) * 1.5
    }
}

#if os(iOS)
private struct ReplyPan: UIGestureRecognizerRepresentable {
    let enabled: Bool
    @Binding var offset: CGFloat
    let reply: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        // Reject vertical pans before UIKit can take them away from the timeline.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let window = pan.view?.window else { return false }
            let delta = pan.translation(in: window)
            let startX = pan.location(in: window).x - delta.x
            return ReplySwipe.canBegin(CGSize(width: delta.x, height: delta.y),
                                       startX: startX, width: window.bounds.width)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView else { return false }
            return other === scroll.panGestureRecognizer
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.isEnabled = enabled
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        pan.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let delta = pan.translation(in: pan.view?.window)
        let translation = CGSize(width: delta.x, height: delta.y)
        switch pan.state {
        case .began, .changed:
            offset = ReplySwipe.isLeftward(translation) ? max(-58, delta.x) : 0
        case .ended, .cancelled, .failed:
            withAnimation(.easeOut(duration: 0.16)) { offset = 0 }
            if enabled, pan.state == .ended, ReplySwipe.commits(translation) { reply() }
        default:
            break
        }
    }
}
#endif
