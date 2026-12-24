// Throwaway comparison for #94. The build script supplies the production template renderer and ring.
import AppKit

// Only the view's presentation data is needed, with no sensors, coordinators or WholeKit linkage.
enum MenuBarActivitySettings { enum Position { case left, right, hidden } }

enum MenuBarActivity {
    enum Kind { case disk, speed, awake
        var symbol: String { "internaldrive" }
    }
    struct Chip: Equatable {
        let kind: Kind
        let text: String
        var symbol: String { kind.symbol }
        var symbols: [String] { [symbol] }
    }
}
enum WholeMotion { static let menuBarActivity: TimeInterval = 0.2 }
enum ReduceMotion {
    static var isOn: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    @MainActor static func run(
        _ duration: TimeInterval, timing: CAMediaTimingFunctionName, changes: @escaping () -> Void,
        completion: (@MainActor () -> Void)? = nil
    ) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = isOn ? 0 : duration
            context.timingFunction = CAMediaTimingFunction(name: timing)
            changes()
        } completionHandler: { MainActor.assumeIsolated { completion?() } }
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem!
    private var overlay: MenuBarActivities?
    private var timer: Timer?
    private var restWidth: CGFloat = 0
    private var value = 0
    private let mode = CommandLine.arguments.last ?? "title"

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = MenuBarIcon.image
        restWidth = item.button?.frame.width ?? MenuBarIcon.size.width
        if mode == "overlay", let button = item.button {
            overlay = MenuBarActivities(frame: button.bounds, ringRect: button.cell!.imageRect(forBounds: button.bounds))
            overlay?.onWidth = { [weak self] width in
                guard let self, self.item.length != width else { return }
                self.item.length = width
            }
            button.image = nil
            button.addSubview(overlay!)
        }
        update()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    private func update() {
        value = (value + 1) % 100
        let text = "\(value)%"
        if let overlay {
            overlay.show([.init(kind: .disk, text: text)]) {}
        } else if mode == "template" {
            let parts = MenuBarActivityContent.parts([.init(kind: .disk, text: text)])
            let image = MenuBarActivityContent.image(parts, position: .right)
            precondition(image.isTemplate)
            precondition(MenuBarActivityContent.image([], position: .right) === MenuBarIcon.image)
            item.button?.image = image
            item.length = restWidth + image.size.width - MenuBarIcon.size.width
        } else {
            let title = NSMutableAttributedString(string: " ")
            let attachment = NSTextAttachment()
            attachment.image = NSImage(systemSymbolName: "internaldrive", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: MenuBarMetrics.font.pointSize, weight: .regular))
            attachment.bounds = NSRect(origin: NSPoint(x: 0, y: -(attachment.image?.alignmentRect.minY ?? 0)), size: attachment.image?.size ?? .zero)
            title.append(NSAttributedString(attachment: attachment))
            title.append(NSAttributedString(string: " \(text)", attributes: [.font: MenuBarMetrics.font]))
            item.button?.imagePosition = .imageLeft
            item.button?.attributedTitle = title
        }
    }
}

@main struct ActivityRenderers {
    static func main() {
        let app = NSApplication.shared
        let delegate = Delegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
