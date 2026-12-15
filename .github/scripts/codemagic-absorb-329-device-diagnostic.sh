#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
[[ "${CM_BRANCH:-}" == iphone-duo-read-along-codemagic && "${CM_TRIGGER_SOURCE:-}" == api &&
   "${ABSORB_329_COMPILE_ONLY:-}" == 1 ]] || {
  echo 'Run the manual Codemagic device diagnostic on iphone-duo-read-along-codemagic.' >&2
  exit 1
}
export DEVELOPER_DIR=/Applications/Xcode-27.1.app/Contents/Developer

source_sha=ff35807f11cf0f1fd25ff4205946683a6c3fc2e0
source_tree=a88d6b3e041205253a774847a3d7b9505544120c
flutter_sha=4cf24164269a5ebf0c16a028a00727d0e77bbb05
bundle=com.gibby503.absorbduo
work="$root/.absorb-codemagic-329-device-diagnostic"
artifacts="$root/artifacts"
export PATH="$work/flutter/bin:$PATH"
mkdir -p "$work" "$artifacts"

verify_device_sdk() {
  [[ "$(uname -m)" == arm64 ]]
  test -d "$DEVELOPER_DIR"
  xcodebuild -version
  test "$(xcrun --sdk iphoneos --show-sdk-version)" = 27.1
}

checkout_source() {
  local destination="$1"
  git -C "$root" worktree add --quiet --detach "$destination" "$source_sha"
  test "$(git -C "$destination" rev-parse HEAD)" = "$source_sha"
  test "$(git -C "$destination" rev-parse 'HEAD^{tree}')" = "$source_tree"
}

prepare_pods() {
  python3 - <<'PY'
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
podfile.write_text(original.replace(placeholder, "platform :ios, '15.0'").replace(hook, floor))
PY
}

prepare_source() {
  local destination="$1"
  git -C "$root" fetch --quiet --no-tags --depth=1 \
    https://github.com/Gibby503/absorb.git "$source_sha"
  checkout_source "$destination"
  cd "$destination"
  test "$(cat .flutter-version)" = 3.47.0
  git clone --quiet --depth=1 --branch 3.47.0 https://github.com/flutter/flutter.git "$work/flutter"
  test "$(git -C "$work/flutter" rev-parse HEAD)" = "$flutter_sha"
  flutter --version
  bash "$root/.github/scripts/seed-ordered-set-spec.sh"
}

compile_device_diagnostic() {
  verify_device_sdk
  prepare_source "$work/iphoneos"
  prepare_pods
  flutter pub get --enforce-lockfile
  flutter build ios --release --no-codesign --no-pub --build-number=329 \
    --dart-define=ABSORB_READ_ALONG_DIAGNOSTICS=true

  local app_dir="$work/iphoneos/build/ios/iphoneos"
  test -x "$app_dir/Runner.app/Runner"
  plutil -lint "$app_dir/Runner.app/Info.plist"
  tar -C "$app_dir" -czf "$artifacts/Absorb-Duo-329-compiled-Runner.app.tar.gz" Runner.app
  (cd "$artifacts" && shasum -a 256 Absorb-Duo-329-compiled-Runner.app.tar.gz > Absorb-Duo-329-compiled-Runner.app.tar.gz.sha256)
}

