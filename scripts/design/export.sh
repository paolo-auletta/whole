#!/bin/bash
# Use the same SwiftPM products as make test. The generated bridge is a tool, never part of Whole.app.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p .build
package=Packages/WholeKit
swift build --package-path "$package" --target WholeKit >&2
products="$package/.build/debug"
map="$package/.build/out/Intermediates.noindex/GeneratedModuleMaps/CWholeShims.modulemap"
xcrun swiftc -swift-version 6 -default-isolation MainActor -I "$products" -Xcc "-fmodule-map-file=$map" \
    "$products/WholeKit.o" "$products/WholeAwakeHelperCore.o" "$products/CWholeShims.o" -framework IOKit \
    App/Sources/Design/Tokens.swift scripts/design/main.swift -o .build/whole-design
.build/whole-design
