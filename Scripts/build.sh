#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
mode=${1:-release}
if [[ $mode != release && $mode != debug ]]; then printf 'usage: %s [release|debug]\n' "$0" >&2; exit 2; fi
mkdir -p .build
root=$(pwd -P)
app="$root/.build/$mode/Aluminum.app"
staging=$(mktemp -d "$root/.build/staging.XXXXXX")
[[ -d "$staging" && "$staging" == "$root/.build/staging."* ]]
trap 'rm -rf -- "$staging"' EXIT
product="$staging/Aluminum.app"
mkdir -p "$product/Contents/MacOS" "$product/Contents/Resources" "$(dirname -- "$app")"
node Scripts/build-web.mjs "$product/Contents/Resources/Web"
cp Sources/AppKit/Info.plist "$product/Contents/Info.plist"
# App icon: compile the Icon Composer bundle into Assets.car (Liquid Glass) + Aluminum.icns (fallback).
xcrun actool "$root/Design/Icon/Aluminum.icon" --compile "$product/Contents/Resources" --platform macosx --minimum-deployment-target 14.0 --app-icon Aluminum --include-all-app-icons --output-partial-info-plist "$staging/icon-partial.plist" --errors --warnings >/dev/null
if [[ $mode == debug ]]; then flags=(-Onone -g -D DEBUG); else flags=(-O -whole-module-optimization); fi
xcrun swiftc -warnings-as-errors -swift-version 5 -target "$(uname -m)-apple-macos14.0" "${flags[@]}" Sources/AppKit/*.swift -o "$product/Contents/MacOS/Aluminum"
/usr/bin/codesign --force --sign - "$product"
/usr/bin/codesign --verify --strict "$product"
# ditto preserves the bundle resource layout. Each build has a separate staging directory.
[[ "$app" == "$root/.build/"*"/Aluminum.app" && ! -L "$app" ]]
if [[ -e "$app" ]]; then rm -rf -- "$app"; fi
/usr/bin/ditto "$product" "$app"
printf '%s\n' "$app"
