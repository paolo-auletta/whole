import ArgumentParser
import WholeKit

/// `whole status`: the app's latest CPU sample, the Monitor's headline values, whether it has Full Disk Access and
/// whether it opens at login.
struct StatusCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract:
            "Show CPU, memory pressure, temperature, free disk, permissions, launch at login and quick capture.",
        discussion: """
            Starts Whole in the background if needed. The request is read-only: it never scans and never
            changes anything. (The installed app turns on launch at login once, the first time it runs.)
            Memory, temperature and disk are read during the request; `whole sys stats` has the details.

            OUTPUT (--json)
              data.findings[]                  Ordered judgments: id, severity, detail,
                                               next (omitted when no command helps);
                                               [] when clear; absent in older apps;
                                               ignore unknown ids and treat unknown
                                               severity as warning
              data.app.flavor                  "debug" or "release"
              data.app.version                 The app's version
              data.app.launchAtLogin           "enabled", "disabled",
                                               "requiresApproval" or "unknown"
                                               (more values may come; treat them
                                               as "unknown")
              data.cpu.usagePercent            0-100, one decimal; null before the
                                               first sample (about 2 s after launch)
              data.cpu.sampledAt               RFC 3339 UTC; null before the first sample
              data.memory.pressure             "normal", "warning" or "critical"; null if
                                               unreadable (more values may come; treat
                                               them as "unknown")
              data.temperatures.hottestCelsius The hotter of the CPU and GPU averages;
                                               null without sensors (virtual machines)
              data.disk.totalBytes             Boot volume size; null when unreadable
              data.disk.availableBytes         Certainly free on the boot volume
              data.permissions.fullDiskAccess  "granted", "denied", "partial" (some
                                               protected folders readable, others
                                               not) or "unknown" (more values may
                                               come; treat them as "unknown")
              data.permissions.protectedRoots  The protected folders checked: name,
                                               path and access ("readable", "denied"
                                               or "unknown"; more values may come)
              data.permissions.screenRecording "granted", "denied" or "unknown" (more
                                               values may come); checked without
                                               asking. Quick capture needs it
              data.quickCapture.enabled        Whether quick capture (copy text from
                                               the screen) is on
              data.quickCapture.shortcut       Its shortcut, for example "⌃⇧⌘O"
              data.quickCapture.active         The shortcut is registered: false when
                                               off or when another app holds it
              data.sampling.state              "running", "slowed" or "paused" (more
                                               values may come; treat them as
                                               "unknown"); while paused, data.cpu is
                                               from before the pause
              data.sampling.intervalSeconds    Seconds between the clock's ticks; null
                                               while paused
              data.sampling.reasons            Why paused or slowed, for example
                                               "screenLocked" or "lowPowerMode" (more
                                               values may come)
              data.sampling.samples            CPU samples taken since the app launched

            EXAMPLES
              whole status
              whole status --json
            """
    )

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let data = try await AppLink(context: context, flavor: flavor).request(StatusService.method)
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do {
                return StatusText.render(try WholeJSON.decode(StatusSnapshot.self, from: data))
            } catch {
                throw WholeError(.internal, "Couldn't read the app's status: \(error)")
            }
        }
    }
}

