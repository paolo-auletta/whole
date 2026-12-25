#!/bin/bash
# Installs Whole from its latest GitHub release, or updates it:
#
#   curl -fsSL https://raw.githubusercontent.com/paolo-auletta/whole/main/install.sh | bash
#
# It downloads Whole.zip, checks that the app inside was signed with Whole's own release certificate, puts it in
# /Applications (~/Applications if you can't write there), links the `whole` command into ~/.local/bin and links the
# agent skills for the agents you use (Claude Code, Codex, Gemini, Grok, Cursor). It never uses sudo and never replaces anything it didn't
# install.
#
# Environment: WHOLE_VERSION=0.1.0 for one version, WHOLE_SKILLS=0 to skip the skills, WHOLE_OPEN=0 to not open the app,
# WHOLE_ZIP=<file> to install a zip you already have (it's checked the same way).
set -euo pipefail

readonly REPO="https://github.com/paolo-auletta/whole"
# The certificate every public release is signed with (scripts/release.sh). A download signed by anything else is
# refused, and the same certificate on each update is what lets macOS keep the permissions you granted.
readonly CERTIFICATE="180C80D67CB0CBDAF7618BEFB18B910D4F2932BF"
readonly REQUIREMENT="identifier \"dev.whole.app\" and certificate leaf = H\"$CERTIFICATE\""
readonly CLI_REQUIREMENT="identifier \"dev.whole.cli\" and certificate leaf = H\"$CERTIFICATE\""
readonly MIN_MACOS=26

WORK=""
STAGE=""
DEST=""
PREVIOUS=0 # 1 while the copy we replace is only in $STAGE.

say() { echo "whole: $*"; }

die() {
	echo "whole: $*" >&2
	exit 1
}

cleanup() {
	if ((PREVIOUS)) && [[ ! -e "$DEST" ]]; then
		mv "$STAGE/previous.app" "$DEST" && echo "whole: the previous copy is back at $DEST" >&2
	fi
	[[ -z "$WORK" ]] || rm -rf "$WORK"
	# Never delete the only previous copy.
	if [[ -n "$STAGE" ]] && { ((!PREVIOUS)) || [[ ! -e "$STAGE/previous.app" ]]; }; then rm -rf "$STAGE"; fi
}

# Fails unless $1 is a complete Whole signed with the release certificate.
is_release() {
	[[ -d "$1" && ! -L "$1" ]] &&
		codesign --verify --strict --deep -R="$REQUIREMENT" "$1" 2>/dev/null &&
		codesign --verify --strict -R="$CLI_REQUIREMENT" "$1/Contents/Helpers/whole" 2>/dev/null
}

# This user's running copies of the app at $DEST.
running() {
	local pid
	for pid in $(pgrep -x -u "$(id -u)" Whole || true); do
		if [[ "$(ps -o comm= -p "$pid" 2>/dev/null)" == "$DEST/Contents/MacOS/Whole" ]]; then echo "$pid"; fi
	done
}

