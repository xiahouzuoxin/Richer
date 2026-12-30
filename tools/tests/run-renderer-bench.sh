#!/bin/bash
# Argument 2 is an explicit opt-in to local, read-only history sampling.
set -euo pipefail
cd "$(dirname "$0")/../.."
products=${1:?Supply the Xcode Release products directory}
db=${2:?Supply a local Richer history store}
temp=$(mktemp -d "${TMPDIR:-/tmp}/richer-render.XXXXXX")
trap 'rm -rf "$temp"' EXIT
ulimit -c 0
cp tools/tests/RendererBench.swift "$temp/main.swift"
swiftc -swift-version 5 -Osize -whole-module-optimization -I "$products" "$products/SwiftMath.o" Richer/MarkdownKit/*.swift "$temp/main.swift" -o "$temp/Bench"
cp -R "$products/Richer.app/Contents/Resources/SwiftMath_SwiftMath.bundle" "$temp/"
python3 tools/tests/render-sample.py "$db" | MallocSpaceEfficient=1 /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network-outbound)(deny network-inbound)' "$temp/Bench" 2>/dev/null | grep '^METRIC'
