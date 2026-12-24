import SwiftUI
import WholeKit

/// The popover's disk drawer, under the disk (docs/design/README.md, "Disk drawer"): the last scan's largest folders,
/// from the app's one `DiskAnalyzerModel`, so a scan started here or in the window shows in both.
///
/// The caches Quick Clean would clear come first, under the disk (`StatusPanelView`). Under them, a line says what the list shows, with the action on its right, laid out as a footer (`PanelFooter`):
/// - **Done:** `Scanned 2 h ago` and **Rescan** (⌘D), then the disk's five largest folders as compact `SizeRow`s (the
///   root's, with the path to the home folder opened: `Library`, `private`, `System`, …;
///   `DiskBrowser.largestFolders`), on the same columns as the panel's other lists: a click opens the window's Disk
///   section at that folder.
/// - **No scan yet** (or one stopped or failed before any finished): that line and **Scan Macintosh HD** (⌘D).
/// - **Failed or stopped rescan:** label the previous scan with its time above the retained rows.
/// - **Scanning:** `Scanning now…` and **Stop** (⌘.), in Rescan's place. The progress is the disk section above
///   (`DiskSection.Scan`: `38.4 GB analyzed`, its bar, its counts), not a bar of its own. The last scan's rows stay
///   under it, dimmed (`WholeOpacity.dimmed`) and disabled, until the new one finishes; a stop or a failure keeps
///   them. The extra timestamp appears only when a previous result needs a label.
///
/// The list reads nothing and keeps no timer: the age is worked out when the drawer opens and when a scan finishes.
struct DiskDrawer: View {
    let disk: DiskAnalyzerModel
    /// False when `PopoverView` binds `⌘D` globally so the button shows its keycaps without a duplicate binding.
    var bindsScanShortcut = true
    /// A row was clicked: the window should open on that folder of the scan (`DiskAnalyzerModel.reveal`).
    let open: (Int) -> Void

    /// When the age was worked out: as the drawer opens (it's built then), and again when a scan finishes.
    @State private var now = Date.now

    /// Uses ⌘. (matching File ▸ Stop Scan and Network) so Escape stays dedicated to closing the popover.
    static let stop = KeyboardShortcut(".", modifiers: .command)

    var body: some View {
        let running = disk.isRunning
        let hasRows = disk.hasScan && !disk.largest.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            PanelFooter(bottom: hasRows ? PanelGrid.surface : PanelGrid.sectionPadding) {
                status(running: running)
            } action: {
                if running {
                    ShortcutButton("Stop", shortcut: Self.stop) { disk.stop() }
                } else {
                    ShortcutButton(
                        disk.hasScan ? "Rescan" : DiskScanRoot.action, shortcut: DiskAnalyzerModel.scanShortcut,
                        bindsShortcut: bindsScanShortcut
                    ) {
                        disk.start()
                    }
                }
            }
            if hasRows {
                rows
                    .opacity(running ? WholeOpacity.dimmed : 1)
                    .wholeAnimation(WholeMotion.dim, value: running)
                    .disabled(running)
                    .accessibilityHidden(running)
            }
        }
        .onChange(of: disk.summary?.scannedAt) { now = .now }
    }

    @ViewBuilder private func status(running: Bool) -> some View {
        // While a scan runs, the disk section above is its progress: this line only says one is running.
        if running {
            Text("Scanning now…").font(WholeType.label)
        } else if disk.hasScan, let summary = disk.summary {
            if isFailure || disk.phase == .cancelled {
                VStack(alignment: .leading, spacing: WholeMetrics.dotGap) {
                    Text(isFailure ? "Scan failed" : "Scan stopped")
                        .font(WholeType.label)
                        .foregroundStyle(isFailure ? WholeColors.errorText : Color.secondary)
                    Text("Previous scan \(DiskScanTime.short(summary.scannedAt))")
                        .font(WholeType.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Scanned \(DiskFormat.age(of: summary.scannedAt, now: now))")
                    .font(WholeType.label)
                    .monospacedDigit()
                    .fixedSize()
            }
        } else {
            Text(idleStatus)
                .font(WholeType.label)
                .foregroundStyle(isFailure ? WholeColors.errorText : Color.secondary)
        }
    }

    private var isFailure: Bool {
        if case .failed = disk.phase { return true }
        return false
    }

    private var idleStatus: String {
        switch disk.phase {
        case .cancelled: "Scan stopped"
        case .failed: "Couldn’t scan"
        default: "No scan yet"
        }
    }

    /// The disk's largest folders, their segments against the biggest of them, as in the window. Every row opens the
    /// window (its hover highlight says it's a button, as a menu item's does), on the popover's list columns
    /// (`PanelGrid`): no chevron slot, so its bars and sizes sit where the Monitor's and the Network's apps put theirs.
    private var rows: some View {
        let biggest = disk.largest.first { !$0.listingFailed }?.allocatedBytes ?? 0
        return VStack(spacing: WholeMetrics.rowGap) {
            ForEach(disk.largest) { row in
                Button {
                    open(row.id)
                } label: {
                    SizeRow(
                        icon: .file(URL(filePath: row.path)), name: row.name, note: row.note,
                        noteIsError: row.listingFailed, share: row.share(of: biggest), size: row.sizeText,
                        mix: row.categories, density: .compact, reservesSlot: false)
                }
                .buttonStyle(.still)
                .diskReference(row.path, folder: true)
                .contextMenu {
                    DiskItemMenu(disk: disk, path: row.path, inWindow: false, open: { open(row.id) })
                }
                .accessibilityLabel([row.name, row.note, row.sizeText].compactMap(\.self).joined(separator: ", "))
                .accessibilityHint("Shows it in Whole’s window")
            }
        }
        .padding(.horizontal, PanelGrid.surface)
        .padding(.bottom, PanelGrid.surface)
    }
}
