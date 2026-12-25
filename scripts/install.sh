#!/bin/bash
# `make install`: put a signed Release build at /Applications/Whole.app, link `whole` onto PATH and link the
# skills bundled with the CLI into the user skill folders of the agents set up here.
#
#   scripts/install.sh check-config        Fast early refusal if signing isn't set up (run before the build).
#   scripts/install.sh install <Whole.app>  Install the built Release bundle.
#
# Full Disk Access is tied to the app's designated requirement, which names the signing certificate. An unsigned or
# ad-hoc build gets a new identity on every build, which silently drops the grant, so this script refuses anything that
# isn't signed by the configured team, and refuses to replace a copy signed with a different certificate.
# `check-config` only saves a build; the real gate is the signature check on the built bundle.
#
# Order: check everything, stage and verify the new copy next to the destination, and only then quit the running copy
# and swap. If the swap fails, the previous copy is put back.
#
# Environment: DEST (default /Applications/Whole.app), BINDIR (default ~/.local/bin),
# SKILL_DIRS (the agents' user skill folders, one "<agent home>:<skills folder>" per line; empty links no skill),
# ALLOW_GRANT_RESET=1 to replace a copy signed with another certificate (Full Disk Access must then be granted again).
set -euo pipefail

readonly APP_ID="dev.whole.app"
readonly CLI_ID="dev.whole.cli"
readonly AWAKE_HELPER_ID="$APP_ID.awake-helper"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
readonly ROOT
readonly SIGNING_NAME="Config/Signing.local.xcconfig"
readonly SIGNING="$ROOT/$SIGNING_NAME"
# The app finds its home in the password database, not $HOME. With an overridden HOME (some agent sandboxes) this
# path misses, and only a copy still at its launch path is found by name.
readonly APP_LOCK="$HOME/Library/Application Support/Whole/app.lock"

die() {
	echo "make install: $*" >&2
	exit 1
}

note() { echo "make install: $*"; }

strip_slashes() {
	local path="$1"
	while [[ "$path" == */ && "$path" != / ]]; do path="${path%/}"; done
	echo "$path"
}

DEST="$(strip_slashes "${DEST:-/Applications/Whole.app}")"
BINDIR="$(strip_slashes "${BINDIR:-$HOME/.local/bin}")"
readonly SKILLS_SUBPATH="Contents/Resources/Skills"
# The agent skills inside the app, each linked into every skill folder under its own name.
readonly SKILLS=(whole whole-network whole-awake whole-clean)
# User skill folders, one per agent, as "<agent home>:<skills folder>". An agent whose home folder doesn't exist isn't
# set up for this user and is skipped. Claude Code reads ~/.claude/skills; Codex, Gemini, Grok and
# Cursor read ~/.agents/skills.
DEFAULT_SKILL_DIRS="$HOME/.claude:$HOME/.claude/skills
$HOME/.codex:$HOME/.agents/skills
$HOME/.gemini:$HOME/.agents/skills
$HOME/.grok:$HOME/.agents/skills
$HOME/.cursor:$HOME/.agents/skills"
SKILL_DIRS="${SKILL_DIRS-$DEFAULT_SKILL_DIRS}"
TEAM=""

# The value of KEY in the signing xcconfig, last assignment wins, comments and spaces stripped.
setting() {
	sed -n "s|^[[:space:]]*$1[[:space:]]*=[[:space:]]*||p" "$SIGNING" | sed 's|[[:space:]]*//.*$||; s|[[:space:]]*$||' | tail -n 1
}

check_config() {
	[[ -f "$SIGNING" ]] || die "$SIGNING_NAME is missing. Copy $SIGNING_NAME.example and set your team (see AGENTS.md,
Signing). An unsigned or ad-hoc build resets Full Disk Access on every build."
	[[ "$(setting CODE_SIGNING_ALLOWED)" == "YES" ]] || die "$SIGNING_NAME must set CODE_SIGNING_ALLOWED = YES."
	TEAM="$(setting DEVELOPMENT_TEAM)"
	[[ -n "$TEAM" && "$TEAM" != "YOURTEAMID" ]] || die "$SIGNING_NAME must set DEVELOPMENT_TEAM to your team ID."
	[[ "$(setting CODE_SIGN_IDENTITY)" != "-" ]] || die "$SIGNING_NAME must not use ad-hoc signing (CODE_SIGN_IDENTITY = -)."
}

bundle_id() {
	/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || true
}