/// Human output for `whole status`. No color.
enum StatusText {
    static func render(_ status: StatusSnapshot) -> String {
        let name = status.app.flavor.displayName
        let cpu = status.cpu.usagePercent.map { "\(Int($0.rounded()))%" } ?? "measuring…"
        var lines: [String] = []
        // Every finding, including IDs this CLI doesn't know: its detail is written for people. Ignoring unknown IDs
        // is the rule for agents reading the JSON.
        if let findings = status.findings, !findings.isEmpty {
            lines.append("Findings")
            for finding in findings {
                let next = finding.next.map { " → \($0)" } ?? ""
                lines.append("\(finding.severity.rawValue): \(finding.detail)\(next)")
            }
            lines.append("")
        }
        lines.append(row("CPU", cpu))
        // Absent only in a reply from an app that predates them: then there's no line at all.
        if let memory = status.memory { lines.append(row("Memory pressure", TextRow.pressure(memory.pressure))) }
        if let temperatures = status.temperatures {
            let text = temperatures.hottestCelsius.map(TextRow.celsius) ?? SysStatsText.unreadable
            lines.append(row("Temperature", text))
        }
        if let disk = status.disk {
            let text = disk.availableBytes.map { "\(TextRow.diskBytes($0)) available" } ?? SysStatsText.unreadable
            lines.append(row("Disk", text))
        }
        let fullDiskAccessSettings = "→ System Settings › Privacy & Security › Full Disk Access › \(name)"
        switch status.permissions.fullDiskAccess {
        case .granted:
            lines.append(row("Full Disk Access", "Granted"))
        case .denied:
            lines.append(row("Full Disk Access", "Not granted"))
            lines.append(row("", fullDiskAccessSettings))
        case .partial:
            // The roots macOS denied, by name. An unknown root isn't listed: it may be readable.
            let denied = (status.permissions.protectedRoots ?? []).filter { $0.access == .denied }.map(\.name)
            lines.append(row("Full Disk Access", "Partial"))
            if !denied.isEmpty { lines.append(row("", "Not readable: " + denied.joined(separator: ", "))) }
            lines.append(row("", fullDiskAccessSettings))
        case .unknown:
            lines.append(row("Full Disk Access", "Couldn't check"))
        }
        switch status.app.launchAtLogin {
        case .enabled:
            lines.append(row("Launch at login", "On"))
        case .disabled:
            lines.append(row("Launch at login", "Off"))
        case .requiresApproval:
            lines.append(row("Launch at login", "Off (needs approval)"))
            lines.append(row("", "→ System Settings › General › Login Items & Extensions › \(name)"))
        case .unknown:
            lines.append(row("Launch at login", "Couldn't check"))
        }
        if let capture = status.quickCapture {
            let state =
                !capture.enabled
                ? "Off"
                : capture.active ? "On, \(capture.shortcut)" : "On, but \(capture.shortcut) couldn’t be registered"
            lines.append(row("Quick capture", state))
            if capture.enabled, status.permissions.screenRecording == .denied {
                lines.append(row("", "Screen Recording not granted"))
                lines.append(
                    row("", "→ System Settings › Privacy & Security › Screen & System Audio Recording › \(name)"))
            }
        }
        if let sampling = status.sampling, let text = samplingText(sampling) {
            lines.append(row("Sampling", text))
        }
        if let update = status.app.availableUpdate { lines.append(row("Update available", update)) }
        lines += ["", "\(name) \(status.app.version)"]
        return lines.joined(separator: "\n") + "\n"
    }

    /// Nil while sampling runs normally: the row only appears when something is worth explaining.
    private static func samplingText(_ sampling: StatusSnapshot.Sampling) -> String? {
        let reasons = sampling.reasons.map(reasonText).joined(separator: ", ")
        let because = reasons.isEmpty ? "" : " (\(reasons))"
        switch sampling.state {
        case .running: return nil
        case .paused: return "Paused\(because)"
        case .slowed, .unknown:
            guard let interval = sampling.intervalSeconds else { return reasons.isEmpty ? nil : "Unknown\(because)" }
            let seconds = interval == interval.rounded() ? "\(Int(interval))" : "\(interval)"
            return "Every \(seconds) s\(because)"
        }
    }

    private static func reasonText(_ reason: String) -> String {
        switch SamplingReason(rawValue: reason) {
        case .systemSleep: "Mac asleep"
        case .displaySleep: "displays asleep"
        case .screenLocked: "screen locked"
        case .sessionInactive: "another user is active"
        case .lowPowerMode: "Low Power Mode"
        case .thermalSerious: "Mac is hot"
        case .thermalCritical: "Mac is very hot"
        case nil: reason
        }
    }

    private static func row(_ label: String, _ value: String) -> String { TextRow.row(label, value) }
}
