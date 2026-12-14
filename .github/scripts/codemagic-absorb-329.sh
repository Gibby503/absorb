#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
[[ "${CM_BRANCH:-}" == iphone-duo-329-codemagic-alternate && "${CM_TRIGGER_SOURCE:-}" == api ]] || {
  echo 'Run this workflow manually on iphone-duo-329-codemagic-alternate.' >&2
  exit 1
}
profile="${ABSORB_TEST_PROFILE:-}"
case "$profile" in
  duo)
    sdk_version=27.3
    test_duo=true
    validation='iPhone Duo simulator iOS 27.3, both displays and live hinge. Physical Duo not tested.'
    ;;
  standard)
    sdk_version=27.2
    test_duo=false
    validation='iPhone 17 simulator iOS 27.0. Duo displays, fold transitions, and physical Duo not tested.'
    ;;
  *) echo 'Select a supported simulator test profile.' >&2; exit 2 ;;
esac

source_sha=ff35807f11cf0f1fd25ff4205946683a6c3fc2e0
source_tree=a88d6b3e041205253a774847a3d7b9505544120c
flutter_sha=4cf24164269a5ebf0c16a028a00727d0e77bbb05
hinge_sha=06cb720276281da7f1aadd3874acb0d0ae5eb2b5
bundle=com.gibby503.absorbduo
work="$root/.absorb-codemagic-329"
artifacts="$root/artifacts"
export DEVELOPER_DIR="/Applications/Xcode-$sdk_version.app/Contents/Developer"
export PATH="$work/flutter/bin:$PATH"
hinge="$work/hinge/skills/hinge/scripts/hinge"
mkdir -p "$work" "$artifacts"

capture_display() {
  local posture="$1" width="$2" height="$3" attempt
  local png="$artifacts/duo-$posture.png"
  for attempt in {1..10}; do
    if bash "$hinge" --device "$device" screenshot "$png" && \
        python3 - "$png" "$width" "$height" <<'PY'
import struct
import sys
from pathlib import Path

with Path(sys.argv[1]).open('rb') as file:
    header = file.read(24)
if header[:8] != b'\x89PNG\r\n\x1a\n' or header[12:16] != b'IHDR':
    raise SystemExit('The active display did not produce a PNG.')
width, height = struct.unpack('>2I', header[16:24])
print(f'Active display: {width} x {height} pixels')
sys.exit(sorted((width, height)) != sorted(map(int, sys.argv[2:])))
PY
    then
      return
    fi
    sleep 1
  done
  echo "Expected the $posture display at $width x $height." >&2
  return 1
}

verify_toolchain() {
  [[ "$(uname -m)" == arm64 ]]
  test -d "$DEVELOPER_DIR"
  xcodebuild -version
  for sdk in iphoneos iphonesimulator; do
    test "$(xcrun --sdk "$sdk" --show-sdk-version)" = "$sdk_version"
  done
}

preflight() {
  verify_toolchain
  printf 'Native validation scope: %s\n' "$validation"
  python3 "$root/.github/scripts/codemagic-duo-simulator.py" "$profile" "$artifacts" "$work/booted-device"
  device="$(cat "$work/booted-device")"

  if [[ "$test_duo" == true ]]; then
    git clone --quiet https://github.com/artemnovichkov/hinge.git "$work/hinge"
    git -C "$work/hinge" checkout --quiet --detach "$hinge_sha"
    test "$(git -C "$work/hinge" rev-parse HEAD)" = "$hinge_sha"
    echo 'Confirm the folded cover display.'
    bash "$hinge" --device "$device" close
    bash "$hinge" --device "$device" orient portrait
    capture_display cover 1398 2034
    echo 'Confirm the unfolded inner display.'
    bash "$hinge" --device "$device" sweep 0 180 2
    capture_display inner 2853 2007
  fi
  xcrun simctl spawn "$device" launchctl list >/dev/null
  printf '%s\n' "$device" > "$work/device"
}

checkout_source() {
  local destination="$1"
  git -C "$root" worktree add --quiet --detach "$destination" "$source_sha"
  test "$(git -C "$destination" rev-parse HEAD)" = "$source_sha"
  test "$(git -C "$destination" rev-parse 'HEAD^{tree}')" = "$source_tree"
}

