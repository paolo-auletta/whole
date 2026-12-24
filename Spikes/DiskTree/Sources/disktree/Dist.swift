// Part A1: the file size distribution, and what each file policy would keep.

import Foundation

let bucketLimits: [UInt64] = [64 << 10, 1 << 20, 10 << 20, 100 << 20, 1 << 30, .max]
let bucketLabels = ["< 64 KiB", "64 KiB - 1 MiB", "1 - 10 MiB", "10 - 100 MiB", "100 MiB - 1 GiB", ">= 1 GiB"]

let distPolicies: [FilePolicy] = [
    "min1m", "min10m", "min100m", "top1", "top3", "top5", "top10", "top20",
    "top3+min1m", "top5+min1m", "top10+min1m", "top3+min10m", "top5+min10m", "top10+min10m", "top20+min10m",
].map { FilePolicy($0)! }

/// Direct-file counts per folder, for the histogram.
let folderFileLimits = [0, 3, 5, 10, 20, 100, 1000, Int.max]

struct DistAccumulator {
    var bucketCount = [Int](repeating: 0, count: bucketLimits.count)
    var bucketBytes = [UInt64](repeating: 0, count: bucketLimits.count)
    var zeroByteFiles = 0
    var fileNameBytes = 0
    var folderNameBytes = 0
    var policyFiles = [Int](repeating: 0, count: distPolicies.count)
    var policyBytes = [UInt64](repeating: 0, count: distPolicies.count)
    var policyNameBytes = [Int](repeating: 0, count: distPolicies.count)
    /// Folders by direct-file count (<= limit), and the files in them.
    var folderHist = [Int](repeating: 0, count: folderFileLimits.count)
    var folderHistFiles = [Int](repeating: 0, count: folderFileLimits.count)
    var maxFilesInFolder = 0
    /// The biggest files seen, with a bit per policy that keeps them.
    var top: [(size: UInt64, mask: UInt32)] = []
    var topFloor: UInt64 = 0
    static let topN = 1000

    mutating func addFolder(_ files: inout [(UInt64, UInt16)]) {
        let n = files.count
        let slot = folderFileLimits.firstIndex { n <= $0 }!
        folderHist[slot] += 1
        folderHistFiles[slot] += n
        maxFilesInFolder = max(maxFilesInFolder, n)
        guard n > 0 else { return }
        files.sort { $0.0 > $1.0 }
        for (rank, (size, nameLength)) in files.enumerated() {
            let b = bucketLimits.firstIndex { size < $0 }!
            bucketCount[b] += 1
            bucketBytes[b] += size
            if size == 0 { zeroByteFiles += 1 }
            fileNameBytes += Int(nameLength)
            var mask: UInt32 = 0
            for (p, policy) in distPolicies.enumerated() where policy.keeps(rank: rank, size: size) {
                policyFiles[p] += 1
                policyBytes[p] += size
                policyNameBytes[p] += Int(nameLength)
                mask |= 1 << p
            }
            if size >= topFloor {
                top.append((size, mask))
                if top.count > 4 * Self.topN { trimTop() }
            }
        }
    }

    mutating func trimTop() {
        top.sort { $0.size > $1.size }
        if top.count > Self.topN { top.removeLast(top.count - Self.topN) }
        if top.count == Self.topN { topFloor = top.last!.size }
    }

    mutating func merge(_ o: DistAccumulator) {
        for i in bucketCount.indices {
            bucketCount[i] += o.bucketCount[i]
            bucketBytes[i] += o.bucketBytes[i]
        }
        zeroByteFiles += o.zeroByteFiles
        fileNameBytes += o.fileNameBytes
        folderNameBytes += o.folderNameBytes
        for i in policyFiles.indices {
            policyFiles[i] += o.policyFiles[i]
            policyBytes[i] += o.policyBytes[i]
            policyNameBytes[i] += o.policyNameBytes[i]
        }
        for i in folderHist.indices {
            folderHist[i] += o.folderHist[i]
            folderHistFiles[i] += o.folderHistFiles[i]
        }
        maxFilesInFolder = max(maxFilesInFolder, o.maxFilesInFolder)
        top += o.top
        trimTop()
    }
}