package_device_diagnostic() {
  cd "$work/iphoneos"
  test "$(git rev-parse HEAD)" = "$source_sha"
  test "$(git rev-parse 'HEAD^{tree}')" = "$source_tree"
  test -s "$artifacts/Absorb-Duo-329-compiled-Runner.app.tar.gz"
  local app=build/ios/iphoneos/Runner.app
  local plist="$app/Info.plist"
  plutil -lint "$plist"
  python3 - "$app" "$bundle" <<'PY'
import plistlib
import subprocess
import sys
from pathlib import Path

app, bundle = Path(sys.argv[1]), sys.argv[2]
info = plistlib.loads((app / 'Info.plist').read_bytes())
expected = {
    'CFBundleDisplayName': 'Absorb Duo', 'CFBundleIdentifier': bundle,
    'CFBundleShortVersionString': '1.15.1', 'CFBundleVersion': '329',
    'CFBundleSupportedPlatforms': ['iPhoneOS'], 'MinimumOSVersion': '15.0',
    'DTPlatformName': 'iphoneos', 'DTSDKName': 'iphoneos27.1',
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
for marker in (b'DuoLaunchTrace', b'duo-launch-trace', b'ABSORB_DUO_LAUNCH_TRACE'):
    assert marker not in runner and marker not in dart, marker
# The trace-free release clears one old preference on upgrade. Allow its
# string in the native executable only when the sole source use is deletion.
key = 'AbsorbDuoBootTraceLatest'
references = subprocess.check_output(['git', 'grep', '-nF', key, '--', 'ios', 'lib'], text=True).splitlines()
assert len(references) == 1, references
path, _, statement = references[0].split(':', 2)
assert path == 'ios/Runner/AppDelegate.swift'
assert statement.strip() == f'UserDefaults.standard.removeObject(forKey: "{key}")'
assert key.encode() not in dart
PY
  local runner widget code
  runner=$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$plist")
  widget="$app/PlugIns/NowPlayingWidgetExtension.appex"
  for code in "$app/$runner" "$widget/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$widget/Info.plist")"; do
    test "$(xcrun lipo -archs "$code")" = arm64
    xcrun vtool -arch arm64 -show-build "$code" > "$work/macho.txt"
    grep -Eq '^[[:space:]]*platform[[:space:]]+IOS[[:space:]]*$' "$work/macho.txt"
  done

  local ipa=Absorb-Duo-Read-Along-Capture-1.15.1-329-Device-Diagnostic.ipa
  local stage="$work/package"
  mkdir -p "$stage/Payload"
  ditto "$app" "$stage/Payload/Runner.app"
  (cd "$stage" && zip -q -r -y "$ipa" Payload)
  unzip -tq "$stage/$ipa"
  unzip -p "$stage/$ipa" Payload/Runner.app/Info.plist | cmp - "$plist"
  (cd "$stage" && shasum -a 256 "$ipa" > "$ipa.sha256")
  {
    printf 'Source commit: %s\nSource tree: %s\nBundle: %s\n' "$source_sha" "$source_tree" "$bundle"
    printf 'Version: 1.15.1 (329)\nPlatform: iPhoneOS arm64\nSDK: iphoneos27.1\nMinimum iOS: 15.0\n'
    printf 'CI commit: %s\nCodemagic package build: %s\n' "$(git -C "$root" rev-parse HEAD)" "${CM_BUILD_ID:?}"
    printf 'Coverage: opt-in device diagnostic, without a full passing native simulator test.\n'
    printf 'Simulator evidence: https://github.com/Gibby503/absorb/actions/runs/49505314922 https://github.com/Gibby503/absorb/actions/runs/49508278386\n'
    printf 'Icon SHA-256: %s\n' "$(shasum -a 256 "$app/AppIcon60x60@2x.png" | cut -d ' ' -f 1)"
    printf 'Bytes: %s\n' "$(stat -f %z "$stage/$ipa")"
    xcodebuild -version
  } > "$stage/build-info.txt"
  cp "$stage/$ipa" "$stage/$ipa.sha256" "$stage/build-info.txt" "$artifacts/"
  cat "$artifacts/build-info.txt" "$artifacts/$ipa.sha256"
  rm -- "$artifacts/Absorb-Duo-329-compiled-Runner.app.tar.gz" \
    "$artifacts/Absorb-Duo-329-compiled-Runner.app.tar.gz.sha256"
}

case "${1:-}" in
  compile) compile_device_diagnostic ;;
  package) package_device_diagnostic ;;
  *) echo 'Expected compile or package.' >&2; exit 2 ;;
esac
