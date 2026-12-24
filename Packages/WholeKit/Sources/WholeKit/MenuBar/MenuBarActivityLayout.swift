import Foundation

/// A right-anchored row. Coordinates are relative to the trailing edge so neighboring extras stay put.
public struct MenuBarActivityLayout: Equatable, Sendable {
    public enum ID: Hashable, Sendable {
        case ring
        case symbol(MenuBarActivity.Kind, Int)
        case value(MenuBarActivity.Kind)
    }

    public struct Item: Identifiable, Equatable, Sendable {
        public let id: ID
        public let content: String
        public let width: CGFloat

        public init(id: ID, content: String, width: CGFloat) {
            self.id = id
            self.content = content
            self.width = width
        }
    }

    public struct Element: Identifiable, Equatable, Sendable {
        public var id: ID { item.id }
        public var item: Item
        public var x: CGFloat
        public var width: CGFloat
        public var scale: CGFloat = 1
        public var opacity: CGFloat = 1
        public var clipStart: CGFloat = 0
        public var clipEnd: CGFloat = 0
        public var ringOcclusion: Range<CGFloat>?
        public var visibleRanges: [Range<CGFloat>] {
            let end = max(clipStart, width - clipEnd)
            guard let ringOcclusion else { return [clipStart..<end] }
            return [
                clipStart..<max(clipStart, min(end, ringOcclusion.lowerBound)),
                min(end, max(clipStart, ringOcclusion.upperBound))..<end,
            ]
        }
        public var visibleWidth: CGFloat { visibleRanges.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
        public var drawingOpacity: CGFloat {
            let inkWidth = item.width * scale
            if visibleWidth + 0.001 >= inkWidth { return opacity }
            return min(opacity, 0.18 * visibleWidth / inkWidth)
        }
    }

    public let position: MenuBarActivitySettings.Position
    public private(set) var elements: [Element]
    public private(set) var width: CGFloat
    public var ring: Element { elements[0] }

    public init(
        ringWidth: CGFloat, chips: [[Item]], position: MenuBarActivitySettings.Position,
        ringGap: CGFloat, chipGap: CGFloat, partGap: CGFloat
    ) {
        self.position = position
        let visible = chips.map { $0.filter { $0.width > 0 } }.filter { !$0.isEmpty }
        let chipWidth =
            visible.flatMap { $0 }.reduce(0) { $0 + $1.width }
            + visible.reduce(0) { $0 + CGFloat($1.count - 1) * partGap }
            + CGFloat(max(0, visible.count - 1)) * chipGap
        let gap = visible.isEmpty ? 0 : ringGap
        width = ringWidth + (position == .hidden ? 0 : chipWidth + gap)
        let ringX = position == .right ? -ringWidth - chipWidth - gap : -ringWidth
        elements = [.init(item: .init(id: .ring, content: "", width: ringWidth), x: ringX, width: ringWidth)]
        var x = position == .left ? -ringWidth - gap - chipWidth : ringX + ringWidth + gap
        for chip in chips {
            var hasPart = false
            for item in chip {
                if position == .hidden || item.width == 0 {
                    elements.append(.init(item: item, x: position == .hidden ? ringX : x, width: 0, opacity: 0))
                } else {
                    if hasPart { x += partGap }
                    elements.append(.init(item: item, x: x, width: item.width))
                    x += item.width
                    hasPart = true
                }
            }
            if hasPart { x += chipGap }
        }
    }

    /// One critically damped step response, normalized to finish at the end of the animation window.
    public static func spring(_ time: CGFloat) -> CGFloat {
        let t = min(max(time, 0), 1)
        let end: CGFloat = 8
        func step(_ x: CGFloat) -> CGFloat { 1 - (1 + x) * exp(-x) }
        return step(end * t) / step(end)
    }

    public func interpolated(to target: Self, progress: CGFloat) -> Self {
        if progress >= 1 { return target }
        var result = target
        let from = Dictionary(uniqueKeysWithValues: elements.map { ($0.id, $0) })
        let to = Dictionary(uniqueKeysWithValues: target.elements.map { ($0.id, $0) })
        let ids = target.elements.map(\.id) + elements.map(\.id).filter { to[$0] == nil }
        let crosses = position != target.position && position != .hidden && target.position != .hidden
        let fadeLead: CGFloat = 0.12
        let changesVisibility = ids.contains {
            ((from[$0]?.width ?? 0) > 0) != ((to[$0]?.width ?? 0) > 0)
        }
        let movement =
            changesVisibility
            ? min(1, max(0, (progress - fadeLead) / (1 - 2 * fadeLead))) : progress
        result.width = width + (target.width - width) * movement
        result.elements = ids.compactMap { id in
            guard let item = to[id]?.item ?? from[id]?.item else { return nil }
            let start = from[id] ?? .init(item: item, x: ring.x, width: 0, scale: 0.8, opacity: 0)
            let end = to[id] ?? .init(item: item, x: target.ring.x, width: 0, scale: 0.8, opacity: 0)
            let collapsesIntoRing =
                position == .hidden || target.position == .hidden || from[id] == nil || to[id] == nil
            let a = start.width
            let b = end.width
            let reveal = a == 0 ? movement : 1 - movement
            // Fade before the slot closes and finish revealing the slot before restoring full ink.
            let alpha: CGFloat
            if a > 0 && b == 0 {
                alpha = start.opacity * max(0.18 * reveal, 1 - 0.82 * progress / fadeLead)
            } else if a == 0 && b > 0 {
                alpha = end.opacity * max(0.18 * reveal, 1 - 0.82 * (1 - progress) / fadeLead)
            } else {
                alpha = start.opacity + (end.opacity - start.opacity) * progress
            }
            let value: Bool
            if case .value = id { value = true } else { value = false }
            let width =
                if collapsesIntoRing && value && min(a, b) == 0 { max(a, b) * reveal * reveal } else {
                    a + (b - a) * movement
                }
            let startScale = collapsesIntoRing && a == 0 ? 0.8 : start.scale
            let endScale = collapsesIntoRing && b == 0 ? 0.8 : end.scale
            let scale = startScale + (endScale - startScale) * movement
            return Element(
                item: b > 0 ? end.item : start.item,
                x: start.x + (end.x - start.x) * movement, width: width,
                scale: scale, opacity: alpha,
                clipStart: start.clipStart * (1 - progress), clipEnd: start.clipEnd * (1 - progress))
        }
        if position == .hidden || target.position == .hidden {
            let side = target.position == .hidden ? position : target.position
            let ring = result.ring
            for index in result.elements.indices.dropFirst() {
                let element = result.elements[index]
                if side == .left {
                    result.elements[index].clipEnd = min(element.width, max(0, element.x + element.width - ring.x))
                } else {
                    result.elements[index].clipStart = min(element.width, max(0, ring.x + ring.width - element.x))
                }
            }
        }
        let ring = result.ring
        for index in result.elements.indices.dropFirst() {
            let element = result.elements[index]
            let gap = max(ring.x - element.x - element.width, element.x - ring.x - ring.width)
            if crosses {
                let clearance = min(1, max(0, gap / 4))
                result.elements[index].opacity *= 0.35 + 0.65 * clearance
            }
            if gap < 0 {
                result.elements[index].ringOcclusion = (ring.x - element.x)..<(ring.x + ring.width - element.x)
            }
        }
        return result
    }
}
