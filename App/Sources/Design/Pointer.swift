import SwiftUI

extension View {
    /// The pointer coming over the view and leaving it. Every hover in the app goes through here or `pointerMoves`:
    /// SwiftUI's, except in a hidden Debug run, which brings its own pointer (`DebugPointer`).
    func pointerOver(_ action: @escaping (Bool) -> Void) -> some View { modifier(PointerOver(action: action)) }

    /// The pointer's place over the view, in its own coordinates, and its leaving.
    func pointerMoves(_ action: @escaping (HoverPhase) -> Void) -> some View { modifier(PointerMoves(action: action)) }
}

private struct PointerOver: ViewModifier {
    let action: (Bool) -> Void
    #if DEBUG
        @State private var inside = false
    #endif

    func body(content: Content) -> some View {
        #if DEBUG
            if DebugPointer.script != nil {
                content.modifier(
                    DebugPointed { point in
                        guard inside != (point != nil) else { return }
                        inside = point != nil
                        action(inside)
                    })
            } else {
                content.onHover(perform: action)
            }
        #else
            content.onHover(perform: action)
        #endif
    }
}

private struct PointerMoves: ViewModifier {
    let action: (HoverPhase) -> Void

    func body(content: Content) -> some View {
        #if DEBUG
            if DebugPointer.script != nil {
                content.modifier(DebugPointed { action($0.map { .active($0) } ?? .ended) })
            } else {
                content.onContinuousHover(perform: action)
            }
        #else
            content.onContinuousHover(perform: action)
        #endif
    }
}

/// A view `4:swipe1500` sends trackpad events to.
@MainActor protocol DebugSwipeTarget {
    func debugSwipe(_ event: NSEvent)
    var debugPosition: Double { get }
}

