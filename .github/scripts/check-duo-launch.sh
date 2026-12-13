#!/usr/bin/env bash
set -euo pipefail

device="$1"
app="$2"
hinge_script="$3"
pose_check="$4"
first_screen="${5:-outer}"
failures=0
bundle="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")"
mkdir -p launch-check

collect_logs() {
  xcrun simctl spawn "$device" log show --style compact --last 20m \
    --predicate "process == \"Runner\" OR ((process == \"SpringBoard\" OR process == \"runningboardd\") AND (eventMessage CONTAINS \"$bundle\" OR eventMessage CONTAINS[c] \"hinge\"))" \
    > launch-check/simulator.log 2>&1 || true
  for directory in "$HOME/Library/Logs/DiagnosticReports" "$HOME/Library/Developer/CoreSimulator/Devices/$device/data/Library/Logs/CrashReporter"; do
    for report in "$directory"/Runner*.ips; do
      if [[ -f "$report" ]]; then cp "$report" launch-check/; fi
    done
  done
}
trap collect_logs EXIT

hinge() { bash "$hinge_script" --device "$device" "$@"; }

open_inner() {
  hinge sweep 0 180 2
  # The foldable's natural inner orientation differs from its cover. The
  # device can report "portrait" while the opened app scene is landscape.
  sleep 3
}

verify_inner_scene() {
  local label="$1" start="$2"
  local log="launch-check/$label-scene-orientation.log"
  xcrun simctl spawn "$device" log show --style compact --start "$start" \
    --predicate "process == \"SpringBoard\" AND eventMessage CONTAINS \"sceneID:$bundle-default\" AND eventMessage CONTAINS \"interfaceOrientation[\"" > "$log"
  cat "$log"
  grep -F 'interfaceOrientation[' "$log" | tail -1 | grep -Eq 'interfaceOrientation\[[34]\]'
}

capture() {
  local label="$1" expected="$2" display
  local posture="launch-check/$label-posture.json"
  for attempt in 1 2 3 4 5 6 7 8; do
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

verify_trace_preference_removed() {
  local data_dir
  data_dir="$(xcrun simctl get_app_container "$device" "$bundle" data)"
  python3 - "$data_dir/Library/Preferences/$bundle.plist" <<'PYTHON'
import plistlib
import sys
from pathlib import Path

preferences = Path(sys.argv[1])
if preferences.exists():
    assert "AbsorbDuoBootTraceLatest" not in plistlib.loads(preferences.read_bytes())
PYTHON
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
if [[ "$bundle" == com.gibby503.absorbduo ]]; then
  # Simulate the saved preference from a build 323 installation.
  data_dir="$(xcrun simctl get_app_container "$device" "$bundle" data)"
  python3 - "$data_dir/Library/Preferences/$bundle.plist" <<'PYTHON'
import plistlib
import sys
from pathlib import Path

path = Path(sys.argv[1])
path.parent.mkdir(parents=True, exist_ok=True)
prefs = plistlib.loads(path.read_bytes()) if path.exists() else {}
prefs["AbsorbDuoBootTraceLatest"] = ["synthetic startup snapshot"]
path.write_bytes(plistlib.dumps(prefs))
assert "AbsorbDuoBootTraceLatest" in plistlib.loads(path.read_bytes())
PYTHON
fi
if [[ "$first_screen" == inner ]]; then
  hinge close
  hinge orient portrait
  open_inner
  capture fresh-inner-before inner
  started="$(date '+%Y-%m-%d %H:%M:%S')"
  launch
  sleep 35
  capture fresh-inner-cold inner
  still_running fresh-inner-cold || failures=1
  verify_trace_preference_removed
  verify_inner_scene fresh-inner-cold "$started" || failures=1
  xcrun simctl terminate "$device" "$bundle" 2>/dev/null || true
fi
hinge sweep 180 0 1
hinge orient portrait
capture outer-before outer
launch
sleep 35
capture outer-cold outer
still_running outer-cold
verify_trace_preference_removed
started="$(date '+%Y-%m-%d %H:%M:%S')"
open_inner
sleep 5
capture live-fold-transition inner
still_running live-fold-transition
verify_inner_scene live-fold-transition "$started" || failures=1

xcrun simctl terminate "$device" "$bundle"
capture unfolded-before-launch inner
started="$(date '+%Y-%m-%d %H:%M:%S')"
launch
sleep 35
capture unfolded-cold inner
still_running unfolded-cold || failures=1
verify_trace_preference_removed
verify_inner_scene unfolded-cold "$started" || failures=1
exit "$failures"