# A field (Identifier, TeamIdentifier, Signature) from the code signature of $1, empty if absent.
signature_field() {
	codesign -dv --verbose=2 "$1" 2>&1 | sed -n "s/^$2=//p" | head -n 1 || true
}

# The team of $1 if it is validly signed (not ad-hoc) with the identifier $2 and a team, else empty.
signed_team() {
	local path="$1" expected="$2" team
	codesign --verify --strict "$path" 2>/dev/null || return 0
	[[ "$(signature_field "$path" Signature)" != "adhoc" ]] || return 0
	[[ "$(signature_field "$path" Identifier)" == "$expected" ]] || return 0
	team="$(signature_field "$path" TeamIdentifier)"
	[[ -n "$team" && "$team" != "not set" ]] && echo "$team"
	return 0
}

# Fails unless $1 is validly signed by the configured team with the identifier $2.
check_signature() {
	local path="$1" expected="$2" id team
	codesign --verify --strict "$path" 2>/dev/null || die "$path has no valid code signature."
	[[ "$(signature_field "$path" Signature)" != "adhoc" ]] || die "$path is ad-hoc signed; that resets Full Disk Access."
	id="$(signature_field "$path" Identifier)"
	[[ "$id" == "$expected" ]] || die "$path is signed as ${id:-nothing}, expected $expected."
	team="$(signature_field "$path" TeamIdentifier)"
	[[ -n "$team" && "$team" != "not set" ]] || die "$path is signed without a team."
	[[ "$team" == "$TEAM" ]] || die "$path is signed by team $team, but $SIGNING_NAME sets $TEAM."
}

# Fails unless $1 is a complete, correctly signed Release bundle of Whole.
check_bundle() {
	local app="$1"
	[[ -d "$app" && ! -L "$app" ]] || die "no app bundle at $app."
	[[ "$(bundle_id "$app")" == "$APP_ID" ]] || die "$app is not a Release build of Whole ($APP_ID)."
	check_signature "$app" "$APP_ID"
	check_signature "$app/Contents/Helpers/whole" "$CLI_ID"
	codesign --verify --strict --deep "$app" 2>/dev/null || die "$app fails deep signature verification."
}

# New builds must include the signed lid helper. Older rollback bundles may predate it.
check_lid_helper() {
	local app="$1"
	check_signature "$app/Contents/MacOS/whole-awake-helper" "$AWAKE_HELPER_ID"
	local daemon_plist="$app/Contents/Library/LaunchDaemons/$AWAKE_HELPER_ID.plist"
	[[ -f "$daemon_plist" ]] || die "$app has no lid helper launchd plist at ${daemon_plist#$app/}."
	[[ "$(/usr/libexec/PlistBuddy -c 'Print :BundleProgram' "$daemon_plist" 2>/dev/null)" == \
		"Contents/MacOS/whole-awake-helper" ]] || die "$daemon_plist has the wrong BundleProgram."
}

# The designated requirement of $1 (what Full Disk Access is tied to).
requirement_of() {
	codesign -d -r- "$1" 2>/dev/null | sed -n 's/^designated => //p' || true
}

# The designated requirement of the Whole already at DEST. Refuses if DEST is anything but a correctly signed Release
# Whole this user can move.
existing_requirement() {
	local requirement
	[[ -d "$DEST" && ! -L "$DEST" ]] || die "$DEST exists and is not an app bundle. Move it away first."
	[[ -n "$(signed_team "$DEST" "$APP_ID")" ]] || die "$DEST is not a correctly signed Whole ($APP_ID). Move it away first."
	[[ -w "$DEST" ]] || die "can't replace $DEST: it isn't writable by you (installed with sudo?). Move it away first."
	requirement="$(requirement_of "$DEST")"
	[[ -n "$requirement" ]] || die "can't read the designated requirement of $DEST."
	echo "$requirement"
}

# Running Release copies of this user: processes named Whole whose bundle is dev.whole.app, plus a Whole process
# holding the Release lock file (that one is Release even if its bundle was moved since launch, so `ps` shows a stale
# path). Whole Dev (dev.whole.app.debug) has its own lock and is left alone.
release_pids() {
	local pid exe uid
	uid="$(id -u)"
	{
		for pid in $(pgrep -x -u "$uid" Whole || true); do
			exe="$(ps -o comm= -p "$pid" 2>/dev/null || true)"
			[[ "$exe" == */Contents/MacOS/Whole ]] || continue
			if [[ "$(bundle_id "${exe%/Contents/MacOS/Whole}")" == "$APP_ID" ]]; then echo "$pid"; fi
		done
		if [[ -e "$APP_LOCK" ]]; then
			for pid in $(lsof -t "$APP_LOCK" 2>/dev/null || true); do
				exe="$(ps -o comm= -p "$pid" 2>/dev/null || true)"
				[[ "$exe" == */Contents/MacOS/Whole ]] || continue
				if [[ "$(ps -o uid= -p "$pid" 2>/dev/null | tr -d ' ')" == "$uid" ]]; then echo "$pid"; fi
			done
		fi
	} | sort -un
	return 0
}

