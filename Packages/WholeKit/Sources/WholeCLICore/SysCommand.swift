import ArgumentParser
import WholeKit

/// `whole sys`: the Monitor's data. A group; `stats` is its one command for now.
struct SysCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sys",
        abstract: "Read what the Monitor shows, and the apps using the most of it.",
        subcommands: [SysStatsCommand.self, SysConsumersCommand.self, SysQuitCommand.self]
    )

    @OptionGroup var output: OutputOptions
}

/// `whole sys stats`: everything the Monitor popover shows, read on demand.
struct SysStatsCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "stats",
        abstract: "Show CPU (total and per core), GPU, memory, temperatures and disk, read now.",
        discussion: """
            Starts Whole in the background if needed. Read-only. Every value is read during the request, so it
            is never stale: CPU load is measured over about half a second, which is roughly how long the
            command takes. A value that can't be read is null (temperatures and GPU on a virtual machine,
            for example), never a fake zero.

            OUTPUT (--json)
              data.sampledAt                   RFC 3339 UTC, when the snapshot was complete
              data.cpu.usagePercent            0-100, one decimal, all cores together
              data.cpu.cores[].usagePercent    0-100 per core, in the kernel's core
                                               order; null for a core with no ticks;
                                               cores is null if not measurable
              data.cpu.windowMs                Milliseconds the CPU load covers
              data.gpu.usagePercent            0-100, the busiest GPU
              data.memory.totalBytes           Physical memory
              data.memory.usedBytes            Activity Monitor's "Memory Used": app +
                                               wired + compressed
              data.memory.appBytes             Also wiredBytes, compressedBytes,
                                               cachedBytes
              data.memory.pressure             "normal", "warning" or "critical" (more
                                               values may come; treat them as
                                               "unknown")
              data.temperatures.cpuCelsius     Average of the CPU sensors
              data.temperatures.gpuCelsius     Average of the GPU sensors
              data.temperatures.hottestCelsius The higher of the two
              data.disk.totalBytes             Boot volume size
              data.disk.availableBytes         Certainly free now
              data.disk.purgeableBytes         macOS's estimate of what it could free

            EXAMPLES
              whole sys stats
              whole sys stats --json
            """
    )

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let data = try await AppLink(context: context, flavor: flavor).request(SystemStatsService.method)
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do {
                return SysStatsText.render(try WholeJSON.decode(SystemStats.self, from: data))
            } catch {
                throw WholeError(.internal, "Couldn't read the app's system stats: \(error)")
            }
        }
    }
}

/// Human output for `whole sys stats`. No color.
enum SysStatsText {
    static let unreadable = "Couldn't read"

    static func render(_ stats: SystemStats) -> String {
        var lines = [TextRow.row("CPU", stats.cpu.usagePercent.map(TextRow.percent) ?? unreadable)]
        if let cores = stats.cpu.cores, !cores.isEmpty {
            let values = cores.map { $0.usagePercent.map(TextRow.percent) ?? "?" }
            for (index, start) in stride(from: 0, to: values.count, by: 8).enumerated() {
                let chunk = values[start..<min(start + 8, values.count)].joined(separator: " ")
                lines.append(TextRow.row(index == 0 ? "Cores" : "", chunk))
            }
        }
        lines.append(TextRow.row("GPU", stats.gpu.usagePercent.map(TextRow.percent) ?? unreadable))
        lines.append(TextRow.row("Memory", memoryText(stats.memory)))
        lines.append(TextRow.row("Memory pressure", TextRow.pressure(stats.memory.pressure)))
        lines.append(TextRow.row("Temperature", temperatureText(stats.temperatures)))
        lines.append(TextRow.row("Disk", diskText(stats.disk)))
        return lines.joined(separator: "\n") + "\n"
    }

    private static func memoryText(_ memory: SystemStats.Memory) -> String {
        guard let used = memory.usedBytes, let total = memory.totalBytes else { return unreadable }
        return "\(TextRow.memoryBytes(used)) of \(TextRow.memoryBytes(total)) used"
    }

    private static func temperatureText(_ temperatures: SystemStats.Temperature) -> String {
        var parts: [String] = []
        if let cpu = temperatures.cpuCelsius { parts.append("CPU \(TextRow.celsius(cpu))") }
        if let gpu = temperatures.gpuCelsius { parts.append("GPU \(TextRow.celsius(gpu))") }
        return parts.isEmpty ? unreadable : parts.joined(separator: ", ")
    }

    private static func diskText(_ disk: SystemStats.Disk) -> String {
        guard let available = disk.availableBytes else { return unreadable }
        var text = "\(TextRow.diskBytes(available)) available"
        if let purgeable = disk.purgeableBytes, purgeable > 0 {
            text += " (+\(TextRow.diskBytes(purgeable)) purgeable)"
        }
        if let total = disk.totalBytes { text += " of \(TextRow.diskBytes(total))" }
        return text
    }
}

/// Shared formatting for human output.
enum TextRow {
    static func row(_ label: String, _ value: String) -> String {
        label.padding(toLength: 19, withPad: " ", startingAt: 0) + value
    }

    /// A rounded whole percentage, like the menu bar.
    static func percent(_ value: Double) -> String { "\(Int(value.rounded()))%" }

    static func celsius(_ value: Double) -> String { "\(Int(value.rounded())) °C" }

    static func pressure(_ pressure: SystemStats.Memory.Pressure?) -> String {
        switch pressure {
        case .normal: "Normal"
        case .warning: "Warning"
        case .critical: "Critical"
        case .unknown: "Unknown"
        case nil: SysStatsText.unreadable
        }
    }

    /// Memory in binary units with macOS's "GB" label, as Activity Monitor and About This Mac show it (16 GiB is
    /// "16.0 GB").
    static func memoryBytes(_ bytes: UInt64) -> String { DiskFormat.scaled(bytes, base: 1024) }

    /// Disk space in decimal units, as Finder and Disk Utility show it.
    static func diskBytes(_ bytes: UInt64) -> String { DiskFormat.bytes(bytes) }
}
