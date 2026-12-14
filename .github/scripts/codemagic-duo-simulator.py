"""Provision and verify the exact simulator selected by the CI workflow."""

import json
import re
import subprocess
import sys
from pathlib import Path


PROFILES = {
    'duo': ('iPhone Duo', '27.3', 'iOS-27-3-iPhone19-4'),
    'standard': ('iPhone 17', '27.0', 'iOS-27-0'),
}
BOOT_TIMEOUT = 210


def simctl(*args, timeout=25):
    return subprocess.run(
        ['xcrun', 'simctl', *args],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        timeout=timeout,
    )


def checked(result):
    if result.returncode:
        raise RuntimeError(result.stdout.strip() or f'simctl exited {result.returncode}')
    return result.stdout


def select_device(inventory, name, version, runtime_suffix):
    model = 'com.apple.CoreSimulator.SimDeviceType.' + name.replace(' ', '-')
    preferred = 'com.apple.CoreSimulator.SimRuntime.' + runtime_suffix
    fallback = None
    runtimes = sorted(inventory['runtimes'], key=lambda r: r['identifier'] != preferred)
    for runtime in runtimes:
        identifier = runtime['identifier']
        if not identifier.startswith('com.apple.CoreSimulator.SimRuntime.iOS-'):
            continue
        if runtime['version'] != version or not runtime['isAvailable']:
            continue
        for device in inventory['devices'].get(identifier, []):
            if device['deviceTypeIdentifier'] == model and device['isAvailable']:
                fallback = fallback or identifier
                if device['state'] == 'Shutdown':
                    return identifier, device['udid'], model
        if identifier == preferred or any(
            device['identifier'] == model for device in runtime.get('supportedDeviceTypes', [])
        ):
            fallback = fallback or identifier
    if fallback:
        return fallback, None, model
    raise RuntimeError(f'No available iOS {version} runtime supports {name}.')


def boot_issue(output, return_code):
    terminal = list(re.finditer(r'^.*\bStatus=(\d+),\s*isTerminal=YES[^\n]*$', output, re.M))
    if 'data migration failed' in output.lower() or (terminal and terminal[-1][1] == '3'):
        return 'data migration failed'
    if return_code:
        return f'bootstatus exited {return_code}'
    if not terminal or not re.search(r'^\s*Finished\.?\s*$', output[terminal[-1].end():], re.M):
        return 'bootstatus never confirmed a finished boot'
    return None


def boot(device, log):
    try:
        result = simctl('bootstatus', device, '-b', timeout=BOOT_TIMEOUT)
        output, reason = result.stdout, boot_issue(result.stdout, result.returncode)
    except subprocess.TimeoutExpired as error:
        output = (error.stdout or b'').decode(errors='replace')
        reason = f'bootstatus timed out after {BOOT_TIMEOUT}s'
    log.write_text(output)
    print(output, end='', flush=True)
    if reason:
        return reason
    booted = json.loads(checked(simctl('list', 'devices', 'booted', '-j')))['devices']
    if not any(d['udid'] == device and d['state'] == 'Booted' for devices in booted.values() for d in devices):
        return 'the selected simulator is no longer Booted'
    try:
        launchd = simctl('spawn', device, 'launchctl', 'list', timeout=20)
    except subprocess.TimeoutExpired:
        return 'launchd readiness probe timed out'
    if launchd.returncode:
        with log.open('a') as transcript:
            transcript.write(launchd.stdout)
        return f'launchd readiness probe exited {launchd.returncode}'
    return None


def create_device(runtime, model):
    device = checked(simctl('create', 'Absorb 329 CI', model, runtime)).strip()
    if not re.fullmatch(r'[\da-fA-F]{8}(?:-[\da-fA-F]{4}){3}-[\da-fA-F]{12}', device):
        raise RuntimeError(f'simctl create did not return a device UDID: {device}')
    return device


def provision(profile, artifacts, device_file):
    name, version, runtime_suffix = PROFILES[profile]
    inventory = json.loads(checked(simctl('list', '-j')))
    runtime, existing, model = select_device(inventory, name, version, runtime_suffix)
    for attempt in (1, 2):
        device = existing if attempt == 1 and existing else create_device(runtime, model)
        print(f'Boot attempt {attempt}/2: {name} {device} ({runtime})', flush=True)
        reason = boot(device, artifacts / f'sim-boot-{attempt}.log')
        if reason is None:
            device_file.write_text(device + '\n')
            return
        print(f'Boot attempt {attempt}/2 failed: {reason}.', file=sys.stderr, flush=True)
        if attempt == 1:
            # Release only the failed device. The fresh one gets its own data directory.
            shutdown = simctl('shutdown', device)
            if shutdown.returncode and 'current state: Shutdown' not in shutdown.stdout:
                checked(shutdown)
    raise RuntimeError(f'{name} failed to boot after two attempts. See the simulator boot logs.')


if __name__ == '__main__':
    try:
        provision(sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3]))
    except (RuntimeError, subprocess.TimeoutExpired, OSError, ValueError) as error:
        sys.exit(str(error))
