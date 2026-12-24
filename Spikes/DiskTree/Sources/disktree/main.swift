// Throwaway spike: files in the disk tree, and FSEvents-driven rescans (docs/research/DISK-TREE.md). Usage:
//
//   disktree dist <root> [--threads N]                     A1: file size distribution and file policies
//   disktree scan <root> <variant> [--threads N] [--browse]
//                                                          A2/A3: scan into one layout, report time and memory.
//                                                          variant: folders (today's DiskFolder) | arena | a file
//                                                          policy for the arena: all, top5, min10m, top5+min10m, ...
//   disktree fsev-ids                                      B1: event ids for 1 h, 24 h, 7 d ago, and the device UUID
//   disktree fsev-volume <root> <out-dir> <label=since-id>... [--threads N]
//                                                          B1/B3: replay each window, classify its changed folders
//                                                          against a fresh scan, write the relist lists to out-dir
//   disktree replay-speed <since-id>                       B1: replay time with a count-only callback, and with paths
//   disktree fsev-probe <since-id> <count>                 B1: the first events a replay delivers, and their files'
//                                                          ctimes (how the history's start was dated)
//   disktree relist <list-file> [--threads N]              B1: time re-listing a list written by fsev-volume
//   disktree fsev-test [--threads N]                       B2: correctness in a scratch folder under the home
//   disktree replay <since-id> <path>                      B2: replay in a new process (used by fsev-test)
//   disktree policy                                        the materialization policy, before and after turning it off
//
// Read-only everywhere except fsev-test's scratch folder (~/.whole-tree-spike-<random>), which it deletes at the end.
// Prints aggregate numbers only (fsev-test prints paths inside its own scratch folder).

import CTreeShim
import Darwin
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
var args = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let value = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return value
}

func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}

let threads = option("--threads").flatMap { Int($0) } ?? 4
let browse = flag("--browse")
guard let command = args.first else { fail("usage: see the top of main.swift") }

switch command {
case "dist":
    runDist(root: args[1], threads: threads)
case "scan":
    runScan(root: args[1], variant: args[2], threads: threads, browse: browse)
case "fsev-ids":
    runFSEventIDs()
case "fsev-volume":
    // Windows as label=since-id, e.g. 1h=1481109437 7d=0.
    let windows = args.dropFirst(3).map { arg -> (String, UInt64) in
        let parts = arg.split(separator: "=")
        return (String(parts[0]), UInt64(parts[1])!)
    }
    runFSEventVolume(root: args[1], outDir: args[2], threads: threads, windows: windows)
case "replay-speed":
    runReplaySpeed(since: UInt64(args[1])!, root: NSHomeDirectory())
case "relist":
    runRelist(listFile: args[1], threads: threads)
case "fsev-test":
    runFSEventTest(threads: threads)
case "replay":
    runReplayChild(since: UInt64(args[1])!, path: args[2])
case "fsev-probe":
    runProbe(since: UInt64(args[1])!, count: Int(args[2])!, root: NSHomeDirectory())
case "policy":
    let before = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
    let off = whole_scan_disable_materialization()
    let after = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
    print("thread policy before=\(before) off=\(off) after=\(after) (IOPOL_MATERIALIZE_DATALESS_FILES_OFF=\(IOPOL_MATERIALIZE_DATALESS_FILES_OFF))")
default:
    fail("unknown command \(command)")
}
