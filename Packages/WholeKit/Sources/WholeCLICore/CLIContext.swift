import Foundation
import WholeKit

/// Everything a command may touch, injected so tests run without the real app, home directory or LaunchServices.
public struct CLIContext: Sendable {
    /// The CLI's own bundle ID, from its embedded Info.plist. Picks the flavor.
    public var bundleIdentifier: String?
    /// `~/Library/Application Support`, or a temp directory in tests.
    public var supportDirectory: String?
    public var launcher: any AppLauncher
    public var makeClient: @Sendable (IPCPaths, Flavor) -> any IPCConnecting
    /// Read-only installation checks; doctor is the only command that uses this boundary.
    public var doctorFileSystem: any DoctorFileSystem
    /// Doctor's app lookup: the launch locator, falling back to LaunchServices for an app other than this CLI's.
    public var locateApp: @Sendable (Flavor) throws(WholeError) -> URL
    public var timing: Timing
    /// The user's home folder: disk analysis's default path and doctor's agent skill folders.
    public var homeDirectory: String?
    /// What a relative path is relative to.
    public var currentDirectory: String?
    /// Shows a one-line status on stderr while a long command runs, replacing the line before; an empty string clears
    /// it. Nil when stderr isn't a terminal, and always in JSON mode, which writes nothing to stderr.
    public var statusLine: (@Sendable (String) -> Void)?

    public init(
        bundleIdentifier: String?, supportDirectory: String?, launcher: any AppLauncher,
        makeClient: @escaping @Sendable (IPCPaths, Flavor) -> any IPCConnecting, timing: Timing = Timing(),
        homeDirectory: String? = nil, currentDirectory: String? = nil, statusLine: (@Sendable (String) -> Void)? = nil,
        doctorFileSystem: any DoctorFileSystem = LocalDoctorFileSystem(),
        locateApp: (@Sendable (Flavor) throws(WholeError) -> URL)? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.supportDirectory = supportDirectory
        self.launcher = launcher
        self.makeClient = makeClient
        self.doctorFileSystem = doctorFileSystem
        if let locateApp {
            self.locateApp = locateApp
        } else {
            self.locateApp = { flavor throws(WholeError) in try AppLocator.locate(flavor, lookingElsewhere: true) }
        }
        self.timing = timing
        self.homeDirectory = homeDirectory
        self.currentDirectory = currentDirectory
        self.statusLine = statusLine
    }

    public static func live() -> CLIContext {
        CLIContext(
            bundleIdentifier: Bundle.main.bundleIdentifier,
            supportDirectory: IPCPaths.userSupportDirectory(),
            launcher: WorkspaceLauncher(),
            makeClient: { IPCClient(paths: $0, flavor: $1) },
            homeDirectory: NSHomeDirectory(),
            currentDirectory: FileManager.default.currentDirectoryPath,
            statusLine: isatty(STDERR_FILENO) == 1 ? TerminalStatusLine.show : nil
        )
    }

    /// Deadlines, shortened in tests.
    public struct Timing: Sendable {
        /// One absolute deadline for connecting, from the first attempt, including any launch.
        public var startup: Duration = .seconds(10)
        /// For the request after the handshake.
        public var request: Duration = .seconds(5)
        /// Pauses between connect attempts; the last one repeats.
        public var backoff: [Duration] = [
            .milliseconds(50), .milliseconds(100), .milliseconds(200), .milliseconds(400), .milliseconds(500),
        ]

        public init() {}
    }
}