prepare_pods() {
  python3 - "$1" <<'PY'
import sys
from pathlib import Path

podfile = Path('ios/Podfile')
original = podfile.read_text()
placeholder = "# platform :ios, '13.0'"
hook = '    flutter_additional_ios_build_settings(target)\n  end\nend'
assert original.count(placeholder) == original.count(hook) == 1
floor = """    flutter_additional_ios_build_settings(target)
  end
  minimum = Gem::Version.new('15.0')
  configurations = installer.pods_project.build_configurations +
    installer.pods_project.targets.flat_map(&:build_configurations)
  configurations.each do |configuration|
    settings = configuration.build_settings
    current = settings['IPHONEOS_DEPLOYMENT_TARGET']
    if current.nil? || (Gem::Version.correct?(current) && Gem::Version.new(current) < minimum)
      settings['IPHONEOS_DEPLOYMENT_TARGET'] = minimum.to_s
    end
  end
end"""
if sys.argv[1] == 'simulator':
    # Whisper's Apple simulator backend is arm64. The VM also runs arm64.
    setting = "    settings['EXCLUDED_ARCHS[sdk=iphonesimulator*]'] = 'x86_64 i386'\n"
    floor = floor.replace('    current =', setting + '    current =')
podfile.write_text(original.replace(placeholder, "platform :ios, '15.0'").replace(hook, floor))
PY
}

prepare() {
  verify_toolchain
  git -C "$root" fetch --quiet --no-tags --depth=1 \
    https://github.com/Gibby503/absorb.git "$source_sha"
  checkout_source "$work/simulator"
  cd "$work/simulator"
  test "$(cat .flutter-version)" = 3.47.0
  git clone --quiet --depth=1 --branch 3.47.0 https://github.com/flutter/flutter.git "$work/flutter"
  test "$(git -C "$work/flutter" rev-parse HEAD)" = "$flutter_sha"
  flutter --version
  bash "$root/.github/scripts/seed-ordered-set-spec.sh"
  prepare_pods simulator
  for config in ios/Flutter/Debug.xcconfig ios/Flutter/Release.xcconfig; do
    printf '\nEXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64 i386\n' >> "$config"
  done
  mkdir -p integration_test
  cp "$root/.github/fixtures/read_along_metrics.dart" integration_test/read_along_metrics.dart
  cp "$root/.github/fixtures/read_along_sizing.dart" integration_test/read_along_sizing_test.dart
  python3 - <<'PY'
from pathlib import Path

file = Path('pubspec.yaml')
source = file.read_text()
assert source.count('dev_dependencies:\n') == 1
file.write_text(source.replace('dev_dependencies:\n', 'dev_dependencies:\n  integration_test:\n    sdk: flutter\n'))
PY
  flutter pub get
}

run_reader_test() {
  local attempt
  cd "$work/simulator"
  if [[ "$test_duo" == true ]]; then
    export ABSORB_HINGE_SCRIPT="$hinge"
  fi
  MEDIA_SIMULATOR="$(cat "$work/device")"
  export MEDIA_SIMULATOR
  python3 -u "$root/.github/fixtures/audiobookshelf.py" > "$artifacts/fixture.log" 2>&1 &
  fixture_pid=$!
  cleanup_fixture() { kill "$fixture_pid" 2>/dev/null || true; }
  trap cleanup_fixture EXIT
  for attempt in {1..30}; do
    if curl --silent --fail --max-time 2 http://127.0.0.1:8765/ping > "$work/fixture-health.json"; then
      break
    fi
    kill -0 "$fixture_pid" 2>/dev/null || break
    sleep 2
  done
  if [[ ! -s "$work/fixture-health.json" ]]; then
    cat "$artifacts/fixture.log" >&2
    echo 'The synthetic audiobook server did not become ready.' >&2
    return 1
  fi
  xcrun simctl privacy "$MEDIA_SIMULATOR" grant all "$bundle" || true
  xcrun simctl spawn "$MEDIA_SIMULATOR" launchctl list >/dev/null
  flutter test integration_test/read_along_sizing_test.dart -d "$MEDIA_SIMULATOR" --no-pub --reporter expanded \
    --dart-define=ABSORB_READ_ALONG_DIAGNOSTICS=true --dart-define="ABSORB_SMOKE_DUO=$test_duo" \
    | tee "$artifacts/reader-test.log"
  grep -F 'Copied size capture for {transcript-sentence, transcript-word}' "$artifacts/reader-test.log"
  grep -F 'Copied size capture for {embedded-narration}' "$artifacts/reader-test.log"
  if [[ "$test_duo" == true ]]; then
    grep -F 'Folded art, dismissal, refold and exact EPUB place verified' "$artifacts/reader-test.log"
    grep -F 'EPUB read-along kept playing on both screens' "$artifacts/reader-test.log"
  else
    grep -F 'Standard iPhone coverage: no Duo, no hinge or both-display validation' "$artifacts/reader-test.log"
  fi
  printf '%s %s\n' "$source_sha" "$profile" > "$work/reader-test-passed"
}