# A `whole` link we may replace: a dangling link, one into some Whole.app, or the one this install creates.
replaceable_link() {
	local link="$1" target
	[[ -L "$link" ]] || return 1
	[[ -e "$link" ]] || return 0
	target="$(readlink "$link")"
	[[ "$target" == */Whole.app/Contents/Helpers/whole || "$target" == "$DEST/Contents/Helpers/whole" ]]
}

# True if $1 is already the link this install makes for skill $2: a symlink to exactly that installed skill. A skill
# folder may hold the user's own skill of that name, so nothing else there is ever replaced, not even a dangling link
# or one into another Whole.app.
is_our_skill_link() {
	local target
	[[ -L "$1" ]] || return 1
	target="$(readlink -n "$1" && echo .)" # The dot keeps a trailing newline in the target from being stripped.
	[[ "${target%.}" == "$DEST/$SKILLS_SUBPATH/$2" ]]
}

# The skill folders to link into: those in SKILL_DIRS whose agent home exists, one per line, each once.
skill_dirs() {
	local entry home dir seen=$'\n'
	while IFS= read -r entry; do
		[[ -n "$entry" ]] || continue
		home="${entry%%:*}"
		dir="$(strip_slashes "${entry#*:}")"
		[[ "$entry" == *:* && "$home" == /* && "$dir" == /* ]] || die "SKILL_DIRS entries are <agent home>:<skills folder>, absolute (got $entry)."
		if [[ -d "$home" && "$seen" != *$'\n'"$dir"$'\n'* ]]; then
			echo "$dir"
			seen+="$dir"$'\n'
		fi
	done <<<"$SKILL_DIRS"
	return 0
}

# Fails unless $1/<skill> is free or already our link for every skill, so linking the skills can't touch anything that
# isn't ours. Checked for all of them before anything changes.
check_skill_dir() {
	local dir="$1" skill link
	[[ (! -e "$dir" && ! -L "$dir") || -d "$dir" ]] || die "$dir exists and is not a directory (or is a broken link)."
	for skill in "${SKILLS[@]}"; do
		link="$dir/$skill"
		if [[ -e "$link" || -L "$link" ]] && ! is_our_skill_link "$link" "$skill"; then
			if [[ -L "$link" ]]; then
				die "$link already exists (a link to $(readlink "$link")). Move it away first, or run with SKILL_DIRS= to skip linking the skills."
			fi
			die "$link already exists (your own skill?). Move it away first, or run with SKILL_DIRS= to skip linking the skills."
		fi
	done
	return 0
}

# Links $1/<skill> to each installed skill. Warns instead of failing: the app is already installed at this point.
link_skill() {
	local dir="$1" skill link
	if ! mkdir -p "$dir" 2>/dev/null; then
		note "warning: can't create $dir; the skills aren't linked there."
		return 0
	fi
	for skill in "${SKILLS[@]}"; do
		link="$dir/$skill"
		if is_our_skill_link "$link" "$skill"; then
			note "$link already links to the installed skill"
			continue
		fi
		# No -f: if anything appeared at $link since the check, ln refuses instead of replacing it. Given the folder,
		# ln names the link after the target's last component, the skill's name, and fails if that name is taken. The
		# trailing slash makes ln fail if the folder itself is gone, instead of creating the link in its place.
		if ln -s "$DEST/$SKILLS_SUBPATH/$skill" "$dir/" 2>/dev/null; then
			note "linked $link -> $DEST/$SKILLS_SUBPATH/$skill"
		else
			note "warning: couldn't link the $skill skill at $link (did something appear there?); left it alone."
		fi
	done
	return 0
}

LOCKDIR=""
STAGE=""
TMP_LINK=""
KEEP_STAGE=0  # 1 from just before the previous copy moves into $STAGE: cleanup keeps $STAGE if previous.app is there.
QUIT_SENT=0   # 1 once we asked the running Whole to quit, until it's relaunched.
RUNNING_APP="" # The bundle that was running when we quit it (as `ps` reports it; it may be stale).
RUNNING_IS_DEST=0 # 1 if that bundle and DEST were the same file before the swap.
SWAP_STARTED=0 # 1 from the moment DEST may change; before that, DEST is untouched.
INSTALLED=0   # 1 once the new copy at DEST is verified.
ROLLED_BACK=0 # 1 once the previous copy is back at DEST.

cleanup() {
	set +e
	[[ -n "$TMP_LINK" ]] && rm -f "$TMP_LINK"
	if [[ -n "$STAGE" ]]; then
		if ((KEEP_STAGE)) && [[ -e "$STAGE/previous.app" ]]; then
			echo "make install: the previous copy is kept in $STAGE/previous.app" >&2
		else
			rm -rf "$STAGE"
		fi
	fi
	# Relaunch only if Whole actually quit (not after a quit timeout), and only a bundle we know: the new copy, the
	# untouched one that was running, or the previous copy we put back, each verified again as a Release Whole of
	# this team. Never whatever else might now be at DEST or at the running copy's old path.
	if ((QUIT_SENT)) && [[ -z "$(release_pids)" ]]; then
		local target=""
		if ((INSTALLED)); then
			target="$DEST"
		elif [[ -n "$RUNNING_APP" ]] && { ! ((SWAP_STARTED)) || ! ((RUNNING_IS_DEST)); }; then
			target="$RUNNING_APP"
		elif ((ROLLED_BACK)); then
			target="$DEST"
		fi
		if [[ -n "$target" ]] && (check_bundle "$target") >/dev/null 2>&1 && open -g "$target"; then
			echo "make install: relaunched Whole ($target)" >&2
		else
			echo "make install: Whole was quit and not restarted; open it again from where it's installed." >&2
		fi
	fi
	[[ -n "$LOCKDIR" ]] && rmdir "$LOCKDIR" 2>/dev/null
	return 0
}

install_app() {
	local src parent link
	src="$(strip_slashes "$1")"
	[[ "$DEST" == /* && "$DEST" == *.app ]] || die "DEST must be an absolute path ending in .app (got $DEST)."
	[[ "$BINDIR" == /* ]] || die "BINDIR must be an absolute path (got $BINDIR)."
	parent="$(dirname "$DEST")"
	link="$BINDIR/whole"

	# 1. The new build: the configured team's signature on the app and the helper, and the agent skills. (Only here:
	# check_bundle also vets an older copy for relaunch, which may predate the skills.)
	check_bundle "$src"
	check_lid_helper "$src"
	local skill
	for skill in "${SKILLS[@]}"; do
		[[ -f "$src/$SKILLS_SUBPATH/$skill/SKILL.md" ]] || die "$src has no agent skill at $SKILLS_SUBPATH/$skill."
	done
	[[ ! "$src" -ef "$DEST" ]] || die "the build and DEST are the same bundle ($DEST)."

	# 2. Everything the install touches, before anything changes.
	[[ -d "$parent" && -w "$parent" ]] || die "can't write to $parent."
	LOCKDIR="$parent/.$(basename "$DEST").install-lock"
	mkdir "$LOCKDIR" 2>/dev/null || {
		LOCKDIR=""
		die "another make install is running (or one was interrupted: remove $parent/.$(basename "$DEST").install-lock)."
	}
	trap cleanup EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM

	local old_requirement=""
	if [[ -e "$DEST" || -L "$DEST" ]]; then
		old_requirement="$(existing_requirement)"
		if [[ "$old_requirement" != "$(requirement_of "$src")" && "${ALLOW_GRANT_RESET:-0}" != "1" ]]; then
			die "$DEST is signed with a different certificate than the new build, so Full Disk Access would have to be
granted again. Run with ALLOW_GRANT_RESET=1 to replace it anyway."
		fi
	fi

	local skill_dir skill_dir_list
	skill_dir_list="$(skill_dirs)" # Exits (set -e) if SKILL_DIRS is malformed.
	while IFS= read -r skill_dir; do
		if [[ -n "$skill_dir" ]]; then check_skill_dir "$skill_dir"; fi
	done <<<"$skill_dir_list"

	[[ ! -e "$BINDIR" || -d "$BINDIR" ]] || die "$BINDIR exists and is not a directory."
	if [[ -e "$link" || -L "$link" ]]; then
		[[ -L "$link" ]] || die "$link exists and is not a symlink. Move it away first."
		replaceable_link "$link" || die "$link points to $(readlink "$link"), not to Whole. Move it away first."
	fi
	mkdir -p "$BINDIR"
	[[ -w "$BINDIR" ]] || die "can't write to $BINDIR."
	TMP_LINK="$BINDIR/.whole.install.$$"
	rm -f "$TMP_LINK"
	ln -s "$DEST/Contents/Helpers/whole" "$TMP_LINK"

	# 3. Stage the copy on the destination volume and verify it.
	STAGE="$(mktemp -d "$parent/.Whole-install.XXXXXX")"
	ditto "$src" "$STAGE/Whole.app"
	check_bundle "$STAGE/Whole.app"
	check_lid_helper "$STAGE/Whole.app"

	# 4. Quit the running Release copy, so the new build takes over the socket and lock.
	local pids
	pids="$(release_pids)"
	if [[ -n "$pids" ]]; then
		local exe
		exe="$(ps -o comm= -p "$(echo $pids | cut -d' ' -f1)" 2>/dev/null || true)"
		RUNNING_APP="${exe%/Contents/MacOS/Whole}"
		if [[ -n "$RUNNING_APP" && "$RUNNING_APP" -ef "$DEST" ]]; then RUNNING_IS_DEST=1; fi
		note "quitting the running Whole (pid $(echo $pids))"
		QUIT_SENT=1
		# shellcheck disable=SC2086
		kill $pids 2>/dev/null || true
		for _ in $(seq 50); do
			[[ -z "$(release_pids)" ]] && break
			sleep 0.1
		done
		[[ -z "$(release_pids)" ]] || die "Whole is still running after 5 s; quit it and run make install again."
	fi

	# 5. Swap. DEST is checked again: something may have changed while we waited.
	local had_previous=0 current_requirement
	if [[ -e "$DEST" || -L "$DEST" ]]; then
		[[ -n "$old_requirement" ]] || die "$DEST appeared during the install; nothing was replaced."
		current_requirement="$(existing_requirement)"
		[[ "$current_requirement" == "$old_requirement" ]] || die "$DEST changed during the install; nothing was replaced."
		SWAP_STARTED=1 # DEST may change from here on.
		KEEP_STAGE=1 # Before the move: an interrupt right after it must not delete the only previous copy.
		mv "$DEST" "$STAGE/previous.app"
		had_previous=1
	fi
	SWAP_STARTED=1
	if ! { mv "$STAGE/Whole.app" "$DEST" && codesign --verify --strict --deep "$DEST" 2>/dev/null; }; then
		if [[ -e "$DEST" || -L "$DEST" ]] && ! mv "$DEST" "$STAGE/failed.app"; then
			die "the new copy at $DEST failed verification and couldn't be moved aside."
		fi
		if ((had_previous)); then
			mv "$STAGE/previous.app" "$DEST" || die "installing the new copy failed, and putting the previous copy back failed too."
			ROLLED_BACK=1
			die "installing the new copy failed; the previous copy is back at $DEST."
		fi
		die "installing the new copy at $DEST failed."
	fi
	INSTALLED=1
	KEEP_STAGE=0

	# 6. Publish the link, checking again that it's still ours to replace.
	if [[ -e "$link" || -L "$link" ]] && ! replaceable_link "$link"; then
		die "$link changed during the install. Whole is installed, but the link was not updated."
	fi
	mv -f -h "$TMP_LINK" "$link"
	TMP_LINK=""

	local version
	version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DEST/Contents/Info.plist")"
	note "installed Whole $version at $DEST (team $TEAM)"
	note "linked $link -> $DEST/Contents/Helpers/whole"

	# 7. Link the agent skills, which live inside the installed app.
	while IFS= read -r skill_dir; do
		if [[ -n "$skill_dir" ]]; then link_skill "$skill_dir"; fi
	done <<<"$skill_dir_list"

	local found
	found="$(command -v whole || true)"
	if [[ -z "$found" ]]; then
		note "warning: $BINDIR is not on your PATH. Add it, or run make install BINDIR=<a directory on PATH>."
	elif [[ ! "$found" -ef "$link" ]]; then
		note "warning: \`whole\` on your PATH is $found, not $link."
	fi

	if ((QUIT_SENT)); then
		QUIT_SENT=0
		if open -g "$DEST"; then note "relaunched Whole"; else note "warning: couldn't relaunch Whole; open $DEST."; fi
	fi
}

case "${1:-}" in
check-config) check_config ;;
install)
	[[ $# -eq 2 ]] || die "usage: $0 install <path to Whole.app>"
	check_config
	install_app "$2"
	;;
*) die "usage: $0 check-config | install <path to Whole.app>" ;;
esac