# Links $2 to $1, replacing only a link into a Whole.app.
link() {
	local target="$1" link="$2"
	if [[ -L "$link" ]]; then
		[[ "$(readlink "$link")" == */Whole.app/Contents/* ]] || {
			say "left $link alone: it's a link to something else"
			return 0
		}
		rm "$link"
	elif [[ -e "$link" ]]; then
		say "left $link alone: it isn't Whole's"
		return 0
	fi
	mkdir -p "$(dirname "$link")" && ln -s "$target" "$link" || say "couldn't create $link"
}

link_skills() {
	local entry home folder skill linked=""
	# All but Claude Code read ~/.agents/skills.
	for entry in "$HOME/.claude:$HOME/.claude/skills" "$HOME/"{.codex,.gemini,.grok,.cursor}":$HOME/.agents/skills"; do
		home="${entry%%:*}"
		folder="${entry#*:}"
		[[ -d "$home" && "$folder" != "$linked" ]] || continue
		linked="$folder"
		for skill in "$DEST"/Contents/Resources/Skills/*/; do
			skill="$(basename "$skill")"
			link "$DEST/Contents/Resources/Skills/$skill" "$folder/$skill"
		done
		say "linked the agent skills in $folder"
	done
}

main() {
	local version url zip app folder bin i key fresh=1

	[[ "$(uname -s)" == Darwin ]] || die "Whole is a Mac app."
	# Under Rosetta `uname -m` says x86_64 on Apple silicon too.
	[[ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" == 1 ]] || die "Whole needs a Mac with Apple silicon."
	version="$(sw_vers -productVersion)"
	((${version%%.*} >= MIN_MACOS)) || die "Whole needs macOS $MIN_MACOS or later. This Mac has $version."
	[[ "$(id -u)" != 0 ]] || die "run this as yourself, without sudo."

	folder=/Applications
	[[ -w "$folder" ]] || folder="$HOME/Applications"
	DEST="$folder/Whole.app"
	if [[ -e "$DEST" || -L "$DEST" ]]; then
		is_release "$DEST" || die "$DEST is not a public release of Whole (built from source?). Move it to the Trash first."
		fresh=0
	fi

	WORK="$(mktemp -d)"
	trap cleanup EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM

	zip="$WORK/Whole.zip"
	if [[ -n "${WHOLE_ZIP:-}" ]]; then
		cp "$WHOLE_ZIP" "$zip"
	else
		url="$REPO/releases/latest/download/Whole.zip"
		[[ -z "${WHOLE_VERSION:-}" ]] || url="$REPO/releases/download/v$WHOLE_VERSION/Whole.zip"
		say "downloading $url"
		curl -fsSL --proto '=https' --retry 3 -o "$zip" "$url" || die "the download failed."
	fi
	ditto -x -k "$zip" "$WORK/app" || die "the download is damaged."
	app="$WORK/app/Whole.app"
	is_release "$app" || die "the download isn't signed with Whole's release certificate. Nothing was installed."
	version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"

	# Staged beside the destination, so the swap is a rename.
	mkdir -p "$folder"
	STAGE="$(mktemp -d "$folder/.Whole-install.XXXXXX")"
	ditto "$app" "$STAGE/Whole.app"
	is_release "$STAGE/Whole.app" || die "the copy in $folder is damaged. Nothing was installed."

	if [[ -n "$(running)" ]]; then
		say "quitting Whole to update it"
		# shellcheck disable=SC2046
		kill $(running) 2>/dev/null || true
		for ((i = 0; i < 50; i++)); do
			[[ -n "$(running)" ]] || break
			sleep 0.1
		done
		[[ -z "$(running)" ]] || die "Whole is still running. Quit it and try again."
	fi

	if [[ -e "$DEST" || -L "$DEST" ]]; then
		is_release "$DEST" || die "$DEST changed during the install. Nothing was replaced."
		PREVIOUS=1
		mv "$DEST" "$STAGE/previous.app"
	fi
	mv "$STAGE/Whole.app" "$DEST" || die "couldn't move Whole to $folder."
	PREVIOUS=0
	# No copy to update: a first open, with the onboarding, even if Whole was here before.
	if ((fresh)); then
		for key in OnboardingShown OnboardingCompleted OnboardingStep; do
			defaults delete dev.whole.app "$key" 2>/dev/null || true
		done
	fi

	say "installed Whole $version at $DEST"
	bin="$HOME/.local/bin"
	link "$DEST/Contents/Helpers/whole" "$bin/whole"
	[[ "${WHOLE_SKILLS:-1}" == 0 ]] || link_skills
	case ":$PATH:" in
	*":$bin:"*) ;;
	*) say "to use the \`whole\` command, add this to ~/.zshrc: export PATH=\"\$HOME/.local/bin:\$PATH\"" ;;
	esac

	if [[ "${WHOLE_OPEN:-1}" != 0 ]]; then
		open "$DEST" && say "Whole is in your menu bar." || say "open $DEST to start."
	fi
}

# Last, so a download cut short runs nothing.
main "$@"
