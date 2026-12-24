import Foundation
import WholeKit

/// The CLI's error messages, one place for wording. Display names follow the flavor.
enum CLIErrors {
    static let usageHint = "Run `whole --help` for the commands, or `whole <command> --help`."

    static func usage(_ message: String) -> WholeError {
        WholeError(.usage, message, hint: usageHint)
    }

    static func unrecognizedBuild(_ bundleIdentifier: String?) -> WholeError {
        WholeError(.internal, "Unrecognized build of whole (bundle ID \(bundleIdentifier ?? "missing")).")
    }

    static let noHomeDirectory = WholeError(.internal, "Couldn't find your home directory.")

    static func appNotFound(_ flavor: Flavor, _ detail: String) -> WholeError {
        WholeError(
            .appNotFound, "Couldn't find \(flavor.displayName): \(detail)",
            hint: "Reinstall \(flavor.displayName) and use the `whole` inside it.")
    }

    static func appLaunchFailed(_ flavor: Flavor, _ detail: String) -> WholeError {
        WholeError(
            .appLaunchFailed, "Couldn't start \(flavor.displayName): \(detail)",
            hint:
                "Open \(flavor.displayName) once from Finder. If you're an agent in a sandbox, run `whole` outside it.")
    }

    static func appUnreachable(_ flavor: Flavor, after startup: Duration) -> WholeError {
        WholeError(
            .appUnreachable,
            "\(flavor.displayName) didn't answer within \(startup.formatted(.units(width: .wide).locale(Locale(identifier: "en_US_POSIX")))).",
            hint: "Quit \(flavor.displayName) and reopen it.")
    }

    static func protocolMismatch(_ flavor: Flavor, app: Int, client: Int, appVersion: String) -> WholeError {
        let message =
            "\(flavor.displayName) \(appVersion) speaks IPC protocol \(app), but this whole speaks protocol \(client)."
        let hint =
            app < client
            ? "Update \(flavor.displayName), or quit it and reopen it."
            : "This whole is stale; use the one inside Whole.app (check `which whole`)."
        return WholeError(.appProtocolMismatch, message, hint: hint)
    }

    static func permissionDenied(_ flavor: Flavor, _ detail: String) -> WholeError {
        WholeError(
            .ipcPermissionDenied, "Not allowed to reach \(flavor.displayName)'s socket (\(detail)).",
            hint: "Allow `whole` to run outside the agent's sandbox.")
    }

    static func ipcError(_ flavor: Flavor, _ detail: String) -> WholeError {
        WholeError(.ipcError, detail, hint: "Quit \(flavor.displayName) and reopen it.")
    }

    static func timeout(_ flavor: Flavor) -> WholeError {
        WholeError(.timeout, "\(flavor.displayName) didn't answer the request in time.", hint: "Retry once.")
    }
}
