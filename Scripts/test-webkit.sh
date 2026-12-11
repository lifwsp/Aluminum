#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
mkdir -p .build
root=$(pwd -P)
staging=$(mktemp -d "$root/.build/smoke.XXXXXX")
[[ -d "$staging" && "$staging" == "$root/.build/smoke."* ]]
trap 'rm -rf -- "$staging"' EXIT
app="$staging/AluminumSmoke.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Web"
node Scripts/build-web.mjs "$app/Contents/Resources/Web"
/usr/bin/plutil -create xml1 "$app/Contents/Info.plist"
/usr/bin/plutil -insert CFBundleIdentifier -string local.aluminum.smoke "$app/Contents/Info.plist"
/usr/bin/plutil -insert CFBundleExecutable -string AluminumSmoke "$app/Contents/Info.plist"
/usr/bin/plutil -insert CFBundlePackageType -string APPL "$app/Contents/Info.plist"
xcrun swiftc -warnings-as-errors -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/AppKit/Web.swift Tests/WebSmoke.swift -o "$app/Contents/MacOS/AluminumSmoke"
/usr/bin/codesign --force --sign - "$app"
"$app/Contents/MacOS/AluminumSmoke"
