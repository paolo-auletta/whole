"""Measure a running Whole's fresh and retained views. Print aggregate counters only."""
import argparse
import ctypes
import json
import os
import statistics
import subprocess
import time

from measure import RusageV6, check_match, libc, usage


def footprint(pid):
    info = RusageV6()
    if libc.proc_pid_rusage(pid, 6, ctypes.byref(info)):
        raise RuntimeError("Cannot read footprint")
    return info.phys_footprint


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True)
    parser.add_argument("--pid", required=True, type=int)
    parser.add_argument("folder")
    args = parser.parse_args()
    cli, version = check_match(args.cli, args.pid)
    root = os.path.abspath(args.folder)
    print(version)

    def sample(*options):
        before = usage(args.pid)
        start = time.monotonic()
        raw = subprocess.check_output(
            [cli, "disk", "analyze", root, "--depth", "2", "--top", "5", "--json", *options],
            timeout=120)
        elapsed = time.monotonic() - start
        after = usage(args.pid)
        assert before["start"] == after["start"]
        data = json.loads(raw)["data"]
        return data, (elapsed * 1000, (after["cpu"] - before["cpu"]) / 1e6,
                      (after["energy"] - before["energy"]) / 1e6, len(raw))

    initial = footprint(args.pid)
    first, cost = sample("--keep")
    print("files, folders, refused, failed", *(first[k] for k in ("files", "folders", "refusedFolders", "failedReads")))
    print("app footprint MiB before, kept", initial / 2**20, footprint(args.pid) / 2**20)
    print("wall ms, app CPU ms, app energy mJ, reply bytes")
    print("initial", cost)
    rows = {"fresh": [], "reuse": []}
    for i in range(6):
        for kind in (list(rows) if i % 2 == 0 else list(reversed(rows))):
            data, cost = sample(*(["--from", first["scanID"]] if kind == "reuse" else []))
            assert data["root"] == first["root"], "Tree changed during trial"
            if kind == "reuse":
                assert data["reused"] and data["scannedAt"] == first["scannedAt"]
            rows[kind].append(cost)
    for kind, samples in rows.items():
        print(kind, "median", *(round(statistics.median(col), 3) for col in zip(*samples)))


if __name__ == "__main__":
    main()
