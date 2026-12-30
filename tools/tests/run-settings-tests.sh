#!/bin/sh
# RICHER_HEADLESS=1 runs only offscreen scroll, hotkey and reflow checks.
set -eu
cd "$(dirname "$0")/../.."
products="${1:-build/Build/Products/Debug}"
lib="$products/Richer.app/Contents/MacOS"
temp=$(mktemp -d "${TMPDIR:-/tmp}/richer-settings.XXXXXX")
trap 'rm -rf "$temp"' EXIT
yaml="${RICHER_PACKAGES:-$products/../../../SourcePackages}/checkouts/Yams/Sources/CYaml/include"
if [ "${RICHER_HEADLESS:-0}" != 1 ]; then
    swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
        tools/tests/SettingsNavigationTests.swift -o "$temp/SettingsNavigationTests"
    "$temp/SettingsNavigationTests"
fi
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
    tools/tests/HotkeysTests.swift -o "$temp/HotkeysTests"
"$temp/HotkeysTests"
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
    tools/tests/ReflowTests.swift -o "$temp/ReflowTests"
"$temp/ReflowTests"
