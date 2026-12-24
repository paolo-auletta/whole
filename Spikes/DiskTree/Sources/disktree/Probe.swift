// What a replay from an event id delivers first: the ids, their order, and the ctimes of the files they changed. Used to
// find out why mapping event ids to times failed (see DISK-TREE.md, "Event ids and time").

import CoreServices
import Darwin
import Foundation

final class IDCollector {
    let body: (String, UInt32, UInt64) -> Void
    init(_ body: @escaping (String, UInt32, UInt64) -> Void) { self.body = body }
}

let idCallback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
    let collector = Unmanaged<IDCollector>.fromOpaque(info!).takeUnretainedValue()
    let p = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
    for i in 0..<count { collector.body(normalize(String(cString: p[i])), flags[i], ids[i]) }
}

func runProbe(since: UInt64, count: Int, root: String) {
    let changed = UInt32(
        kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemRenamed
            | kFSEventStreamEventFlagItemInodeMetaMod | kFSEventStreamEventFlagItemXattrMod)
    let isFile = UInt32(kFSEventStreamEventFlagItemIsFile)
    var seen: [(UInt64, String, UInt32)] = []
    let lock = NSLock()
    let done = DispatchSemaphore(value: 0)
    var finished = false
    let collector = IDCollector { path, flags, id in
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        seen.append((id, path, flags))
        if seen.count >= count || flags & evHistoryDone != 0 {
            finished = true
            done.signal()
        }
    }
    var context = FSEventStreamContext(
        version: 0, info: Unmanaged.passUnretained(collector).toOpaque(), retain: nil, release: nil,
        copyDescription: nil)
    let stream = FSEventStreamCreate(
        kCFAllocatorDefault, idCallback, &context, [root] as CFArray, since, 0,
        FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents))!
    let queue = DispatchQueue(label: "probe")
    FSEventStreamSetDispatchQueue(stream, queue)
    let start = now()
    FSEventStreamStart(stream)
    _ = done.wait(timeout: .now() + 120)
    let seconds = now() - start
    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    FSEventStreamRelease(stream)
    let events = queue.sync { lock.withLock { seen } }
    let nowUnix = Date().timeIntervalSince1970
    let ids = events.filter { $0.2 & evHistoryDone == 0 }.map { $0.0 }
    print(
        "since \(since): \(events.count) events in \(String(format: "%.2f", seconds)) s, first ids \(Array(ids.prefix(3))), min \(ids.min() ?? 0) max \(ids.max() ?? 0), in id order: \(ids == ids.sorted()), history done: \(events.contains { $0.2 & evHistoryDone != 0 })"
    )
    // ctime (hours ago) of surviving changed files, by fifths of the sample in delivery order.
    let chunk = max(events.count / 5, 1)
    for c in 0..<5 {
        let part = events.dropFirst(c * chunk).prefix(chunk)
        var ago: [Double] = []
        for (_, path, flags) in part where flags & isFile != 0 && flags & changed != 0 && path.hasPrefix(root + "/") {
            if protectedRoot(of: String(path.dropFirst(root.count + 1))) != nil { continue }
            var st = stat()
            guard lstat(path, &st) == 0 else { continue }
            ago.append((nowUnix - Double(st.st_ctimespec.tv_sec)) / 3600)
        }
        ago.sort()
        let idr = part.isEmpty ? "-" : "\(part.first!.0)-\(part.last!.0)"
        let q =
            ago.isEmpty
            ? "-"
            : String(format: "%.2f / %.2f / %.2f", ago[ago.count * 9 / 10], ago[ago.count / 2], ago[ago.count / 10])
        print("  fifth \(c): ids \(idr), files \(ago.count), ctime hours ago p90/p50/p10: \(q)")
    }
}
