/// What the Monitor item and its popover show: the latest values and their sparkline histories.
///
/// The app applies each clock tick here on the main thread. The values read on the clock (CPU, temperatures, GPU load and memory) keep their history
/// all the time; it's a few hundred numbers in fixed buffers, and the popover opens with every trend's line already
/// drawn. The disk and its history exist only while the popover is open (`endDetail()` drops them), and per-core load
/// only while the CPU trend is open (`endTrend()` drops it).
///
/// Each tick reads only the metrics that are due (`metricsDue(at:cadence:)`): all of them while no trend is open, and
/// while one is, its metric on every tick (the clock then ticks at the cadence's `focused` interval) and the others once
/// the `base` interval has passed since their last tick. So with the RAM trend open, memory gets a point every second
/// and the CPU, GPU and the menu bar title every 3 s, from the one clock.
///
/// It also gates the background reads (`beginTick(at:cadence:readCPU:)`, `beginRead()`, `finish(_:readings:)`): one
/// read runs at a time, a read started before a pause is dropped, and detail is applied only to the popover session
/// (and per-core load only to the trend session) that asked for it.
public struct MonitorState: Sendable, Equatable {
    /// Aggregate CPU load from 0 to 1.
    public private(set) var cpu: Double?
    public private(set) var temperatures: Temperatures?
    /// Load per core from 0 to 1, in the kernel's core order. Only while the CPU trend is open.
    public private(set) var cores: [Double]?
    /// GPU load from 0 to 1. Read on the clock, like the CPU.
    public private(set) var gpu: Double?
    /// Read on the clock, like the CPU.
    public private(set) var memory: MemoryUsage?
    /// Only while the popover is open.
    public private(set) var disk: DiskUsage?
    /// Download and upload throughput, in bits per second. Read on the clock, like the CPU.
    public private(set) var network: NetworkRate?
    /// The apps using the network most, busiest first. Only while the Network section shows (nil otherwise):
    /// `baseline` until its second read (the first is the baseline), `unavailable` when the last read failed (the
    /// ranking it showed goes), and the apps after that.
    public private(set) var apps: NetworkAppsReading?

    /// How far back each trend goes: three minutes, whatever the clock's interval. A metric's values are 3 s apart,
    /// and 1 s apart while its own trend is open, so a trend often mixes both; it's drawn on a time axis, so that's
    /// fine. It's also how long a pause may last before the trends start over (`resumed(at:)`).
    public static let trendWindow: Duration = .seconds(180)
    /// Room for `trendWindow` at the fastest interval (the metric's own trend open), so a trend open for minutes still
    /// spans it. Every metric gets it: any of them can be the one whose trend opens.
    public static let trendCapacity = Int(trendWindow / SamplingPolicy.trendInterval)

    public private(set) var cpuHistory = Self.trendHistory()
    public private(set) var cpuTemperatureHistory = Self.trendHistory()
    public private(set) var gpuTemperatureHistory = Self.trendHistory()
    public private(set) var gpuHistory = Self.trendHistory()
    /// Used memory as a share of the total, from 0 to 1.
    public private(set) var memoryHistory = Self.trendHistory()
    /// Download and upload throughput, in bits per second: the Network section's charts.
    public private(set) var downloadHistory = Self.trendHistory()
    public private(set) var uploadHistory = Self.trendHistory()
    /// Available disk space in bytes, one value per disk read (every `MonitorSampler.diskInterval`): two minutes.
    public private(set) var diskHistory = MonitorHistory(capacity: 12)

    /// Whether detail readings are kept: true between `beginDetail()` and `endDetail()`.
    public private(set) var showsDetail = false
    /// The metric whose trend is open, between `beginTrend(_:)` and `endTrend()`. It's read on every tick; per-core
    /// load is read and kept only while it's the CPU.
    public private(set) var trend: MonitorMetric?
    /// Whether a trend is open.
    public var showsTrend: Bool { trend != nil }
    /// Whether the apps using the network are read: between `beginApps()` and `endApps()`, while the Network section's
    /// drawer is open.
    public private(set) var showsApps = false
    /// The direction the apps are ranked by while they're read: the open chart's (`beginApps(_:)`).
    public private(set) var appsRanking: NetworkDirection?

