#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
products="${1:-build/Build/Products/Release}"
temp=$(mktemp -d "${TMPDIR:-/tmp}/richer-bench.XXXXXX")
trap 'rm -rf "$temp"' EXIT
sources=()
while IFS= read -r path; do sources+=("$path"); done < <(find Richer -name '*.swift' ! -name RicherApp.swift ! -name AppDelegate.swift ! -name StatusItemController.swift)
yaml="${RICHER_PACKAGES:-$products/../../../SourcePackages}/checkouts/Yams/Sources/CYaml/include"
swiftc -swift-version 5 -Osize -whole-module-optimization -parse-as-library -I "$products" -I "$yaml" "$products/KeyboardShortcuts.o" "$products/ZIPFoundation.o" "$products/Yams.o" "$products/CYaml.o" "${sources[@]}" tools/tests/NativeBench.swift -o "$temp/NativeBench"
cp "$products/Richer.app/Contents/MacOS/RicherOCR" "$temp/"
# A command-line process does not inherit Launch Services bundle settings.
if [[ "$(plutil -extract LSEnvironment.MallocSpaceEfficient raw "$products/Richer.app/Contents/Info.plist" 2>/dev/null || true)" == 1 ]]; then
    export MallocSpaceEfficient=1
fi
"$temp/NativeBench" "${@:2}"