func runDist(root: String, threads: Int) {
    let (device, _) = deviceAndInode(root)
    let start = now()
    let walk = Walk(items: [WorkItem(path: root, id: 0, fileID: nil)], firstID: 1, device: device, sink: .dist, threads: threads)
    let outputs = walk.run()
    var d = DistAccumulator()
    var stats = Stats()
    for o in outputs {
        d.merge(o.dist)
        stats.merge(o.stats)
    }
    let seconds = now() - start
    let files = d.bucketCount.reduce(0, +)
    let bytes = d.bucketBytes.reduce(0, +)
    let folders = walk.folderCount
    func pct(_ a: Double, _ b: Double) -> String { String(format: "%.2f%%", 100 * a / b) }
    print("# dist  root=~  seconds=\(String(format: "%.1f", seconds))  folders=\(folders) files=\(files) bytes=\(bytes)")
    print("# refused=\(stats.refusedFolders) failed=\(stats.failedReads) icloudFiles=\(stats.iCloudOnlyFiles) icloudFolders=\(stats.iCloudOnlyFolders) otherVolumes=\(stats.otherVolumes) hardLinkDup=\(stats.hardLinkDuplicates)")
    print("# zero-byte files=\(d.zeroByteFiles)  avg file name=\(String(format: "%.1f", Double(d.fileNameBytes) / Double(max(files, 1)))) B  avg folder name=\(String(format: "%.1f", Double(d.folderNameBytes) / Double(max(folders - 1, 1)))) B")
    print("\n| Allocated size | Files | Share of files | Bytes (GB) | Share of bytes |")
    print("|---|---|---|---|---|")
    for i in bucketLimits.indices {
        print("| \(bucketLabels[i]) | \(d.bucketCount[i]) | \(pct(Double(d.bucketCount[i]), Double(files))) | \(String(format: "%.2f", Double(d.bucketBytes[i]) / 1e9)) | \(pct(Double(d.bucketBytes[i]), Double(bytes))) |")
    }
    print("\n| Folders with N direct files | Folders | Files in them |")
    print("|---|---|---|")
    var lower = 0
    for (i, limit) in folderFileLimits.enumerated() {
        let label = limit == 0 ? "0" : limit == .max ? "> \(folderFileLimits[i - 1])" : "\(lower)-\(limit)"
        print("| \(label) | \(d.folderHist[i]) | \(d.folderHistFiles[i]) |")
        lower = limit &+ 1
    }
    print("max direct files in one folder: \(d.maxFilesInFolder)")

    d.trimTop()
    print("\n| Policy | Files kept | Share of files | Bytes covered | Name bytes | Est. memory (15 B + name) | Global top 100 / 1000 kept |")
    print("|---|---|---|---|---|---|---|")
    for (p, policy) in distPolicies.enumerated() {
        let kept = d.policyFiles[p]
        let est = kept * 15 + d.policyNameBytes[p]
        let top100 = d.top.prefix(100).filter { $0.mask & (1 << p) != 0 }.count
        let top1000 = d.top.prefix(1000).filter { $0.mask & (1 << p) != 0 }.count
        print("| \(policy) | \(kept) | \(pct(Double(kept), Double(files))) | \(pct(Double(d.policyBytes[p]), Double(bytes))) | \(mb(d.policyNameBytes[p])) MB | \(mb(est)) MB | \(top100) / \(top1000) |")
    }
    let allEst = files * 15 + d.fileNameBytes
    print("| all | \(files) | 100% | 100% | \(mb(d.fileNameBytes)) MB | \(mb(allEst)) MB | 100 / 1000 |")
}
