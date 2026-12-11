#!/bin/bash
# Fresh process per state. Run while other WebKit apps are idle; PID deltas identify XPC children.
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
app=${1:-/Applications/Aluminum.app}
bench="$PWD/Fixtures/LocalBenchmark/Clippings"
article=()
for file in "$bench"/*.md; do [[ -f "$file" ]] && article+=("$file"); done
[[ ${#article[@]} == 1 && -x "$app/Contents/MacOS/Aluminum" ]] || { echo 'Missing app or local benchmark copy' >&2; exit 1; }
others=()
while IFS= read -r file; do others+=("$file"); done < <(git ls-files -z -- Fixtures/InVault Fixtures/OutsideVault | python3 -c 'import os,sys; print("\n".join(os.path.abspath(os.fsdecode(s)) for s in sys.stdin.buffer.read().split(b"\0") if s.endswith(b".md")))')
[[ ${#others[@]} == 9 ]]
mkdir -p .build/measurements
prefix=$(mktemp -d "$PWD/.build/measurements/run.XXXXXX")
[[ -n "$prefix" ]]
printf 'Output: %s\n' "$prefix"
processes() { ps -axo pid=,command= | awk '/XPCServices\/com.apple.WebKit\.(WebContent|GPU|Networking)\.xpc/ && $0 !~ /awk/ {print $1, $2}' | LC_ALL=C sort; }
appPID=''
cleanup() { if [[ -n "$appPID" ]]; then kill "$appPID" 2>/dev/null || true; fi; }
trap cleanup EXIT
for spec in empty image ten; do
  processes > "$prefix/$spec.before"
  args=()
  case $spec in image) args=("${article[0]}");; ten) args=("${others[@]}" "${article[0]}");; esac
  before=$(pgrep -x Aluminum || true)
  if ((${#args[@]})); then open -n -a "$app" "${args[@]}"; else open -n -a "$app"; fi
  for ((attempt=0;attempt<50;attempt++)); do
    current=$(pgrep -x Aluminum || true)
    appPID=$(LC_ALL=C comm -13 <(printf '%s\n' "$before" | LC_ALL=C sort) <(printf '%s\n' "$current" | LC_ALL=C sort))
    [[ "$appPID" =~ ^[0-9]+$ ]] && break
    sleep .1
  done
  [[ "$appPID" =~ ^[0-9]+$ ]]
  sleep "${ALUMINUM_SETTLE_SECONDS:-4}"
  processes > "$prefix/$spec.after"
  LC_ALL=C comm -13 "$prefix/$spec.before" "$prefix/$spec.after" > "$prefix/$spec.webkit"
  pids=()
  while read -r pid executable; do pids+=("$pid"); done < "$prefix/$spec.webkit"
  expected=0; if [[ $spec != empty ]]; then expected=3; fi
  if [[ ${#pids[@]} != "$expected" ]]; then printf '%s: %d additional WebKit processes, expected %d; stop other WebKit launches and retry (see %s).\n' "$spec" "${#pids[@]}" "$expected" "$prefix" >&2; exit 1; fi
  if [[ $expected == 3 ]]; then
    for service in WebContent GPU Networking; do
      if ! awk -v service="$service" '$2 ~ ("/com[.]apple[.]WebKit[.]" service "$") {n++} END {exit (n != 1)}' "$prefix/$spec.webkit"; then
        printf '%s: could not identify a unique %s process\n' "$spec" "$service" >&2; exit 1
      fi
    done
  fi
  /usr/bin/footprint --format bytes "$appPID" ${pids[@]+"${pids[@]}"} > "$prefix/$spec.footprint"
  /usr/sbin/lsof -nP -a -p "$(IFS=,; echo "$appPID${pids[*]+,${pids[*]}}")" -i > "$prefix/$spec.internet" || true
  awk -v state="$spec" '/Footprint:/ {if ($1 != "Summary") for(i=1;i<NF;i++) if($i=="Footprint:") sum += $(i+1); print} END {printf "%s total: %.3f MB\n",state,sum/1000000}' "$prefix/$spec.footprint"
  kill "$appPID"
  appPID=''
  sleep 2
done
