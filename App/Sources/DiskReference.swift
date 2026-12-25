import AppKit
import SwiftUI

/// Drags a folder or file of the scan as a reference: its URL alone, as Finder's drags have it. With its path as text
/// too, an app that takes both adds it twice (a chat's attachment and the path beside it). AppKit's drag, not `onDrag`: that one copies the whole folder into `~/Library/Caches` first and hands
/// over the copy. Nothing here reads, copies or moves the item.
private final class DiskReferenceDrag: NSObject, NSDraggingSource {
    /// AppKit doesn't keep the source; there's one drag at a time.
    private static var current: DiskReferenceDrag?

    private let chip: DiskReferenceChip

    private init(chip: DiskReferenceChip) {
        self.chip = chip
    }

    static func begin(path: String, folder: Bool, scheme: ColorScheme, event: NSEvent) {
        guard current == nil, let window = event.window, let view = window.contentView else { return }
        let item = NSPasteboardItem()
        let url = URL(filePath: path, directoryHint: folder ? .isDirectory : .notDirectory)
        item.setString(url.absoluteString, forType: .fileURL)
        let dragged = NSDraggingItem(pasteboardWriter: item)
        // Empty: macOS draws a drag's image see-through, so the chip is a window of its own.
        let point = view.convert(event.locationInWindow, from: nil)
        dragged.setDraggingFrame(
            NSRect(origin: point, size: NSSize(width: 1, height: 1)),
            contents: NSImage(size: NSSize(width: 1, height: 1)))
        release(window, event: event)
        let source = DiskReferenceDrag(
            chip: DiskReferenceChip(
                path: path, scheme: scheme, start: window.convertPoint(toScreen: event.locationInWindow)))
        current = source
        let session = view.beginDraggingSession(with: [dragged], event: event, source: source)
        // The chip goes back by itself.
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    /// The session keeps the mouse up to itself, and SwiftUI would hold the press into the next click. A mouse up far
    /// from every control ends it first, without a click.
    private static func release(_ window: NSWindow, event: NSEvent) {
        guard
            let up = NSEvent.mouseEvent(
                with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000), modifierFlags: [],
                timestamp: event.timestamp, windowNumber: window.windowNumber, context: nil,
                eventNumber: event.eventNumber, clickCount: 1, pressure: 0)
        else { return }
        window.sendEvent(up)
    }

    /// Only what makes a reference or a copy: never a move or a delete, the Trash included.
    func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        // A hidden test run must not drop into the app that's really on screen there.
        context == .outsideApplication && !StatusItemController.hidden ? [.copy, .link] : []
    }

    func draggingSession(_ session: NSDraggingSession, movedTo point: NSPoint) {
        chip.follow(point)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        Self.current = nil
        chip.finish(dropped: !operation.isEmpty)
    }
}

/// What a drag of the Disk page carries under the pointer: the item's icon and name on a solid capsule, in a small
/// window that takes no clicks. Moved by the drag's own events, with no timer.
private final class DiskReferenceChip {
    private static let iconSide: CGFloat = 20

    private let panel: NSPanel
    private let start: NSPoint

    init(path: String, scheme: ColorScheme, start: NSPoint) {
        self.start = start
        let host = NSHostingView(
            rootView: HStack(spacing: WholeMetrics.boxGap) {
                Image(nsImage: FileIcons.shared.cached(path) ?? FileIcons.placeholder)
                    .resizable().scaledToFit()
                    .frame(width: Self.iconSide, height: Self.iconSide)
                Text((path as NSString).lastPathComponent).font(WholeType.body).lineLimit(1)
            }
            .fixedSize()
            .padding(WholeMetrics.rowPadding)
            .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
            .overlay(Capsule().strokeBorder(WholeColors.hairline, lineWidth: WholeMetrics.hairlineWidth))
            .environment(\.colorScheme, scheme))
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.contentView = host
        panel.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        // Hidden test runs stay behind the desktop picture, as their window does.
        panel.level = NSWindow.Level(
            Int(
                StatusItemController.hidden
                    ? CGWindowLevelForKey(.desktopWindow) - 1 : CGWindowLevelForKey(.draggingWindow)))
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        // Whole can be hidden or lose focus halfway through a drag to another app.
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isReleasedWhenClosed = false
        follow(start)
        panel.orderFrontRegardless()
    }

    /// Beside the pointer, so what's under it stays readable.
    private func origin(at point: NSPoint) -> NSPoint {
        NSPoint(x: point.x + WholeMetrics.boxGap, y: point.y - panel.frame.height / 2)
    }

    func follow(_ point: NSPoint) {
        panel.setFrameOrigin(origin(at: point))
    }

    /// Gone at once on a drop. Otherwise it goes back to where it was picked up, fading.
    func finish(dropped: Bool) {
        guard !dropped, !ReduceMotion.isOn, !WholeMotion.isReduced else { return panel.close() }
        let panel = panel
        let back = NSRect(origin: origin(at: start), size: panel.frame.size)
        ReduceMotion.run(WholeMotion.drawer, timing: .easeOut) {
            panel.animator().setFrame(back, display: true)
            panel.animator().alphaValue = 0
        } completion: {
            panel.close()
        }
    }
}

private struct DiskReferenceModifier: ViewModifier {
    /// What's under the point where the press began, or nil when there's nothing to drag there.
    let item: (CGPoint) -> (path: String, folder: Bool)?
    @Environment(\.colorScheme) private var scheme
    @State private var began = false

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 4)
                .onChanged { drag in
                    guard !began, let event = NSApp.currentEvent, event.type == .leftMouseDragged else { return }
                    began = true
                    // The disk itself isn't something to hand over.
                    guard let item = item(drag.startLocation), item.path != "/" else { return }
                    // Not inside the gesture's own update: starting the drag ends the gesture.
                    DispatchQueue.main.async {
                        DiskReferenceDrag.begin(path: item.path, folder: item.folder, scheme: scheme, event: event)
                    }
                }
                .onEnded { _ in began = false })
    }
}

extension View {
    /// Makes this row or icon draggable as a reference to `path` (`DiskReferenceDrag`).
    func diskReference(_ path: String, folder: Bool) -> some View {
        diskReference { _ in (path, folder) }
    }

    /// The same for a view that draws many items: `item` gives the one at a point of the view.
    func diskReference(_ item: @escaping (CGPoint) -> (path: String, folder: Bool)?) -> some View {
        modifier(DiskReferenceModifier(item: item))
    }
}
