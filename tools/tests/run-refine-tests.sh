#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/richer-refine-tests.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT HUP INT TERM
swiftc -parse-as-library -module-name RefineMigrationTests -module-cache-path "$test_dir/modules" \
  tools/tests/fixtures/LegacyRefineHistory.swift -o "$test_dir/seed-history"
"$test_dir/seed-history" "$test_dir/history.store"
products="${1:-build/Build/Products/Debug}"
lib="$products/Richer.app/Contents/MacOS"
yaml="${RICHER_PACKAGES:-$products/../../../SourcePackages}/checkouts/Yams/Sources/CYaml/include"
swiftc -parse-as-library -I "$products" -I "$yaml" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" \
  tools/tests/RefineTests.swift -o "$test_dir/refine-tests"
"$test_dir/refine-tests" "$test_dir/history.store"
