import ArgumentParser
import Darwin
import Foundation
import WholeKit

/// `whole disk` reads the app's last finished scan; `analyze` scans now.
struct DiskCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "disk",
        abstract: "Show the app's last finished disk scan without scanning again.",
        discussion: """
            Starts Whole in the background if needed. Read-only: reads the saved overview, never the folder tree.
            The figures may be old. Run `whole disk analyze [path]` for fresh numbers; a home scan can take minutes.
            A protected folder appears among the largest folders only as its total; nothing inside it is listed.

            OUTPUT (--json)
              data.sampledAt                  When this snapshot was read, RFC 3339 UTC
              data.scanning                   Whether a scan is running in the app now
              data.state                      "available", "none", or "legacy" (no overview)
              data.last                       Last finished scan, or null
              data.last.root                  Absolute scan root
              data.last.scannedWholeDisk      Whether it covered the whole volume
              data.last.scannedAt, finishedAt  Start and derived finish time, RFC 3339 UTC
              data.last.durationMs            Scan duration in milliseconds
              data.last.categories            Allocated bytes by category, nonzero only
              data.last.largest[]              The app's top folders (5): path, allocatedBytes,
                                              complete (false means a lower bound)
              data.last.volume                 totalBytes, availableBytes, purgeableBytes
                                              as the scan read them; null if unavailable
              data.last.summary                refusedFolders, failedReads, iCloudOnlyFiles,
                                              iCloudOnlyBytes, iCloudOnlyFolders, hiddenBytes

            No saved overview: last is null. Open the app's Disk section or run `whole disk analyze`.
            Errors: timeout if reading stalls, internal if the saved file is unreadable or corrupt,
            path-unreadable if its root can't be shared, reply-too-large if it exceeds the reply limit.

            EXAMPLES
              whole disk
              whole disk --json
            """,
        subcommands: [DiskAnalyzeCommand.self, DiskRescanCommand.self]
    )

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let data = try await AppLink(context: context, flavor: flavor).request(DiskStatusService.method)
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do {
                return DiskStatusText.render(
                    try WholeJSON.decode(DiskStatus.self, from: data), appName: flavor.displayName)
            } catch {
                throw WholeError(.internal, "Couldn't read the app's saved disk overview.")
            }
        }
    }
}

struct DiskRescanCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "rescan",
        abstract: "Refresh Whole’s Disk view in the background after a cleanup.",
        discussion: "Returns immediately. Check whole disk --json for scanning and the last finished scan date."
    )

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let data = try await AppLink(context: context, flavor: flavor).request(DiskRescanService.method)
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            guard case .object(let payload) = data, case .string(let state) = payload["state"] else {
                throw WholeError(.internal, "Couldn’t read the disk refresh status.")
            }
            switch state {
            case "started": return "Disk refresh started.\n"
            case "queued": return "Disk refresh queued.\n"
            default: return "Disk refresh unavailable.\n"
            }
        }
    }
}

