#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)" = Darwin ]] || { echo "Requires macOS and Xcode."; exit 1; }
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
if ! command -v xcodegen >/dev/null; then
    echo "Install XcodeGen with brew install xcodegen"
    exit 1
fi
xcodegen generate
work=$(mktemp -d "$PWD/build-mac.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
xcodebuild -project Richer.xcodeproj -scheme Richer -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$PWD/build" \
    ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO \
    SWIFT_VERSION=5.0 MARKETING_VERSION=0.4.0 CURRENT_PROJECT_VERSION=10 build
mkdir "$work/image"
app="$work/image/Richer.app"
ditto build/Build/Products/Release/Richer.app "$app"
lipo "$app/Contents/MacOS/Richer" -verify_arch arm64 x86_64
codesign --force --sign - --entitlements Richer/Resources/Richer.entitlements "$app"
codesign --verify --deep --strict --verbose=2 "$app"
ln -s /Applications "$work/image/Applications"
dmg="$PWD/Richer-Agent-0.4.0.dmg"
hdiutil create -ov -volname "Richer Agent" -srcfolder "$work/image" -format UDZO "$dmg"
hdiutil verify "$dmg"
shasum -a 256 "$dmg"
if [[ -z "${CI:-}" ]]; then open "$dmg"; fi