    /// Whether a background read is running. Reads never queue up behind it.
    public private(set) var readInFlight = false
    /// Pauses so far: a read started before the latest pause is dropped.
    private var pauses = 0
    private var isPaused = false
    /// When sampling paused, for `resumed(at:)`.
    private var pausedAt: ContinuousClock.Instant?
    /// Popover sessions so far (each open and each close starts one): detail goes only to the session that asked.
    private var sessions = 0
    /// Trend sessions so far (each open, switch and close starts one): per-core load goes only to the one that asked.
    private var trendSessions = 0
    /// Apps sessions so far (each open and close of the Network section's drawer starts one): the apps go only to the
    /// one that asked.
    private var appsSessions = 0
    /// When each metric was last taken by a tick (whether its read ran or the tick was recorded alone), for
    /// `metricsDue(at:cadence:)`.
    private var lastTicks: [MonitorMetric: ContinuousClock.Instant] = [:]
    /// The latest tick that came while a read was running. Its read starts as soon as that one finishes.
    private var waitingTick: Tick?
    /// A tick was recorded after the running read started, so that read's results are out of date.
    private var readSuperseded = false
    /// The next read starts over (`MonitorRequest.restart`): at launch, when the popover opens, after a pause.
    private var restartDue = true
    /// The next read forgets the throughput's baseline (`MonitorRequest.restartNetwork`): after a pause.
    private var restartNetworkDue = false
    /// The next read forgets the apps' baseline (`MonitorRequest.restartApps`): when the Network section shows.
    private var restartAppsDue = false

    /// A clock tick: the metrics it reads, and the CPU load read on the main thread if the CPU is one of them.
    private struct Tick: Sendable, Equatable {
        var metrics: Set<MonitorMetric>
        var cpu: Double?
        var time: ContinuousClock.Instant
    }

    public init() {}

    private static func trendHistory() -> MonitorHistory {
        MonitorHistory(capacity: trendCapacity, maxAge: trendWindow)
    }

    /// Used memory as a share of the total, from 0 to 1. Nil when memory can't be read.
    public var memoryShare: Double? { memory.flatMap(Self.usedShare) }

    /// `CPU% · temp`, with the CPU temperature. The menu bar item is an icon now; this stays for live values as an
    /// option (VISION "What the menu bar items show") and as the tests' compact view of the CPU and its temperature.
    public var menuBarTitle: String {
        MonitorFormat.menuBarTitle(cpu: cpu, temperature: temperatures?.cpu)
    }

    /// A clock tick at `time`. It takes the metrics due (`metricsDue(at:cadence:)`) and, if the CPU is one of them,
    /// calls `readCPU` for the aggregate load (read on the main thread; it isn't read otherwise, so its delta spans the
    /// CPU's own interval). Returns the ticket for its background read, or nil while another read is running: the tick
    /// then waits and its read starts when that one finishes. If a newer tick comes first (a read stalled for a whole
    /// interval), the older one is recorded on its own, with a gap in the lines its read would have drawn. The CPU
    /// point is placed at `time`, however late its read finishes.
    public mutating func beginTick(
        at time: ContinuousClock.Instant = .now, cadence: SamplingCadence, readCPU: () -> Double?
    ) -> MonitorTicket? {
        guard !isPaused else { return nil }
        let metrics = metricsDue(at: time, cadence: cadence)
        for metric in metrics { lastTicks[metric] = time }
        return begin(Tick(metrics: metrics, cpu: metrics.contains(.cpu) ? readCPU() : nil, time: time))
    }

    /// The metrics a tick at `time` reads. Every one while no trend is open. While one is, its metric always, and each
    /// other one once `cadence.base` has passed since its last tick, less half a tick of slack so the timer's leeway
    /// can't push it to the tick after: with 1 s ticks and a 3 s base, every third tick. Measured in time, not ticks,
    /// so it holds when the clock's interval changes (back-off, a trend opening).
    public func metricsDue(at time: ContinuousClock.Instant, cadence: SamplingCadence) -> Set<MonitorMetric> {
        guard let trend else { return Set(MonitorMetric.allCases) }
        let due = cadence.base - cadence.focused / 2
        return Set(
            MonitorMetric.allCases.filter { metric in
                metric == trend || lastTicks[metric].map { time - $0 >= due } ?? true
            })
    }

