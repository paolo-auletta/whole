#!/bin/bash
# `make lint`'s design check (AGENTS.md, "Design system"): fails on the commonest ways a view slips out of the design
# system, by grep over the app's sources. It's a guardrail, not a parser: it catches the literal patterns below.
#
#   Everywhere in App/Sources:
#     .buttonStyle(.plain)   dims the label while pressed and skips the state ladder: use a design-system style
#     .help(                 a system tooltip: Whole's own is `.wholeTip`; allowed only as an icon-only button's label
#     .fontDesign(           overrides the explicit fonts below it (Geist Mono turns into SF)
#   Outside App/Sources/Design (where the tokens and primitives live):
#     .weight( / .fontWeight(   a weight set by hand: a style that needs a weight is a `WholeType` style
#     cornerRadius: <number>    a literal corner: corners are `WholeMetrics` tokens
#
# Comments don't count. A line that has a justified exception says so with a trailing `// design-lint: allow (<why>)`.
set -euo pipefail

cd "$(dirname "$0")/.."
readonly SOURCES=App/Sources
readonly DESIGN=App/Sources/Design
readonly ALLOW='design-lint: allow'

failed=0
check() {
	local what="$1" pattern="$2" scope="$3"
	local hits
	# shellcheck disable=SC2086 # $scope is a list of paths.
	hits="$(grep -rnE --include='*.swift' -- "$pattern" $scope | grep -v "$ALLOW" | grep -vE '^[^:]+:[0-9]+: *//' || true)"
	if [ -n "$hits" ]; then
		echo "lint-design: $what" >&2
		echo "$hits" | sed 's/^/  /' >&2
		failed=1
	fi
}

# Every Swift file in the app but the design system's own.
outside() {
	find "$SOURCES" -name '*.swift' -not -path "$DESIGN/*"
}

# Every Swift file in the app except Surface.swift and Gallery.swift.
outside_surface() {
	find "$SOURCES" -name '*.swift' -not -path "$DESIGN/Surface.swift" -not -path "$DESIGN/Gallery.swift"
}

check ".buttonStyle(.plain): use .still, .inline or a capsule" '\.buttonStyle\(\.plain\)' "$SOURCES"
check ".help(: use .wholeTip, or mark an icon-only button's label" '\.help\(' "$SOURCES"
check ".fontDesign(: set fonts from WholeType" '\.fontDesign\(' "$SOURCES"
check "a weight set by hand outside $DESIGN: use a WholeType style" '\.(font)?[wW]eight\(' "$(outside | tr '\n' ' ')"
check "a literal corner radius outside $DESIGN: use a WholeMetrics token" 'cornerRadius: *[0-9]' "$(outside | tr '\n' ' ')"
check "direct glassEffect/GlassEffectContainer outside Surface.swift and Gallery.swift: use wholeSurface / WholeGlassContainer" '\.glassEffect\(|GlassEffectContainer' "$(outside_surface | tr '\n' ' ')"

if [ "$failed" = 1 ]; then
	echo "lint-design: failed (AGENTS.md, \"Design system\")" >&2
	exit 1
fi
echo "lint-design: clean"
