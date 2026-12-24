#!/bin/bash
# Throwaway spike for issue #20: measure the idle cost of status item title policies side by side.
#
#   Spikes/StatusItemCost/measure.sh [seconds] [policies]     defaults: 180, "none change step2"
#   INTERVAL=5 Spikes/StatusItemCost/measure.sh                 tick interval in seconds (default 2)
#   BARE=1 Spikes/StatusItemCost/measure.sh                     also run `change` straight from this shell
#
# Each policy runs as its own copy of a small LSUIElement app bundle, launched through LaunchServices (`open -n`)
# like the installed Whole. That matters: launched from a terminal, the same code runs mostly on performance cores
# and reports different CPU time and energy. The installed Whole (/Applications/Whole.app), if running, is measured
# over the same window. Reports CPU time, instructions, cycles, the share of cycles on performance cores, and energy,
# from proc_pid_rusage. Close nothing and click nothing while it runs.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SECONDS_TO_MEASURE="${1:-180}"
read -r -a POLICIES <<<"${2:-none change step2}"
INTERVAL="${INTERVAL:-2}"
OUT="$HERE/.build/measure"

# Same toolchain choice as the Makefile: full Xcode even if xcode-select points at the Command Line Tools.
if [[ "$(xcode-select -p 2>/dev/null)" == *CommandLineTools* && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi
swift build -c release --package-path "$HERE" >/dev/null
BIN="$HERE/.build/release"

# A minimal app bundle around the spike binary. Ad-hoc signed: it's a throwaway spike that needs no TCC grants (the
# "never sign ad-hoc" rule in AGENTS.md is about Whole.app and Full Disk Access).
APP="$OUT/StatusCost.app"
rm -rf "$OUT" && mkdir -p "$APP/Contents/MacOS"
cp "$BIN/statuscost" "$APP/Contents/MacOS/statuscost"
cat >"$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.whole.spike.statuscost</string>
  <key>CFBundleExecutable</key><string>statuscost</string>
  <key>CFBundleName</key><string>StatusCost</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP" 2>/dev/null

# `spikes` are ours to stop; `pids` is everything measured, Whole included, which is never killed.
names=() pids=() spikes=()
cleanup() { [[ ${#spikes[@]} -gt 0 ]] && kill "${spikes[@]}" 2>/dev/null || true; spikes=(); }
trap cleanup EXIT

for policy in "${POLICIES[@]}"; do
    open -n -a "$APP" --stdout "$OUT/$policy.txt" --args "$policy" "$INTERVAL"
done
if [[ -n "${BARE:-}" ]]; then
    "$BIN/statuscost" change "$INTERVAL" >"$OUT/change-bare.txt" &
    names+=("change (shell)") pids+=($!) spikes+=($!)
fi
sleep 3
for policy in "${POLICIES[@]}"; do
    pid="$(pgrep -f "$APP/Contents/MacOS/statuscost $policy")"
    names+=("$policy") pids+=("$pid") spikes+=("$pid")
done
if whole=$(pgrep -f '^/Applications/Whole[.]app/Contents/MacOS/Whole( |$)'); then
    [[ "$whole" =~ ^[0-9]+$ ]] || { echo "Expected one installed Whole process" >&2; exit 1; }
    names+=("Whole") pids+=("$whole")
fi

sleep 10  # Let launch work settle before the window starts.
"$BIN/rusage" "${pids[@]}" >"$OUT/start.txt"
[[ $(wc -l <"$OUT/start.txt") -eq ${#pids[@]} ]] || { echo "Missing start counters" >&2; exit 1; }
sleep "$SECONDS_TO_MEASURE"
"$BIN/rusage" "${pids[@]}" >"$OUT/end.txt"
awk 'NF != 8 { exit 1 }' "$OUT/start.txt" "$OUT/end.txt" || { echo "Unreadable process counters" >&2; exit 1; }
[[ $(wc -l <"$OUT/end.txt") -eq ${#pids[@]} ]] || { echo "Missing end counters" >&2; exit 1; }
cleanup
sleep 1

echo "Window: ${SECONDS_TO_MEASURE} s, interval ${INTERVAL} s, $(sysctl -n machdep.cpu.brand_string), macOS $(sw_vers -productVersion)"
printf '%-16s %7s %10s %10s %7s %9s\n' process "CPU %" "M instr" "M cycles" "P-core" "power mW"
i=0
paste "$OUT/start.txt" "$OUT/end.txt" | while read -r _ c0 i0 y0 p0 e0 _ _ _ c1 i1 y1 p1 e1 _ _; do
    awk -v n="${names[$i]}" -v d="$SECONDS_TO_MEASURE" -v c="$((c1 - c0))" -v ins="$((i1 - i0))" \
        -v y="$((y1 - y0))" -v p="$((p1 - p0))" -v e="$((e1 - e0))" 'BEGIN {
            printf "%-16s %7.3f %10.1f %10.1f %6.0f%% %9.3f\n", n, c / 1e9 / d * 100, ins / 1e6, y / 1e6,
                (y > 0 ? p / y * 100 : 0), e / 1e6 / d }'
    i=$((i + 1))
done
echo
cat "$OUT"/*.txt 2>/dev/null | grep "title changes" || true
