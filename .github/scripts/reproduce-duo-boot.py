"""Probe the hosted Duo session with no Flutter, app build or hinge tooling."""

import importlib.util
import json
import subprocess
import sys
from pathlib import Path


def runtime_inventory():
    command = ['xcrun', 'simctl', 'runtime', 'list', '-j']
    result = subprocess.run(command, capture_output=True, check=True, text=True, timeout=15)
    return json.loads(result.stdout)


def probe(artifacts, simulator):
    host_log = [
        '/usr/bin/log', 'stream', '--style', 'compact', '--level', 'info', '--predicate',
        '(process == "simdiskimaged" OR process == "cryptexd" OR '
        'process == "CoreSimulatorService" OR process BEGINSWITH "SimLaunchHost") AND '
        '(eventMessage CONTAINS[c] "mount" OR eventMessage CONTAINS[c] "invalidat" OR '
        'eventMessage CONTAINS[c] "session" OR eventMessage CONTAINS[c] "crash")',
    ]
    with (artifacts / 'host-events.log').open('w') as log:
        stream = subprocess.Popen(host_log, stdout=log, stderr=subprocess.STDOUT)
        try:
            initial = runtime_inventory()
            (artifacts / 'runtime-before.json').write_text(json.dumps(initial, indent=2))
            inventory = json.loads(simulator.checked(simulator.simctl('list', '-j')))
            runtime, device = simulator.select_device(inventory)
            if device is None:
                raise RuntimeError('No preinstalled, shut-down iOS 27.1 iPhone Duo for this comparison.')
            print(f'Booting the preinstalled Duo {device} on {runtime} with no Flutter preparation.', flush=True)
            issue = simulator.boot(device, artifacts / 'bootstatus.log')
            paths = sorted({row['runtimeBundlePath'] for row in initial.values()
                            if row.get('runtimeIdentifier') == runtime and row.get('runtimeBundlePath')})
            observed = {path: (Path(path) / 'Contents/Info.plist').is_file() for path in paths}
            (artifacts / 'runtime-readability-after.json').write_text(json.dumps(observed, indent=2))
            if issue:
                raise RuntimeError(issue)
            print('The preinstalled Duo answered a direct launchd probe after boot.', flush=True)
        finally:
            if stream.poll() is None:
                stream.terminate()
                try:
                    stream.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    stream.kill()
                    stream.wait()


if __name__ == '__main__':
    target = Path(sys.argv[1])
    target.mkdir(parents=True, exist_ok=True)
    source = Path(__file__).with_name('codemagic-duo-simulator.py')
    spec = importlib.util.spec_from_file_location('duo_simulator', source)
    simulator = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(simulator)
    try:
        probe(target, simulator)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
