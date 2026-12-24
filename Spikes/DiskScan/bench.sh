#!/bin/bash
# Throwaway spike for issue #6: time du, the FileManager enumerator and the getattrlistbulk scanner on one root.
#
#   Spikes/DiskScan/bench.sh [root] [runs] [out-dir]     defaults: $HOME, 3, .build/bench
#   THREADS="1 4 8" Spikes/DiskScan/bench.sh              thread counts for the bulk scanner
#   TOOLS="du whole" Spikes/DiskScan/bench.sh             only these tools (du, fm, bulkN, whole = WholeKit's scanner)
#
# Read-only. Every tool runs with dataless materialization off (du via `diskscan exec`), so nothing is
# downloaded from iCloud. Each run rotates the tool order so no tool always gets the warmest cache.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="${1:-$HOME}"
RUNS="${2:-3}"
OUT="${3:-$HERE/.build/bench}"
THREADS="${THREADS:-1 4 8}"
BIN="$HERE/.build/release/diskscan"

# Same toolchain choice as the Makefile: full Xcode even if xcode-select points at the Command Line Tools.
if [[ "$(xcode-select -p 2>/dev/null)" == *CommandLineTools* && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi
swift build -c release --package-path "$HERE" >/dev/null
mkdir -p "$OUT"
RESULTS="$OUT/results.tsv"
printf 'run\ttool\treal_s\tuser_s\tsys_s\tmax_rss_mb\tbytes\tfiles\tdirs\tpermission_denied\tdataless_skipped\tother_errors\n' >"$RESULTS"

field() { sed -n "s/.*\"$1\": \([^,}]*\).*/\1/p" "$2" | head -1; }

run_tool() { # run, label, command...
    local run="$1" label="$2"
    shift 2
    local log="$OUT/run$run-$label"
    # du exits 1 when it hits unreadable directories; that is expected, so don't let `set -e` stop the run.
    /usr/bin/time -l "$@" >"$log.out" 2>"$log.err" || true
    local real user sys rss
    real=$(awk '/ real /{print $1}' "$log.err")
    user=$(awk '/ real /{print $3}' "$log.err")
    sys=$(awk '/ real /{print $5}' "$log.err")
    rss=$(awk '/maximum resident set size/{printf "%.1f", $1/1048576}' "$log.err")
    local bytes files dirs perm dataless other
    if [[ "$label" == du ]]; then
        bytes=$(($(awk '{print $1}' "$log.out") * 1024))
        files=-
        dirs=-
        perm=$(grep -cE '^du: .*(Operation not permitted|Permission denied)$' "$log.err" || true)
        other=$(grep '^du: ' "$log.err" | grep -cvE '(Operation not permitted|Permission denied)$' || true)
        dataless=-
    else
        bytes=$(field bytes "$log.out")
        files=$(field files "$log.out")
        dirs=$(field dirs "$log.out")
        perm=$(field permission_denied "$log.out")
        dataless=$(field dataless_skipped "$log.out")
        other=$(field other_errors "$log.out")
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$run" "$label" "$real" "$user" "$sys" "$rss" \
        "$bytes" "$files" "$dirs" "$perm" "$dataless" "$other" | tee -a "$RESULTS"
}

if [[ -n "${TOOLS:-}" ]]; then
    read -ra TOOLS <<<"$TOOLS"
else
    TOOLS=(du fm)
    for t in $THREADS; do TOOLS+=("bulk$t"); done
    TOOLS+=(whole)
fi

for ((run = 1; run <= RUNS; run++)); do
    n=${#TOOLS[@]}
    for ((i = 0; i < n; i++)); do
        tool=${TOOLS[$(((i + run - 1) % n))]}
        case "$tool" in
        du) run_tool "$run" du "$BIN" exec -- /usr/bin/du -skx "$ROOT" ;;
        fm) run_tool "$run" fm "$BIN" fm "$ROOT" ;;
        bulk*) run_tool "$run" "$tool" "$BIN" bulk "$ROOT" --threads "${tool#bulk}" ;;
        whole) run_tool "$run" whole "$BIN" whole "$ROOT" ;;
        esac
    done
done

echo "Results: $RESULTS"
