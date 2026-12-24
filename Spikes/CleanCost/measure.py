#!/usr/bin/env python3
"""Throwaway spike for #119: what Clean costs in energy and time, split between the app and the `whole` CLI.

  Spikes/CleanCost/measure.py --cli <Whole.app>/Contents/Helpers/whole --pid <pid> [--plans 1-3]

Measures an app that is already running, like Spikes/StatusItemCost: proc_pid_rusage counters, start to end of a
window. Phases: idle, `clean plan --last` reads, fresh plans (only with --plans), idle again.

It never launches, quits or builds anything. --plans scans the real home read-only, replaces the preset's saved
summary, and each plan holds one of Whole's 4 plan slots for up to 15 minutes, so at most 3 are made.
Replies can hold file names: they're parsed in memory and dropped. Only totals are printed and nothing is written.
Close Whole's panel and window and leave the Mac alone while it runs. Limits: docs/research/IDLE-COST.md.
"""
import argparse
import ctypes
import json
import os
import plistlib
import re
import signal
import socket
import statistics
import subprocess
import sys
import threading
import time

MAX_PLANS = 3  # Whole keeps 4 live plans; leave one for the user.
READ_PAUSE, PLAN_PAUSE = 2, 15  # Seconds after each call, still in its window, to catch work the app does late.
READ_DEADLINE, PLAN_DEADLINE = 20, 135  # Past the CLI's own deadlines (10 s startup plus 5 s or 120 s).
SUPPORT_DIRECTORIES = {  # WholeKit's Flavor.
    "dev.whole.app": "Whole",
    "dev.whole.app.debug": "WholeDev",
    "dev.whole.app.debug.astratools": "WholeAstraTools",
}
PROTOTYPE_DIRECTORY = "WholeAstraTools"
SOCKET_PATH_BYTES = 103  # Darwin's 104-byte sun_path, less its NUL.

libc = ctypes.CDLL(None, use_errno=True)

# rusage_info_v6 in <sys/resource.h>: a 16-byte UUID, then these 64-bit fields.
FIELDS = """user_time system_time pkg_idle_wkups interrupt_wkups pageins wired_size resident_size phys_footprint
start_abstime exit_abstime child_user_time child_system_time child_pkg_idle_wkups child_interrupt_wkups child_pageins
child_elapsed_abstime diskio_bytesread diskio_byteswritten qos_default qos_maintenance qos_background qos_utility
qos_legacy qos_user_initiated qos_user_interactive billed_system_time serviced_system_time logical_writes
lifetime_max_phys_footprint instructions cycles billed_energy serviced_energy interval_max_phys_footprint runnable_time
flags user_ptime system_ptime pinstructions pcycles energy_nj penergy_nj""".split()


class RusageV6(ctypes.Structure):
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(name, ctypes.c_uint64) for name in FIELDS] + [
        ("rest", ctypes.c_uint64 * 32)]  # Newer fields and spare room.


class Timebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


timebase = Timebase()
libc.mach_timebase_info(ctypes.byref(timebase))


class BenchmarkError(Exception):
    pass


def usage(pid):
    """Cumulative counters. Also works for a child that exited but isn't reaped yet."""
    info = RusageV6()
    if libc.proc_pid_rusage(pid, 6, ctypes.byref(info)) != 0:
        raise BenchmarkError(f"can't read the counters of pid {pid}: {os.strerror(ctypes.get_errno())}")
    ns = timebase.numer / timebase.denom
    return {
        "start": info.start_abstime,
        "cpu": (info.user_time + info.system_time) * ns,
        "children": (info.child_user_time + info.child_system_time) * ns,
        "instructions": info.instructions, "cycles": info.cycles, "pcycles": info.pcycles,
        "energy": info.energy_nj, "read": info.diskio_bytesread,
    }


def subtract(after, before):
    return {key: after[key] - before[key] for key in after if key != "start"}


def add(rows):
    return {key: sum(row[key] for row in rows) for key in rows[0]}


class App:
    """The app under test, pinned to one process. A restart or a reused pid stops the run."""

    def __init__(self, pid):
        self.pid = pid
        self.start = usage(pid)["start"]

    def read(self):
        now = usage(self.pid)
        if now["start"] != self.start:
            raise BenchmarkError("the app restarted during the run")
        return now