package_device() {
  if [[ ! -f "$work/reader-test-passed" ]] || [[ "$(cat "$work/reader-test-passed")" != "$source_sha $profile" ]]; then
    echo 'The pinned native Copy and privacy tests must pass in this workflow before packaging the IPA.' >&2
    return 1
  fi
  checkout_source "$work/iphoneos"
  cd "$work/iphoneos"
  prepare_pods device
  flutter pub get --enforce-lockfile
  flutter build ios --release --no-codesign --no-pub --build-number=329 \
    --dart-define=ABSORB_READ_ALONG_DIAGNOSTICS=true

  local app=build/ios/iphoneos/Runner.app
  local plist="$app/Info.plist"
  plutil -lint "$plist"
  python3 - "$app" "$bundle" "$sdk_version" <<'PY'
import plistlib
import sys
from pathlib import Path

app, bundle, sdk = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
info = plistlib.loads((app / 'Info.plist').read_bytes())
expected = {
    'CFBundleDisplayName': 'Absorb Duo', 'CFBundleIdentifier': bundle,
    'CFBundleShortVersionString': '1.15.1', 'CFBundleVersion': '329',
    'CFBundleSupportedPlatforms': ['iPhoneOS'], 'MinimumOSVersion': '15.0',
    'DTPlatformName': 'iphoneos', 'DTSDKName': f'iphoneos{sdk}',
    'UILaunchStoryboardName': 'LaunchScreen', 'AbsorbSiriKitEnabled': False,
}
for key, value in expected.items():
    assert info[key] == value, (key, info[key], value)
assert 'UIMainStoryboardFile' not in info
scenes = info['UIApplicationSceneManifest']['UISceneConfigurations']
assert 'UISceneStoryboardFile' not in scenes['UIWindowSceneSessionRoleApplication'][0]
assert scenes['CPTemplateApplicationSceneSessionRoleApplication'][0]['UISceneConfigurationName'] == 'CarPlay'
assert info['CFBundleIcons']['CFBundlePrimaryIcon']['CFBundleIconName'] == 'AppIcon'
assert (app / 'AppIcon60x60@2x.png').stat().st_size > 0
assert not list(app.rglob('embedded.mobileprovision'))
widget = app / 'PlugIns/NowPlayingWidgetExtension.appex'
assert plistlib.loads((widget / 'Info.plist').read_bytes())['CFBundleIdentifier'] == bundle + '.NowPlayingWidget'
runner = (app / info['CFBundleExecutable']).read_bytes()
dart = (app / 'Frameworks/App.framework/App').read_bytes()
for label in ('Start Read Along size capture', 'Copy Read Along size capture'):
    assert label.encode() in dart or label.encode('utf-16-le') in dart, label
assert b'com.absorb.reader-hinge' in runner and b'com.absorb.reader-hinge' in dart
assert b'ereader_show_cover_when_folded' in dart
for marker in (b'DuoLaunchTrace', b'duo-launch-trace', b'AbsorbDuoBootTraceLatest', b'ABSORB_DUO_LAUNCH_TRACE'):
    assert marker not in runner and marker not in dart, marker
PY
  local runner widget code
  runner=$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$plist")
  widget="$app/PlugIns/NowPlayingWidgetExtension.appex"
  for code in "$app/$runner" "$widget/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$widget/Info.plist")"; do
    test "$(xcrun lipo -archs "$code")" = arm64
    xcrun vtool -arch arm64 -show-build "$code" > "$work/macho.txt"
    grep -Eq '^[[:space:]]*platform[[:space:]]+IOS[[:space:]]*$' "$work/macho.txt"
  done

  local ipa=Absorb-Duo-Read-Along-Capture-1.15.1-329.ipa
  local stage="$work/package"
  mkdir -p "$stage/Payload"
  ditto "$app" "$stage/Payload/Runner.app"
  (cd "$stage" && zip -q -r -y "$ipa" Payload)
  unzip -tq "$stage/$ipa"
  unzip -p "$stage/$ipa" Payload/Runner.app/Info.plist | cmp - "$plist"
  (cd "$stage" && shasum -a 256 "$ipa" > "$ipa.sha256")
  {
    printf 'Source commit: %s\nSource tree: %s\nBundle: %s\n' "$source_sha" "$source_tree" "$bundle"
    printf 'Version: 1.15.1 (329)\nPlatform: iPhoneOS arm64\nSDK: iphoneos%s\nMinimum iOS: 15.0\n' "$sdk_version"
    printf 'Native validation scope: %s\n' "$validation"
    printf 'Icon SHA-256: %s\n' "$(shasum -a 256 "$app/AppIcon60x60@2x.png" | cut -d ' ' -f 1)"
    printf 'Bytes: %s\n' "$(stat -f %z "$stage/$ipa")"
    xcodebuild -version
  } > "$stage/build-info.txt"
  cp "$stage/$ipa" "$stage/$ipa.sha256" "$stage/build-info.txt" "$artifacts/"
  cat "$artifacts/build-info.txt" "$artifacts/$ipa.sha256"
}

case "${1:-}" in
  preflight) preflight 2>&1 | tee "$artifacts/preflight.txt" ;;
  prepare) prepare ;;
  test)
    rm -f "$work/reader-test-passed"
    preflight 2>&1 | tee "$artifacts/preflight.txt"
    run_reader_test
    ;;
  package) package_device ;;
  *) echo 'Expected preflight, prepare, test, or package.' >&2; exit 2 ;;
esac
