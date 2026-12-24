import CoreGraphics
import Testing

@testable import WholeKit

struct WindowDragAnchorTests {
    private func frame(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: x, y: y, width: 940, height: 600) }

    @Test func aDragThatFollowsThePointerIsLeftAlone() {
        var anchor = WindowDragAnchor()
        anchor.began(frame: frame(300, 400), pointer: CGPoint(x: 750, y: 980))
        #expect(
            anchor.moved(frame: frame(100, 200), pointer: CGPoint(x: 551, y: 779), buttonDown: true, animating: false)
                == nil)
        // Crossing displays without a jump.
        #expect(
            anchor.moved(frame: frame(-200, -600), pointer: CGPoint(x: 250, y: -20), buttonDown: true, animating: false)
                == nil)
    }

    @Test func aJumpPutsTheWindowBackUnderThePointerEvenOnTheFirstMove() {
        var anchor = WindowDragAnchor()
        anchor.began(frame: frame(300, 400), pointer: CGPoint(x: 750, y: 980))
        // The first move the app sees is already the jump.
        #expect(
            anchor.moved(
                frame: frame(-1265, -1586), pointer: CGPoint(x: 156, y: -12), buttonDown: true, animating: false)
                == CGPoint(x: -294, y: -592))
        // AppKit may move it again later in the same drag: still measured from the press.
        #expect(
            anchor.moved(
                frame: frame(-1024, -1112), pointer: CGPoint(x: 100, y: -80), buttonDown: true, animating: false)
                == CGPoint(x: -350, y: -660))
    }

    @Test func aJumpBackOntoTheStartingDisplayIsCorrectedToo() {
        var anchor = WindowDragAnchor()
        anchor.began(frame: frame(300, 400), pointer: CGPoint(x: 750, y: 980))
        #expect(
            anchor.moved(frame: frame(-300, -600), pointer: CGPoint(x: 150, y: -20), buttonDown: true, animating: false)
                == nil)
        // Back up onto the first display in the same drag, and jumped again.
        #expect(
            anchor.moved(frame: frame(1300, 900), pointer: CGPoint(x: 700, y: 900), buttonDown: true, animating: false)
                == CGPoint(x: 250, y: 320))
    }

    @Test func aResizeNeverMovesTheWindow() {
        var anchor = WindowDragAnchor()
        anchor.began(frame: CGRect(x: 300, y: 400, width: 1100, height: 600), pointer: CGPoint(x: 300, y: 700))
        // The left edge dragged past the minimum: the window stopped, the pointer didn't.
        #expect(
            anchor.moved(
                frame: CGRect(x: 460, y: 400, width: 940, height: 600), pointer: CGPoint(x: 600, y: 700),
                buttonDown: true, animating: false
            ) == nil)
        #expect(
            anchor.moved(
                frame: CGRect(x: 460, y: 400, width: 940, height: 600), pointer: CGPoint(x: 600, y: 700),
                buttonDown: true, animating: false
            ) == nil)
    }

    @Test func aSecondPressNeverInheritsTheFirstGrab() {
        var anchor = WindowDragAnchor()
        anchor.began(frame: frame(300, 400), pointer: CGPoint(x: 750, y: 980))
        #expect(
            anchor.moved(frame: frame(-300, -600), pointer: CGPoint(x: 150, y: -20), buttonDown: true, animating: false)
                == nil)
        // Released with no move in between, then grabbed at another spot of the title bar.
        anchor.began(frame: frame(-300, -600), pointer: CGPoint(x: -250, y: -15))
        #expect(
            anchor.moved(
                frame: frame(-350, -650), pointer: CGPoint(x: -300, y: -65), buttonDown: true, animating: false) == nil)
    }

    @Test func aMoveWithTheButtonUpEndsTheGesture() {
        var anchor = WindowDragAnchor()
        anchor.began(frame: frame(300, 400), pointer: CGPoint(x: 750, y: 980))
        // Pressed in the title bar without dragging, released, then moved by the system (Window ▸ Center).
        #expect(
            anchor.moved(frame: frame(-900, -900), pointer: CGPoint(x: 10, y: 10), buttonDown: false, animating: true)
                == nil)
        // A later drag without a title bar press is never corrected.
        #expect(
            anchor.moved(
                frame: frame(-900, -900), pointer: CGPoint(x: -500, y: -300), buttonDown: true, animating: false) == nil
        )
        #expect(
            anchor.moved(frame: frame(100, 100), pointer: CGPoint(x: -400, y: -250), buttonDown: true, animating: false)
                == nil)
    }

    @Test func aPressOutsideTheTitleBarNeverArmsIt() {
        var anchor = WindowDragAnchor()
        anchor.began(frame: frame(300, 400), pointer: CGPoint(x: 750, y: 980))
        anchor.cancel()
        // The window moved by the system while a click is held in its content.
        #expect(
            anchor.moved(frame: frame(554, 276), pointer: CGPoint(x: 600, y: 500), buttonDown: true, animating: false)
                == nil)
    }

    @Test func aClickThatNeverMovedTheWindowLeavesNoGrabForALaterUnseenDrag() {
        var anchor = WindowDragAnchor()
        // A click on the title bar's sidebar button: pressed and released, the window never moved.
        anchor.began(frame: frame(300, 400), pointer: CGPoint(x: 420, y: 980))
        anchor.released()
        // Later a window manager drags it with the button down, its press never seen by Whole.
        #expect(
            anchor.moved(frame: frame(500, 300), pointer: CGPoint(x: 900, y: 880), buttonDown: true, animating: false)
                == nil)
    }

    @Test func aReleaseAfterACorrectedJumpStillFollowsTheAnimation() {
        var anchor = WindowDragAnchor()
        anchor.began(frame: frame(300, 400), pointer: CGPoint(x: 750, y: 980))
        #expect(
            anchor.moved(
                frame: frame(-1265, -1586), pointer: CGPoint(x: 156, y: -12), buttonDown: true, animating: false)
                == CGPoint(x: -294, y: -592))
        anchor.released()
        #expect(
            anchor.moved(
                frame: frame(-1024, -1112), pointer: CGPoint(x: 600, y: -400), buttonDown: false, animating: true)
                == CGPoint(x: -294, y: -592))
    }

    @Test func afterTheReleaseOnlyTheAnimationFinishingACorrectedJumpIsFollowed() {
        var anchor = WindowDragAnchor()
        anchor.began(frame: frame(300, 400), pointer: CGPoint(x: 750, y: 980))
        #expect(
            anchor.moved(
                frame: frame(-1265, -1586), pointer: CGPoint(x: 156, y: -12), buttonDown: true, animating: false) != nil
        )
        // Released while AppKit animates the window to where the jump put it.
        #expect(
            anchor.moved(
                frame: frame(-1024, -1112), pointer: CGPoint(x: 156, y: -12), buttonDown: false, animating: true)
                == CGPoint(x: -294, y: -592))
        // Done: the next move without the button ends it.
        #expect(
            anchor.moved(
                frame: frame(-1000, -1000), pointer: CGPoint(x: 156, y: -12), buttonDown: false, animating: false)
                == nil)
        #expect(
            anchor.moved(frame: frame(-900, -900), pointer: CGPoint(x: 156, y: -12), buttonDown: false, animating: true)
                == nil)
    }

    @Test func afterTheReleaseTheWindowStaysWhereTheDragLeftItWhereverThePointerGoes() {
        var anchor = WindowDragAnchor()
        anchor.began(frame: frame(300, 400), pointer: CGPoint(x: 750, y: 980))
        #expect(
            anchor.moved(
                frame: frame(-1265, -1586), pointer: CGPoint(x: 156, y: -12), buttonDown: true, animating: false)
                == CGPoint(x: -294, y: -592))
        // Released, and the pointer heads off to another control while AppKit still animates the window.
        #expect(
            anchor.moved(
                frame: frame(-1024, -1112), pointer: CGPoint(x: 600, y: -400), buttonDown: false, animating: true)
                == CGPoint(x: -294, y: -592))
        #expect(
            anchor.moved(
                frame: frame(-1100, -1200), pointer: CGPoint(x: 900, y: -700), buttonDown: false, animating: true)
                == CGPoint(x: -294, y: -592))
        // The display to keep it on is chosen by the same pointer.
        #expect(anchor.reference == CGPoint(x: 156, y: -12))
    }
}
