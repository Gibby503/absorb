#!/usr/bin/env bash
set -euo pipefail
# This runner could read the CocoaPods index but could not resolve
# jsDelivr, the redirect host for this pod's specs. Use the same
# official specs from their pinned source repository.
if [[ ! -f "$HOME/.cocoapods/repos/trunk/.url" ]]; then
  pod repo add-cdn trunk https://cdn.cocoapods.org/
fi
python3 - <<'PY'
import json
import subprocess
from pathlib import Path
versions = ("1.0.0", "2.0.0", "2.0.1", "2.0.2", "2.0.3", "2.0.4", "2.0.5",
            "2.0.6", "3.0.0", "3.0.1", "3.1.0", "4.0.0", "5.0.0", "6.0.3")
root = Path.home() / ".cocoapods/repos/trunk/Specs/6/8/6/OrderedSet"
upstream = "https://raw.githubusercontent.com/CocoaPods/Specs/af9844056036df213f8f6acdb1f7a265f250fbfc"
for version in versions:
    path = root / version / "OrderedSet.podspec.json"
    document = subprocess.check_output(
        ["curl", "--silent", "--show-error", "--fail", "--retry", "3",
         f"{upstream}/Specs/6/8/6/OrderedSet/{version}/{path.name}"]
    )
    spec = json.loads(document)
    assert spec["name"] == "OrderedSet" and spec["version"] == version
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(document)
PY
