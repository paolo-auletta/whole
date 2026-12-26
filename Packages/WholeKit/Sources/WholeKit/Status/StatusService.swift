import Dispatch
import Synchronization

/// Answers `status` over IPC. Read-only: never scans, never changes anything. CPU comes from the shared clock; memory
/// pressure, the hottest temperature and disk available are read during the request (`SystemStatsSampler.headline`).
public struct StatusService: IPCHandler {
    public static let method = "status"

    private let flavor: Flavor
    private let version: String
    private let availableUpdate: @Sendable () -> String?
    private let cpu: CPUSampleBox
    private let stats: SystemStatsSampler
    private let probe: ProtectedRootsAccessProbe
    private let loginItem: BlockingReader<LaunchAtLoginState>
    private let quickCapture: QuickCaptureStatusBox?
    private let menuBarActivity: MenuBarActivitySettingsBox

    /// `loginItemQueue` must be the queue the app registers on (`LaunchAtLogin.queue`), so a read waits for it (up to
    /// `loginItemTimeout`).
    public init(
        flavor: Flavor, version: String = Whole.version, cpu: CPUSampleBox, stats: SystemStatsSampler,
        probe: ProtectedRootsAccessProbe,
        loginItem: any LoginItemService, loginItemQueue: DispatchQueue = LaunchAtLogin.queue,
        loginItemTimeout: Duration = .seconds(1), quickCapture: QuickCaptureStatusBox? = nil,
        menuBarActivity: MenuBarActivitySettingsBox = .init(),
        availableUpdate: @escaping @Sendable () -> String? = { nil }
    ) {
        self.quickCapture = quickCapture
        self.menuBarActivity = menuBarActivity
        self.flavor = flavor
        self.version = version
        self.availableUpdate = availableUpdate
        self.cpu = cpu
        self.stats = stats
        self.probe = probe
        self.loginItem = BlockingReader(on: loginItemQueue, timeout: loginItemTimeout) { loginItem.state }
    }

    public func snapshot() async -> StatusSnapshot {
        // Independent reads, side by side: a slow one adds its own wait, not the sum.
        async let launchAtLogin = readLaunchAtLogin()
        async let access = probe.check()
        async let headline = stats.headline()
        var app = StatusSnapshot.App(
            flavor: flavor, version: version, launchAtLogin: await launchAtLogin,
            menuBarActivity: menuBarActivity.current)
        app.availableUpdate = availableUpdate()
        let report = await access
        let permissions = StatusSnapshot.Permissions(
            fullDiskAccess: report.fullDiskAccess, protectedRoots: report.roots,
            screenRecording: quickCapture?.screenRecordingAccess)
        let monitor = await headline
        // After the waits, in one read: the freshest sample, consistent with the count and schedule beside it.
        let current = cpu.current
        var snapshot = StatusSnapshot(
            app: app, cpu: current.cpu, permissions: permissions, sampling: current.sampling, headline: monitor,
            quickCapture: quickCapture?.current)
        snapshot.findings = StatusFindings.evaluate(snapshot)
        return snapshot
    }

    /// The login item's state is a blocking XPC call, read on `loginItemQueue` through a `BlockingReader`: off the
    /// cooperative pool (like `ProtectedRootsAccessProbe`) and off the main actor. A read that takes longer than
    /// `loginItemTimeout` reports `unknown`, so a stalled background task manager never holds up the rest of the reply,
    /// and requests can't pile up behind the stall.
    private func readLaunchAtLogin() async -> LaunchAtLoginState {
        await loginItem.value() ?? .unknown
    }

    public func respond(to method: String, params: JSONValue) async -> IPCReply {
        guard method == Self.method else { return .unsupported(method) }
        do {
            return .data(try WholeJSON.value(of: await snapshot()))
        } catch {
            return .failure(WholeError(.internal, "Couldn't encode the status: \(error)"))
        }
    }
}