    /// When the next value on the base cadence falls due: the oldest last tick among the metrics other than the open
    /// trend's, plus `cadence.base`. A clock whose interval changes (a trend closing, a back-off) starts from here
    /// rather than a whole interval later, so those values stay `base` apart. Nil before the first tick.
    public func nextDue(cadence: SamplingCadence) -> ContinuousClock.Instant? {
        MonitorMetric.allCases.filter { $0 != trend }.compactMap { lastTicks[$0] }.min().map { $0 + cadence.base }
    }

    private mutating func begin(_ tick: Tick) -> MonitorTicket? {
        guard readInFlight else { return start(tick.metrics, tick: tick) }
        if let stalled = waitingTick { recordAlone(stalled) }
        waitingTick = tick
        return nil
    }

    /// The read the popover starts when it opens, and a trend when it opens or switches. It reads every metric, or
    /// only the open trend's (with its per-core load for the CPU), so the others keep their cadence. Nil while another
    /// read is running or sampling is paused: the running read's `finish(_:readings:)` then starts it.
    public mutating func beginRead() -> MonitorTicket? {
        guard !isPaused, !readInFlight else { return nil }
        return start(trend.map { [$0] } ?? Set(MonitorMetric.allCases), tick: nil)
    }

    /// Applies a finished read, unless sampling paused since it started. If a later tick was recorded without it, only
    /// its disk reading is kept. Its detail is applied only if the popover session that asked for it is still the
    /// current one, and its per-core load only if the trend session is. Returns the next read to start now, if any: a
    /// tick that waited, or the read of a popover or trend that opened while this one ran.
    public mutating func finish(_ ticket: MonitorTicket, readings: MonitorReadings) -> MonitorTicket? {
        readInFlight = false
        defer { readSuperseded = false }
        if ticket.pause == pauses {
            if !readSuperseded {
                if ticket.isTick, ticket.request.metrics.contains(.cpu) {
                    cpu = ticket.cpu
                    cpuHistory.append(ticket.cpu, at: ticket.time)
                }
                // The popover's and the trend's reads aren't ticks: they update the values they read without adding
                // a point, so the lines keep their cadence.
                apply(
                    readings, metrics: ticket.request.metrics, detail: ticket.session == sessions,
                    cores: ticket.trendSession == trendSessions, apps: ticket.appsSession == appsSessions,
                    appendPoints: ticket.isTick)
            } else if ticket.session == sessions {
                // Its per-tick lines are out of date, but the disk is read only every `diskInterval`: dropping it
                // would leave the disk blank until the next one. The apps likewise: a failed read dropped here would
                // leave the last ranking up as if current (a `nettop` stalled to its deadline is what supersedes a
                // read), and their next read is seconds away.
                applyApps(readings, current: ticket.appsSession == appsSessions)
                applyDisk(readings)
            }
        }
        if let waiting = waitingTick {
            waitingTick = nil
            return begin(waiting)
        }
        let detailDue = showsDetail && ticket.session != sessions
        let trendDue = showsTrend && ticket.trendSession != trendSessions
        let appsDue = showsApps && ticket.appsSession != appsSessions
        return detailDue || trendDue || appsDue ? beginRead() : nil
    }

    /// Starts a read of `metrics`, for `tick` or (nil) for the popover's or a trend's own read. The request is built
    /// now, from the current popover and trend.
    private mutating func start(_ metrics: Set<MonitorMetric>, tick: Tick?) -> MonitorTicket {
        readInFlight = true
        let apps = showsDetail && showsApps
        defer {
            restartDue = false
            restartNetworkDue = false
            if apps { restartAppsDue = false }
        }
        return MonitorTicket(
            pause: pauses, session: sessions, trendSession: trendSessions, appsSession: appsSessions,
            isTick: tick != nil, cpu: tick?.cpu, time: tick?.time ?? .now,
            request: MonitorRequest(
                metrics: metrics, detail: showsDetail, cores: trend == .cpu && metrics.contains(.cpu),
                apps: apps, appsRanking: apps ? appsRanking : nil, restart: restartDue,
                restartNetwork: restartNetworkDue,
                restartApps: apps && restartAppsDue))
    }

    /// Applies a tick's CPU load and readings directly, without the read gate. For tests: the app goes through
    /// `beginTick(at:cadence:readCPU:)` and `finish(_:readings:)`.
    mutating func record(cpu: Double?, readings: MonitorReadings) {
        self.cpu = cpu
        cpuHistory.append(cpu)
        record(readings)
    }

