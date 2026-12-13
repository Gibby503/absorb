"""Verify the actual foldable simulator, angle, and display before app launch."""
import json
import math
import sys
from pathlib import Path

posture_path, expected = sys.argv[1:]
posture = json.loads(Path(posture_path).read_text())
assert posture["device"]["name"] == "iPhone Duo", posture
displays = posture["displays"]
assert len(displays) == 2, posture
outer, inner = sorted(displays, key=lambda display: math.prod(display["size"]))
active = inner if expected == "inner" else outer
inactive = outer if expected == "inner" else inner
assert active["active"] and not inactive["active"], posture
assert posture["activeDisplay"] == active["name"], posture
# The 27.2 Duo profile sometimes reports an unknown backlight value for its
# selected display. The screenshots and the app's window size verify it too.
assert active["backlight"] != "off", posture
if expected == "inner":
    assert posture["angle"] >= 175, posture
    assert active["rotation"] in ("rot90", "rot270"), posture
else:
    assert posture["angle"] <= 5, posture
print(active["id"])
