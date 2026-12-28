#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
products="$1"
lib="$products/Richer.app/Contents/MacOS"
temp=$(mktemp -d "${TMPDIR:-/tmp}/richer-ax.XXXXXX")
app="$temp/Richer Test Surface.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PLIST'
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.zuoxin.Richer.TestSurface</string>
<key>CFBundleName</key><string>Richer Test Surface</string>
<key>CFBundleExecutable</key><string>Surface</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
swiftc -parse-as-library tools/tests/ComputerFixture.swift -o "$app/Contents/MacOS/Surface"
codesign -s - "$app"
swiftc -parse-as-library -I "$products" -I "${RICHER_PACKAGES:-$products/../../../SourcePackages}/checkouts/Yams/Sources/CYaml/include" "$lib/Richer.debug.dylib" -Xlinker -rpath -Xlinker "$lib" tools/tests/ComputerTests.swift -o "$temp/check"
"$temp/check" "$app"
