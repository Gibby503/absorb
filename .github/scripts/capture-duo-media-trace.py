import plistlib
import subprocess
import sys
import time
from pathlib import Path

device, result = sys.argv[1:]
bundle = "com.gibby503.absorbduo"
deadline = time.monotonic() + 35 * 60
while time.monotonic() < deadline:
    app = subprocess.run(
        ["xcrun", "simctl", "get_app_container", device, bundle, "data"],
        capture_output=True,
        text=True,
        check=False,
    )
    if app.returncode == 0:
        path = Path(app.stdout.strip()) / "Library" / "Preferences" / f"{bundle}.plist"
        try:
            trace = plistlib.loads(path.read_bytes())["AbsorbDuoBootTraceLatest"]
        except (OSError, KeyError, plistlib.InvalidFileException):
            pass
        else:
            if any("Flutter render callback" in line for line in trace):
                Path(result).write_text("\n".join(trace) + "\n")
                break
    time.sleep(2)
else:
    sys.exit("The simulator never exposed a complete launch trace")
