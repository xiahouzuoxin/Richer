#!/bin/sh
# Opt-in GUI test. Opens its own Settings scene and a temporary input panel.
set -eu
cd "$(dirname "$0")/../.."
products="${1:-build/Build/Products/Debug}"
lib="$products/Richer.app/Contents/MacOS"
temp=$(mktemp -d "${TMPDIR:-/tmp}/richer-settings.XXXXXX")
trap 'rm -rf "$temp"' EXIT
yaml="${RICHER_PACKAGES:-$products/../../../SourcePackages}/checkouts/Yams/Sources/CYaml/include"
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
    tools/tests/SettingsNavigationTests.swift -o "$temp/SettingsNavigationTests"
"$temp/SettingsNavigationTests"
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
    tools/tests/HotkeysTests.swift -o "$temp/HotkeysTests"
"$temp/HotkeysTests"
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
    tools/tests/ReflowTests.swift -o "$temp/ReflowTests"
"$temp/ReflowTests"
