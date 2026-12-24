import CoreGraphics

/// Keeps the main window under the pointer while it's dragged onto another display.
///
/// On macOS 27 a window with a transparent title bar (`titlebarAppearsTransparent`) jumps when a title bar drag crosses
/// displays: the window server moves it by about the new display's origin, so it lands far from the pointer and the
/// drag carries on from there. The same window with an opaque title bar, and Finder's windows, follow the pointer.
/// During a drag the pointer's offset from the window's origin is otherwise constant (within a couple of points), so
/// the grab is taken when the button is pressed in the title bar (`began`), and while the button stays down the window
/// is put back under the pointer whenever a move changes that offset by more than `tolerance`, on any display,
/// including one crossed back to. Only a title bar press arms it (`cancel` for any other press), and once the button is
/// up it acts only on AppKit's animation finishing a jump it already corrected; any other move ends the gesture.
///
/// The caller keeps the returned origin on the pointer's display (`constrainFrameRect`), so a correction never undoes
/// the menu bar stopping the title bar: there the constrained origin is the window's own and nothing moves. A change of
/// the window's size (an edge resize, macOS's tiling) takes a fresh grab from the new frame while the button is down,
/// and ends the gesture once it's up, so it never acts during a resize.
public struct WindowDragAnchor: Sendable, Equatable {
    /// Larger than the pointer's drift during a drag (about 2 pt), smaller than the jump (hundreds of points).
    public static let tolerance: CGFloat = 16

    private var grab: CGPoint?
    private var size: CGSize?
    /// Whether this gesture already corrected a jump: only then may AppKit's animation after the release be followed.
    private var corrected = false
    /// The pointer on the last move with the button down: after the release the window stays where the drag left it,
    /// wherever the pointer goes next.
    private var lastPointer: CGPoint?
    /// The pointer the last returned origin was measured from (after the release, the last one with the button down):
    /// the caller picks the display to keep the window on by it, not by where the pointer went since.
    public private(set) var reference: CGPoint?

    public init() {}

    /// The button pressed in the title bar, at `pointer`, with the window at `frame` (screen coordinates): the grab for
    /// the drag that may follow. Taken here rather than on the first move, which may already be the jump.
    public mutating func began(frame: CGRect, pointer: CGPoint) {
        grab = CGPoint(x: pointer.x - frame.minX, y: pointer.y - frame.minY)
        size = frame.size
        corrected = false
        lastPointer = pointer
        reference = nil
    }

    /// Any other press in the window: no title bar drag, nothing to correct.
    public mutating func cancel() {
        grab = nil
        corrected = false
        lastPointer = nil
        reference = nil
    }

    /// The button released in the window. A press that never moved it (a click on the title bar), or a
    /// drag that never jumped, leaves nothing to follow: its grab ends here, so a later move whose press Whole never
    /// saw (a window manager's drag) can't use it. A corrected drag keeps it for AppKit's animation after the release.
    /// (A release AppKit's own window-drag loop takes, as after a click on the empty title bar, may never reach the
    /// caller's event monitor: then the grab lasts until the next press or a move with the button up.)
    public mutating func released() {
        if !corrected { cancel() }
    }

    /// Called on every move of the window, with its frame and the pointer in screen coordinates, whether the button is
    /// down, and whether AppKit is animating the window (`inLiveResize`). Returns the origin to put the window back to,
    /// or `nil` to leave it.
    public mutating func moved(frame: CGRect, pointer: CGPoint, buttonDown: Bool, animating: Bool) -> CGPoint? {
        guard let grab, buttonDown || (animating && corrected) else {
            cancel()
            return nil
        }
        if buttonDown { lastPointer = pointer }
        let pointer = buttonDown ? pointer : lastPointer ?? pointer
        let offset = CGPoint(x: pointer.x - frame.minX, y: pointer.y - frame.minY)
        guard size == frame.size else {
            if buttonDown {
                self.grab = offset
                size = frame.size
            } else {
                cancel()
            }
            return nil
        }
        guard abs(offset.x - grab.x) > Self.tolerance || abs(offset.y - grab.y) > Self.tolerance else { return nil }
        corrected = true
        reference = pointer
        return CGPoint(x: pointer.x - grab.x, y: pointer.y - grab.y)
    }
}
