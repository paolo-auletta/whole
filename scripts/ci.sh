#!/bin/bash
# `make ci`: the GitHub CI job (.github/workflows/ci.yml), run on this Mac.
#
#   scripts/ci.sh [<commit>]   Default: HEAD.
#
# It tests a commit, not the working tree, the way GitHub would: a clean checkout of that commit in .build/ci (a git
# worktree), so uncommitted and untracked files aren't in it and Config/Signing.local.xcconfig (gitignored) isn't
# either, so the build is unsigned, as in CI. Then the same steps as the workflow, in its order: Xcode 27.2, the
# pinned tools, the WholeKit tests, the unsigned app build, the formatting check. It stops at the first failure.
#
# The checkout keeps its build folders between runs, so a run builds incrementally. CI_CLEAN=1 removes them first,
# for a from-scratch run like GitHub's.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
readonly ROOT
readonly CHECKOUT="$ROOT/.build/ci"
readonly XCODE_VERSION="27.2"
readonly LOCAL_XCODE_VERSION="${CI_XCODE_VERSION:-$XCODE_VERSION}"

fail() {
	echo "make ci: $*" >&2
	exit 1
}

SHA="$(git -C "$ROOT" rev-parse --verify --quiet "${1:-HEAD}^{commit}")" || fail "no such commit: ${1:-HEAD}"
readonly SHA
SUBJECT="$(git -C "$ROOT" log -1 --format=%s "$SHA")"
readonly SUBJECT

# One run at a time: they share the checkout.
mkdir -p "$ROOT/.build"
readonly LOCK="$ROOT/.build/ci.lock"
mkdir "$LOCK" 2>/dev/null || fail "another run holds $LOCK (remove it if no run is going)"
trap 'rmdir "$LOCK"' EXIT

if [ -n "$(git -C "$ROOT" status --porcelain)" ]; then
	echo "Note: the working tree has uncommitted changes. They aren't tested: CI runs on the commit."
fi

# The workflow selects Xcode 27.2 explicitly. When xcode-select names the Command Line Tools, use the full Xcode, as
# the Makefile does (this also covers running the script without make).
if [ -z "${DEVELOPER_DIR:-}" ] && [[ "$(xcode-select -p 2>/dev/null)" == *CommandLineTools* ]] &&
	[ -d /Applications/Xcode.app/Contents/Developer ]; then
	export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
# No `| head` here: with pipefail, head closing the pipe early can fail xcodebuild with SIGPIPE.
VERSION_OUTPUT="$(xcodebuild -version 2>/dev/null)" || fail "xcodebuild didn't run (is the full Xcode selected?)"
XCODE="${VERSION_OUTPUT%%$'\n'*}"
case "$LOCAL_XCODE_VERSION" in
	"$XCODE_VERSION"|27.3) ;;
	*) fail "unsupported CI_XCODE_VERSION=$LOCAL_XCODE_VERSION (expected $XCODE_VERSION or 27.3)" ;;
esac
[ "$XCODE" = "Xcode $LOCAL_XCODE_VERSION" ] || fail "expected Xcode $LOCAL_XCODE_VERSION, found $XCODE. For a local 27.3 run use make ci CI_XCODE_VERSION=27.3."
if [ "$LOCAL_XCODE_VERSION" != "$XCODE_VERSION" ]; then
	echo "make ci: local $XCODE run. GitHub Actions uses Xcode $XCODE_VERSION."
fi

# The checkout: created once, then moved to the commit and cleaned of everything but its build folders.
git -C "$ROOT" worktree prune
if [ -e "$CHECKOUT/.git" ]; then
	git -C "$CHECKOUT" checkout --quiet --detach --force "$SHA"
	if [ "${CI_CLEAN:-0}" = 1 ]; then
		git -C "$CHECKOUT" clean -qfdx
	else
		git -C "$CHECKOUT" clean -qfdx -e .build -e Packages/WholeKit/.build
	fi
else
	git -C "$ROOT" worktree add --quiet --detach "$CHECKOUT" "$SHA"
fi

echo "make ci: $(git -C "$ROOT" rev-parse --short "$SHA") $SUBJECT ($XCODE, unsigned)"
START=$SECONDS
step() {
	local name="$1"
	shift
	local began=$SECONDS
	echo "== $name"
	"$@" || fail "'$name' failed on $(git -C "$ROOT" rev-parse --short "$SHA")"
	echo "== $name: passed ($((SECONDS - began)) s)"
}

cd "$CHECKOUT"
step "Install tools" make bootstrap
step "WholeKit tests" make test
step "Build the app (unsigned)" make build
# Release too: code under `#if DEBUG`/`#else` can build in one configuration and not the other (#75, a Release-only error).
step "Build the app (unsigned, Release)" env CONFIG=Release make build
step "Check formatting" make lint
echo "make ci: passed on $SHA in $((SECONDS - START)) s"