def executable(pid):
    buffer = ctypes.create_string_buffer(4096)
    if libc.proc_pidpath(pid, buffer, 4096) <= 0:
        raise BenchmarkError(f"no readable process with pid {pid}")
    return os.path.realpath(os.fsdecode(buffer.value))


def socket_owner(path):
    """The pid listening on Whole's socket. Connects and hangs up; sends no request."""
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(5)
        try:
            client.connect(path)
            return int.from_bytes(client.getsockopt(0, 2, 4), sys.byteorder)  # SOL_LOCAL, LOCAL_PEERPID
        except OSError as error:
            raise BenchmarkError(f"can't reach Whole's socket: {error.strerror or 'timed out'}")


def command(*arguments):
    result = subprocess.run(arguments, capture_output=True, text=True, env={**os.environ, "LC_ALL": "C"})
    return result.stdout.strip()


def socket_path(directory, home=None):
    """WholeKit's IPCPaths.socket: ipc.sock, or s for the prototype when only s fits Darwin's limit."""
    folder = f"{home or os.path.expanduser('~')}/Library/Application Support/{directory}"
    standard, short = folder + "/ipc.sock", folder + "/s"
    fits = lambda path: len(path.encode()) <= SOCKET_PATH_BYTES  # noqa: E731
    return short if directory == PROTOTYPE_DIRECTORY and not fits(standard) and fits(short) else standard


def check_match(cli, pid):
    """Refuses unless the CLI and the pid are the same build, and the CLI would talk to that pid."""
    cli = os.path.realpath(cli)
    suffix = "/Contents/Helpers/whole"
    if not cli.endswith(".app" + suffix) or not os.access(cli, os.X_OK):
        raise BenchmarkError("--cli must be the whole inside an app: <Whole.app>/Contents/Helpers/whole")
    bundle = cli[:-len(suffix)]
    running = executable(pid)
    if os.path.dirname(running) != bundle + "/Contents/MacOS":
        raise BenchmarkError("--pid isn't the app that contains --cli")
    if command("ps", "-o", "ppid=", "-p", str(pid)) != "1":
        raise BenchmarkError("the app wasn't started by LaunchServices (its parent isn't launchd)")
    started = time.mktime(time.strptime(command("ps", "-o", "lstart=", "-p", str(pid)), "%a %b %d %H:%M:%S %Y"))
    if max(os.path.getmtime(running), os.path.getmtime(cli)) > started + 1:
        raise BenchmarkError("the build on disk is newer than the running app; reopen the app yourself first")
    with open(bundle + "/Contents/Info.plist", "rb") as file:
        info = plistlib.load(file)
    directory = SUPPORT_DIRECTORIES.get(info.get("CFBundleIdentifier"))
    if directory is None:
        raise BenchmarkError("unknown bundle id")
    if socket_owner(socket_path(directory)) != pid:
        raise BenchmarkError("another copy of Whole owns the socket, so --cli wouldn't reach --pid")
    return cli, f"{info['CFBundleIdentifier']} {info.get('CFBundleShortVersionString')} ({info.get('CFBundleVersion')})"


def wait_unreaped(pid):
    """Blocks until the child exits but leaves it unreaped, so its final counters can still be read."""
    siginfo = ctypes.create_string_buffer(256)
    while libc.waitid(1, pid, siginfo, 0x4 | 0x20) != 0:  # P_PID, WEXITED | WNOWAIT
        if ctypes.get_errno() != 4:  # EINTR
            raise BenchmarkError("can't wait for the CLI")


def inspect(output, status):
    """Keeps only counts from a reply: (error code or None, facts). The reply itself is never shown or stored."""
    try:
        reply = json.loads(output)
        if reply["ok"] is not True:
            code = str(reply["error"]["code"])
            return (code if re.fullmatch(r"[a-z0-9-]{1,40}", code) else "unrecognized-error"), {}
        data = reply["data"]
        facts = {"bytes": len(output)}
        if "items" in data:
            facts["items"] = len(data["items"])
        else:
            facts["empty"] = data["summary"] is None
        return (None if status == 0 else "nonzero-exit"), facts
    except (ValueError, KeyError, TypeError):
        return "unreadable-reply", {}


