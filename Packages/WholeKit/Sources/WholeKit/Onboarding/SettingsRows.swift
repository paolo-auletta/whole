import CoreGraphics
import Foundation

/// Finds an app's switch in System Settings' Background App Activity from the text read in a picture of its window, so
/// the guide can ring it. Settings gives other apps no positions without Accessibility access, which Whole doesn't ask
/// for. By layout, not by words: Settings can be in any language.
public enum SettingsRows {
    /// The switch's size, and the distance from the window's right edge to its middle, on macOS 27.
    public static let switchSize = CGSize(width: 38, height: 18)
    static let switchInset: CGFloat = 48
    /// Rows scroll under the window's toolbar: one up there isn't in view.
    static let toolbar: CGFloat = 56
    /// The sidebar, which can name things too.
    static let sidebar: CGFloat = 230

    /// The switch's frame in a window of `size`, from the window's top-left corner; nil when `name`'s row isn't in view.
    ///
    /// `pieces` have Vision's boxes: normalized, from the bottom-left corner. Open at Login lists apps too, with their
    /// kind on the same line; a row with a switch has no text after its name.
    public static func switchFrame(of name: String, in pieces: [RecognizedPiece], size: CGSize) -> CGRect? {
        let wanted = [name.lowercased(), name.lowercased() + ".app"]
        let rows = pieces.filter { piece in
            wanted.contains(piece.text.trimmingCharacters(in: .whitespaces).lowercased())
                && piece.box.minX * size.width > sidebar
                && !pieces.contains { other in
                    other.box.minX > piece.box.maxX && abs(other.box.midY - piece.box.midY) < piece.box.height / 2
                }
        }
        guard let row = rows.min(by: { $0.box.midY < $1.box.midY }) else { return nil }
        let middle = CGPoint(x: size.width - switchInset, y: (1 - row.box.midY) * size.height)
        guard middle.y > toolbar, middle.y < size.height - switchSize.height else { return nil }
        return CGRect(
            x: middle.x - switchSize.width / 2, y: middle.y - switchSize.height / 2, width: switchSize.width,
            height: switchSize.height)
    }
}
