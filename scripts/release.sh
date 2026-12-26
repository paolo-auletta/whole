#!/bin/bash
# The public download (docs/STACK.md, "Public releases").
#
#   scripts/release.sh identity   Once per project: create the release certificate and print its fingerprint.
#   scripts/release.sh build      Build, sign and check HEAD, as .build/release/Whole.zip and Whole.dmg.
#   scripts/release.sh publish    Create the GitHub release v<version> from them.
#
# Releases aren't notarized: there's no Developer ID. They're signed with one self-signed certificate instead, so
# install.sh can refuse any other build and macOS keeps the user's permissions through updates. That certificate can't
# be replaced: with a new one install.sh refuses to update, and everyone grants Full Disk Access again. Its private key
# lives in its own keychain on the maintainer's Mac, never in the repository or in CI.
#
# The lid helper ships too: it and the app check each other by this certificate (`LidHelperTrust`).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
readonly ROOT
readonly NAME="Whole Release"
readonly KEYCHAIN="$HOME/Library/Keychains/whole-release.keychain-db"
readonly PASSWORD_ITEM="Whole release keychain"
readonly OUT="$ROOT/.build/release"
readonly APP="$OUT/Whole.app"
readonly HELPER="$APP/Contents/MacOS/whole-awake-helper"

# As in the Makefile: the full Xcode, even if xcode-select points at the Command Line Tools.
if [[ -z "${DEVELOPER_DIR:-}" && "$(xcode-select -p 2>/dev/null)" == *CommandLineTools* &&
	-d /Applications/Xcode.app/Contents/Developer ]]; then
	export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

die() {
	echo "release: $*" >&2
	exit 1
}

pinned() { sed -n 's/^readonly CERTIFICATE="\([0-9A-F]\{40\}\)"$/\1/p' "$ROOT/install.sh"; }

unlock() {
	[[ -f "$KEYCHAIN" ]] || die "no release certificate on this Mac ($KEYCHAIN)."
	security unlock-keychain -p "$(security find-generic-password -s "$PASSWORD_ITEM" -w)" "$KEYCHAIN"
}

fingerprint() {
	security find-certificate -c "$NAME" -Z "$KEYCHAIN" | sed -n 's/^SHA-1 hash: //p'
}

identity() {
	local tmp password
	[[ ! -e "$KEYCHAIN" ]] || die "$KEYCHAIN already exists. Never replace a certificate that has signed a release."
	umask 077
	tmp="$(mktemp -d)"
	# shellcheck disable=SC2064
	trap "rm -rf '$tmp'" EXIT
	password="$(openssl rand -hex 24)"
	cat >"$tmp/config" <<-CONFIG
		[req]
		distinguished_name = name
		x509_extensions = ext
		prompt = no
		[name]
		CN = $NAME
		[ext]
		basicConstraints = critical, CA:false
		keyUsage = critical, digitalSignature
		extendedKeyUsage = critical, codeSigning
	CONFIG
	/usr/bin/openssl req -x509 -newkey rsa:3072 -nodes -days 9125 -config "$tmp/config" \
		-keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
	/usr/bin/openssl pkcs12 -export -name "$NAME" -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
		-out "$tmp/identity.p12" -passout "pass:$password"
	security add-generic-password -a "$USER" -s "$PASSWORD_ITEM" -w "$password"
	security create-keychain -p "$password" "$KEYCHAIN"
	security set-keychain-settings -t 600 "$KEYCHAIN"
	security import "$tmp/identity.p12" -k "$KEYCHAIN" -P "$password" -T /usr/bin/codesign >/dev/null
	# Lets codesign use the key without a dialog.
	security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$KEYCHAIN" >/dev/null 2>&1
	echo "Fingerprint for CERTIFICATE in install.sh: $(fingerprint)"
}

# codesign only finds an identity in a keychain on the search list, so the release one is there while signing.
sign() {
	local certificate="$1" list=() line
	shift
	while IFS= read -r line; do
		line="${line#*\"}"
		list+=("${line%\"*}")
	done < <(security list-keychains -d user)
	security list-keychains -d user -s "${list[@]}" "$KEYCHAIN"
	local status=0
	codesign --force --sign "$certificate" --keychain "$KEYCHAIN" --options runtime --timestamp=none "$@" || status=$?
	security list-keychains -d user -s "${list[@]}"
	return $status
}

