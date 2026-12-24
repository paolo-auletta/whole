#!/bin/bash
# Throwaway spike: scan time and memory per tree layout, rounds with the order rotated (docs/research/DISK-TREE.md).
#
#   Spikes/DiskTree/bench.sh [root] [rounds] [out-dir]        defaults: $HOME, 3, .build/bench
#   VARIANTS="folders arena top5+min1m all" Spikes/DiskTree/bench.sh
#   RELIST_DIR=<dir with relist-*.tsv from `disktree fsev-volume`> adds the relists to the rotation
#   BROWSE=1 also times building every folder's rows (A3)
#
# Read-only. Every scan runs with iCloud materialization off on each worker thread.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="${1:-$HOME}"
ROUNDS="${2:-3}"
OUT="${3:-$HERE/.build/bench}"
VARIANTS="${VARIANTS:-folders arena min1m top5+min1m all}"
BIN="$HERE/.build/release/disktree"

if [[ "$(xcode-select -p 2>/dev/null)" == *CommandLineTools* && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi
swift build -c release --package-path "$HERE" >/dev/null
mkdir -p "$OUT"
RESULTS="$OUT/results.jsonl"
: >"$RESULTS"

read -ra TOOLS <<<"$VARIANTS"
if [[ -n "${RELIST_DIR:-}" ]]; then
    for f in "$RELIST_DIR"/relist-*.tsv; do TOOLS+=("relist:$f"); done
fi

for ((run = 1; run <= ROUNDS; run++)); do
    echo "# round $run, load: $(sysctl -n vm.loadavg)" | tee -a "$RESULTS"
    n=${#TOOLS[@]}
    for ((i = 0; i < n; i++)); do
        tool=${TOOLS[$(((i + run - 1) % n))]}
        case "$tool" in
        relist:*) "$BIN" relist "${tool#relist:}" | tee -a "$RESULTS" ;;
        *) "$BIN" scan "$ROOT" "$tool" ${BROWSE:+--browse} | tee -a "$RESULTS" ;;
        esac
    done
done
echo "Results: $RESULTS"