def call(cli, arguments, deadline):
    began = time.monotonic()
    child = subprocess.Popen([cli, *arguments], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, close_fds=False)
    expired = threading.Event()

    def stop():
        expired.set()
        os.kill(child.pid, signal.SIGKILL)  # Only our own CLI child; Whole cancels a request whose client left.

    timer = threading.Timer(deadline, stop)
    timer.start()
    exited = False
    try:
        output = child.stdout.read()
        wait_unreaped(child.pid)
        exited = True
        wall = time.monotonic() - began
        cost = usage(child.pid)
    finally:
        timer.cancel()
        timer.join()  # Before reaping, so a late kill can't reach a reused pid.
        if not exited:
            os.kill(child.pid, signal.SIGKILL)
        child.stdout.close()
        status = child.wait()
    error, facts = ("deadline", {}) if expired.is_set() else inspect(output, status)
    del cost["start"]
    return {"wall": wall, "cli": cost, "error": error, "facts": facts}


def idle(app, seconds):
    before, began = app.read(), time.monotonic()
    time.sleep(seconds)
    cost = subtract(app.read(), before)
    return {"seconds": time.monotonic() - began, "app": cost}


def calls(app, cli, arguments, count, pause, deadline):
    """One window per call, pause included. Stops at the first failure."""
    done = []
    for _ in range(count):
        before, began = app.read(), time.monotonic()  # Also stops here if the app quit: the CLI would relaunch it.
        result = call(cli, arguments, deadline)
        time.sleep(pause)
        result["app"] = subtract(app.read(), before)
        result["seconds"] = time.monotonic() - began
        if result["error"]:
            return done, result["error"]
        done.append(result)
    return done, None


def number(value, digits=2):
    return "n/a" if value is None else f"{value:.{digits}f}"


def power(phase):
    """Average mW, or nil: a Mac whose kernel reports no energy must not look free."""
    return phase["app"]["energy"] / 1e6 / phase["seconds"] if phase["app"]["energy"] else None


def pcore(cost):
    return cost["pcycles"] / cost["cycles"] * 100 if cost["cycles"] else None


def report_idle(name, phase):
    cost = phase["app"]
    print(f"{name}: {phase['seconds']:.0f} s, {number(power(phase), 3)} mW, CPU {cost['cpu'] / 1e7 / phase['seconds']:.3f}%, "
          f"{cost['instructions'] / 1e6 / phase['seconds']:.2f} M instr/s, P-core {number(pcore(cost), 0)}%")


def report_calls(name, done, error, idles):
    print(f"\n{name}: {len(done)} succeeded" + (f", stopped by {error} (that call isn't counted)" if error else ""))
    if not done:
        return
    count = len(done)
    wall = [row["wall"] * 1000 for row in done]
    print(f"  wall time ms: median {statistics.median(wall):.1f}, min {min(wall):.1f}, max {max(wall):.1f}")
    seconds = sum(row["seconds"] for row in done)
    app, cli = add([row["app"] for row in done]), add([row["cli"] for row in done])

    def above_idle(key):
        rates = [phase["app"][key] / phase["seconds"] for phase in idles]
        spread = (max(rates) - min(rates)) / 2 * seconds / count
        return (app[key] - statistics.mean(rates) * seconds) / count, spread

    print(f"  {'per call':<24}{'energy mJ':>11}{'CPU ms':>10}{'M instr':>10}{'P-core':>8}{'disk MB':>9}")

    def line(label, energy, cpu, instructions, share, read):
        share = "" if share is None else f"{share:.0f}%"
        print(f"  {label:<24}{number(energy, 3):>11}{cpu / 1e6:>10.2f}{instructions / 1e6:>10.2f}{share:>8}{read / 1e6:>9.2f}")

    has_energy = all(phase["app"]["energy"] for phase in idles) and app["energy"]
    net = {key: above_idle(key) for key in ("energy", "cpu", "instructions", "read")}
    line("app, whole window", app["energy"] / 1e6 / count if app["energy"] else None, app["cpu"] / count,
         app["instructions"] / count, pcore(app), app["read"] / count)
    line("app, above idle", net["energy"][0] / 1e6 if has_energy else None, *(net[k][0] for k in ("cpu", "instructions")),
         None, net["read"][0])
    line("  ± idle drift", net["energy"][1] / 1e6 if has_energy else None, *(net[k][1] for k in ("cpu", "instructions")),
         None, net["read"][1])
    line("CLI process", cli["energy"] / 1e6 / count if cli["energy"] else None, cli["cpu"] / count,
         cli["instructions"] / count, pcore(cli), cli["read"] / count)
    if any(abs(value) <= spread for value, spread in (net["cpu"], net["energy"])):
        print("  The app's cost above idle is within idle drift: not distinguishable from zero in this run.")
    if count <= MAX_PLANS:
        print("  app energy mJ in call order, whole window: "
              + ", ".join(number(row["app"]["energy"] / 1e6 or None) for row in done))
    if app["children"]:
        print(f"  app's finished child processes: {app['children'] / 1e6 / count:.2f} ms CPU per call (energy not counted)")
    print(f"  reply: median {statistics.median(row['facts']['bytes'] for row in done) / 1000:.1f} kB"
          + (f", {statistics.median(row['facts']['items'] for row in done):.0f} items" if "items" in done[0]["facts"] else ""))
    empty = sum(row["facts"].get("empty", False) for row in done)
    if empty:
        print(f"  {empty} of {count} reads found no saved summary, so they cost less than a real read.")


