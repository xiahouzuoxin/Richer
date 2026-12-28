#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
products="${1:-build/Build/Products/Release}"
temp=$(mktemp -d "${TMPDIR:-/tmp}/richer-bench.XXXXXX")
trap 'rm -rf "$temp"' EXIT
sources=()
while IFS= read -r path; do sources+=("$path"); done < <(find Richer -name '*.swift' ! -name RicherApp.swift ! -name AppDelegate.swift ! -name StatusItemController.swift)
swiftc -swift-version 5 -O -whole-module-optimization -parse-as-library -I "$products" "$products/KeyboardShortcuts.o" "${sources[@]}" tools/tests/NativeBench.swift -o "$temp/NativeBench"
"$temp/NativeBench"