build() {
	local certificate version settings built
	cd "$ROOT"
	[[ -z "$(git status --porcelain)" ]] || die "commit or stash your changes first: a release is a commit."
	certificate="$(pinned)"
	[[ -n "$certificate" ]] || die "install.sh has no CERTIFICATE fingerprint."
	unlock
	[[ "$(fingerprint)" == "$certificate" ]] || die "the certificate on this Mac isn't the one install.sh expects."
	version="$(sed -n 's/^MARKETING_VERSION = //p' Config/Base.xcconfig)"
	grep -q "version = \"$version\"" Packages/WholeKit/Sources/WholeKit/Whole.swift ||
		die "Config/Base.xcconfig and Whole.swift name different versions."

	make gen
	# Unsigned, then signed below: Signing.local.xcconfig would put the maintainer's own certificate on it.
	settings=(CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY= DEVELOPMENT_TEAM=)
	xcodebuild -project Whole.xcodeproj -scheme Whole -destination "platform=macOS,arch=arm64" -configuration Release \
		-derivedDataPath .build/release-xcode "${settings[@]}" build -quiet
	built=.build/release-xcode/Build/Products/Release/Whole.app
	rm -rf "$OUT"
	mkdir -p "$OUT"
	ditto "$built" "$APP"
	cp LICENSE "$APP/Contents/Resources/Licenses/Whole-LICENSE.txt"
	xattr -cr "$APP"
	# The debug map names every object file by its path on this Mac.
	xcrun strip -S -x "$APP/Contents/MacOS/Whole" "$APP/Contents/Helpers/whole" "$HELPER" 2>/dev/null

	sign "$certificate" --identifier dev.whole.cli "$APP/Contents/Helpers/whole"
	sign "$certificate" --identifier dev.whole.app.awake-helper "$HELPER"
	sign "$certificate" --identifier dev.whole.app --entitlements App/Whole.entitlements "$APP"
	check "$certificate"

	ditto -c -k --keepParent "$APP" "$OUT/Whole.zip"
	image
	echo "$version $(git rev-parse HEAD)" >"$OUT/commit"
	echo "release: Whole $version, $(du -h "$OUT/Whole.zip" | cut -f1 | tr -d ' '), sha256 $(shasum -a 256 "$OUT/Whole.zip" | cut -d' ' -f1)"
}

# The website's download: the same app beside a link to Applications.
image() (
    local folder="$OUT/image" mount="$OUT/mount" writable="$OUT/layout.dmg"
    mkdir -p "$folder/.background" "$mount"
    swift scripts/dmg-background.swift "$folder/.background/install.png"
    ditto "$APP" "$folder/Whole.app"
    ln -s /Applications "$folder/Applications"
    hdiutil create -quiet -volname Whole -srcfolder "$folder" -fs APFS -format UDRW -size 160m "$writable"
    hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$mount" "$writable"
    trap 'hdiutil detach -quiet "$mount" || true' EXIT
    osascript scripts/dmg-layout.applescript "$mount"
    [[ -s "$mount/.DS_Store" ]] || die "Finder didn't save the install window."
    hdiutil detach -quiet "$mount"
    trap - EXIT
    hdiutil convert -quiet "$writable" -format ULMO -o "$OUT/Whole.dmg"
    rm -rf "$folder" "$writable" "$mount"
)

check() {
	local certificate="$1" file info
	codesign --verify --strict --deep -R="identifier \"dev.whole.app\" and certificate leaf = H\"$certificate\"" "$APP" ||
		die "the app's signature is wrong."
	codesign --verify --strict -R="identifier \"dev.whole.app.awake-helper\" and certificate leaf = H\"$certificate\"" \
		"$HELPER" || die "the lid helper's signature is wrong."
	[[ -f "$APP/Contents/Library/LaunchDaemons/dev.whole.app.awake-helper.plist" ]] || die "the lid helper's plist is missing."
	for file in "$APP/Contents/MacOS/Whole" "$APP/Contents/Helpers/whole" "$HELPER"; do
		# Read in full first: with pipefail, `grep -q` ending the pipe early would change the answer.
		info="$(codesign -dv --entitlements - "$file" 2>&1)" || die "can't read the signature of $file."
		[[ "$info" == *"flags=0x10000(runtime)"* ]] || die "$file has no Hardened Runtime."
		[[ "$info" != *get-task-allow* ]] || die "$file can be debugged."
	done
	# Nothing about the Mac that built it.
	if grep -rqaF -e "/Users/$USER" -e "$(git config user.email)" "$APP"; then die "the app contains private build details."; fi
}

publish() {
	local version commit
	cd "$ROOT"
	[[ -f "$OUT/commit" ]] || die "run build first."
	read -r version commit <"$OUT/commit"
	git fetch -q origin main
	git merge-base --is-ancestor "$commit" origin/main || die "$commit isn't on GitHub's main."
	(
		cd "$OUT"
		shasum -a 256 Whole.zip >Whole.zip.sha256
		shasum -a 256 Whole.dmg >Whole.dmg.sha256
	)
	bash scripts/release-notes.sh "$version" "$commit" "$OUT"
	gh release create "v$version" "$OUT"/Whole.{zip,dmg}{,.sha256} "$OUT/Whole.json" --target "$commit" --title "Whole $version" \
		"$@"
}

case "${1:-}" in
identity | build) "$1" ;;
publish)
	shift
	publish "$@"
	;;
*) die "usage: $0 identity | build | publish [gh release options]" ;;
esac
