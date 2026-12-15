#!/usr/bin/env bash
set -euo pipefail
[[ "${GITHUB_REPOSITORY:-}" == Gibby503/absorb &&
   "${GITHUB_REF:-}" == refs/heads/iphone-duo-330-github-split-kernel &&
   "${GITHUB_EVENT_NAME:-}" == workflow_dispatch && "$(uname -s)" == Linux ]]

source_sha=937e3880b9c8cd9cc32ca900d20349a5422f4813
source_tree=b7cc6f7d7f3d0f967292f57b650f95669dcd1406
baseline_sha=ff35807f11cf0f1fd25ff4205946683a6c3fc2e0
flutter_sha=4cf24164269a5ebf0c16a028a00727d0e77bbb05
engine_sha=5f77625673248ee5846fbcaf5d3e1a3878386fd7
root="$(git rev-parse --show-toplevel)"
git fetch --quiet --no-tags --depth=1 https://github.com/Gibby503/absorb.git "$source_sha" "$baseline_sha"
test "$(git rev-parse "$source_sha^{tree}")" = "$source_tree"
test "$(git diff --name-only "$baseline_sha" "$source_sha")" = "$(cat <<'FILES'
lib/services/read_along_diagnostics.dart
lib/services/read_along_script.dart
lib/widgets/ebook_reader_view.dart
FILES
)"
# Asset selection (including the icon subset) is unchanged from build 329.
if git diff -U0 "$baseline_sha" "$source_sha" -- lib/widgets/ebook_reader_view.dart | grep -E '^[+-][^+-].*(Icon|Font|Asset|Image)'; then
  echo 'Reader changes must not alter Flutter asset selection for the retained bundle.' >&2
  exit 1
fi

build_source="$RUNNER_TEMP/absorb-330-source"
flutter_home="$RUNNER_TEMP/absorb-330-flutter-sdk"
kernel_output="$RUNNER_TEMP/absorb-330-kernel"
git worktree add --quiet --detach "$build_source" "$source_sha"
git clone --quiet --depth=1 --branch 3.47.0 https://github.com/flutter/flutter.git "$flutter_home"
test "$(git -C "$flutter_home" rev-parse HEAD)" = "$flutter_sha"
export PATH="$flutter_home/bin:$PATH"
cd "$build_source"
test "$(cat .flutter-version)" = 3.47.0
flutter --version
test "$(cat "$flutter_home/bin/cache/engine.stamp")" = "$engine_sha"
flutter pub get --enforce-lockfile
capture_define="$(printf '%s' ABSORB_READ_ALONG_DIAGNOSTICS=true | base64)"
flutter assemble --no-version-check --output="$RUNNER_TEMP/absorb-330-linux-assemble" \
  -dTargetPlatform=ios -dTargetFile=lib/main.dart -dBuildMode=release \
  -dConfiguration=Release -dIosArchs=arm64 -dTrackWidgetCreation=false \
  -dDartObfuscation=false "--DartDefines=$capture_define" kernel_snapshot_program

mapfile -t kernels < <(find .dart_tool/flutter_build -name app.dill -type f -size +1M)
test "${#kernels[@]}" = 1
mkdir -p "$kernel_output"
cp "${kernels[0]}" "$kernel_output/app.dill"
printf 'source=%s\ntree=%s\nflutter=%s\nengine=%s\ntarget=ios release arm64\nrun=%s\n' \
  "$source_sha" "$source_tree" "$flutter_sha" "$engine_sha" "$GITHUB_RUN_ID" > "$kernel_output/kernel-info.txt"
(cd "$kernel_output" && sha256sum app.dill > app.dill.sha256)
