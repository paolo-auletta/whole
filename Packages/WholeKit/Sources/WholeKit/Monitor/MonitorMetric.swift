/// What the clock reads, one metric per trend: the Monitor's three gauges, each of which can open its trend in the
/// popover, and the Network section's throughput charts. The open trend's metric is the one read every time the clock
/// ticks (`MonitorState.beginTick(at:cadence:readCPU:)`); the others keep the base cadence. The Network section counts
/// as the network's trend while it's shown.
///
/// What each one reads: CPU is the aggregate load, the CPU temperature and, while its trend is open, per-core load.
/// GPU is the GPU load and the GPU temperature. RAM is memory. Network is the download and upload throughput and,
/// while its drawer is open, the apps using it most.
public enum MonitorMetric: Sendable, Hashable, CaseIterable {
    case cpu, gpu, memory, network
}
