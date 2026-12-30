#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
products="${1:-build/Build/Products/Debug}"
lib="$products/Richer.app/Contents/MacOS"
temp=$(mktemp -d "${TMPDIR:-/tmp}/richer-local-state.XXXXXX")
trap 'rm -rf "$temp"' EXIT
testBinary="$temp/RicherLocalTest-$(uuidgen)"
yaml="${RICHER_PACKAGES:-$products/../../../SourcePackages}/checkouts/Yams/Sources/CYaml/include"
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
    tools/tests/LocalStateTests.swift -o "$testBinary"
suite=$(uuidgen)
"$testBinary" seed "$suite"
"$testBinary" verify "$suite"
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
    tools/tests/SessionTests.swift -o "$temp/session-tests"
"$temp/session-tests"
if [ "${RICHER_HEADLESS:-0}" != 1 ]; then
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
    tools/tests/SessionLifecycleTests.swift -o "$temp/session-lifecycle-tests"
"$temp/session-lifecycle-tests"
fi
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
    tools/tests/HistoryStorageTests.swift -o "$temp/history-storage-tests"
"$temp/history-storage-tests"
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
    tools/tests/PluginTests.swift -o "$temp/plugin-tests"
"$temp/plugin-tests"
if [ "${RICHER_HEADLESS:-0}" != 1 ]; then
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
    tools/tests/ActionMenuTests.swift -o "$temp/action-menu-tests"
"$temp/action-menu-tests" -AppleLanguages '(en)'
fi

swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
    tools/tests/SidebarTests.swift -o "$temp/sidebar-tests"
"$temp/sidebar-tests"
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
    tools/tests/ExperienceTests.swift -o "$temp/experience-tests"
"$temp/experience-tests"
