#!/usr/bin/env bash
set -euo pipefail

device="$1"
app="$2"
hinge_script="$3"
pose_check="$4"
first_screen="${5:-outer}"
bundle="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")"
mkdir -p launch-check

collect_logs() {
  xcrun simctl spawn "$device" log show --style compact --last 20m \
    --predicate "process == \"Runner\" OR ((process == \"SpringBoard\" OR process == \"runningboardd\") AND (eventMessage CONTAINS \"$bundle\" OR eventMessage CONTAINS[c] \"hinge\"))" \
    > launch-check/simulator.log 2>&1 || true
}
trap collect_logs EXIT

hinge() { bash "$hinge_script" --device "$device" "$@"; }

capture() {
  local label="$1" expected="$2" display
  local posture="launch-check/$label-posture.json"
  for attempt in 1 2 3 4; do
    if hinge posture --json > "$posture" && display="$(python3 "$pose_check" "$posture" "$expected" 2>launch-check/"$label"-posture-error.txt)"; then
      cat "$posture"
      xcrun simctl io "$device" screenshot --display="$display" "launch-check/$label.png"
      sips -g pixelWidth -g pixelHeight "launch-check/$label.png"
      return
    fi
    sleep 2
  done
  cat "$posture" "launch-check/$label-posture-error.txt" >&2
  return 1
}

launch() {
  local output
  output="$(xcrun simctl launch --terminate-running-process "$device" "$bundle")"
  echo "$output"
  pid="${output##*: }"
  [[ "$pid" =~ ^[0-9]+$ ]]
}
still_running() {
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "$1: app exited (PID $pid)." >&2
    return 1
  fi
}

xcrun simctl uninstall "$device" "$bundle" 2>/dev/null || true
xcrun simctl install "$device" "$app"
if [[ "$first_screen" == inner ]]; then
  hinge sweep 0 180 2
  hinge orient landscape-right
  capture fresh-inner-before inner
  launch
  sleep 35
  capture fresh-inner-cold inner
  still_running fresh-inner-cold
  xcrun simctl terminate "$device" "$bundle"
fi
hinge sweep 180 0 1
hinge orient portrait
capture outer-before outer
launch
sleep 35
capture outer-cold outer
still_running outer-cold
hinge sweep 0 180 2
hinge orient landscape-left
sleep 5
capture live-fold-transition inner
still_running live-fold-transition

xcrun simctl terminate "$device" "$bundle"
capture unfolded-before-launch inner
launch
sleep 35
capture unfolded-cold inner
still_running unfolded-cold
