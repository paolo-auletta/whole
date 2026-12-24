import Foundation
import WholeKit

/// CLI-only diagnostics. The envelope says whether the report was produced; `healthy` describes its checks.
struct DoctorReport: Sendable, Encodable {
    var checks: [DoctorCheck]

    /// Screen Recording is informational, even when its permission couldn't be read, and so is launch at login's
    /// `requiresApproval`: macOS reports it both when the item was never allowed and when the user turned it off on
    /// purpose, which is a fine setup.
    var healthy: Bool {
        checks.allSatisfy {
            $0.id == "screen-recording" || $0.state == .ok || ($0.id == "launch-at-login" && $0.state == .warning)
        }
    }

    enum CodingKeys: String, CodingKey { case healthy, checks }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(healthy, forKey: .healthy)
        try container.encode(checks, forKey: .checks)
    }
}

struct DoctorCheck: Sendable, Codable {
    enum State: String, Sendable, Codable {
        case ok, warning, failed, unknown

        init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    var id: String
    var state: State
    var detail: String
    /// Omitted for an OK check; always present otherwise.
    var fix: String?

    init(_ id: String, _ state: State, _ detail: String, fix: String? = nil) {
        self.id = id
        self.state = state
        self.detail = detail
        self.fix = fix
    }
}

/// Interpret only the status fields doctor needs. Missing fields and future enum values stay unknown, without
/// losing other checks because a newer app added a field or an older one omitted it.
enum DoctorChecks {
    private static func string(_ value: JSONValue?) -> String? {
        if case .string(let value) = value { return value }
        return nil
    }

    static func handshake(_ ack: Frame.HelloAck?, flavor: Flavor, error: WholeError?) -> [DoctorCheck] {
        let retry = error?.hint ?? "Quit \(flavor.displayName), reopen it, then run `whole doctor` again."
        guard let ack else {
            return [
                DoctorCheck("app", .failed, error?.message ?? "The app didn't answer.", fix: retry),
                DoctorCheck("versions", .unknown, "CLI \(Whole.version); app version unavailable.", fix: retry),
                DoctorCheck("protocol", .unknown, "CLI protocol \(IPCProtocol.version); app unavailable.", fix: retry),
                DoctorCheck("flavor", .unknown, "CLI \(flavor.rawValue); app flavor unavailable.", fix: retry),
            ]
        }
        let appName = Flavor(rawValue: ack.flavor)?.displayName ?? "Whole"
        let versionsMatch = ack.appVersion == Whole.version
        let protocolMatches = ack.protocolVersion == IPCProtocol.version
        let flavorMatches = ack.flavor == flavor.rawValue
        return [
            DoctorCheck("app", .ok, "\(appName) \(ack.appVersion) (\(ack.flavor)) answered the handshake."),
            DoctorCheck(
                "versions", versionsMatch ? .ok : .warning, "CLI \(Whole.version), app \(ack.appVersion).",
                fix: versionsMatch ? nil : "Update Whole and use the CLI inside that app; check `which whole`."),
            DoctorCheck(
                "protocol", protocolMatches ? .ok : .failed,
                "CLI protocol \(IPCProtocol.version), app protocol \(ack.protocolVersion).",
                fix: protocolMatches
                    ? nil
                    : CLIErrors.protocolMismatch(
                        flavor, app: ack.protocolVersion, client: IPCProtocol.version, appVersion: ack.appVersion
                    ).hint),
            DoctorCheck(
                "flavor", flavorMatches ? .ok : .failed, "CLI \(flavor.rawValue), app \(ack.flavor).",
                fix: flavorMatches ? nil : "Quit both Whole builds, then reopen \(flavor.displayName)."),
        ]
    }

    static func status(_ data: JSONValue?, flavor: Flavor, error: WholeError?) -> [DoctorCheck] {
        let retry = error?.hint ?? "Reopen \(flavor.displayName), then run `whole doctor` again."
        let unavailable = error.map { "Status unavailable: \($0.message)" } ?? "The app didn't report this setting."
        let permissions = data?["permissions"]
        let access = string(permissions?["fullDiskAccess"])
        let settings = "System Settings › Privacy & Security › Full Disk Access › \(flavor.displayName)"
        let fda: DoctorCheck
        switch access {
        case "granted": fda = DoctorCheck("full-disk-access", .ok, "Granted.")
        case "partial", "denied":
            fda = DoctorCheck(
                "full-disk-access", .warning, access == "partial" ? "Partially granted." : "Not granted.",
                fix: "Allow \(flavor.displayName) in \(settings).")
        default:
            fda = DoctorCheck(
                "full-disk-access", .unknown, data == nil ? unavailable : "Couldn't determine access.",
                fix: data == nil ? retry : "Check \(settings), then run `whole doctor` again.")
        }
        let login: DoctorCheck
        let loginSettings = "System Settings › General › Login Items & Extensions › \(flavor.displayName)"
        switch flavor == .debug ? "debug" : string(data?["app"]?["launchAtLogin"]) {
        // A Debug build never registers for login (`whole status`), so its `unknown` isn't a problem.
        case "debug": login = DoctorCheck("launch-at-login", .ok, "Debug builds don't launch at login.")
        case "enabled": login = DoctorCheck("launch-at-login", .ok, "Enabled.")
        case "disabled": login = DoctorCheck("launch-at-login", .ok, "Disabled.")
        case "requiresApproval":
            login = DoctorCheck(
                "launch-at-login", .warning, "Off: needs approval, or was turned off in System Settings.",
                fix: "To open Whole at login, allow it in \(loginSettings).")
        default:
            login = DoctorCheck(
                "launch-at-login", .unknown, data == nil ? unavailable : "Couldn't check launch at login.",
                fix: data == nil ? retry : "Check \(loginSettings).")
        }
        let screen: DoctorCheck
        switch string(permissions?["screenRecording"]) {
        case "granted": screen = DoctorCheck("screen-recording", .ok, "Granted; needed only for quick capture.")
        case "denied": screen = DoctorCheck("screen-recording", .ok, "Not granted; needed only for quick capture.")
        default:
            screen = DoctorCheck(
                "screen-recording", .unknown, "Not checked; needed only for quick capture.",
                fix:
                    "If you use quick capture, check System Settings › Privacy & Security › Screen & System Audio Recording."
            )
        }
        return [fda, screen, login]
    }
}

enum DoctorText {
    static func render(_ report: DoctorReport) -> String {
        report.checks.map { check in
            let state = check.state.rawValue.uppercased().padding(toLength: 9, withPad: " ", startingAt: 0)
            var text = TextRow.row(label(check.id), state + DiskAnalyzeText.printable(check.detail))
            if let fix = check.fix { text += "\n" + TextRow.row("", "→ " + DiskAnalyzeText.printable(fix)) }
            return text
        }.joined(separator: "\n") + "\n"
    }

    private static func label(_ id: String) -> String {
        switch id {
        case "app": "App"
        case "versions": "Versions"
        case "protocol": "Protocol"
        case "flavor": "Flavor"
        case "full-disk-access": "Full Disk Access"
        case "screen-recording": "Screen Recording"
        case "launch-at-login": "Launch at login"
        default: "Skills"
        }
    }
}