    /// A tick whose read never ran, because the one before it stalled. The stalled read's results are now older than
    /// this tick, so they're dropped when it finishes.
    private mutating func recordAlone(_ tick: Tick) {
        let time = tick.time
        if tick.metrics.contains(.cpu) {
            cpu = tick.cpu
            cpuHistory.append(tick.cpu, at: time)
            cpuTemperatureHistory.appendGap(at: time)
        }
        if tick.metrics.contains(.gpu) {
            gpuTemperatureHistory.appendGap(at: time)
            gpuHistory.appendGap(at: time)
        }
        if tick.metrics.contains(.memory) { memoryHistory.appendGap(at: time) }
        if tick.metrics.contains(.network) {
            downloadHistory.appendGap(at: time)
            uploadHistory.appendGap(at: time)
        }
        readSuperseded = true
    }

    /// Applies readings directly, without the read gate. For tests: the app goes through `finish(_:readings:)`.
    ///
    /// Temperatures, GPU load and memory are applied always. The disk is applied only while `showsDetail`, and
    /// per-core load only while the CPU trend is open: a read without them leaves the shown values alone, and so does
    /// one that skipped the disk.
    mutating func record(_ readings: MonitorReadings) {
        apply(readings, metrics: Set(MonitorMetric.allCases), detail: true, cores: true, apps: true, appendPoints: true)
    }

    /// Applies the values of `metrics` only, the ones the read asked for: the CPU's temperature with the CPU, the
    /// GPU's with the GPU (the sensor reads both; the other keeps its value and cadence).
    private mutating func apply(
        _ readings: MonitorReadings, metrics: Set<MonitorMetric>, detail: Bool, cores coresCurrent: Bool,
        apps appsCurrent: Bool, appendPoints: Bool
    ) {
        let time = readings.measuredAt ?? .now
        let cpuRead = metrics.contains(.cpu)
        let gpuRead = metrics.contains(.gpu)
        let memoryRead = metrics.contains(.memory)
        let networkRead = metrics.contains(.network)
        if cpuRead || gpuRead {
            temperatures = Self.merged(temperatures, readings.temperatures, cpu: cpuRead, gpu: gpuRead)
        }
        if gpuRead { gpu = readings.gpu }
        if memoryRead { memory = readings.memory }
        if networkRead { network = readings.network }
        if appendPoints {
            if cpuRead { cpuTemperatureHistory.append(readings.temperatures?.cpu, at: time) }
            if gpuRead {
                gpuTemperatureHistory.append(readings.temperatures?.gpu, at: time)
                gpuHistory.append(readings.gpu, at: time)
            }
            if memoryRead { memoryHistory.append(memoryShare, at: time) }
            if networkRead {
                downloadHistory.append(readings.network?.download, at: time)
                uploadHistory.append(readings.network?.upload, at: time)
            }
        }
        guard showsDetail, detail else { return }
        if trend == .cpu, coresCurrent, readings.coresRead { cores = readings.cores }
        applyApps(readings, current: appsCurrent)
        applyDisk(readings)
    }

    /// The apps read, for the drawer's session that asked (`current`). The baseline read has no rates: the list keeps
    /// what it showed (finding, as the section shows, or unavailable after a failed read). A failed read replaces the
    /// ranking: an old one would pass for current.
    private mutating func applyApps(_ readings: MonitorReadings, current: Bool) {
        guard showsDetail, showsApps, current, let read = readings.apps, read != .baseline else { return }
        apps = read
    }

    /// `new`'s CPU and GPU temperatures where they were read, `old`'s where they weren't. Nil when neither is known.
    private static func merged(_ old: Temperatures?, _ new: Temperatures?, cpu: Bool, gpu: Bool) -> Temperatures? {
        if cpu, gpu { return new }
        let cpuValue = cpu ? new?.cpu : old?.cpu
        let gpuValue = gpu ? new?.gpu : old?.gpu
        guard cpuValue != nil || gpuValue != nil, let source = new?.source ?? old?.source else { return nil }
        return Temperatures(cpu: cpuValue, gpu: gpuValue, source: source)
    }

    private mutating func applyDisk(_ readings: MonitorReadings) {
        guard showsDetail, readings.diskRead else { return }
        disk = readings.disk
        diskHistory.append(readings.disk.map { Double($0.availableBytes) })
    }

