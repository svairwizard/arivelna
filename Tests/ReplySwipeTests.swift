import XCTest
@testable import Arivelna

final class ReplySwipeTests: XCTestCase {
    func testScrollAndBackGestureDoNotStartReply() {
        for delta in [CGSize(width: -6, height: 20), CGSize(width: -10, height: -30),
                      CGSize(width: -14, height: 12), CGSize(width: 50, height: 0), .zero] {
            XCTAssertFalse(ReplySwipe.canBegin(delta, startX: 190, width: 390))
        }
    }

    func testScreenEdgesAreReservedEvenForLeftwardMovement() {
        let swipe = CGSize(width: -22, height: 1)
        for startX in [0, 14, 23, 367, 376, 390] {
            XCTAssertFalse(ReplySwipe.canBegin(swipe, startX: CGFloat(startX), width: 390))
        }
        XCTAssertTrue(ReplySwipe.canBegin(swipe, startX: 280, width: 390))
    }

    func testReplyRequiresDeliberateSwipeThroughRelease() {
        XCTAssertFalse(ReplySwipe.commits(CGSize(width: -49, height: 0)))
        XCTAssertFalse(ReplySwipe.commits(CGSize(width: -65, height: -80)))
        XCTAssertTrue(ReplySwipe.commits(CGSize(width: -50, height: -5)))
    }
}
