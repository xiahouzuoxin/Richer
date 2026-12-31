#!/bin/bash
# Build and verify both executables against the pinned local leaf certificate.
set -euo pipefail
cd "$(dirname "$0")/.."
config=Config/LocalSigning.xcconfig
if [[ ! -r "$config" ]]; then
    echo "Link Config/LocalSigning.xcconfig from your original checkout first." >&2
    exit 1
fi
identity=$(awk '$1=="CODE_SIGN_IDENTITY" && $2=="=" {print toupper($3)}' "$config")
if [[ ! "$identity" =~ ^[A-F0-9]{40}$ ]]; then
    echo "Expected a pinned signing certificate fingerprint." >&2
    exit 1
fi
dir="${1:-build}"
xcodegen generate
xcodebuild -project Richer.xcodeproj -scheme Richer -configuration Release -derivedDataPath "$dir" build
app="$dir/Build/Products/Release/Richer.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
archs=$(lipo -archs "$app/Contents/MacOS/Richer" | tr ' ' '-')
zip="$dir/Richer-$version-local-$archs.zip"
tmp=$(mktemp -d "$dir/sign-check.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
ditto -c -k --keepParent "$app" "$tmp/archive.zip"
ditto -x -k "$tmp/archive.zip" "$tmp/check"
copy="$tmp/check/Richer.app"
codesign --verify --strict --deep "$copy"
for part in "$copy" "$copy/Contents/MacOS/RicherOCR"; do
    codesign -d --extract-certificates="$tmp/leaf" "$part"
    actual=$(shasum "$tmp/leaf0" | awk '{ print toupper($1) }')
    [[ "$actual" == "$identity" ]] || { echo "Unexpected signature on $part" >&2; exit 1; }
    rm "$tmp/leaf0"
done
mv "$tmp/archive.zip" "$zip"
shasum -a 256 "$zip"
