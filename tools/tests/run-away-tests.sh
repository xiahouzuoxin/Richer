#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
products="${1:-build/Build/Products/Debug}"
lib="$products/Richer.app/Contents/MacOS"
temp=$(mktemp -d "${TMPDIR:-/tmp}/richer-away.XXXXXX")
trap 'rm -rf "$temp"' EXIT
yaml="${RICHER_PACKAGES:-$products/../../../SourcePackages}/checkouts/Yams/Sources/CYaml/include"
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
    tools/tests/AwayTests.swift -o "$temp/away-tests"
"$temp/away-tests" "${2:-}"