#if DEBUG
    /// A hidden run's own pointer (`-WholeDebugHidden YES -WholeDebugPointer "3:170,240 3.5:170,274 5:click"`): the places
    /// it goes, from the panel's top left, at those seconds after the panel opens, gliding from one to the next. The real
    /// pointer never moves. SwiftUI takes no synthetic moves for a window that can't be seen, so `pointerOver` and
    /// `pointerMoves` read this one instead.
    @Observable final class DebugPointer {
        static let shared = DebugPointer()
        static let script =
            StatusItemController.hidden ? UserDefaults.standard.string(forKey: "WholeDebugPointer") : nil

        private(set) var point: CGPoint?
        /// Held since `5:down`, so it drags where it goes, until `6:up`.
        private(set) var pressed = false
        /// On the window's sheet, which draws it then.
        private(set) var inSheet = false
        /// Counted for the film (`DebugPointerShown`).
        private(set) var clicks = 0
        /// 2 for the second of two quick clicks, as the system counts them.
        private var clickCount = 1
        private var clickedAt = Date.distantPast

        /// The hidden panel and window, which `4:panel` and `4:window` switch between. `4:sheet` is the alert on
        /// the current one. `4:popover` targets its first visible child, such as a preset editor.
        private var windows: [NSWindow] = []

        func run(in window: NSWindow) {
            guard let script = Self.script else { return }
            windows.append(window)
            guard windows.count == 1 else { return }
            Task {
                var panel = window
                let opened = ContinuousClock.now
                for step in script.split(separator: " ") {
                    let parts = step.split(separator: ":")
                    guard parts.count == 2, let time = Double(parts[0]) else { continue }
                    try? await Task.sleep(until: opened + .seconds(time), clock: .continuous)
                    if parts[1] == "panel" || parts[1] == "window" {
                        panel = windows.first { ($0 is NSPanel) == (parts[1] == "panel") } ?? panel
                        inSheet = false
                    } else if parts[1] == "snap" {
                        snap(panel)
                    } else if parts[1] == "popover" {
                        panel = panel.childWindows?.first(where: { $0.isVisible }) ?? panel
                    } else if parts[1] == "sheet" {
                        panel = panel.attachedSheet ?? panel
                        inSheet = panel.isSheet
                    } else if parts[1] == "click" {
                        clicks += 1
                        clickCount = -clickedAt.timeIntervalSinceNow < NSEvent.doubleClickInterval ? 2 : 1
                        clickedAt = .now
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { post(type, in: panel) }
                    } else if parts[1] == "down" || parts[1] == "up" {
                        pressed = parts[1] == "down"
                        post(pressed ? .leftMouseDown : .leftMouseUp, in: panel)
                    } else if parts[1].hasPrefix("scroll") {
                        await scroll(Double(parts[1].dropFirst(6)) ?? 0, in: panel)
                    } else if parts[1].hasPrefix("swipe") {
                        await swipe(Double(parts[1].dropFirst(5)) ?? 0, in: panel)
                    } else if parts[1].hasPrefix("key") {
                        press(String(parts[1].dropFirst(3)), in: panel)
                    } else {
                        let place = parts[1].split(separator: ",").compactMap { Double($0) }
                        if place.count >= 2 {
                            let frames = place.count > 2 ? Int(place[2] * 60) : 10
                            await glide(to: CGPoint(x: place[0], y: place[1]), over: frames, in: panel)
                        } else {
                            point = nil
                        }
                    }
                }
            }
        }

        private var snaps = 0

        /// `4:snap` draws the window into `<WholeDebugSnap>-<n>.png`, for when the screen can't be captured (locked).
        private func snap(_ window: NSWindow) {
            guard let prefix = UserDefaults.standard.string(forKey: "WholeDebugSnap"),
                let view = window.contentView?.superview ?? window.contentView,
                let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: "\(prefix)-\(snaps).png"))
            snaps += 1
        }

        /// `5:scroll3000` scrolls the list under the pointer that far down over two seconds, and logs what its frames
        /// cost the main thread: SwiftUI's layout and drawing, committed at every step.
        /// `4:swipe1500` sends the ruler under test a sideways trackpad swipe: 0.15 s at that speed (points a second), then
        /// its momentum, as the system does. Prints where the ruler was at each frame.
        private func swipe(_ speed: Double, in window: NSWindow) async {
            func find(_ view: NSView) -> DebugSwipeTarget? {
                (view as? DebugSwipeTarget) ?? view.subviews.lazy.compactMap(find).first
            }
            guard let target = window.contentView.flatMap(find) else { return NSLog("swipe: no ruler") }
            func send(_ points: Double, phase: Int64 = 0, momentum: Int64 = 0) {
                guard
                    let event = CGEvent(
                        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0,
                        wheel2: Int32(points.rounded()), wheel3: 0)
                else { return }
                event.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
                if let event = NSEvent(cgEvent: event) { target.debugSwipe(event) }
            }
            let began = ContinuousClock.now
            var (speed, path) = (speed, "")
            for frame in 0..<180 {
                let points = -speed / 60
                switch frame {
                case 0: send(points, phase: 1)
                case 1..<9: send(points, phase: 2)
                case 9: send(0, phase: 4)
                default:
                    if abs(points) >= 0.5 { send(points, momentum: frame == 10 ? 1 : 2) }
                    speed *= exp(-4.0 / 60)
                }
                path += String(
                    format: "%.0f:%.1f ", Double((ContinuousClock.now - began) / .milliseconds(1)), target.debugPosition
                )
                try? await Task.sleep(until: began + .milliseconds(1000 * (frame + 1) / 60), clock: .continuous)
            }
            fputs("SWIPE \(path)\n", stderr)
        }

        private func scroll(_ distance: Double, in window: NSWindow) async {
            guard let point, let root = window.contentView else { return }
            func find(_ view: NSView) -> NSScrollView? {
                for child in view.subviews.reversed() { if let found = find(child) { return found } }
                guard let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor else { return nil }
                let place = scroll.convert(scroll.bounds, to: nil)
                return place.contains(CGPoint(x: point.x, y: window.frame.height - point.y)) ? scroll : nil
            }
            guard let list = find(root) else { return NSLog("scroll: no list") }
            let steps = 120
            var costs: [Double] = []
            for _ in 0..<steps {
                let began = ContinuousClock.now
                var origin = list.contentView.bounds.origin
                origin.y += distance / Double(steps)
                list.contentView.scroll(to: origin)
                list.reflectScrolledClipView(list.contentView)
                window.layoutIfNeeded()
                window.displayIfNeeded()
                CATransaction.flush()
                costs.append(Double((ContinuousClock.now - began).components.attoseconds) / 1e15)
                try? await Task.sleep(until: began + .milliseconds(16), clock: .continuous)
            }
            costs.sort()
            let mean = costs.reduce(0, +) / Double(steps)
            fputs(
                String(
                    format: "SCROLL mean %.1f ms, p95 %.1f, worst %.1f, over 8 ms: %d, at %.0f\n", mean,
                    costs[steps * 95 / 100], costs[steps - 1], costs.filter { $0 > 8 }.count,
                    list.contentView.bounds.origin.y), stderr)
        }

        /// `3:170,240,0.6` takes that long over it, easing as a hand does.
        private func glide(to end: CGPoint, over frames: Int, in panel: NSWindow) async {
            guard let start = point else { return point = end }
            let began = ContinuousClock.now
            for frame in 1...frames {
                let time = CGFloat(frame) / CGFloat(frames)
                let share = frames > 10 ? time * time * (3 - 2 * time) : time
                point = CGPoint(x: start.x + (end.x - start.x) * share, y: start.y + (end.y - start.y) * share)
                if pressed { post(.leftMouseDragged, in: panel) }
                try? await Task.sleep(until: began + .milliseconds(16 * frame), clock: .continuous)
            }
        }

        /// `6:key125` presses that key code, `6:key51cmd` with ⌘.
        private func press(_ key: String, in panel: NSWindow) {
            let command = key.hasSuffix("cmd")
            guard let code = UInt16(command ? String(key.dropLast(3)) : key) else { return }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                // From a CGEvent, so it has the characters a real key gives.
                let source = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type == .keyDown)
                source?.flags = command ? .maskCommand : []
                let event = source.flatMap(NSEvent.init(cgEvent:))
                guard let event else { return }
                if type == .keyDown, panel.performKeyEquivalent(with: event) { return }
                panel.sendEvent(event)
            }
        }

        private func post(_ type: NSEvent.EventType, in panel: NSWindow) {
            guard let point else { return }
            let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: point.x, y: panel.frame.height - point.y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 0, clickCount: clickCount, pressure: 1)
            if let event { NSApp.postEvent(event, atStart: false) }
        }
    }

    /// The script's pointer drawn over the window, for a film of it (`-WholeDebugPointerShown YES`).
    struct DebugPointerShown: View {
        private static let on = UserDefaults.standard.bool(forKey: "WholeDebugPointerShown")
        @State private var down = false
        var inSheet = false

        var body: some View {
            let pointer = DebugPointer.shared
            if Self.on, pointer.inSheet == inSheet, let point = pointer.point {
                Image(nsImage: NSCursor.arrow.image)
                    .scaleEffect(down || pointer.pressed ? 0.8 : 1, anchor: .topLeading)
                    .animation(.easeOut(duration: 0.1), value: down || pointer.pressed)
                    .offset(x: point.x - NSCursor.arrow.hotSpot.x, y: point.y - NSCursor.arrow.hotSpot.y)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .onChange(of: pointer.clicks) {
                        down = true
                        Task {
                            try? await Task.sleep(for: .milliseconds(130))
                            down = false
                        }
                    }
            }
        }
    }

    private struct DebugPointed: ViewModifier {
        /// The pointer in the view, nil outside it.
        let moved: (CGPoint?) -> Void
        @State private var frame = CGRect.zero
        @State private var inside = false

        func body(content: Content) -> some View {
            content
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) {
                    frame = $0
                    report()
                }
                .onChange(of: DebugPointer.shared.point) { report() }
        }

        private func report() {
            let point = DebugPointer.shared.point.flatMap { frame.contains($0) ? $0 : nil }
            guard point != nil || inside else { return }
            inside = point != nil
            moved(point.map { CGPoint(x: $0.x - frame.minX, y: $0.y - frame.minY) })
        }
    }
#endif
