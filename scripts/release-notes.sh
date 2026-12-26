#!/bin/bash
# Called by publish. Use the actual GitHub commit authors, never infer handles from names or e-mail.
set -euo pipefail
version="$1"
commit="$2"
out="$3"
notes="docs/releases/$version.txt"
previous="$(git describe --tags --match 'v[0-9]*' --abbrev=0 "$commit^")"
gh api --paginate "repos/paolo-auletta/whole/compare/$previous...$commit?per_page=100" \
    --jq '.commits[] | select(.parents | length == 1) | .author.login // empty' > "$out/authors.txt"
/usr/bin/jq -n --arg version "$version" --rawfile notes "$notes" --rawfile authors "$out/authors.txt" '
    {version: $version, changes: ($notes | split("\n") | map(select(length > 0))),
     authors: ($authors | split("\n") | map(select(length > 0)) | unique)}
    | if (.changes | length) < 1 or (.changes | length) > 4 or any(.changes[]; length > 110)
        or (.authors | length) > 100 or any(.authors[]; test("^[A-Za-z0-9-]{1,39}$") | not)
      then error("Invalid release summary or author list") else . end' > "$out/Whole.json"
