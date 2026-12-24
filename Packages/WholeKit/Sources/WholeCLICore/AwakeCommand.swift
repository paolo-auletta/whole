import ArgumentParser
import Foundation
import WholeKit

/// `whole awake`: whether Keep awake runs; `whole awake start` and `whole awake stop` run it.
struct AwakeCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "awake",
        abstract: "Show whether Whole keeps the Mac awake, and until when.",
        discussion: """
            Starts Whole in the background if needed. Read-only. Keep awake is the menu bar's Awake section:
            `whole awake start` turns it on, `whole awake stop` turns it off.

            OUTPUT (--json)
              data.state                 "on" or "off". More values may come
              data.startedAt             RFC 3339 UTC, null while off
              data.endsAt                RFC 3339 UTC; null while off or until stopped
              data.remainingSeconds      Whole seconds left; null while off or until
                                         stopped
              data.duration              "30m", "2h" or "indefinitely"; null while off
              data.lidClosed.requested   Whether it was asked to keep the Mac awake with
                                         the lid closed
              data.lidClosed.state       "off", "starting", "holding", "needs-approval"
                                         (allow Whole in System Settings › General ›
                                         Login Items & Extensions), "unavailable" or
                                         "low-battery"

            EXAMPLES
              whole awake
              whole awake --json
            """,
        subcommands: [AwakeStartCommand.self, AwakeStopCommand.self]
    )

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let data = try await AppLink(context: context, flavor: flavor).request(AwakeService.statusMethod)
        return try AwakeText.output(data)
    }
}

/// `whole awake start`: keeps the Mac awake for a length, or until stopped.
struct AwakeStartCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "start",
        abstract: "Keep the Mac awake for a while, or until stopped.",
        discussion: """
            Starts Whole in the background if needed. Keeps the Mac and its display from sleeping when idle, as
            the menu bar's Awake section does, and shows in it. While Keep awake runs, this replaces its length
            (counted from now) and its lid choice. A length is minutes or hours (30m, 90, 2h, 1h30m) up to a
            week. Turning it off (`whole awake stop`, or the menu bar) ends it for everyone, as does quitting
            Whole.

            --lid-closed also keeps the Mac awake with its lid closed. That needs a helper the user allows once
            in System Settings › General › Login Items & Extensions; until then lidClosed.state is
            "needs-approval" and the Mac still sleeps when its lid closes. On battery at or below 10 % the lid is let
            go, so a closed Mac can sleep (lidClosed.state "low-battery").

            OUTPUT (--json)
              The shape of `whole awake`'s data.

            EXAMPLES
              whole awake start --for 2h
              whole awake start --indefinitely --lid-closed
            """
    )

    @Option(name: .customLong("for"), help: "How long: 30m, 2h, 1h30m.")
    var length: String?

    @Flag(help: "Until stopped.")
    var indefinitely = false

    @Flag(help: "Also with the lid closed.")
    var lidClosed = false

    @OptionGroup var output: OutputOptions

    func validate() throws {
        if (length == nil) == !indefinitely {
            throw ValidationError("Give a length with --for (30m, 2h), or --indefinitely.")
        }
        if let length, AwakeDuration(token: length) == nil {
            throw ValidationError("--for takes minutes or hours (30m, 90, 2h, 1h30m) up to a week.")
        }
    }

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let duration = indefinitely ? AwakeDuration.indefinitely : length.flatMap(AwakeDuration.init(token:))
        guard let duration else { throw WholeError(.usage, "Give a length with --for, or --indefinitely.") }
        let params: JSONValue
        do {
            params = try WholeJSON.value(of: AwakeStartRequest(duration: duration.token, lidClosed: lidClosed))
        } catch {
            throw WholeError(.internal, "Couldn't encode the request: \(error)")
        }
        let data = try await AppLink(context: context, flavor: flavor).request(
            AwakeService.startMethod, params: params)
        return try AwakeText.output(data)
    }
}

/// `whole awake stop`: lets the Mac sleep again.
struct AwakeStopCommand: ParsableCommand, WholeRunnable {
    static let configuration = CommandConfiguration(
        commandName: "stop",
        abstract: "Let the Mac sleep again.",
        discussion: """
            Starts Whole in the background if needed. Turns Keep awake off, however it was started. Nothing
            happens when it's already off.

            OUTPUT (--json)
              The shape of `whole awake`'s data.

            EXAMPLES
              whole awake stop
            """
    )

    @OptionGroup var output: OutputOptions

    func execute(in context: CLIContext, flavor: Flavor) async throws(WholeError) -> CommandOutput {
        let data = try await AppLink(context: context, flavor: flavor).request(AwakeService.stopMethod)
        return try AwakeText.output(data)
    }
}

/// Human output for `whole awake`. No color.
enum AwakeText {
    static func output(_ data: JSONValue) throws(WholeError) -> CommandOutput {
        CommandOutput(data: data) { () throws(WholeError) -> String in
            do {
                return render(try WholeJSON.decode(AwakeStatus.self, from: data))
            } catch {
                throw WholeError(.internal, "Couldn't read Keep awake's status: \(error)")
            }
        }
    }

    static func render(_ status: AwakeStatus, now: Date = Date()) -> String {
        guard status.state == "on" else { return TextRow.row("Keep awake", "Off") + "\n" }
        var state = "On, until stopped"
        if let endsAt = status.endsAt {
            let left = AwakeFormat.remainingWords(endsAt.timeIntervalSince(now))
            let time = endsAt.formatted(date: .omitted, time: .shortened)
            let until =
                Calendar.current.isDate(endsAt, inSameDayAs: now)
                ? time : "\(endsAt.formatted(.dateTime.weekday(.abbreviated))) \(time)"
            state = "On, \(left) (until \(until))"
        }
        var lines = [TextRow.row("Keep awake", state)]
        if status.lidClosed.requested {
            lines.append(TextRow.row("Lid closed", lid(status.lidClosed.state)))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func lid(_ state: LidAwakeState) -> String {
        switch state {
        case .off: "Off"
        case .starting: "Starting…"
        case .holding: "Stays awake"
        case .needsApproval: "Needs approval → System Settings › General › Login Items & Extensions"
        case .unavailable: "Unavailable"
        case .lowBattery: "Sleeps: battery at or below \(PowerSource.lowBatteryPercent) %"
        }
    }
}
