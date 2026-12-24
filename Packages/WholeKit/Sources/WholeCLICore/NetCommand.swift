import ArgumentParser
import Foundation
import WholeKit

/// `whole net`: the network's throughput now and the last speed test; `whole net speedtest` runs one.
struct NetCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "net",
        abstract: "Show the network's throughput now and the last speed test.",
        discussion: """
            Starts Whole in the background if needed. Read-only. The throughput is measured during the request,
            over about half a second, all network interfaces together (not loopback or VPN tunnels, whose
            traffic is counted on the interface they use). Run `whole net speedtest` for a speed test.

            OUTPUT (--json)
              data.sampledAt                         RFC 3339 UTC, when the window ended
              data.throughput.downloadBitsPerSecond  Bits per second received, null if
                                                     unreadable or nothing to compare
              data.throughput.uploadBitsPerSecond    Bits per second sent
              data.throughput.windowMs               Milliseconds the rates cover
              data.speedTest.state                   "idle", "running", "stopping" (a
                                                     stopped test's process is exiting) or
                                                     "finishing" (a timed-out test's process
                                                     is exiting); in the last two a new test
                                                     waits for it. More values may come;
                                                     treat them as "unknown"
              data.speedTest.last                    The last finished test (see `whole net
                                                     speedtest`), or null
              data.speedTest.progress                Only while one runs: its figures so far

            EXAMPLES
              whole net
              whole net --json
            """,
        subcommands: [NetSpeedTestCommand.self, NetDiagnoseCommand.self]
    )

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let data = try await AppLink(context: context, flavor: flavor).request(NetworkService.statusMethod)
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do {
                return NetText.render(try WholeJSON.decode(NetworkStatus.self, from: data))
            } catch {
                throw WholeError(.internal, "Couldn't read the app's network status: \(error)")
            }
        }
    }
}

/// `whole net speedtest`: one speed test with Apple's `networkQuality`, run now.
struct NetSpeedTestCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "speedtest",
        abstract: "Run a speed test now: download, then upload, and the idle latency.",
        discussion: """
            Starts Whole in the background if needed. Runs Apple's networkQuality from the app, the download
            and then the upload, which takes about 15 seconds and uses real data on your connection (a few
            hundred megabytes on a fast line). One test runs at a time: while one runs (from the menu bar or
            another command), this joins it. Shows its progress on stderr when that's a terminal. Ctrl-C stops
            a test this command started. A test stops after 25 seconds. Starting one within a minute of the
            last one a command started fails with speed-test-cooldown; too many commands waiting on one, with
            speed-test-busy.

            OUTPUT (--json)
              data.testedAt                    RFC 3339 UTC, when the test started
              data.durationMs                  How long it ran
              data.downloadBitsPerSecond       Download capacity, bits per second
              data.uploadBitsPerSecond         Upload capacity, bits per second
              data.idleLatencyMs               Round trip with the line idle, one
                                               decimal
              data.interface                   The interface it ran on ("en0")
            A value the test didn't measure is null.

            EXAMPLES
              whole net speedtest
              whole net speedtest --json
            """
    )

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        var onProgress: (@Sendable (JSONValue) -> Void)?
        if let statusLine = context.statusLine {
            statusLine(NetText.progress(.starting))
            onProgress = { data in
                guard let progress = try? WholeJSON.decode(SpeedTestProgress.self, from: data) else { return }
                statusLine(NetText.progress(progress))
            }
        }
        defer { context.statusLine?("") }
        let data = try await AppLink(context: context, flavor: flavor).request(
            NetworkService.speedTestMethod, waitsForever: true, onProgress: onProgress)
        return CommandOutput(data: data) { () throws(WholeError) -> String in
            do {
                return NetText.render(try WholeJSON.decode(SpeedTestResult.self, from: data))
            } catch {
                throw WholeError(.internal, "Couldn't read the app's speed test: \(error)")
            }
        }
    }
}

/// Human output for `whole net`. No color.
enum NetText {
    static func render(_ status: NetworkStatus, now: Date = Date()) -> String {
        var lines = [
            TextRow.row("Download", rate(status.throughput.downloadBitsPerSecond)),
            TextRow.row("Upload", rate(status.throughput.uploadBitsPerSecond)),
        ]
        if status.speedTest.state == "running" {
            lines.append(TextRow.row("Speed test", "Running…"))
        } else if status.speedTest.state == "stopping" {
            lines.append(TextRow.row("Speed test", "Stopping…"))
        } else if status.speedTest.state == "finishing" {
            // The last test timed out: `last` is the one before, so it isn't shown as this one's result.
            lines.append(TextRow.row("Speed test", "Timed out; its process is still exiting"))
        } else if let last = status.speedTest.last {
            lines.append(
                TextRow.row(
                    "Speed test",
                    "\(DiskFormat.age(of: last.testedAt, now: now).capitalizedFirst)"
                        + ": \(rate(last.downloadBitsPerSecond)) down, \(rate(last.uploadBitsPerSecond)) up"))
            lines.append(TextRow.row("", "\(NetworkFormat.milliseconds(last.idleLatencyMs)) idle latency"))
        } else {
            lines.append(TextRow.row("Speed test", "Not run yet → whole net speedtest"))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func render(_ result: SpeedTestResult) -> String {
        var lines = [
            TextRow.row("Download", rate(result.downloadBitsPerSecond)),
            TextRow.row("Upload", rate(result.uploadBitsPerSecond)),
            TextRow.row("Idle latency", NetworkFormat.milliseconds(result.idleLatencyMs)),
        ]
        if let interface = result.interface {
            lines.append(TextRow.row("Interface", DiskAnalyzeText.printable(interface)))
        }
        lines.append(TextRow.row("Took", DiskFormat.duration(milliseconds: result.durationMs)))
        return lines.joined(separator: "\n") + "\n"
    }

    /// The status line while a test runs: `Starting the speed test…`, then `Testing download… 233 Mbps`, then
    /// `Testing upload… 331 Mbps  (↓ 233 Mbps)`.
    static func progress(_ progress: SpeedTestProgress) -> String {
        switch progress.phase {
        case .starting:
            return "Starting the speed test…"
        case .download:
            return "Testing download… \(figure(progress.downloadBitsPerSecond))"
        case .upload:
            return
                "Testing upload… \(figure(progress.uploadBitsPerSecond))  (↓ \(figure(progress.downloadBitsPerSecond)))"
        }
    }

    /// A live figure, or `—` before it has one.
    private static func figure(_ bitsPerSecond: Int64?) -> String {
        NetworkFormat.rate(bitsPerSecond.map(Double.init))
    }

    /// A rate, or `Couldn't read`.
    private static func rate(_ bitsPerSecond: Int64?) -> String {
        bitsPerSecond.map { NetworkFormat.rate(Double($0)) } ?? SysStatsText.unreadable
    }
}

extension String {
    /// `just now` → `Just now`.
    fileprivate var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
