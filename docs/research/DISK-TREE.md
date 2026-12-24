# Research: Files in the disk tree, and FSEvents rescans

> Spike run 2026-11-25. Code in [`Spikes/DiskTree/`](../../Spikes/DiskTree/) (throwaway; not in the app, WholeKit, lint
> or CI). Builds on the scanner spike, [DISK-SCAN.md](DISK-SCAN.md).

## TL;DR

**A. Files in the tree: keep every file of 1 MiB or more, plus the 5 biggest of each folder (`top5+min1m`), in a
struct-of-arrays arena.** On `~` (152.8 k folders, 1.01 M files, 61 GB) that keeps 25% of the files, which hold 84% of
the bytes, and all of the 1,000 biggest files. The tree takes **18.7 MB**, against 15.5 MB for today's folders-only
`DiskFolder` tree: files cost 3.2 MB more than today. Keeping every file would take 42.1 MB. Recording names
doesn't change the scan time, which is bound by I/O (9.2 to 12 s for every layout). Building a folder's sorted rows
takes microseconds, so the browser can sort on every drill-down.

**B. FSEvents rescans: keep a live stream while the tree is in memory, and do a full scan when the window reopens after
a long gap. Don't replay long histories.** The incremental update was exact in the correctness test: creates, appends,
deletes, renames, moves within, out and in, a swap of two folders, 64 levels of nesting, 10 k files in a burst, and
changes made during the scan, all checked against a fresh scan. A saved id replayed the same way from a new process.
But replaying history is the expensive part: `fseventsd` replays about 13 k events per second on one core, so a day of
changes under `~` (455 k events) takes ~35 s, three times a full scan. An hour of this (busy) session, 11 k events,
replays in ~1 s and re-lists in under 0.4 s: **~8× faster than the 10-14 s full scan**. The break-even is around
140 k events, a few hours of activity. The history since boot (6.9 days, 4.3 M events) took 8 minutes to replay and
carried dropped-event flags that force a full scan anyway.
`FSEventsGetLastEventIdForDeviceBeforeTime` returns 0 on macOS 27.2, and the replayable history started at the last
boot, so the app saves `FSEventsGetCurrentEventId()` itself before each scan and treats a reboot as a full rescan.

Details and the fallbacks in [Decision](#decision).

## Method

### What runs

One spike binary, `disktree`, with the production walker's rules: `getattrlistbulk` only (the C shim is a copy of
WholeKit's `WholeScan.c`), one owned thread per performance core (4), each with iCloud materialization turned off and
checked with `getiopolicy_np` before it reads anything, iCloud-only (`SF_DATALESS`) entries skipped before any call on
them, `O_NOFOLLOW_ANY` opens checked with `fstat` (same volume, same file id as the listing said), no other volumes,
hard links counted once by file id. It records into one of these sinks:

| Variant | What it keeps |
|---|---|
| `folders` | Today's tree: a copy of WholeKit's `DiskFolder` (Swift `String` name, `Int?` parent, `[Int]` children, sizes, counts, three flags; stride 72 B) and its `summarize` step. |
| `arena` | Folders as a struct of arrays indexed by folder id: parent, first child and next sibling (`UInt32` each), name offset (`UInt32`) and length (`UInt16`) into one `[UInt8]` UTF-8 buffer, flags (`UInt8`), the folder's file id (`UInt64`, for rescans), subtree allocated bytes (`UInt64`), file and clone counts (`UInt32`), and the folder's own files' bytes and count (`UInt64` + `UInt32`, for the "smaller files" row and for rescans). 55 B per folder plus its name. |
| `arena` + policy | The same, plus the files the policy keeps: allocated bytes (`UInt64`), name offset and length, flags (clone), 15 B per file plus its name, each folder's files contiguous (start and count, `UInt32` each, 8 B per folder). |
| `all` | The arena with every file. |

Policies: `minN` keeps every file of at least N; `topK` keeps a folder's K biggest files (ties broken by name, so the
pick doesn't depend on listing order); `topK+minN` keeps both.

- **Memory.** The tree's bytes are computed (array capacity × element size; for `DiskFolder`, a name longer than 15
  UTF-8 bytes is a heap allocation of 32 B + its bytes, and a children array 32 B + 8 B per slot of capacity, both
  rounded by `malloc_good_size`), and checked against `malloc_zone_statistics`' bytes in use before and after
  releasing the tree: they matched to 0.1 MB for every variant. The process's `phys_footprint` and its peak
  (`task_info(TASK_VM_INFO)`) are reported too: they include the scan's temporaries.
