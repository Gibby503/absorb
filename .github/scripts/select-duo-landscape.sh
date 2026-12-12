#!/usr/bin/env bash
set -euo pipefail

device="$1"
hinge_script="$2"
pose_check="$3"
safari=com.apple.mobilesafari
mkdir -p launch-check

hinge() { bash "$hinge_script" --device "$device" "$@"; }

hinge close
hinge orient portrait
hinge sweep 0 180 2
for hold in default portrait landscape-left landscape-right portrait-upside-down; do
  xcrun simctl terminate "$device" "$safari" 2>/dev/null || true
  if [[ "$hold" != default ]]; then
    hinge orient "$hold"
  fi
  sleep 3
  pose="launch-check/preflight-$hold.json"
  hinge posture --json | tee "$pose" >&2
  display="$(python3 "$pose_check" "$pose" inner)"
  start="$(date '+%Y-%m-%d %H:%M:%S')"
  xcrun simctl launch --terminate-running-process "$device" "$safari" >&2
  sleep 5
  xcrun simctl io "$device" screenshot --display="$display" "launch-check/preflight-$hold.png" >&2
  log="launch-check/preflight-$hold.log"
  xcrun simctl spawn "$device" log show --style compact --start "$start" \
    --predicate 'process == "SpringBoard" AND eventMessage CONTAINS "sceneID:com.apple.mobilesafari-default" AND eventMessage CONTAINS "interfaceOrientation["' > "$log"
  xcrun simctl terminate "$device" "$safari"
  if grep -F 'interfaceOrientation[' "$log" | tail -1 | grep -E 'interfaceOrientation\[[34]\]'; then
    echo "DUO_ANGLE_INPUT=$hold" >> "$GITHUB_ENV"
    exit
  fi
done
echo "Safari never received a landscape inner scene on this simulator." >&2
exit 1
