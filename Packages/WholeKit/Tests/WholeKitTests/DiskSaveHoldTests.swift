import Darwin
import Foundation
import Testing
import WholeTestSupport

@testable import WholeKit

/// `DiskSaveHold` driven as the app's disk model drives it: a scan that finished while a cleanup run was on, the run's
/// report, its reconciliation (`DiskScanResult.afterCleaning`) and the quit that waits for them, over a hand-made
/// snapshot of `/` whose folders lead to a fresh temp directory.
@Suite @MainActor struct DiskSaveHoldTests {
    private let dir = TempDir()
    private var base: String {
        let resolved = realpath(dir.path, nil)!
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// What the disk model does, without its views: the shown scan, what it saved, and a barrier in its reconciliation.
    @MainActor private final class Model {
        let hold = DiskSaveHold()
        var shown: DiskScanResult?
        var saved: [DiskScanResult] = []
        let barrier = Gate()

        func scanFinished(_ result: DiskScanResult, runActive: Bool) {
            shown = result
            hold.scanFinished(overlapping: false, runActive: runActive)
            save()
        }

        func cleanRunEnded(_ removed: [CleanTarget.File]) {
            if let shown, !removed.isEmpty {
                hold.reconciling(true)
                Task {
                    await barrier.wait()
                    self.shown = await shown.afterCleaning(removed)
                    if hold.reconciled() { save() }
                    hold.reconciling(false)
                }
            }
            if hold.runEnded() { save() }
        }

        func save() {
            guard !hold.isHeld, let shown else { return }
            saved.append(shown)
        }
    }

    /// `/` down to `base`, with these folders of 1000 bytes and one file each under it.
    private func snapshot(_ below: [String]) -> DiskScanResult {
        var rows = [DiskFolder(name: "/", parent: nil)]
        func add(_ name: String, under parent: Int) {
            rows.append(DiskFolder(name: name, parent: parent))
            rows[parent].children.append(rows.count - 1)
        }
        for name in base.split(separator: "/").map(String.init) { add(name, under: rows.count - 1) }
        let top = rows.count - 1
        for name in below {
            add(name, under: top)
            var next: Int? = rows.count - 1
            while let i = next {
                rows[i].allocatedBytes += 1000
                rows[i].files += 1
                next = rows[i].parent
            }
        }
        return DiskScanResult(
            root: "/", tree: DiskTree(folders: rows), scannedAt: Date(timeIntervalSinceReferenceDate: 800_000_000),
            duration: .zero)
    }

    private func removed(_ name: String) -> CleanTarget.File {
        CleanTarget.File(
            path: base + "/" + name, pathRedacted: false, device: 0, inode: 0, kind: "directory", modifiedSeconds: 0,
            modifiedNanoseconds: 0)
    }

    /// The scan walked both folders, then the run deleted them and one's app made it again, then the scan finished,
    /// then the run reported. Quit waits for the reconciliation held at the barrier, and only its result is saved.
    @Test func aScanFinishedDuringARunIsSavedOnlyOnceReconciledAndQuitWaits() async throws {
        try FileManager.default.createDirectory(atPath: base + "/recreated", withIntermediateDirectories: true)
        let model = Model()
        model.scanFinished(snapshot(["deleted", "recreated"]), runActive: true)
        #expect(model.hold.isHeld && model.saved.isEmpty)

        model.cleanRunEnded([removed("deleted"), removed("recreated")])
        var quitting = true
        let quit = Task {
            await model.hold.settled(runActive: false, timeout: .seconds(30))
            quitting = false
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(quitting && model.saved.isEmpty)

        model.barrier.open()
        await quit.value
        let saved = try #require(model.saved.last)
        #expect(model.saved.count == 1 && !model.hold.isHeld)
        #expect(saved.tree.folder(at: base + "/deleted") == nil)
        #expect(saved.tree.folder(at: base + "/recreated") != nil)
    }

    /// A run that deleted nothing (one that failed or was a dry run reports the same) lets the held scan be saved.
    @Test func aRunThatDeletedNothingReleasesTheSave() async {
        let model = Model()
        let scan = snapshot(["kept"])
        model.scanFinished(scan, runActive: true)
        #expect(model.saved.isEmpty)
        model.cleanRunEnded([])
        #expect(model.saved == [scan] && !model.hold.isHeld)
        await model.hold.settled(runActive: false, timeout: .seconds(30))
    }

    /// Quitting with a run on waits for it to report, but never past the timeout.
    @Test func quitWaitsForARunOnlyUntilTheTimeout() async {
        let hold = DiskSaveHold()
        let start = ContinuousClock.now
        await hold.settled(runActive: true, timeout: .milliseconds(50))
        #expect(ContinuousClock.now - start >= .milliseconds(50))

        let reported = Task { await hold.settled(runActive: true, timeout: .seconds(30)) }
        for _ in 0..<20 { await Task.yield() }
        #expect(!hold.runEnded())
        await reported.value
    }
}