def conditions():
    source = re.search(r"'([A-Za-z ]+)'", command("pmset", "-g", "ps"))
    low = re.search(r"lowpowermode\s+(\d)", command("pmset", "-g"))
    return (f"{command('sysctl', '-n', 'machdep.cpu.brand_string')}, macOS {command('sw_vers', '-productVersion')}, "
            f"{source.group(1) if source else 'power source unknown'}, "
            f"Low Power Mode {({'0': 'off', '1': 'on'}).get(low.group(1), 'unknown') if low else 'unknown'}, "
            f"load {os.getloadavg()[0]:.1f}")


def bounded(low, high):
    def parse(text):
        value = int(text)
        if not low <= value <= high:
            raise argparse.ArgumentTypeError(f"must be {low} to {high}")
        return value
    return parse


def main(arguments=None, check=check_match):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cli", required=True, help="the whole inside the running app")
    parser.add_argument("--pid", required=True, type=bounded(2, 2**31 - 1), help="the running app's pid")
    parser.add_argument("--idle", type=bounded(1, 900), default=120, help="seconds per idle window (default 120)")
    parser.add_argument("--reads", type=bounded(0, 200), default=20, help="--last reads (default 20)")
    parser.add_argument("--plans", type=bounded(0, MAX_PLANS), default=0, help="fresh plans: real read-only scans (default 0)")
    parser.add_argument("--preset", choices=["light", "balanced", "deep"], default="balanced")
    options = parser.parse_args(arguments)
    try:
        app = App(options.pid)
        cli, build = check(options.cli, options.pid)
        app.read()
        print(f"{build}, preset {options.preset}\n{conditions()}\n", flush=True)
        plan = ["clean", "plan", "--preset", options.preset, "--json"]
        time.sleep(min(10, options.idle))  # Let the checks settle.
        idles = [idle(app, options.idle)]
        reads, read_error = calls(app, cli, [*plan, "--last"], options.reads, READ_PAUSE, READ_DEADLINE)
        plans, plan_error = calls(app, cli, plan, options.plans, PLAN_PAUSE, PLAN_DEADLINE)
        idles.append(idle(app, options.idle))
        check(options.cli, options.pid)
    except BenchmarkError as error:
        print(f"Stopped: {error}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("Stopped. Plans already made expire within 15 minutes.", file=sys.stderr)
        return 130
    report_idle("Idle before", idles[0])
    report_idle("Idle after", idles[1])
    if options.reads:
        report_calls("clean plan --last", reads, read_error, idles)
    if options.plans:
        report_calls("clean plan (fresh)", plans, plan_error, idles)
        if plans:
            print(f"  {len(plans)} plan slots stay taken for up to 15 minutes.")
    print("\nPer-process kernel estimates, not wall power. Work macOS services do for Whole isn't included.")
    return 1 if read_error or plan_error else 0


if __name__ == "__main__":
    sys.exit(main())