    /// The popover opened: keep detail readings from now on.
    public mutating func beginDetail() {
        showsDetail = true
        sessions += 1
        restartDue = true  // A fresh per-core baseline, and the disk read right away.
    }

    /// The popover closed: drop the detail values (the disk and, with its trend, per-core load) and the disk's
    /// history. GPU load and memory are read on the clock, so they and their trends stay.
    public mutating func endDetail() {
        if showsTrend { endTrend() }  // A trend lives in the popover.
        if showsApps { endApps() }
        showsDetail = false
        sessions += 1
        disk = nil
        diskHistory.removeAll()
    }

    /// A trend opened in the popover, or the open one switched to `metric`: read `metric` on every tick from now on,
    /// and per-core load while it's the CPU. Each metric is a trend session of its own, so per-core load read for the
    /// CPU's never lands in another's.
    public mutating func beginTrend(_ metric: MonitorMetric) {
        guard metric != trend else { return }
        if trend == .network, showsApps { endApps() }  // The drawer lives in the Network section.
        trend = metric
        trendSessions += 1
        cores = nil
    }

    /// The trend closed: drop per-core load.
    public mutating func endTrend() {
        if trend == .network, showsApps { endApps() }
        trend = nil
        trendSessions += 1
        cores = nil
    }

    /// A Network chart's drawer opened: read the apps using the network (`MonitorRequest.apps`) from now on, ranked by
    /// that chart's direction (both together when nil). Each direction is a session of its own: switching ends the
    /// last one first.
    public mutating func beginApps(_ ranking: NetworkDirection? = nil) {
        guard !showsApps || ranking != appsRanking else { return }
        if showsApps { endApps() }
        showsApps = true
        appsRanking = ranking
        appsSessions += 1
        restartAppsDue = true
        apps = .baseline
    }

    /// The drawer closed: drop the apps.
    public mutating func endApps() {
        showsApps = false
        appsRanking = nil
        appsSessions += 1
        apps = nil
    }

    /// Sampling paused: a read already running is dropped when it finishes, and a waiting tick is forgotten.
    public mutating func paused(at time: ContinuousClock.Instant = .now) {
        pauses += 1
        isPaused = true
        pausedAt = time
        waitingTick = nil
    }

    /// Sampling resumed after a pause, at `time`. After a pause longer than `trendWindow` the trends start over: the
    /// first new value would push every older one out of the window anyway, and until it came the chart would show
    /// only stale readings. After a shorter one, every line gets a break, so the charts don't join readings across the
    /// pause.
    public mutating func resumed(at time: ContinuousClock.Instant = .now) {
        isPaused = false
        restartDue = true
        restartNetworkDue = true  // The throughput's baseline is from before the pause.
        if showsApps {
            // The ranking is from before the pause, and the apps' baseline starts over (`restart`): the drawer finds
            // them again rather than show it as current.
            apps = .baseline
            restartAppsDue = true
        }
        let startOver = pausedAt.map { time - $0 > Self.trendWindow } ?? false
        pausedAt = nil
        for history in [
            \MonitorState.cpuHistory, \.cpuTemperatureHistory, \.gpuTemperatureHistory, \.gpuHistory, \.memoryHistory,
            \.downloadHistory, \.uploadHistory, \.diskHistory,
        ] {
            if startOver {
                self[keyPath: history].removeAll()
            } else {
                self[keyPath: history].appendGap(at: time)
            }
        }
    }

    private static func usedShare(_ memory: MemoryUsage) -> Double? {
        memory.totalBytes > 0 ? Double(memory.usedBytes) / Double(memory.totalBytes) : nil
    }
}

/// One background read, from `MonitorState.beginTick(at:cadence:readCPU:)` or `beginRead()`, handed back to `finish(_:readings:)`.
public struct MonitorTicket: Sendable, Equatable {
    fileprivate let pause: Int
    fileprivate let session: Int
    fileprivate let trendSession: Int
    fileprivate let appsSession: Int
    /// A clock tick's read, which adds points. The popover's and a trend's own reads don't.
    fileprivate let isTick: Bool
    /// The tick's CPU load, applied with the read's results so the title changes at most once per tick. Only when
    /// the tick read the CPU (`request.metrics`).
    fileprivate let cpu: Double?
    /// When the tick was taken (and its CPU load read).
    fileprivate let time: ContinuousClock.Instant
    /// What to read, from the popover state when the read was started.
    public let request: MonitorRequest
}
