import CoreGraphics
import Foundation
import Testing

@testable import WholeKit

@Suite struct CaptureListReconciliationTests {
    private func box(_ top: CGFloat, x: CGFloat = 0.1) -> CGRect {
        CGRect(x: x, y: top - 0.02, width: 0.5, height: 0.02)
    }

    @Test func markerIsStrippedOnlyWhenItLeadsTheText() {
        #expect(CaptureDocumentInput.strippingMarker("• ", from: "• Parent item") == "Parent item")
        #expect(CaptureDocumentInput.strippingMarker("1.", from: "1. Install") == "Install")
        #expect(CaptureDocumentInput.strippingMarker("-", from: "--timeout") == "--timeout")
        #expect(CaptureDocumentInput.strippingMarker("•", from: "Parent") == "Parent")
        #expect(CaptureDocumentInput.strippingMarker("", from: "• Parent") == "• Parent")
    }

    /// Vision's native nested list: the parent's own line keeps its marker, and its text (rebuilt from that
    /// line) must not, or marker validation drops the parent and orphans its children.
    @Test func nativeNestedParentKeepsItsChildren() {
        let parentBox = box(0.9)
        let childBox = box(0.85, x: 0.15)
        let parentText = CaptureDocumentInput.strippingMarker("•", from: "• Travel documents")
        let items: [CaptureDocumentInput.Item] = [
            .init(
                text: parentText, marker: "•", kind: .unordered, box: parentBox, depth: 0,
                line: .init(text: "• Travel documents", box: parentBox)),
            .init(
                text: "Passport", marker: "◦", kind: .unordered, box: childBox, depth: 1,
                line: .init(text: "◦ Passport", box: childBox), transcript: "◦ Passport"),
        ]
        let doc = CaptureDocument(
            .init(
                paragraphs: [
                    .init(lines: [.init(text: "• Travel documents", box: parentBox)], box: parentBox),
                    .init(lines: [.init(text: "◦ Passport", box: childBox)], box: childBox),
                ],
                lists: [.init(items: items, box: parentBox.union(childBox))]))
        #expect(doc.markdown == "- Travel documents\n  - Passport")
    }

    /// A list whose first surviving item is deeper than a later one keeps every item.
    @Test func leadingDeeperItemDoesNotDropLaterSiblings() {
        let items: [CaptureDocumentInput.Item] = [
            .init(text: "Orphan child", marker: "•", kind: .unordered, box: box(0.9, x: 0.15), depth: 1),
            .init(text: "Parent", marker: "•", kind: .unordered, box: box(0.85), depth: 0),
            .init(text: "Child", marker: "•", kind: .unordered, box: box(0.8, x: 0.15), depth: 1),
        ]
        let doc = CaptureDocument(.init(lists: [.init(items: items, box: box(0.9).union(box(0.8)))]))
        #expect(doc.markdown == "- Orphan child\n- Parent\n  - Child")
    }

    @Test func twoLineHeadingStaysOneMarkdownHeading() {
        let doc = CaptureDocument(blocks: [.heading(level: 1, text: "Getting Started\nwith Whole")])
        #expect(doc.markdown == "# Getting Started with Whole")
    }
}
