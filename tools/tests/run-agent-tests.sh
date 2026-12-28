#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
products="${1:-build/Build/Products/Debug}"
lib="$products/Richer.app/Contents/MacOS"
temp=$(mktemp -d "${TMPDIR:-/tmp}/richer-agent-tests.XXXXXX")
trap 'rm -rf "$temp"' EXIT HUP INT TERM
yaml="${RICHER_PACKAGES:-$products/../../../SourcePackages}/checkouts/Yams/Sources/CYaml/include"
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
  tools/tests/AgentTests.swift -o "$temp/agent-tests"
if [ -n "${RICHER_SNAPSHOT:-}" ]; then
  mkdir -p "$temp/Test.app/Contents/MacOS"
  cp -R "$products/Richer.app/Contents/Resources" "$temp/Test.app/Contents/"
  cp "$lib/RicherOCR" "$temp/Test.app/Contents/MacOS/"
  mv "$temp/agent-tests" "$temp/Test.app/Contents/MacOS/agent-tests"
  "$temp/Test.app/Contents/MacOS/agent-tests" -AppleLanguages '(zh-Hans)'
else
  cp "$lib/RicherOCR" "$temp/"
  "$temp/agent-tests"
fi
swiftc -parse-as-library Richer/Features/InputWindow/InputPanel.swift Richer/Features/InputWindow/RicherTextEditor.swift \
  tools/tests/InputMethodTests.swift -o "$temp/ime-tests"
"$temp/ime-tests"
