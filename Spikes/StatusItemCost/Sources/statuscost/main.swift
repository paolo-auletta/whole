// Throwaway spike for issue #20: what does a menu bar status item cost while idle, and what drives it?
//
//   statuscost <policy> [interval-seconds]      default policy `change`, interval 2
//
// Policies (all read host CPU load on a main-queue DispatchSourceTimer, like Whole's clock):
//   none     never touch the title after launch (the cost of the clock and the CPU read alone)
//   change   set `attributedTitle` (monospaced digits) only when the text changes: what Whole does today
//   step2    like `change`, but move the shown value only when the reading is 2 points or more away from it
//   every    set `attributedTitle` on every tick, even when the text is the same
//
// The item is set up like Whole's (autosave name, fixed width for the widest value, a target/action) and its text
// starts with the policy's first letter, so several copies can run side by side. On SIGTERM it prints one line with
// the number of ticks and title changes. See docs/research/IDLE-COST.md.
import AppKit
import Darwin

let policy = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "change"
let interval = CommandLine.arguments.count > 2 ? Double(CommandLine.arguments[2]) ?? 2 : 2
guard ["none", "change", "step2", "every"].contains(policy) else {
    FileHandle.standardError.write(Data("usage: statuscost none|change|step2|every [interval-seconds]\n".utf8))
    exit(64)
}

struct Ticks {
    var busy: UInt64
    var total: UInt64

    static func read() -> Ticks {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        let t = info.cpu_ticks
        let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3)  // user + system + nice
        return Ticks(busy: busy, total: busy + UInt64(t.2))
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let timer = DispatchSource.makeTimerSource(queue: .main)
    let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
    let prefix = String(policy.prefix(1))
    var previous = Ticks.read()
    var title = ""
    var shown: Double?
    var ticks = 0
    var changes = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        item.autosaveName = "dev.whole.spike.statuscost.\(policy)"
        setTitle("\(prefix)100%")
        item.length = item.button?.fittingSize.width ?? 48
        setTitle("\(prefix)–%")
        changes = 0
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown])

        timer.setEventHandler { [weak self] in self?.tick() }
        let ms = Int(interval * 1000)
        timer.schedule(deadline: .now() + .milliseconds(ms), repeating: .milliseconds(ms), leeway: .milliseconds(ms / 10))
        timer.resume()
    }

    @objc func clicked() {}

    func tick() {
        let now = Ticks.read()
        defer { previous = now }
        let total = now.total &- previous.total
        guard total > 0 else { return }
        ticks += 1
        let reading = Double(now.busy &- previous.busy) / Double(total) * 100
        var value = reading
        switch policy {
        case "none":
            return
        case "step2":
            if let shown, abs(reading - shown) < 2 { value = shown } else { shown = reading.rounded() }
        case "every":
            title = ""
        default:
            break
        }
        setTitle("\(prefix)\(Int(value.rounded()))%")
    }

    func setTitle(_ text: String) {
        guard text != title else { return }
        title = text
        changes += 1
        item.button?.attributedTitle = NSAttributedString(string: text, attributes: [.font: font])
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = Delegate()
app.delegate = delegate

signal(SIGTERM, SIG_IGN)
let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
terminate.setEventHandler {
    print("\(policy) \(interval)s: \(delegate.ticks) ticks, \(delegate.changes) title changes")
    exit(0)
}
terminate.resume()
app.run()
