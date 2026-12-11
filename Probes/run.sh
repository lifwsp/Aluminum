#!/bin/bash
# Pass the temporary npm prefix used for the spike; no project dependencies are modified.
set -euo pipefail
prefix=${1:?temporary npm prefix}
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
app="$prefix/AluminumProbe.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$root/Probes/probe.html" "$app/Contents/Resources/"
cp "$root/Probes/probe.js" "$prefix/probe.js"
"$prefix/node_modules/.bin/esbuild" "$prefix/probe.js" --bundle --minify --outfile="$prefix/probe.bundle.js"
/usr/bin/swiftc -O "$root/Probes/Probe.swift" -o "$app/Contents/MacOS/AluminumProbe"
/usr/bin/plutil -create xml1 "$app/Contents/Info.plist"
/usr/bin/plutil -insert CFBundleIdentifier -string local.aluminum.preflight "$app/Contents/Info.plist"
/usr/bin/plutil -insert CFBundleExecutable -string AluminumProbe "$app/Contents/Info.plist"
/usr/bin/plutil -insert CFBundlePackageType -string APPL "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$app"
for kind in empty normal large; do
  for mini in false true; do
    out="$prefix/$kind-$mini"
    printf 'window.probeConfig={kind:"%s",mini:%s};\n' "$kind" "$mini" > "$app/Contents/Resources/probe.js"
    /usr/bin/tee -a "$app/Contents/Resources/probe.js" < "$prefix/probe.bundle.js" >/dev/null
    webkit_processes() { ps -axo pid=,command= | awk '/XPCServices\/com.apple.WebKit\.(WebContent|GPU|Networking)\.xpc/ && $0 !~ /awk/ {print $1}' | LC_ALL=C sort; }
    webkit_processes > "$out.before"
    "$app/Contents/MacOS/AluminumProbe" > "$out.log" 2>&1 &
    pid=$!
    for ((i=0;i<100;i++)); do awk '/^\{/ {ok=1} END {exit !ok}' "$out.log" && break; sleep .1; done
    sleep 1
    # macOS launchd parents the XPC services; identify added PIDs against an idle baseline.
    webkit_processes > "$out.after"
    pids=()
    while IFS= read -r child; do pids+=("$child"); done < <(LC_ALL=C comm -13 "$out.before" "$out.after")
    /usr/bin/footprint --noCategories --format bytes "$pid" ${pids[@]+"${pids[@]}"} > "$out.memory"
    kill "$pid"
    wait "$pid" || true
    printf '%s\n' "$out"
  done
done
