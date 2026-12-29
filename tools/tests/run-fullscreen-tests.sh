#!/bin/sh
# Opt-in only. Briefly presents a second application in native full screen.
set -eu
cd "$(dirname "$0")/../.."
products="${1:-build/Build/Products/Debug}"
lib="$products/Richer.app/Contents/MacOS"
temp=$(mktemp -d "${TMPDIR:-/tmp}/richer-fullscreen.XXXXXX")
trap 'rm -rf "$temp"' EXIT
yaml="${RICHER_PACKAGES:-$products/../../../SourcePackages}/checkouts/Yams/Sources/CYaml/include"
swiftc -parse-as-library tools/tests/FullscreenHost.swift -o "$temp/Fullscreen"
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
    tools/tests/FullscreenMenuTests.swift -o "$temp/test"
perl -e 'alarm 30; exec @ARGV' "$temp/test" -AppleLanguages '(en)' -richer.showDockIcon YES -richer.transparency 0