- **Rounds.** [`bench.sh`](../../Spikes/DiskTree/bench.sh) runs each variant in its own process, 3 rounds, with the
  order rotated each round. Load average 4.6 to 5.3 (the machine was in use).
- **Browse.** For every folder, the rows the browser shows: its subfolders and kept files, sorted by size, the first
  100 named (`String` from the UTF-8 buffer). Timed per folder, on the folder with the most rows (median of 21), and
  for the whole tree's 100 biggest kept files.

FSEvents (`CoreServices`), directory-level streams (`kFSEventStreamCreateFlagNone`) on the home folder, delivered on a
dispatch queue with latency 0, replayed from an event id until `kFSEventStreamEventFlagHistoryDone`:

- **Change volume.** The events, distinct folders and flags of three windows, each folder classified against a scan
  taken just before: in the tree and listable (to re-list), not in the tree (gone since, or inside a folder the scan
  couldn't list), or the scan couldn't list it. Then re-listing them (one `getattrlistbulk` pass each, recursive for
  `MustScanSubDirs`) with the walker, in a separate process, rounds rotated with full scans. Re-listing only touches
  folders the scan itself listed, so it never opens anything the walk wouldn't.
- **Correctness.** In a scratch folder created for the test (`~/.whole-tree-spike-<random>`, deleted at the end;
  nothing else was written): the event id is read, the scratch tree is scanned (with the `top5+min1m` policy) while a
  hook changes a folder the walk has just listed, then the changes below are made, the history is replayed from the
  saved id, the incremental update is applied to the scanned tree, and the result is compared with a fresh scan:
  every folder's allocated bytes, file count, own bytes and count, flags and kept files (names and sizes).
- **Protected folders.** Counted from the replays only, by path prefix against WholeKit's `ProtectedRoots.homeFolders`
  and `homeContainers`. Nothing inside them was opened, listed or written beyond the walker's own attempt to list the
  root.

### Machine

- Mac with Apple M4 (4 performance + 6 efficiency cores), 16 GB RAM, internal SSD, APFS Data volume 80% full,
  `kern.maxvnodes` 250,553. macOS 27.2 (26B123), Swift 6.4.2 (Xcode 27.2), `swift build -c release`.
- `~`: 152.8 k folders, 1,014,880 files and symlinks (375 extra hard links), 61.2 GB allocated, 443,424 iCloud-only
  files skipped, 537 folders refused (no Full Disk Access, as in DISK-SCAN.md), 1 other volume. Names average 17.3 B
  (files) and 10.4 B (folders). The home changed since DISK-SCAN.md (fewer files).
- Up 6.9 days at the time of the run.

## Results

### A1. Files by allocated size

| Allocated size | Files | Share of files | Bytes (GB) | Share of bytes |
|---|---|---|---|---|
| < 64 KiB | 966,922 | 95.29% | 6.84 | 11.17% |
| 64 KiB - 1 MiB | 40,402 | 3.98% | 9.16 | 14.96% |
| 1 - 10 MiB | 6,940 | 0.68% | 18.38 | 30.03% |
| 10 - 100 MiB | 407 | 0.04% | 9.42 | 15.40% |
| 100 MiB - 1 GiB | 47 | 0.00% | 11.11 | 18.16% |
| >= 1 GiB | 3 | 0.00% | 6.29 | 10.27% |

39,240 files allocate 0 bytes (empty files and symlinks). Files directly in a folder:

| Files in the folder | Folders | Files in them |
|---|---|---|
| 0 | 68,825 | 0 |
| 1-3 | 48,105 | 81,805 |
| 4-5 | 12,790 | 56,032 |
| 6-10 | 10,862 | 80,054 |
| 11-20 | 5,947 | 88,267 |
| 21-100 | 5,147 | 188,260 |
| 101-1000 | 1,042 | 213,041 |
| > 1000 | 105 | 307,262 |

The biggest folder holds 17,325 files.

### A1. What each policy keeps

"Est. memory" is the files' own cost in the arena: 15 B per file plus its name. "Top 1000" is how many of the 1,000
biggest files in `~` the policy keeps.

| Policy | Files kept | Share of files | Share of bytes | Est. memory | Top 100 / top 1000 kept |
|---|---|---|---|---|---|
| `min1m` | 7,397 | 0.73% | 73.86% | 0.4 MB | 100 / 1000 |
| `min10m` | 457 | 0.05% | 43.83% | 0.0 MB | 100 / 457 |
| `min100m` | 50 | 0.00% | 28.43% | 0.0 MB | 50 / 50 |
| `top1` | 83,998 | 8.28% | 46.73% | 2.5 MB | 77 / 489 |
| `top3` | 189,484 | 18.67% | 60.94% | 5.7 MB | 100 / 703 |
| `top5` | 253,352 | 24.97% | 65.25% | 7.6 MB | 100 / 789 |
| `top10` | 340,301 | 33.54% | 70.72% | 10.2 MB | 100 / 892 |
| `top20` | 432,038 | 42.58% | 75.98% | 13.1 MB | 100 / 982 |
| `top3+min1m` | 194,443 | 19.16% | 81.95% | 6.0 MB | 100 / 1000 |
| **`top5+min1m`** | **257,960** | **25.42%** | **83.67%** | **7.8 MB** | **100 / 1000** |
| `top10+min1m` | 344,356 | 33.94% | 85.82% | 10.5 MB | 100 / 1000 |
| `top3+min10m` | 189,540 | 18.68% | 62.12% | 5.7 MB | 100 / 759 |
| `top5+min10m` | 253,374 | 24.97% | 65.67% | 7.6 MB | 100 / 811 |
| `top10+min10m` | 340,301 | 33.54% | 70.72% | 10.2 MB | 100 / 892 |
| all | 1,014,721 | 100% | 100% | 31.2 MB | 100 / 1000 |

- **A size threshold is what finds the biggest files.** `min1m` keeps under 1% of the files and three quarters of the
  bytes, and every file of the top 1,000. A per-folder top K alone misses many of them, because big files bunch up:
  `top10` keeps a third of all files and still misses 108 of the top 1,000.
- **A per-folder top K is what makes drilling down useful.** Most folders hold only small files (95% of files are
  under 64 KiB), so with `min1m` alone most folders would show nothing but a "smaller files" row. `top5` names the
  biggest five everywhere; the folders that hold more than five files (23 k of 153 k) get the row for the rest.
- `min10m` adds nothing to `top10`: every file of 10 MiB or more is already among its folder's 10 biggest here.

### A2. Memory and scan time per layout

Tree: the bytes the tree holds (computed, equal to malloc's bytes in use). Footprint: `phys_footprint` after the scan
with the tree built and the scan's temporaries freed; peak is the same in every run (the tree is built at the end).
Wall: the scan and the tree build, median (min-max) of 3 rounds.

| Layout | Tree | Per folder | Per entry | Files kept | Footprint after scan | Wall (s) |
|---|---|---|---|---|---|---|
| (a) `folders` (today's `DiskFolder`) | 15.5 MB | 106.6 B | 14.0 B | 0 | 35-40 MB | 11.3 (9.5-11.5) |
| (b) `arena` | 9.7 MB | 66.2 B | 8.7 B | 0 | 27-28 MB | 9.6 (9.4-11.0) |
| (c) `arena` + `min1m` | 11.2 MB | - | 10.1 B | 7,405 | 29-30 MB | 10.1 (9.4-11.7) |
| (c) **`arena` + `top5+min1m`** | **18.7 MB** | - | **16.8 B** | **257,995** | **46-49 MB** | **10.6 (9.4-11.7)** |
| (d) `arena` + every file | 42.1 MB | - | 37.8 B | 1,014,880 | 98-103 MB | 11.5 (9.2-12.0) |

"Per entry" divides by folders + files (1.17 M). Where the bytes go:

- (a): the array of 72-byte structs is 10.5 MB, children arrays 3.4 MB (one per folder with subfolders, 32 B header
  plus spare capacity from appending), out-of-line names 1.6 MB (only names over 15 bytes allocate; shorter ones fit
  in the `String`).
- (b): 8.1 MB of per-folder arrays (55 B per folder: 18 B of links and name reference, 28 B of sizes and counts, 8 B
  of file id, 1 B of flags) and 1.5 MB of names. The arena is 37% smaller than (a), in about 15 allocations instead
  of one per long name and per folder with subfolders.
- Files: 15.0 B per file in arrays plus 17.3 B of name on average, about 32 B per kept file, and 8 B per folder for
  the file range. `top5+min1m` adds 9.0 MB to the arena (3.7 MB of arrays, 4.2 MB of names, 1.2 MB of ranges);
  every file adds 32.4 MB.
- **The footprint after a scan is 2.4 to 2.9× the tree.** malloc keeps the pages the scan's temporaries used (each
  worker's records and names, the work items' path strings), so releasing them or the tree gives back no footprint
  (measured: 0.0 MB released for every variant, while malloc's bytes in use dropped by the tree's size). The spike
  also copies each worker's records into the final arrays at the end, so both exist at once. Production should write
  each worker's folders and files straight into arrays that become the tree (per-worker segments, or one shared
  arena), so the scan's peak is close to the tree.
- **Recording names costs no wall time.** Every layout scans in 9.2 to 12 s, within the run-to-run noise; the walk
  waits on the file system (DISK-SCAN.md), and copying ~35 MB of names is a few milliseconds of CPU.

### A3. Building a folder's rows

| Layout | All 152.8 k folders | Per folder p50 / p99 | Biggest folder | Root | Top 100 files of the tree |
|---|---|---|---|---|---|
| (a) `folders` | - | 0.04 / 0.21-0.33 µs | 1,130 rows: 20-33 µs | - | - |
| (b) `arena` | 11-18 ms | 0.04 / 0.25-0.42 µs | 1,130 rows: 15-22 µs | 86 rows: 2.3-3.3 µs | - |
| (c) `top5+min1m` | 23-33 ms | 0.08-0.12 / 0.46-0.62 µs | 1,130 rows: 20-36 µs | 91 rows: 3.3-5.4 µs | 0.13-0.21 ms |
| (d) every file | 43-63 ms | 0.08-0.12 / 2.3-3.6 µs | 17,325 rows: 92-135 µs | 118 rows: 3.4-4.9 µs | 0.32-0.46 ms |

Ranges are over the 3 rounds. A drill-down costs microseconds even in the biggest folder, and a whole-tree "biggest
files" list under half a millisecond, so neither needs an index or a cache: sort on demand. With every file kept, the
biggest folder is a 17 k-file folder (`all`); with `top5+min1m` it shows its 5 biggest files and one row for the rest.

### B1. Event ids and time

- **`FSEventsGetLastEventIdForDeviceBeforeTime` returns 0** for every device (`/`, the Data volume, `~`) and every
  time, "now" included, so there is no way to ask for "the id an hour ago". The current id was 1.48 billion.
- **Replayable history started at the last boot** (6.9 days before the run). A replay from id 0 starts at ids in the
  thousands, and the files changed by its first events were all changed at or after the boot (their ctimes stopped at
  166.06-166.09 h ago, uptime 166.1 h). Whether the id counter or only the history restarted can't be told without a
  reboot (see [Caveats](#caveats)).
- **Ids can't be dated from the files they touched.** Two attempts to map ids to times by file metadata failed: ctime
  (a copy or a clone keeps an old ctime: one file "changed" 269 days ago turned up among recent events) and birth time
  (copies keep their creation date, and files recreated since look newer). So the windows below are defined by ids the
  spike knew the time of, plus one rough one:

| Window | Since | How its time is known |
|---|---|---|
| 1 h | the id read at 22:18, replayed at 23:18 (566 k ids later) | Measured: the id was saved, then the spike waited. |
| ≈ 1 day | id 1,400,000,000 (81 M ids back) | Rough: the files its first events changed have ctimes up to ~24 h old. |
| since boot (6.9 days) | id 0 | The history's start, above. |

The 1-hour window is this session: other agents' builds and the spike's own (the repository lives under `~`), plus
the usual background activity. It had 11 k events under `~`, fewer than the day's average hour (~19 k).

### B1. Change volume, replay and re-list

Directory-level replay of `~`, latency 0. "Folders" are distinct folders with events; "re-list" are those in the tree
and listable, the rest being gone since (temporary folders), inside a folder the scan couldn't list, or unlistable
themselves. Re-list time: the walker re-reading those folders (recursively for `MustScanSubDirs`), 3 rounds rotated
with full scans of `~`, which took 9.9-13.9 s in the same rotations.

| Window | Events | Folders | Replay | `MustScanSubDirs` / `UserDropped` | Re-list | Re-list time | Incremental total vs full scan |
|---|---|---|---|---|---|---|---|
| 1 h | 11,212 | 4,308 | 0.75-1.35 s | 0 / 0 | 2,897 | 0.08-0.33 s | ~1-1.7 s, **~8× faster** |
| ≈ 1 day | 454,848 | 126,834 | 29.7-35.7 s | 0 / 0 | 8,325 | 0.47-0.48 s | ~31-36 s, **~3× slower** |
| since boot | 4,279,464 | 1,062,570 | 467 s | 1,973 / 1,973, one on `~` itself | 73,052 | 17.2-17.5 s | full rescan anyway: **~40× slower** |

- **The replay is the cost, and it's in `fseventsd`.** It ran at 13-15 k events per second whatever the callback did:
  for the day, 35.2 s with a callback that only counts and 29.9 s with one that keeps every path. Our process used
  1 s of CPU in 65 s; `fseventsd` used 17.4 s of CPU in an 18.2 s replay, one core flat out. Flags didn't matter
  (`WatchRoot | NoDefer` 32.0 s, latency 1 s 29.7 s, none 35.7 s for the same day).
- **Re-listing is cheap**: 8,325 folders (88 k entries) in under half a second, against 11 s for the whole tree.
  Most changed folders are gone by the time the window is replayed: in the day, 118 k of the 127 k folders with
  events weren't in the tree (mostly temporary folders, deleted since).
- **Long replays carry dropped events.** The since-boot replay had 1,973 events flagged `MustScanSubDirs |
  UserDropped`, one of them for `~` itself, which means a full scan. Whether they record a past drop or this replay
  falling behind can't be told; the same client replaying the day had none.
- **No folder was missed by path.** Of the folders with events that were still on disk, born before the scan and
  outside the protected roots, but not in the tree (317 in the day, 1,081 since boot), none had a parent the scan had
  listed: they were all inside folders it couldn't read. Event paths matched the tree's names byte for byte.
- Keeping 1.06 M event paths as Swift strings took the process to 292 MB. A real implementation maps each event to a
  tree folder as it arrives and keeps the folder's id, not the path.

### B2. Correctness in a scratch folder

The scratch tree (15 folders, 46 files) was scanned with `top5+min1m` after saving the event id. While the scan ran, a
hook appended 200 KB to a file and added a file in a folder the walk had just listed, and created a new folder with a
file in the already-listed root. Then: 5 files created, a file grown by 1 MB, 2 files deleted, a file renamed, a
folder moved to another folder, a folder moved out to a sibling scratch folder and another moved in from it, two
folders swapped by name (through a third name), 64 nested folders with a file at the bottom, a folder deleted, a 5 MB
file truncated to 1 MB, and 10,000 files of 100 B in one folder.

| Check | Result |
|---|---|
| Replay from the saved id | 97 events, 80 folders (77 in the tree), 0.28 s, no flags. The mid-scan changes, the deepest folder and the burst folder (one event, not `MustScanSubDirs`) were all there. |
| Incremental update | 75 folders re-listed, 5 subtrees dropped, 7 scanned and grafted, 2 gone; 0.047 s (a fresh scan: 0.013 s). |
| Incremental vs a fresh scan | **0 mismatches** in 81 folders: totals (58,396,672 B, 10,051 files), every folder's sizes and counts, and the kept files' names and sizes. The tree before the update differed in 84 folders. |
| Without comparing file ids | 2 mismatches: the swapped folders kept each other's sizes. A rename changes only the parent, and the parent's listing shows the same two names. |
| Replay from a new process | The same 80 folders (same hash) and the same device UUID. |
| `FSEventsCopyUUIDForDevice` | Stable across calls, processes and the run. A reset couldn't be caused without root. |
| Live latency, change to callback | 11.6 ms median (6.9-12.3) with latency 0, with or without `NoDefer`; 11.4-11.8 ms median with latency 1 s on an idle stream (one of five took 593 ms without `NoDefer`). |
| The watched root renamed away and back | Live stream with `WatchRoot`: 2 `RootChanged` events. A replay of the same span (with `WatchRoot`): no `RootChanged`, only an event for the parent folder. |

### B3. Events in protected folders

FSEvents reports changes inside folders the process can't list. In the day's replay, 55,236 of the 127 k changed
folders were under protected roots (151 roots, 78 of which the scan was refused): among others `~/Library/Mail` (115
folders below it), `~/Library/Messages` (2), `~/Library/Safari` (1), `~/Library/Biome` (388), `~/.Trash` (1,216),
and 298 folders in 57 group containers (55 refused). Since boot: 450,621 folders under 402 protected roots, 104 of them
refused. Each event carries the full path, with the names of the folders below the root, and no Full Disk Access is
needed to receive it. `~/Documents` (48,609 folders in the day) is listable here, because the terminal has access to
it, and the repository lives in it.

## Caveats

- **One Mac, one home folder, a busy machine.** Load average 4-5 throughout: other agents were building, and the
  repository lives under `~`, so its builds are part of the change volume. An idle Mac has fewer events per hour;
  a Mac that builds all day has more.
- **The ≈ 1 day window is rough** (see B1); the 1-hour and since-boot windows aren't.
- **Reboots weren't tested.** History started at the last boot here. If event ids restart at boot (the id counter, not
  only the history), a saved id from before a reboot could be higher than every new id, and a replay from it would
  return nothing: a silently stale tree. Until a reboot test shows otherwise, a reboot means a full rescan. Pending: a
  human reboots between saving an id and replaying it.
- **A reset event database wasn't tested** (it needs root to delete `.fseventsd`, or a fresh volume). The UUID check is
  Apple's documented guard.
- **Hard links in the incremental update**: the spike's re-list counts a hard-linked file again in each re-listed
  folder that has a link to it (the test had none). Production needs the scan's link table (file id → the folder that
  counted it) kept with the tree, and a change seen through one link must re-list the folder that counted it: a write
  through a second link raises an event only for that link's folder.
- **The arena grows on updates**: dropped subtrees and a re-listed folder's old file range stay as garbage until the
  arena is compacted (copy the live nodes once garbage passes a share of the total).
- **Re-list timings ran warm**: right after full scans, so many folders were in the vnode cache. A re-list after a real
  gap is slower per folder, but the replay dominates either way.
- **Replay throughput is `fseventsd`'s**, on this Mac, with this history. A Mac with a quieter or a more compressed
  history replays faster per day, not faster per event.
- **No Full Disk Access**: 537 folders refused, as in DISK-SCAN.md. With it, the tree grows by what's in them.
- The memory numbers are the spike's layouts in the spike's process; the app adds the window's own state.

## Decision

**A. Files in the tree**

1. **Policy: every file of at least 1 MiB, plus the 5 biggest of each folder.** The threshold gives an exact "biggest
   files" list (everything over 1 MiB) and most of the bytes (84% here); the top 5 makes every folder show its
   biggest files when drilled into. The rest of a folder is one row ("N smaller files, X"), its count and size from
   the folder's own totals minus the kept files. Ties are broken by name so the pick doesn't change between scans.
   If a view ever needs every file of one folder, list that folder live (one `getattrlistbulk` pass) when it opens,
   instead of keeping every file of every folder.
2. **Layout: a struct-of-arrays arena**, as measured in (b) and (c): per folder `UInt32` parent, first child and next
   sibling; name offset and length into one `[UInt8]` of UTF-8 names; allocated bytes, file and clone counts, the
   folder's own files' bytes and count, its file id and flags; per kept file its allocated bytes, name and flags, each
   folder's files contiguous (start, count). Sorting a folder's rows on each drill-down is fast enough (≤ 36 µs for
   the biggest folder here) to need no index.
3. **Memory budget: ~17 MB per million entries** for the tree with this policy (16.8 B per entry on `~`, 13% folders):
   ~74 B per folder (63 B of arrays and its name) plus ~32 B per kept file. Every file would be ~38 MB per million
   entries, and today's `DiskFolder` tree is 14 MB per million entries without any files. Build the tree in place
   (each worker writes into arrays that become the tree) so the scan's peak stays near the tree, instead of the
   2.4-2.9× the spike measured with a copy at the end.

**B. FSEvents rescans**

4. **Reliable enough as an update, not as a substitute for the first scan after a long gap.** With file ids compared,
   the incremental update was exact for every kind of change tried, including changes made during the scan, and a
   saved id replays the same from a new process. The limit is cost: a replay runs at ~13 k events per second in
   `fseventsd`, so on this home it beats a full scan only for gaps of a few hours of activity: break-even at ~140 k
   events against an 11 s scan, where the measured hour had 11 k and the day 455 k.
5. **While the tree is in memory (the window open): a live stream** on the scanned root, started with the id saved
   before the scan (so changes made during the scan come in first), `WatchRoot | NoDefer`, latency ~1 s. Each batch:
   map paths to tree folders, re-list them parents first on the scanner's threads, and apply. Events arrive ~12 ms
   after a change.
6. **When the tree is gone (the window closed and reopened): a full scan**, as today. If the tree is ever kept longer,
   replay from the saved id with a budget: stop and rescan when the replay has run for about half the last full
   scan's duration.
7. **Full rescan (or, for a deeper folder, a rescan of its subtree) when:**
   - `MustScanSubDirs` on the root; for a deeper folder, rescan that folder's subtree;
   - `UserDropped` or `KernelDropped` anywhere (they came with `MustScanSubDirs` in this history);
   - `EventIdsWrapped`;
   - `RootChanged` (live stream with `WatchRoot`), or the root's file id differs from the scan's (a replay doesn't
     report `RootChanged`);
   - `FSEventsCopyUUIDForDevice` differs from the UUID saved with the id;
   - the saved id is above `FSEventsGetCurrentEventId()`, or the Mac has rebooted since the id was saved
     (`kern.boottime`), until a reboot test shows ids survive it;
   - the replay runs over its budget.
   And per folder: a subfolder whose file id changed under the same name is dropped and scanned again.
8. **Never pass event paths over IPC, and never show them, below a protected root.** FSEvents reports full paths inside
   Mail, Messages, Safari, other apps' containers and the Trash without Full Disk Access. An event there maps to the
   protected root (or to nothing, when the root couldn't be listed), as `ProtectedRoots` already does for scan paths.
9. Save `FSEventsGetCurrentEventId()` with the tree before every scan: `FSEventsGetLastEventIdForDeviceBeforeTime`
   returned 0 here, so there's no other way to know where to start.

## Reproduce

```sh
cd Spikes/DiskTree
swift build -c release
B=.build/release/disktree
$B policy                                   # thread materialization policy before and after turning it off
$B dist ~                                   # A1 tables
BROWSE=1 VARIANTS="folders arena min1m top5+min1m all" ./bench.sh ~ 3   # A2/A3, ~4 min on ~
$B scan ~ top5+min1m                        # one layout; the second line has tree_heap_mb (malloc bytes in use)
$B fsev-ids                                 # current id, FSEventsGetLastEventIdForDeviceBeforeTime, UUID hash
$B fsev-probe 0 20000                       # where the replayable history starts (ctimes of its first files)
ID=$($B fsev-ids | awk '/current id/{print $3}')   # save an id, wait an hour, then:
$B fsev-volume ~ /tmp/fsev 1h=$ID 1d=1400000000 boot=0   # B1/B3; writes /tmp/fsev/relist-*.tsv (~10 min with boot)
VARIANTS="arena" RELIST_DIR=/tmp/fsev ./bench.sh ~ 3     # re-list times, rotated with full scans
$B replay-speed 1400000000                  # replay with a count-only callback, then keeping paths
$B fsev-test                                # B2 in ~/.whole-tree-spike-<random>, deleted at the end
```

The relist lists hold real paths: keep them out of the repository.
