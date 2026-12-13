from pathlib import Path
import sys

trace = Path(sys.argv[1]).read_text()
checkpoints = (
    "Flutter startup deferred to scene",
    "App delegate completed",
    "Scene connected, storyboard window false",
    "Flutter engine run returned true",
    "Plugins registered",
    "Flutter render callback, splash attached false, key true",
)
positions = [trace.index(checkpoint) for checkpoint in checkpoints]
assert positions == sorted(positions), trace