/// `whole disk analyze`: a folder's subfolders by allocated size, scanned now.
struct DiskAnalyzeCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "analyze",
        abstract: "Show a folder's subfolders by size on disk, biggest first.",
        discussion: """
            Starts Whole in the background if needed. Read-only: nothing is moved, changed or downloaded from
            iCloud. Without --from, scans the folder now, which can take minutes for a whole home folder; the command waits
            for it (no time limit) and shows progress on stderr when that's a terminal. Ctrl-C stops the scan.

            Folders macOS protects (Desktop, Documents, Downloads, Mail, Messages, Safari, other apps'
            containers, iCloud Drive, Photos libraries, Time Machine backups, network and removable
            volumes, ...) show one total size and nothing inside them, with or without Full Disk Access.
            A path inside one shows that folder's total instead. Their contents are shown only in the
            Whole app. Without Full Disk Access a protected folder may be marked not readable: its size is
            then unknown, not zero.

            OUTPUT (--json)
              data.root                        The folder scanned (inside a protected
                                               folder: that folder)
              data.root.name, .path            Its name and absolute path
              data.root.allocatedBytes         Bytes allocated on disk below it, hard
                                               links once
              data.root.protected              true for a protected folder: only its
                                               size (and complete, unreadable,
                                               reclaimableBytes) is listed
              data.root.files                  Files below it
              data.root.complete               false if a folder below couldn't be read.
                                               On a protected folder, false only when
                                               it couldn't be read at all (size unknown)
              data.root.unreadable             true (else omitted) when the folder itself
                                               couldn't be listed: its size is unknown,
                                               not zero
              data.root.reclaimableBytes       With --reclaimable: about what deleting
                                               it would free; null if unknown
              data.root.categories             Bytes by category (apps, documents,
                                               media, developer, system, other; only
                                               those with bytes). Not on a protected
                                               folder
              data.root.children[]             Subfolders, the same shape, biggest
                                               first, to --depth levels
              data.root.omittedChildren        Direct subfolders omitted by --top,
                                               present only when it limits the list
              data.depth                       Levels listed
              data.scannedAt, data.durationMs  When the scan started, how long it took
              data.files, data.folders         Counted by the scan
              data.refusedFolders              Folders Whole wasn't allowed to read
              data.failedReads                 Folders and entries it couldn't read
              data.iCloudOnlyFiles             iCloud-only files, not downloaded, and
              data.iCloudOnlyBytes             their size (not in allocatedBytes)
              data.iCloudOnlyFolders           iCloud-only folders, never listed
              data.otherVolumes                Other volumes inside, not entered
              data.volume                      Only for a volume's mount point (/):
                                               totalBytes, usedBytes, hiddenBytes

            EXAMPLES
              whole disk analyze
              whole disk analyze ~/Library --depth 2 --json
              whole disk analyze ~/Library --top 5 --json
            """
    )

    @Argument(help: "The folder to analyze. Defaults to your home folder.")
    var path: String?

    @Option(help: "Levels of subfolders to list, 0 to \(DiskAnalyzeService.maxDepth).")
    var depth = DiskAnalyzeService.defaultDepth

    @Option(help: "Largest subfolders to list per parent (1 to \(DiskAnalyzeService.topRange.upperBound)).")
    var top: Int?

    @Flag(help: "Keep one bounded scan in memory for five minutes for --from.")
    var keep = false

    @Option(help: "Read this scan ID without rescanning. Supply the original path or a subfolder.")
    var from: String?

    @Flag(help: "Also show about what deleting each listed folder would free. Scans each one again.")
    var reclaimable = false

    @OptionGroup var output: OutputOptions

    func validate() throws {
        if let from, UUID(uuidString: from) == nil || keep || path == nil {
            throw ValidationError("--from requires a scan UUID and folder and cannot be combined with --keep.")
        }
        if reclaimable && (keep || from != nil) {
            throw ValidationError("--reclaimable requires a fresh scan without --keep.")
        }
        guard (0...DiskAnalyzeService.maxDepth).contains(depth) else {
            throw ValidationError("--depth must be from 0 to \(DiskAnalyzeService.maxDepth).")
        }
        if let top, !DiskAnalyzeService.topRange.contains(top) {
            throw ValidationError("--top must be from 1 to \(DiskAnalyzeService.topRange.upperBound).")
        }
    }

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        var parameters = DiskAnalyzeService.Parameters(
            path: try Self.absolutePath(path, context: context), depth: depth, reclaimable: reclaimable, top: top)
        parameters.keep = keep
        parameters.scanID = from
        var onProgress: (@Sendable (JSONValue) -> Void)?
        if let statusLine = context.statusLine {
            onProgress = { data in
                guard let progress = try? WholeJSON.decode(DiskAnalyzeProgress.self, from: data) else { return }
                statusLine(DiskAnalyzeText.progress(progress))
            }
        }
        defer { context.statusLine?("") }
        let data = try await AppLink(context: context, flavor: flavor).request(
            from == nil ? DiskAnalyzeService.method : DiskAnalyzeService.reuseMethod, params: parameters.json,
            waitsForever: true, onProgress: onProgress)
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do {
                return DiskAnalyzeText.render(
                    try WholeJSON.decode(DiskAnalysis.self, from: data), appName: flavor.displayName)
            } catch {
                throw WholeError(.internal, "Couldn't read the app's disk analysis: \(error)")
            }
        }
    }

    /// The path the app scans: absolute, with `~` expanded; `..` and symlinks are left for the app to walk. Checked
    /// by bytes: a name may start with a combining mark, which `Character`s would join to the slash before it.
    static func absolutePath(_ argument: String?, context: CLIContext) throws(WholeError) -> String {
        let slash = UInt8(ascii: "/")
        guard let argument else {
            guard let home = context.homeDirectory else { throw CLIErrors.noHomeDirectory }
            return home
        }
        let bytes = Array(argument.utf8)
        if bytes == [UInt8(ascii: "~")] || bytes.starts(with: [UInt8(ascii: "~"), slash]) {
            guard let home = context.homeDirectory else { throw CLIErrors.noHomeDirectory }
            return home + String(decoding: bytes.dropFirst(), as: UTF8.self)
        }
        if bytes.first == slash { return argument }
        guard !bytes.isEmpty else { throw CLIErrors.usage("The path is empty.") }
        guard let current = context.currentDirectory else {
            throw WholeError(.internal, "Couldn't find the current directory.")
        }
        return (current.utf8.last == slash ? current : current + "/") + argument
    }
}

