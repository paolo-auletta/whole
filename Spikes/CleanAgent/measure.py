"""Read-only, aggregate-only cache benchmark. Run with the installed Release CLI."""
from collections import Counter
import json
from pathlib import Path
import subprocess
import time

root = str(Path.home() / "Library/Caches")


def measure(*args):
    start = time.monotonic()
    proc = subprocess.run(args, capture_output=True, timeout=300)
    print(args[0], args[1], round(time.monotonic() - start, 3), "seconds", "exit", proc.returncode)
    return proc


def whole(*args):
    proc = measure("whole", *args, "--json")
    reply = json.loads(proc.stdout)
    if proc.returncode or reply["schema"] != "whole/v1" or not reply["ok"]:
        raise RuntimeError(reply.get("error", {}).get("code", "invalid response"))
    return reply["data"]


def receipts():
    return whole("clean", "receipt")["receipts"]


before = receipts()
last = whole("disk").get("last")
print("overview", last and last.get("scannedAt"))
baseline = measure("/usr/bin/du", "-sk", root)
if baseline.stdout:
    print("du bytes", int(baseline.stdout.split()[0]) * 1024, "partial", bool(baseline.returncode))
scan = whole("disk", "analyze", root, "--depth", "1", "--top", "5")
print({k: scan.get(k) for k in ("scannedAt", "failedReads", "refusedFolders")})
print({k: scan["root"].get(k) for k in ("allocatedBytes", "complete", "omittedChildren")})
plan = whole("clean", "plan")
print("complete", plan["complete"])
for bucket in ("eligible", "blocked", "reportOnly"):
    print(bucket, {k: v for k, v in plan["totals"][bucket].items() if type(v) is int})
print("safe", Counter((i["selected"], i.get("reason"), i.get("reclaimableBytes") is None)
                      for i in plan["items"] if i["tier"] == "safe"))
print("receipts unchanged", before == receipts())
