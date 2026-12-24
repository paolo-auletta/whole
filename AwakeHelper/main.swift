import Foundation
import Security
import WholeKit

// The lid helper (`whole-awake-helper`): a launch daemon the app registers with `SMAppService.daemon` and the user
// allows once in System Settings › General › Login Items & Extensions. It runs as root for one thing: turning the
// system's `SleepDisabled` setting on while the app holds it (Keep awake with the lid closed), and off again
// (`LidSleepGuard`). Only the app, signed by the same team, may connect. A hold lasts as long as its connection, so a
// quit or a crash of the app lets the Mac sleep again. It reconciles at launch (it runs at load, so at every boot too)
// and exits once nothing holds and nobody is connected; launchd starts it again on the app's next connection.

/// Its bundle identifier is its launchd label and XPC service: the app's, plus `.awake-helper`.
guard let label = Bundle.main.bundleIdentifier, label.hasSuffix(".awake-helper") else { exit(EX_CONFIG) }
let appID = String(label.dropLast(".awake-helper".count))

/// Written while this helper holds the setting, so a helper that died holding undoes it at its next start.
let marker = URL(filePath: "/Library/Application Support").appending(path: label).appending(path: "lid-hold")
let lidGuard = LidSleepGuard(calls: .live(marker: marker))
lidGuard.reconcile()

/// The app this helper serves: the same team's signature with the app's identifier. Nil when the helper itself isn't
/// signed by a team (an unsigned build), which then serves nobody.
func clientRequirement() -> String? {
    var code: SecCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
    var info: CFDictionary?
    guard
        SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
            == errSecSuccess,
        let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty
    else { return nil }
    return "identifier \"\(appID)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
}

/// Everything below runs on the main queue: the guard isn't thread safe.
final class Session: NSObject, LidHelperXPC, @unchecked Sendable {
    let id: Int
    /// Main-queue only: prevents a queued `hold` from re-acquiring after `invalidationHandler` ran.
    var invalidated = false

    init(id: Int) { self.id = id }

    func hold(withReply reply: @escaping @Sendable (Bool) -> Void) {
        DispatchQueue.main.async {
            guard !self.invalidated else { return reply(false) }
            reply(lidGuard.hold(self.id))
            Lifetime.shared.update()
        }
    }

    func release(withReply reply: @escaping @Sendable () -> Void) {
        DispatchQueue.main.async {
            lidGuard.release(self.id)
            Lifetime.shared.update()
            reply()
        }
    }
}

/// Exits a little after the last connection closes with nothing held.
@MainActor final class Lifetime {
    static let shared = Lifetime()
    var connections = 0
    private var exitTimer: DispatchWorkItem?

    func update() {
        exitTimer?.cancel()
        exitTimer = nil
        if lidGuard.cleanupPending {
            let retry = DispatchWorkItem {
                lidGuard.retryCleanup()
                Lifetime.shared.update()
            }
            exitTimer = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: retry)
            return
        }
        guard connections == 0, !lidGuard.isHeld else { return }
        let timer = DispatchWorkItem { exit(0) }
        exitTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timer)
    }
}

final class Listener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private var nextID = 0

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // The listener checks the client's signature (`setConnectionCodeSigningRequirement`) before this is called.
        let id = DispatchQueue.main.sync {
            nextID += 1
            Lifetime.shared.connections += 1
            Lifetime.shared.update()
            return nextID
        }
        let session = Session(id: id)
        connection.exportedInterface = NSXPCInterface(with: LidHelperXPC.self)
        connection.exportedObject = session
        connection.invalidationHandler = {
            DispatchQueue.main.async {
                session.invalidated = true
                lidGuard.release(id)
                Lifetime.shared.connections -= 1
                Lifetime.shared.update()
            }
        }
        connection.resume()
        return true
    }
}

guard let requirement = clientRequirement() else {
    // Unsigned: nothing may connect. Reconciled above, so there's nothing left to do.
    exit(0)
}
// On daemon unload / System Settings disable / shutdown, launchd sends SIGTERM: restore SleepDisabled and remove the
// marker before exiting so the Mac is never left unable to sleep.
signal(SIGTERM, SIG_IGN)
let sigtermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
sigtermSource.setEventHandler {
    lidGuard.shutdown()
    exit(0)
}
sigtermSource.resume()

let delegate = Listener()
let listener = NSXPCListener(machServiceName: label)
listener.setConnectionCodeSigningRequirement(requirement)
listener.delegate = delegate
listener.resume()
Lifetime.shared.update()
dispatchMain()
