import Darwin
import Foundation

/// Only a public installation can replace itself. All work runs on a dedicated queue.
public enum ReleaseInstaller {
    public enum Failure: Error {
        case location, download, invalid, replace

        public var message: String {
            switch self {
            case .location: "Only a public copy of Whole in Applications can update itself."
            case .download: "Couldn’t download the update. Check your connection and try again."
            case .invalid: "The download didn’t match the expected version or signature."
            case .replace: "Couldn’t replace Whole. Check that you can write to Applications."
            }
        }
    }

    private static let queue = DispatchQueue(label: "dev.whole.updates", qos: .utility)

    public static func install(_ version: String, at app: URL) async throws {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try perform(version, at: app) })
            }
        }
    }

    private static func perform(_ version: String, at app: URL) throws {
        let files = FileManager.default
        let paths = ["/Applications/Whole.app", files.homeDirectoryForCurrentUser.path + "/Applications/Whole.app"]
        guard ReleaseCheck.newer(version), version.count <= 16, app == Bundle.main.bundleURL,
            paths.contains(app.path), app.resolvingSymlinksInPath().path == app.path,
            verified(app, version: Whole.version)
        else { throw Failure.location }
        let folder = app.deletingLastPathComponent()
        let stage = folder.appendingPathComponent(".Whole-update-" + UUID().uuidString, isDirectory: true)
        guard mkdir(stage.path, 0o700) == 0 else { throw Failure.replace }
        var swapped = false
        defer { if !swapped { try? files.removeItem(at: stage) } }
        let zip = stage.appendingPathComponent("Whole.zip")
        let candidate = stage.appendingPathComponent("Whole.app", isDirectory: true)
        let url = "https://github.com/paolo-auletta/whole/releases/download/v\(version)/Whole.zip"
        guard
            run(
                "/usr/bin/curl",
                [
                    "-q", "-fsSL", "--proto", "=https", "--max-redirs", "5", "--max-time", "90",
                    "--max-filesize", "67108864", "-o", zip.path, url,
                ])
        else { throw Failure.download }
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, stage.path]),
            verified(candidate, version: version), verified(app, version: Whole.version)
        else { throw Failure.invalid }
        try swap(candidate, app)
        swapped = true
        // Never dispose of a different object if another installer raced the exchange.
        guard verified(candidate, version: Whole.version), verified(app, version: version) else {
            try swap(candidate, app)
            throw Failure.replace
        }
        try? files.removeItem(at: stage)
    }

    static func swap(_ candidate: URL, _ installed: URL) throws {
        guard renamex_np(candidate.path, installed.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.replace }
    }

    static func verified(_ app: URL, version: String) -> Bool {
        let pin = "certificate leaf = H\"180C80D67CB0CBDAF7618BEFB18B910D4F2932BF\""
        guard app.resolvingSymlinksInPath().path == app.path,
            run(
                "/usr/bin/codesign",
                ["--verify", "--strict", "--deep", "-R=identifier \"dev.whole.app\" and " + pin, app.path]),
            run(
                "/usr/bin/codesign",
                [
                    "--verify", "--strict", "-R=identifier \"dev.whole.cli\" and " + pin,
                    app.path + "/Contents/Helpers/whole",
                ]),
            let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return false }
        return plist["CFBundleShortVersionString"] as? String == version
    }

    private static func run(_ path: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationReason == .exit && process.terminationStatus == 0
    }
}