/// Human output for `whole disk analyze`. No color.
enum DiskAnalyzeText {
    /// `appName` is the app's display name for the build (`Whole` or `Whole Dev`).
    static func render(_ analysis: DiskAnalysis, appName: String = Flavor.release.displayName) -> String {
        var rows: [(size: String, label: String)] = []
        var anyProtected = false
        func visit(_ item: DiskAnalysis.Item, level: Int) {
            var label = String(repeating: "  ", count: level) + printable(level == 0 ? item.path : item.name)
            var notes: [String] = []
            // Couldn't be read at all: its size is unknown, not zero. An app that predates `unreadable` marks a
            // protected root it couldn't read with `complete: false` alone.
            let unreadable = item.unreadable || (item.isProtected && item.complete == false)
            if item.isProtected {
                anyProtected = true
                notes.append(unreadable ? "protected, not readable" : "protected")
            } else if unreadable {
                notes.append("not readable")
            } else if item.complete == false {
                notes.append("incomplete")
            }
            if let reclaimable = item.reclaimableBytes {
                notes.append(reclaimable.map { "\(TextRow.diskBytes($0)) reclaimable" } ?? "reclaimable unknown")
            }
            if let omitted = item.omittedChildren {
                notes.append("\(count(omitted)) more \(omitted == 1 ? "subfolder" : "subfolders") omitted")
            }
            if !notes.isEmpty { label += "  (" + notes.joined(separator: ", ") + ")" }
            // What was counted before a listing failed is a lower bound; nothing counted is unknown, never "0 B".
            let size = unreadable && item.allocatedBytes == 0 ? "?" : TextRow.diskBytes(item.allocatedBytes)
            rows.append((size, label))
            item.children?.forEach { visit($0, level: level + 1) }
        }
        visit(analysis.root, level: 0)
        let width = rows.map(\.size.count).max() ?? 0
        var lines = rows.map { String(repeating: " ", count: width - $0.size.count) + $0.size + "  " + $0.label }

        lines.append("")
        if let id = analysis.scanID, let root = analysis.scanRoot {
            lines.append(
                "Scan \(printable(id)) at \(analysis.scannedAt) for \(printable(root)). Counts below cover that full scan."
            )
        }
        lines.append(
            "\(count(analysis.files)) files in \(count(analysis.folders)) folders, scanned in "
                + duration(milliseconds: analysis.durationMs) + ".")
        if let categories = analysis.root.categories, !categories.isEmpty {
            lines.append("By category: " + Self.categories(categories) + ".")
        }
        if analysis.refusedFolders > 0 {
            lines.append(
                "\(count(analysis.refusedFolders)) folders couldn't be read: \(appName) isn't allowed to. Full Disk Access "
                    + "includes most of them.")
        }
        if analysis.failedReads > 0 {
            lines.append("\(count(analysis.failedReads)) folders or files couldn't be read for another reason.")
        }
        if analysis.iCloudOnlyFiles > 0 || analysis.iCloudOnlyFolders > 0 {
            lines.append(
                "iCloud-only, not downloaded and not counted: \(count(analysis.iCloudOnlyFiles)) files "
                    + "(\(TextRow.diskBytes(analysis.iCloudOnlyBytes))) and \(count(analysis.iCloudOnlyFolders)) "
                    + "folders.")
        }
        if let volume = analysis.volume {
            lines.append(
                "Hidden space: \(TextRow.diskBytes(volume.hiddenBytes)) used on the volume but not found by the scan "
                    + "(\(TextRow.diskBytes(volume.usedBytes)) used of \(TextRow.diskBytes(volume.totalBytes))).")
        }
        if anyProtected {
            lines.append("Protected folders show one total. Only the \(appName) app shows what's inside them.")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// `Developer 62.1 GB, System 40.0 GB`: largest first (by name on a tie), a category this build doesn't know by its
    /// key.
    static func categories(_ categories: [String: UInt64]) -> String {
        categories.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { "\(DiskCategory(rawValue: $0.key)?.name ?? printable($0.key)) \(TextRow.diskBytes($0.value))" }
            .joined(separator: ", ")
    }

    static func progress(_ progress: DiskAnalyzeProgress) -> String {
        let phase =
            switch progress.phase {
            case .waiting: "Waiting for another analysis to finish…"
            case .scanning: "Scanning…"
            case .summarizing: "Adding up…"
            case .reclaimable: "Measuring reclaimable space…"
            }
        guard progress.phase != .waiting else { return phase }
        var text = "\(phase) \(count(progress.entries)) items, \(TextRow.diskBytes(progress.allocatedBytes))"
        if let path = progress.currentPath { text += "  " + printable(path) }
        return text
    }

    /// `text` safe to print on a terminal: control characters (a newline that would forge a row, an escape that
    /// would restyle it) and bidirectional overrides are shown as `\u{…}` escapes. JSON keeps the names as they are.
    static func printable(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            let isBidiControl = (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
            if scalar.properties.generalCategory == .control || isBidiControl {
                result += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// `1234567` as `1,234,567`, the same in every locale.
    static func count(_ value: Int) -> String { DiskFormat.count(value) }

    static func duration(milliseconds: Int) -> String { DiskFormat.duration(milliseconds: milliseconds) }
}

/// The live status line on stderr: each call replaces the line before; an empty string clears it.
enum TerminalStatusLine {
    @Sendable static func show(_ text: String) {
        _ = clearsOnInterrupt
        var size = winsize()
        let columns = ioctl(STDERR_FILENO, TIOCGWINSZ, &size) == 0 && size.ws_col > 0 ? Int(size.ws_col) : 80
        let line = Array(("\r\u{1B}[K" + fit(text, width: columns - 1)).utf8)
        _ = line.withUnsafeBytes { write(STDERR_FILENO, $0.baseAddress, $0.count) }
    }

    /// Ctrl-C ends the process before any `defer` runs: the handler clears the line, then lets the signal kill it.
    private static let clearsOnInterrupt: Void = {
        signal(SIGINT) { signalNumber in
            let clear: StaticString = "\r\u{1B}[K"  // Constant bytes: nothing allocated in the handler.
            _ = write(STDERR_FILENO, clear.utf8Start, clear.utf8CodeUnitCount)
            signal(signalNumber, SIG_DFL)
            raise(signalNumber)
        }
    }()

    /// `text` cut in the middle to `width` terminal columns, so a long path keeps its start and its end. A line wider
    /// than the terminal would wrap, and the next update would clear only its last row.
    static func fit(_ text: String, width: Int) -> String {
        guard columns(text) > width, width > 1 else { return text }
        let headWidth = (width - 1) / 2
        var head = ""
        var used = 0
        for character in text {
            let next = columns(character)
            if used + next > headWidth { break }
            head.append(character)
            used += next
        }
        var tail: [Character] = []
        used = 0
        for character in text.reversed() {
            let next = columns(character)
            if used + next > width - 1 - headWidth { break }
            tail.append(character)
            used += next
        }
        return head + "…" + String(tail.reversed())
    }

    /// Terminal columns `text` takes: 2 for each wide character (CJK, Hangul, fullwidth forms, emoji), 1 otherwise.
    static func columns(_ text: String) -> Int { text.reduce(0) { $0 + columns($1) } }

    private static func columns(_ character: Character) -> Int {
        guard let scalar = character.unicodeScalars.first else { return 0 }
        if scalar.properties.isEmojiPresentation || character.unicodeScalars.contains(where: { $0.value == 0xFE0F }) {
            return 2
        }
        let wide: [ClosedRange<UInt32>] = [
            0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA000...0xA4CF,
            0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x20000...0x3FFFD,
        ]
        return wide.contains(where: { $0.contains(scalar.value) }) ? 2 : 1
    }
}
