internal import CWholeShims
import Darwin
import Foundation
import UniformTypeIdentifiers

/// What the detail of one file or folder says beside the scan's own numbers.
public enum DiskItemFacts {
    /// `ZIP archive`, `Folder`, `Application`: from the name alone, so nothing is read.
    public static func kind(name: String, isFolder: Bool) -> String {
        let ext = (name as NSString).pathExtension
        // An unknown ending gets a type made up for it, which has no name to show.
        let type = ext.isEmpty ? nil : UTType(filenameExtension: ext, conformingTo: isFolder ? .package : .data)
        guard let type, !type.isDynamic, let name = type.localizedDescription, let first = name.first else {
            return isFolder ? "Folder" : "File"
        }
        return first.uppercased() + name.dropFirst()
    }

    /// When a file was last changed, nil if it can't be told. Reads only its entry, never what's in it, and doesn't
    /// follow a link. Looking a path up can bring back a folder iCloud has evicted, so that's turned off, for a thread
    /// of its own: the setting is the thread's, and a queue's threads are shared.
    public static func modified(_ path: String) async -> Date? {
        await withCheckedContinuation { continuation in
            let thread = Thread {
                var info = stat()
                guard whole_scan_disable_materialization(), lstat(path, &info) == 0 else {
                    return continuation.resume(returning: nil)
                }
                continuation.resume(
                    returning: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)))
            }
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }
}
