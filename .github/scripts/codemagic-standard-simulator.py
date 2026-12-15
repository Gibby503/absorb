"""Provision a live standard iPhone 17 session on iOS 27.0."""

import json
import re
import subprocess
import sys
import time
from pathlib import Path


DEVICE = 'com.apple.CoreSimulator.SimDeviceType.iPhone-17'
RUNTIME = 'com.apple.CoreSimulator.SimRuntime.iOS-27-0'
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


def select_device(inventory):
    if not any(r['identifier'] == RUNTIME and r['version'] == '27.0' and r['isAvailable']
               for r in inventory['runtimes']):
        raise RuntimeError('The iOS 27.0 simulator runtime is unavailable.')
    for device in inventory['devices'].get(RUNTIME, []):
        if device['deviceTypeIdentifier'] == DEVICE and device['isAvailable'] and device['state'] == 'Shutdown':
            return device['udid']
    return None


def boot_result(output, return_code):
    terminal = list(re.finditer(r'^.*\bStatus=(\d+),\s*isTerminal=YES[^\n]*$', output, re.M))
    if return_code:
        raise RuntimeError(f'bootstatus exited {return_code}')
    if terminal:
        last = terminal[-1]
        message = output[last.end():]
        if last[1] == '3' and re.search(r'^\s*Data Migration Failed\.?\s*$', message, re.M):
            return 'migration warning'
        if re.search(r'^\s*Finished\.?\s*$', message, re.M):
            return 'finished'
    raise RuntimeError('bootstatus did not report a recognized terminal state')


def launchd_issue(device, log):
    for attempt in range(3):
        try:
            # Probe the selected device directly. Listing every booted device
            # can stall independently of that simulator's launchd session.
            checked(simctl('spawn', device, 'launchctl', 'list', timeout=20))
            return None
        except (RuntimeError, subprocess.TimeoutExpired) as error:
            detail = str(error)
        with log.open('a') as transcript:
            transcript.write(f'Launchd probe {attempt + 1}/3: {detail}\n')
        if attempt < 2:
            time.sleep(2)
    return f'launchd did not become usable ({detail})'


def boot(device, log):
    try:
        result = simctl('bootstatus', device, '-b', timeout=BOOT_TIMEOUT)
        output = result.stdout
    except subprocess.TimeoutExpired as error:
        output = (error.stdout or b'').decode(errors='replace')
        log.write_text(output)
        print(output, end='', flush=True)
        return f'bootstatus timed out after {BOOT_TIMEOUT}s'
    log.write_text(output)
    print(output, end='', flush=True)
    try:
        state = boot_result(output, result.returncode)
    except RuntimeError as error:
        return str(error)
    if state == 'migration warning':
        print('Data migration reported failure; require a working launchd session before testing.', flush=True)
    return launchd_issue(device, log)


def create_device():
    device = checked(simctl('create', 'Absorb Standard iPhone CI', DEVICE, RUNTIME, timeout=45)).strip()
    if not re.fullmatch(r'[\da-fA-F]{8}(?:-[\da-fA-F]{4}){3}-[\da-fA-F]{12}', device):
        raise RuntimeError(f'simctl create did not return a device UDID: {device}')
    return device


def provision(artifacts, device_file):
    inventory = json.loads(checked(simctl('list', '-j')))
    existing = select_device(inventory)
    for attempt in (1, 2):
        device = existing if attempt == 1 and existing else create_device()
        print(f'Boot attempt {attempt}/2: iPhone 17 {device} ({RUNTIME})', flush=True)
        log = artifacts / f'sim-boot-{attempt}.log'
        reason = boot(device, log)
        if reason is None:
            device_file.write_text(device + '\n')
            return
        print(f'Boot attempt {attempt}/2 failed: {reason}.', file=sys.stderr, flush=True)
        if attempt == 1:
            # Release only the failed device. A stalled shutdown must not
            # prevent the single bounded attempt with a fresh data directory.
            try:
                shutdown = simctl('shutdown', device)
                if 'current state: Shutdown' not in shutdown.stdout:
                    checked(shutdown)
            except (RuntimeError, subprocess.TimeoutExpired) as error:
                message = f'Could not shut down the first iPhone 17; trying a fresh device: {error}'
                with log.open('a') as transcript:
                    transcript.write(f'{message}\n')
                print(message, file=sys.stderr, flush=True)
    raise RuntimeError('iPhone 17 failed to boot after two attempts. See the simulator boot logs.')


if __name__ == '__main__':
    try:
        provision(Path(sys.argv[1]), Path(sys.argv[2]))
    except (RuntimeError, subprocess.TimeoutExpired, OSError, ValueError) as error:
        sys.exit(str(error))
