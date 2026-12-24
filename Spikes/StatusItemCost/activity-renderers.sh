#!/bin/bash
# Compare the original attributed title, production template and rejected AppKit overlay at one change/second.
# Launches through LaunchServices. No installation, signing command, sensors or permissions.
# Usage: Spikes/StatusItemCost/activity-renderers.sh [seconds, default 60]
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$HERE/.build/activities"
DURATION="${1:-60}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$OUT"
sed '/^import WholeKit$/d' "$ROOT/App/Sources/Design/MenuBarActivities.swift" > "$OUT/MenuBarActivities.swift"
swiftc -O -parse-as-library "$HERE/ActivityRenderers.swift" "$OUT/MenuBarActivities.swift" "$HERE/RejectedActivityOverlay.swift" \
    "$ROOT/App/Sources/Design/MenuBarIcon.swift" -o "$OUT/activity-renderers"
swift build -c release --package-path "$HERE" >/dev/null
for mode in title template overlay; do
    app="$OUT/$mode.app"
    mkdir -p "$app/Contents/MacOS"
    cp "$OUT/activity-renderers" "$app/Contents/MacOS/activity-renderers"
    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.whole.spike.activity.$mode</string>
<key>CFBundleExecutable</key><string>activity-renderers</string>
<key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/>
</dict></plist>
PLIST
    open -n "$app" --args "$mode"
done
sleep 5
pids=()
for mode in title template overlay; do pids+=("$(pgrep -f "$OUT/$mode.app/Contents/MacOS/activity-renderers")"); done
trap 'kill "${pids[@]}" 2>/dev/null || true' EXIT
"$HERE/.build/release/rusage" "${pids[@]}" > "$OUT/start.txt"
sleep "$DURATION"
"$HERE/.build/release/rusage" "${pids[@]}" > "$OUT/end.txt"
python3 - "$OUT" "$DURATION" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1]); duration = int(sys.argv[2])
for mode, start, end in zip(['title', 'template', 'overlay'], (p/'start.txt').read_text().splitlines(), (p/'end.txt').read_text().splitlines()):
    a, b = [list(map(int, row.split())) for row in [start, end]]
    print(mode, 'seconds', duration, 'CPU %', (b[1]-a[1])/1e9/duration*100,
          'M instructions', (b[2]-a[2])/1e6, 'mW', (b[5]-a[5])/1e6/duration)
PY
