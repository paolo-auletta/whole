#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
landing="${LANDING:-Landing}"
target="$landing/dist/design.css"
mkdir -p .build
tmp=$(mktemp .build/design.XXXXXX)
trap 'rm -f "$tmp"' EXIT
bash scripts/design/export.sh >"$tmp"
case "$1" in
    sync)
        test -f "$landing/dist/index.html" || { echo "Set LANDING to the website's Landing directory." >&2; exit 1; }
        cp "$tmp" "$target"
        ;;
    check)
        diff -u "$target" "$tmp" || { echo "Run make design-sync and commit the updated design.css." >&2; exit 1; }
        swift "$landing/check-demo.swift"
        ;;
    live)
        curl --fail --silent --show-error --max-time 20 https://whole.paolo.sh/design.css | diff -u "$tmp" -
        echo "Production design.css matches the Swift tokens."
        ;;
    *) exit 2 ;;
esac
