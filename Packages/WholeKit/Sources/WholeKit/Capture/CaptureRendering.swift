import Foundation

extension CaptureDocument {
    public var text: String { blocks.map(Self.text).joined(separator: "\n\n") }
    public var markdown: String {
        var result = ""
        var previousList = false
        for block in blocks {
            let list: Bool = {
                if case .list = block { return true }; return false
            }()
            if !result.isEmpty { result += previousList && list ? "\n\n<!-- -->\n\n" : "\n\n" }
            result += Self.markdown(block)
            previousList = list
        }
        return result
    }
    public var html: String { "<meta charset=\"utf-8\">\n" + blocks.map(Self.html).joined(separator: "\n") }

    private static func text(_ block: Block) -> String {
        switch block {
        case .paragraph(let text), .heading(_, let text): return text
        case .code(let text): return text
        case .list(let list): return text(list, indent: "")
        case .table(let rows): return rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
        }
    }

    private static func text(_ list: CaptureList, indent: String) -> String {
        list.items.map { item in
            let marker = item.marker.trimmingCharacters(in: .whitespacesAndNewlines)
            let continuation = indent + "  "
            let content = item.text.components(separatedBy: "\n\n").map {
                $0.replacingOccurrences(of: "\n", with: "\n" + continuation)
            }.joined(separator: "\n\n" + continuation)
            let line = indent + (marker.isEmpty ? "" : marker + " ") + content
            if !item.continuation.isEmpty {
                let blocks = item.continuation.map { block in
                    Self.text(block).components(separatedBy: "\n").map { $0.isEmpty ? "" : continuation + $0 }.joined(
                        separator: "\n")
                }
                return ([line] + blocks).joined(separator: "\n\n")
            }
            return ([line] + item.children.map { text($0, indent: indent + "  ") }).joined(separator: "\n")
        }.joined(separator: "\n")
    }

    private static func markdown(_ block: Block) -> String {
        switch block {
        case .paragraph(let text): return markdownLines(text)
        case .heading(let level, let text):
            // An ATX heading is one line: a kept break would turn a two-line heading's second line into body text.
            return renderMarkdownHeading(text, level: level)
        case .code(let text):
            // The fence has to be longer than any run of backticks in the code.
            let run = text.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
            let fence = String(repeating: "`", count: max(3, run + 1))
            return fence + "\n" + text + "\n" + fence
        case .list(let list): return markdown(list, indent: "")
        case .table(let rows):
            guard let header = rows.first, !header.isEmpty else { return "" }
            func row(_ cells: [String]) -> String {
                "| " + cells.map { renderMarkdownTableCell($0) }.joined(separator: " | ") + " |"
            }
            return
                ([row(header), "| " + header.map { _ in "---" }.joined(separator: " | ") + " |"]
                + rows.dropFirst().map(row)).joined(separator: "\n")
        }
    }

    private static func markdown(_ list: CaptureList, indent: String) -> String {
        list.items.enumerated().map { index, item in
            let marker = list.ordered ? "\(list.startNumber + index). " : "- "
            // CommonMark requires children to align with the parent's content. Bullets use two spaces; ordered
            // markers require three (or more for multi-digit numbers) to remain nested in actual Markdown parsers.
            let childIndent = indent + String(repeating: " ", count: marker.count)
            let line = indent + marker + markdownLines(item.text, indent: childIndent, listItem: true)
            if !item.continuation.isEmpty {
                let blocks = item.continuation.map { block -> String in
                    switch block {
                    case .paragraph(let text): return childIndent + markdownLines(text, indent: childIndent)
                    case .list(let list): return markdown(list, indent: childIndent)
                    default:
                        return Self.markdown(block).components(separatedBy: "\n").map {
                            $0.isEmpty ? "" : childIndent + $0
                        }.joined(
                            separator: "\n")
                    }
                }
                return ([line] + blocks).joined(separator: "\n\n")
            }
            return
                ([line]
                + item.children.enumerated().map { index, child in
                    // A nested ordered list starting above 1 cannot interrupt its parent's paragraph in CommonMark.
                    let separation =
                        index > 0
                        ? "\n" + childIndent + "<!-- -->\n\n"
                        : child.ordered && child.startNumber != 1 ? "\n" : ""
                    return separation + markdown(child, indent: childIndent)
                }).joined(separator: "\n")
        }.joined(separator: "\n")
    }

    private static func html(_ block: Block) -> String {
        switch block {
        case .paragraph(let text): return "<p>\(htmlLines(text))</p>"
        case .heading(let level, let text):
            let level = max(1, min(3, level))
            return "<h\(level)>\(escapeHTML(text))</h\(level)>"
        case .code(let text): return "<pre><code>\(escapeHTML(text))</code></pre>"
        case .list(let list): return html(list)
        case .table(let rows):
            guard let header = rows.first else { return "" }
            func row(_ cells: [String], tag: String) -> String {
                "<tr>" + cells.map { "<\(tag)>\(escapeHTML($0))</\(tag)>" }.joined() + "</tr>"
            }
            return "<table><thead>" + row(header, tag: "th") + "</thead><tbody>"
                + rows.dropFirst().map { row($0, tag: "td") }.joined() + "</tbody></table>"
        }
    }

    private static func html(_ list: CaptureList) -> String {
        let tag = list.ordered ? "ol" : "ul"
        let start = list.ordered && list.startNumber != 1 ? " start=\"\(list.startNumber)\"" : ""
        return "<\(tag)\(start)>"
            + list.items.map { item in
                let paragraphs = item.text.components(separatedBy: "\n\n")
                let content =
                    paragraphs.count == 1
                    ? htmlLines(item.text)
                    : paragraphs.map { "<p>\(htmlLines($0))</p>" }.joined()
                let continuation =
                    item.continuation.isEmpty ? item.children.map(html).joined() : item.continuation.map(html).joined()
                return "<li>" + content + continuation + "</li>"
            }.joined() + "</\(tag)>"
    }

    private static func markdownLines(_ text: String, indent: String = "", listItem: Bool = false) -> String {
        text.components(separatedBy: "\n\n").enumerated().map { paragraphIndex, paragraph in
            renderMarkdownParagraph(paragraph, indent: indent, listItem: listItem && paragraphIndex == 0)
        }.joined(separator: "\n\n" + indent)
    }

    private static func htmlLines(_ text: String) -> String {
        escapeHTML(text).replacingOccurrences(of: "\n", with: "<br>")
    }

    static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

extension CaptureDocument.CaptureList {
    var startNumber: Int {
        guard ordered, let marker = items.first?.marker,
            let range = marker.range(of: #"^\s*\(?(\d{1,9})[.)．）、]"#, options: .regularExpression)
        else { return 1 }
        let digits = marker[range].filter(\.isNumber)
        return Int(digits) ?? 1
    }
}
