#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
products="${1:-build/Build/Products/Release}"
temp=$(mktemp -d "${TMPDIR:-/tmp}/richer-bench.XXXXXX")
trap 'rm -rf "$temp"' EXIT
sources=()
while IFS= read -r path; do sources+=("$path"); done < <(find Richer -name '*.swift' ! -name RicherApp.swift ! -name AppDelegate.swift ! -name StatusItemController.swift)
yaml="${RICHER_PACKAGES:-$products/../../../SourcePackages}/checkouts/Yams/Sources/CYaml/include"
swiftc -swift-version 5 -Osize -whole-module-optimization -parse-as-library -I "$products" -I "$yaml" "$products/KeyboardShortcuts.o" "$products/ZIPFoundation.o" "$products/Yams.o" "$products/CYaml.o" "$products/SwiftMath.o" "${sources[@]}" tools/tests/NativeBench.swift -o "$temp/NativeBench"
cp -R "$products/Richer.app/Contents/Resources/SwiftMath_SwiftMath.bundle" "$temp/"
cp "$products/Richer.app/Contents/MacOS/RicherOCR" "$temp/"
# A command-line process does not inherit Launch Services bundle settings.
if [[ "$(plutil -extract LSEnvironment.MallocSpaceEfficient raw "$products/Richer.app/Contents/Info.plist" 2>/dev/null || true)" == 1 ]]; then
    export MallocSpaceEfficient=1
fi
if [[ "${2:-}" == --background-suite ]]; then
    # Build once. Do not carry framework caches across workloads or read any
    # personal store unless the caller explicitly supplies its location.
    "$temp/NativeBench" --workloads --energy --hidden
    "$temp/NativeBench" --pipeline --hidden
    if [[ -n "${3:-}" ]]; then
        [[ -f "$3" ]] || { echo "Missing history database" >&2; exit 1; }
        "$temp/NativeBench" --hidden --local-history "$3"
    fi
    "$temp/NativeBench" --hidden --distinct --transcript
    set -- "$products" --prepare-only
fi
if [[ "${2:-}" == --prepare-only ]]; then
    set -o pipefail
    "$temp/NativeBench" "${@:2}" | tee "$temp/wake.log"
    # Hidden panels measure editor readiness. Keep visible wake budgets separate.
    awk '
        $1=="warm" && $2==100 && $5=="p95_ms" { warm = $6 }
        $1=="first_char" && $2==111 && $5=="p95_ms" { key = $6 }
        END {
            if (warm > 0 && warm <= 8 && key > 0 && key <= 8) exit 0
            print "Missing samples or P95 above 8 ms for warm preparation or first input" > "/dev/stderr"
            exit 1
        }
    ' "$temp/wake.log"
else
    "$temp/NativeBench" "${@:2}"
fi
