# Research: Disk scanner benchmark

> Spike for #6, run 2026-11-24. Code in
> [`Spikes/DiskScan/`](../../Spikes/DiskScan/) (throwaway; not in the app, WholeKit, lint or CI).

## TL;DR

**Decision: stay pure Swift.** On `~` (1.64 M entries plus 443 k iCloud dataless files, 68 GB) the `getattrlistbulk`
scanner with 4 owned threads takes **~15.5 s against ~46 s for `du -skx`** (3×) and ~48 s for a `FileManager`
enumerator, in under 12 MB of memory. All three match byte for byte on the fixtures and hit the same 541 permission
errors on `~`. The live home totals vary between runs. The benchmark runs with iCloud materialization off.

Two things to carry into M3 (details in [Decision](#decision)):

1. **One worker thread per performance core** (4 on this M4). 8 threads are only ~6% faster and use ~2.7× the
   kernel time. Under load, 10 threads were no faster than 8.
2. **Don't request `ATTR_CMNEXT_PRIVATESIZE` in the main pass.** It costs ~40% wall time and doubles kernel time.
   `ATTR_CMNEXT_EXT_FLAGS` (clone/purgeable flags) is almost free. Ask for the private size later, only for the items a
   view or a plan needs. Without it one thread took 34.9 and 34.4 s against 45.9 and 44.9 s for `du`.

## Method

### What runs

| Tool | How it walks | Command |
|---|---|---|
| `du` | `/usr/bin/du -skx ~` (libc `fts`, one thread). Started through `diskscan exec`, which sets the **process** materialization policy to off and then `execvp`s `du`, so `du` can't download from iCloud either. | `diskscan exec -- /usr/bin/du -skx ~` |
| FileManager | `FileManager.default.enumerator(at:includingPropertiesForKeys:)` with `.isDirectoryKey, .isVolumeKey, .totalFileAllocatedSizeKey, .linkCountKey, .fileIdentifierKey`, one thread, process policy off. | `diskscan fm ~` |
| bulk | `getattrlistbulk` through a C shim, N owned `Thread`s sharing a LIFO of directories, each thread sets `setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)` first. | `diskscan bulk ~ --threads N` |

The spike uses this bulk scanner:

- One `getattrlistbulk` call returns a whole buffer (256 KiB per thread) of entries with `ATTR_CMN_NAME | DEVID |
  OBJTYPE | FLAGS | FILEID | ERROR`, `ATTR_DIR_MOUNTSTATUS | ALLOCSIZE`, `ATTR_FILE_LINKCOUNT | ALLOCSIZE`, and with
  `FSOPT_ATTR_CMN_EXTENDED`, `ATTR_CMNEXT_PRIVATESIZE | EXT_FLAGS`. `FSOPT_NOFOLLOW`, no `FSOPT_PACK_INVAL_ATTRS`: the
  shim decodes only the attributes the `returned` set says are present.
- Hard links (`LINKCOUNT` > 1) are counted once, deduped by `ATTR_CMN_FILEID` (one volume, so the inode is enough).
- `SF_DATALESS` entries are skipped (files and directories, never opened), and counted.
- Doesn't cross volumes (entry `DEVID` ≠ root's, or `DIR_MNTSTATUS_MNTPOINT`) or follow symlinks (`O_NOFOLLOW` on
  every `open`, symlinks are counted as entries but never entered).
- Blocking syscalls (`open`, `getattrlistbulk`, `close`) run only on the N owned threads; the Swift cooperative pool is
  never used. Each thread keeps its own counters and merges once at the end (no `AsyncStream` yet, see Caveats).

### Scan rules and byte accounting

- **Root:** `~` (`/Users/<me>`), on the Data volume.
- **Bytes:** all three count allocated size and deduplicate hard links. `du -k` uses `st_blocks` × 512 and rounds the
  total to whole KiB. FileManager uses `totalFileAllocatedSize` and omits directory allocation. Bulk uses
  `ATTR_FILE_ALLOCSIZE` and includes `ATTR_DIR_ALLOCSIZE` for non-root directories, which is 0 on APFS in practice.
- **Exclusions:** none by path. Same volume only (`du -x`, `isVolume` → `skipDescendants`, `DEVID`/mount status), no
  symlink following (default for all three), packages are entered.
- **iCloud:** all three ran with materialization off. On this Mac running macOS 27.2, `getiopolicy_np` returned
  `2` (ON) for the default process policy. `diskscan exec -- diskscan policy` printed `process=1` (OFF), confirming
  that the override survived `execve`. Bulk skips dataless entries before accounting. `du` and FileManager still
  `lstat` them, and dataless files contribute 0 allocated bytes.
- **Permissions:** all run from the same terminal (the same shell, **no Full Disk Access**; Desktop, Documents and
  Downloads already granted), so all hit the same 541 `EPERM` directories (Mail, Safari, other apps' containers, ...).
- **Timing:** `/usr/bin/time -l` (wall, user, sys, peak RSS). [`bench.sh`](../../Spikes/DiskScan/bench.sh) runs every
  tool once per round and rotates the order each round. See [Caveats](#caveats) for the order in Series B.

### Machine

- Mac with Apple M4 (4 performance + 6 efficiency cores), 16 GB RAM, internal Apple SSD (AP0256Z, 251 GB), APFS
  Data volume 77% full.
- macOS 27.2 (26B123), Swift 6.4.2 (Xcode 27.2), `swift build -c release`.
- `~`: 1.48 M files and symlinks (+ 443,450 dataless iCloud files), 160 k directories, 68 GB allocated, 309 extra hard
  links, 430 k files flagged `EF_MAY_SHARE_BLOCKS` (clones). One other volume inside `~` (a `devicefs` mount under
  `~/Library/Developer/CoreDevice/DeviceFS`), skipped by all three.
- `kern.maxvnodes` = 250,553, well below the ~2.1 M directory entries, so even back-to-back runs are never fully
  "warm" (see [Caveats](#caveats)).

## Results

Wall time is `/usr/bin/time`'s `real` for the whole process, including launch. "Bytes" is the allocated size counted.
The home directory changes between runs as logs and caches are written. In Series B round two, FileManager reported
67.84 GB and `du` and bulk reported 68.01 GB, a spread of about 0.25%.

### Series B: quieter machine (load average ~3), 2 rounds, the primary numbers

| Tool | Wall (s) | vs `du` | User (s) | Sys (s) | Peak RSS (MB) | Bytes (GB) | Skipped: EPERM / dataless / other |
|---|---|---|---|---|---|---|---|
| `du -skx` | 45.2, 47.0 | 1.0× | 0.5 | 18.0 | 10.7 | 67.77 / 68.01 | 541 / (stat'd, 0 bytes) / 0 |
| FileManager | 47.7, 48.3 | 0.96× | 6.0, 6.9 | 10.9, 12.3 | 8.7 | 67.79 / 67.84 | 541 / (stat'd, 0 bytes) / 0 |
| bulk, 1 thread | 48.8, 49.7 | 0.94× | 0.2 | 14.7, 15.1 | 7.8 | 67.78 / 68.01 | 541 / 443,450 / 0 |
| **bulk, 4 threads** | **15.5, 16.0** | **2.9×** | 0.2 | 20.5, 21.4 | 10.0 | 67.79 / 68.01 | 541 / 443,450 / 0 |
| bulk, 8 threads | 14.3, 15.5 | 3.1× | 0.3 | 54.7, 60.2 | 11.8 | 67.82 / 68.01 | 541 / 443,450 / 0 |

### Series A: loaded machine (the maintainer's CI for another project was running, load average 6-14), 3 rounds

Median (min-max). The ranking is the same as Series B; the absolute numbers are noisier.

| Tool | Wall (s) | vs `du` | Sys (s) | Peak RSS (MB) |
|---|---|---|---|---|
| `du -skx` | 76.0 (66.6-77.5) | 1.0× | 36.0 | 10.3 |
| FileManager | 67.0 (50.1-81.0) | 1.1× | 15.6 | 8.6 |
| bulk, 1 thread | 65.7 (51.8-71.0) | 1.2× | 25.8 | 8.0 |
| bulk, 4 threads | 20.8 (19.8-34.1) | 3.7× | 32.3 | 10.0 |
| bulk, 6 threads | 19.4 (16.2-31.6) | 3.9× | 53.1 | 11.0 |
| bulk, 8 threads | 16.4 (15.7-27.6) | 4.6× | 70.1 | 12.3 |
| bulk, 10 threads | 20.7 (18.2-28.8) | 3.7× | 121.0 | 13.1 |

### Cost of the extended attributes (`FSOPT_ATTR_CMN_EXTENDED`), 4 threads, interleaved, 2 rounds

| Requested | Wall (s) | Sys (s) |
|---|---|---|
| `PRIVATESIZE` + `EXT_FLAGS` (the default above) | 16.4, 17.5 | 20.8, 25.9 |
| `EXT_FLAGS` only (`--no-privatesize`) | 12.3, 12.4 | 12.6, 12.6 |
| `PRIVATESIZE` only (`--no-ext-flags`) | 17.9, 19.3 | 27.0, 32.0 |
| neither (`--no-extended`) | 11.6, 12.0 | 11.6, 11.9 |

And back to back without `PRIVATESIZE`: **1 thread 34.9, 34.4 s; 4 threads 14.0, 12.1 s; `du` 45.9, 44.9 s.**

### Series C: the production scanner (#31), 3 rounds

WholeKit's `DiskScanner` at commit `a606ffb` (4 workers here, from `hw.perflevel0.physicalcpu`) through the same
harness (`diskscan whole`, `TOOLS="du whole bulk4" ./bench.sh "$HOME" 3`), with the tool order rotated each round.
Load average ~4.

| Tool | Wall (s) | vs `du` | User (s) | Sys (s) | Peak RSS (MB) | Bytes (GB) | Skipped: EPERM / dataless / other |
|---|---|---|---|---|---|---|---|
| `du -skx` | 45.8, 43.3, 43.9 | 1.0× | 0.5 | 19.0-19.6 | 14.8 | 73.06 | 541 / (stat'd) / 0 |
| spike bulk, 4 threads | 15.5, 16.6, 14.9 | 2.8× | 0.2 | 22.9-26.9 | 10.4 | 73.06 | 541 / 443,424 / 0 |
| **`DiskScanner`** | **10.4, 11.2, 10.4** | **4.2×** | 0.3 | 13.0-15.3 | 53.0 | 73.06 | 541 / 443,424 / 0 |

- The production scanner is faster than the spike because its main pass doesn't ask for `PRIVATESIZE` (the spike's
  default does), as the Decision below says. Its per-folder checks (an `fstat` after each open, no symlink in any
  path component) don't show. It matches `du` within the home directory's own drift between runs (< 0.01%).
- Peak memory is ~50 MB instead of ~10 MB because it keeps the folder tree (182 k folders) that the spike threw away.
- It skipped one nested volume (`cross_volume_skipped: 1`) and counted 28.0 GB of iCloud-only files that it didn't
  touch.
- **Scanning `/`.** The system volume lists its firmlinks (`/Users`, `/Library`, `/Applications`, `/private`, ...)
  with `SF_FIRMLINK` and the system volume's file id, while opening them leads to the data volume's folders. The
  scanner follows them (checked by volume only) and skips the data volume's own mount point,
  `/System/Volumes/Data`, so the data counts once under its usual paths: 153.9 GB, 2.65 M files, 605 k folders in
  21.7 s, 877 folders refused without Full Disk Access, 11 other volumes, no failed reads (`df`: 13.8 GB used on the
  system volume, 171.3 GB on the data volume; the rest is behind the refused folders or outside any folder, like
  snapshots and swap).

### What the numbers say

- **The walk is I/O-latency bound, not CPU bound.** User time is under 1 s for every scanner except FileManager
  (6-14 s), and one thread spends most of its wall time waiting (49 s wall, 15 s sys). Parallelism pays because it keeps
  several metadata reads in flight on the SSD, not because it uses more CPU.
- **Kernel time grows faster than the speedup past 4 threads** (Series A, under load: sys 32 s at 4, 70 s at 8, 121 s at 10; Series B: 21 s at 4, 57 s at 8).
  Under load, 10 threads were no faster than 8, and their wall-time ranges overlapped. In Series B, 4 threads give ~95%
  of the best wall time at about a third of the kernel time.
- **Exact agreement on the fixtures.** On `~/Library/Mobile Documents` (54 k dirs, 443 k dataless files), all three
  tools report exactly 268,148,736 bytes. They also agree byte for byte on the fixture with a hard link, a clone, a
  symlink and 3,000 small files.
- `du` reported zero other errors, suggesting no dataless directories were encountered. Bulk combines files and
  directories in its dataless skip counter.
- **FileManager is not faster than `du`** and still `lstat`s every dataless file: it reports 1.925 M files where bulk
  reports 1.481 M + 443 k skipped. It also has the most user time (Foundation object overhead).
- **Memory is a non-issue**: under 14 MB peak for every tool. Each bulk thread holds a 256 KiB attribute buffer and a
  ~0.9 MB decoded-entry array; the hard-link set held 309 extra links.
- **Reclaimable vs apparent:** `PRIVATESIZE` summed to 63.35 GB of 67.53 GB allocated, so ~4.2 GB of `~` is shared
  between APFS clones. That is the gap the "reclaimable" column in STACK is meant to show.

## Caveats

- **No cold-cache numbers.** A true cold run needs `sudo purge` or a reboot; this spike doesn't use sudo. The closest
  thing: the first full scan of `~` in the session (bulk, 8 threads, before any `du` run) took 24.6 s wall and 113 s sys
  under load. Since `~` has ~8× more entries than `kern.maxvnodes`, even back-to-back runs re-read much of the metadata,
  so the "warm" numbers above are closer to a real first scan than a small-tree benchmark would be.
- **Cache order.** The 4-thread bulk scanner ran fourth and third in Series B's two rounds, after other traversals
  had warmed metadata. Run order may explain part of the speedup. A future rerun should balance first positions
  across tools.
- **Shared machine.** Series A ran while the maintainer's CI for another project was using the CPU and disk; Series B
  and the attribute table ran with a load average of ~3 (some background Python processes still running). Two or three
  rounds per tool are enough to rank the tools, not for tight confidence intervals. Rerun `bench.sh` on an idle Mac for
  cleaner numbers.
- **No Full Disk Access.** All tools hit the same 541 `EPERM` directories (Mail, Safari, other apps' containers, ...).
  With FDA the totals grow and every tool has more to walk; the ratio should hold but wasn't measured.
- **One Mac, one home directory, internal SSD.** Not measured: an Intel Mac, an external or network volume, a
  home with many more files (e.g. 10 M entries), or a FileVault-off machine.
- **`du` also gets the materialization policy.** A walk with materialization enabled can trigger iCloud downloads
  for dataless directories. M3 should explicitly turn materialization off for any helper process it spawns to walk
  the disk and verify the effective policy without assuming a default.
- **One unprotected walk happened before the scanner existed:** while checking for dataless files I ran
  `find ~/Library/Mobile\ Documents -flags +dataless` once with the default policy. `find` doesn't read file contents,
  but if a dataless *directory* was in that tree, listing it could have asked iCloud for its listing. No file content was
  downloaded; every benchmark run afterwards had materialization off.
- The spike scanner doesn't stream results; it only merges counters at the end. The production scanner (Series C)
  keeps per-folder records, sends throttled progress and the result through an
  `AsyncStream`, and is still faster than the spike.
- The spike counts symlinks and other non-directories with the files, and counts each directory's own allocation (0 on
  APFS), like `du`.

## Decision

**Stay pure Swift.** The pass bar was "faster than `du`": the `getattrlistbulk` scanner with 4 owned threads is ~3×
faster than `du -skx` in Series B. All three tools matched exactly on the fixtures and hit the same permission errors
on the live tree. Bulk skips dataless entries before accounting. No native helper and no "optimize vs helper" issue is
needed before M3.

What the M3 scanner should take from this spike:

1. **Worker count = performance-core count** (`hw.perflevel0.physicalcpu`, 4 here), capped at ~6. More threads mostly buy
   kernel time in these runs. For background rescans, 2 threads is an unmeasured heuristic.
2. **Main pass: allocated size + `EXT_FLAGS`, no `PRIVATESIZE`.** Show allocated size as "apparent" right away. Get
   "reclaimable" (`PRIVATESIZE`) afterwards, only for what's on screen or in a cleanup plan (a `getattrlist` per item,
   or a second bulk pass limited to directories with `EF_MAY_SHARE_BLOCKS` files), so the first result isn't 40% slower.
3. Keep what worked: one `getattrlistbulk` per directory batch with a 256 KiB buffer, decode only the `returned`
   attributes in C, skip `SF_DATALESS` before any syscall, per-thread `setiopolicy_np(..., IOPOL_SCOPE_THREAD, ..._OFF)`
   checked with `getiopolicy_np`, `O_NOFOLLOW` opens, `DEVID` + `DIR_MNTSTATUS_MNTPOINT` for volume boundaries,
   hard links deduped by `FILEID` only when `LINKCOUNT` > 1, per-thread counters merged once.
4. Never use `FileManager` for the walk: it is no faster than `du`, uses ~30× the user CPU time of the bulk scanner, and stats every
   dataless file.

## Reproduce

```sh
cd Spikes/DiskScan
swift build -c release
.build/release/diskscan policy                        # default materialization policy
.build/release/diskscan exec -- .build/release/diskscan policy   # policy after exec (should be process=1)
THREADS="1 4 6 8 10" ./bench.sh "$HOME" 3              # Series A: writes .build/bench/results.tsv (~25 min on ~)
THREADS="1 4 8" ./bench.sh "$HOME" 2                   # Series B (~8 min)
# Attribute cost, 4 threads; add `/usr/bin/time -l` in front for wall/sys time:
for x in "" --no-privatesize --no-ext-flags --no-extended; do .build/release/diskscan bulk ~ --threads 4 $x; done
.build/release/diskscan fm ~/Library/Mobile\ Documents  # FileManager on one subtree
```
