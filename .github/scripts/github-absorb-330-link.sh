#!/usr/bin/env bash
set -euo pipefail
[[ "${GITHUB_REPOSITORY:-}" == Gibby503/absorb &&
   "${GITHUB_REF:-}" == refs/heads/iphone-duo-330-github-split-kernel &&
   "${GITHUB_EVENT_NAME:-}" == workflow_dispatch && "$(uname -s)" == Darwin ]]
export DEVELOPER_DIR=/Applications/Xcode_26.6.app/Contents/Developer
[[ "$(xcrun --sdk iphoneos --show-sdk-version)" == 26.5 ]]
xcodebuild -version
uname -m

kernel="$RUNNER_TEMP/absorb-330-kernel"
app="$RUNNER_TEMP/absorb-330-flutter/App.framework"
engine=5f77625673248ee5846fbcaf5d3e1a3878386fd7
mkdir -p "$kernel" "$app"
unzip -q "$RUNNER_TEMP/absorb-330-kernel.zip" -d "$kernel"
(
  cd "$kernel"
  test -s app.dill
  shasum -a 256 -c app.dill.sha256
  grep -Fx 'source=937e3880b9c8cd9cc32ca900d20349a5422f4813' kernel-info.txt
  grep -Fx 'tree=b7cc6f7d7f3d0f967292f57b650f95669dcd1406' kernel-info.txt
  grep -Fx 'flutter=4cf24164269a5ebf0c16a028a00727d0e77bbb05' kernel-info.txt
  grep -Fx "engine=$engine" kernel-info.txt
  grep -Fx 'target=ios release arm64' kernel-info.txt
  grep -Fx "run=$GITHUB_RUN_ID" kernel-info.txt
)

python3 .github/scripts/package-absorb-330-dart-device.py --copy-framework \
  "$RUNNER_TEMP/absorb-329-device.zip" "$app"
curl --fail --silent --show-error --location --connect-timeout 20 --max-time 160 \
  "https://storage.googleapis.com/flutter_infra_release/flutter/$engine/ios-release/artifacts.zip" \
  -o "$RUNNER_TEMP/flutter-ios-release.zip"
echo "5aacc1bc5ba646b4d56982d4867f403bfbbf8276d0c9f919beba21ef920aaee9  $RUNNER_TEMP/flutter-ios-release.zip" | shasum -a 256 -c
gen_snapshot="$RUNNER_TEMP/gen_snapshot_arm64"
unzip -p "$RUNNER_TEMP/flutter-ios-release.zip" gen_snapshot_arm64 > "$gen_snapshot"
echo "3be05d85a4334d8349679b7f7b285a150bf377b84a3c068427d1e3b6f7119171  $gen_snapshot" | shasum -a 256 -c
chmod +x "$gen_snapshot"
"$gen_snapshot" --deterministic --snapshot_kind=app-aot-macho-dylib \
  "--macho=$RUNNER_TEMP/absorb-330-app-thin" "--macho-object=$RUNNER_TEMP/absorb-330-app.o" \
  --macho-min-os-version=15.0 --macho-rpath=@executable_path/Frameworks,@loader_path/Frameworks \
  --macho-install-name=@rpath/App.framework/App "$kernel/app.dill"
xcrun strip -x "$RUNNER_TEMP/absorb-330-app-thin" -o "$RUNNER_TEMP/absorb-330-app-stripped"
xcrun lipo -create "$RUNNER_TEMP/absorb-330-app-stripped" -output "$app/App"
test "$(xcrun lipo -archs "$app/App")" = arm64
chmod +x "$app/App"
codesign --force --sign - "$app/App"
tar -czf "$RUNNER_TEMP/absorb-330-flutter-release.tar.gz" -C "$RUNNER_TEMP/absorb-330-flutter" App.framework
