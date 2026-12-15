#!/usr/bin/env bash
set -euo pipefail

[[ "${GITHUB_REPOSITORY:-}" == Gibby503/absorb &&
   "${GITHUB_REF:-}" == refs/heads/iphone-duo-330-github-dart-device-sequoia &&
   "${GITHUB_EVENT_NAME:-}" == workflow_dispatch ]]
root="$(git rev-parse --show-toplevel)"
source_sha=937e3880b9c8cd9cc32ca900d20349a5422f4813
source_tree=b7cc6f7d7f3d0f967292f57b650f95669dcd1406
baseline_sha=c0792736a0850449c69eec5c3a30e669b6648d7e
flutter_sha=4cf24164269a5ebf0c16a028a00727d0e77bbb05
engine_sha=5f77625673248ee5846fbcaf5d3e1a3878386fd7
export DEVELOPER_DIR=/Applications/Xcode_26.3.app/Contents/Developer
[[ "$(uname -m)" == arm64 && -d "$DEVELOPER_DIR" ]]
xcodebuild -version
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
[[ "$(xcrun --sdk iphoneos --show-sdk-version)" == 26.2 ]]

git fetch --quiet --no-tags --depth=1 https://github.com/Gibby503/absorb.git "$source_sha" "$baseline_sha"
test "$(git rev-parse "$source_sha^{tree}")" = "$source_tree"
test "$(git diff --name-only "$baseline_sha" "$source_sha")" = "$(cat <<'FILES'
lib/services/narration_script.dart
lib/services/read_along_diagnostics.dart
lib/services/read_along_script.dart
lib/widgets/ebook_reader_view.dart
FILES
)"

build_source="$RUNNER_TEMP/absorb-330-source"
flutter_home="$RUNNER_TEMP/absorb-330-flutter-sdk"
build_output="$RUNNER_TEMP/absorb-330-flutter"
git worktree add --quiet --detach "$build_source" "$source_sha"
git clone --quiet --depth=1 --branch 3.47.0 https://github.com/flutter/flutter.git "$flutter_home"
test "$(git -C "$flutter_home" rev-parse HEAD)" = "$flutter_sha"
export PATH="$flutter_home/bin:$PATH"
cd "$build_source"
test "$(cat .flutter-version)" = 3.47.0
flutter --version
test "$(cat "$flutter_home/bin/cache/engine.stamp")" = "$engine_sha"
flutter precache --ios
bash "$root/.github/scripts/seed-ordered-set-spec.sh"
flutter pub get --enforce-lockfile

# Use the same release bundle target that Flutter's Xcode backend runs.
# The existing native executable already contains the iOS 27.1 hinge APIs.
capture_define="$(printf '%s' ABSORB_READ_ALONG_DIAGNOSTICS=true | base64)"
flutter assemble --no-version-check --output="$build_output/" \
  -dTargetPlatform=ios -dTargetFile=lib/main.dart -dBuildMode=release \
  -dConfiguration=Release -dIosArchs=arm64 "-dSdkRoot=$sdk" \
  -dTreeShakeIcons=true -dTrackWidgetCreation=false -dDartObfuscation=false \
  -dAction=build "-dSrcRoot=$PWD/ios" -dXcodeBuildScript=build \
  "--DartDefines=$capture_define" release_ios_bundle_flutter_assets

# Keep the compiled result if a later compatibility check fails.
tar -czf "$RUNNER_TEMP/absorb-330-flutter-release.tar.gz" -C "$build_output" App.framework
