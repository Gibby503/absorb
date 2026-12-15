"""Check for a stable iOS 27.1 mount before booting the test simulator."""

import json
import subprocess
import sys
import time
from pathlib import Path


def snapshot(timeout):
    command = ['xcrun', 'simctl', 'runtime', 'list', '-j']
    result = subprocess.run(command, timeout=timeout, text=True, capture_output=True, check=True)
    records = []
    for identifier, runtime in sorted(json.loads(result.stdout).items()):
        bundle = runtime.get('runtimeBundlePath')
        records.append({
            'id': identifier,
            'runtime': runtime.get('runtimeIdentifier'),
            'platform': runtime.get('platformIdentifier'),
            'version': runtime.get('version'),
            'build': runtime.get('build'),
            'kind': runtime.get('kind'),
            'state': runtime.get('state'),
            'unusableSubstate': runtime.get('unusableSubstate'),
            'mount': runtime.get('mountPath'),
            'bundleReadable': bool(bundle and (Path(bundle) / 'Contents/Info.plist').is_file()),
        })
    return records


def wait_for_mount(log):
    deadline = time.monotonic() + 90
    stable_since = None
    previous = None
    with log.open('w') as observations:
        while (remaining := deadline - time.monotonic()) > 0:
            try:
                records = snapshot(min(15, remaining))
                observations.write(json.dumps({'time': time.time(), 'runtimes': records}) + '\n')
            except (subprocess.SubprocessError, ValueError, OSError) as error:
                observations.write(json.dumps({'time': time.time(), 'error': str(error)}) + '\n')
                records = []
            observations.flush()
            ios_271 = [row for row in records if row['platform'] == 'com.apple.platform.iphonesimulator'
                       and row['version'] == '27.1']
            ready = [row for row in ios_271 if row['state'] != 'Unusable']
            now = time.monotonic()
            if ready and all(row['state'] == 'Ready' and row['bundleReadable'] for row in ready):
                if previous != ios_271 or stable_since is None:
                    stable_since = now
                if now - stable_since >= 15:
                    print('iOS 27.1 simulator runtime mounts are readable and stable.')
                    return
                previous = ios_271
            else:
                stable_since = None
            time.sleep(min(5, max(0, deadline - now)))
    raise SystemExit('No stable, readable iOS 27.1 runtime mount within 90 seconds.')


if __name__ == '__main__':
    wait_for_mount(Path(sys.argv[1]))
