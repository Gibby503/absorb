"""Verify an iOS 27.1 iPhone Duo session before using its hinge."""

import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path


DUO = 'com.apple.CoreSimulator.SimDeviceType.iPhone-Duo'
DUO_RUNTIME = 'com.apple.CoreSimulator.SimRuntime.iOS-27-1-iPhone19-4'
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
    fallback = None
    runtimes = sorted(inventory['runtimes'], key=lambda r: r['identifier'] != DUO_RUNTIME)
    for runtime in runtimes:
        identifier = runtime['identifier']
        if not identifier.startswith('com.apple.CoreSimulator.SimRuntime.iOS-'):
            continue
        if runtime['version'] != '27.1' or not runtime['isAvailable']:
            continue
        for device in inventory['devices'].get(identifier, []):
            if device['deviceTypeIdentifier'] == DUO and device['isAvailable']:
                fallback = fallback or identifier
                if device['state'] == 'Shutdown':
                    return identifier, device['udid']
        if identifier == DUO_RUNTIME or any(
            device['identifier'] == DUO for device in runtime.get('supportedDeviceTypes', [])
        ):
            fallback = fallback or identifier
    if fallback:
        return fallback, None
    raise RuntimeError('No available iOS 27.1 runtime supports iPhone Duo.')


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
        # Nexus ran XCTest after this tool result. Require independently working
        # launchd here and the caller's actual display checks before testing Absorb.
        print('Data migration reported failure; require a live session and display checks.', flush=True)
    return launchd_issue(device, log)


def create_device(runtime):
    device = checked(simctl('create', 'Absorb Duo CI', DUO, runtime, timeout=45)).strip()
    if not re.fullmatch(r'[\da-fA-F]{8}(?:-[\da-fA-F]{4}){3}-[\da-fA-F]{12}', device):
        raise RuntimeError(f'simctl create did not return a device UDID: {device}')
    return device


def provision(artifacts, device_file, *, fresh_first=False):
    inventory = json.loads(checked(simctl('list', '-j')))
    runtime, existing = select_device(inventory)
    if fresh_first:
        # On the hosted image, commands timed out after booting the
        # preinstalled Duo. Create our device before booting any simulator.
        print(f'Creating a fresh iPhone Duo on {runtime} before boot.', flush=True)
        existing = None
    for attempt in (1, 2):
        device = existing if attempt == 1 and existing else create_device(runtime)
        print(f'Boot attempt {attempt}/2: iPhone Duo {device} ({runtime})', flush=True)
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
                message = f'Could not shut down the first Duo; trying a fresh device: {error}'
                with log.open('a') as transcript:
                    transcript.write(f'{message}\n')
                print(message, file=sys.stderr, flush=True)
    raise RuntimeError('iPhone Duo failed to boot after two attempts. See the simulator boot logs.')


if __name__ == '__main__':
    try:
        provision(Path(sys.argv[1]), Path(sys.argv[2]),
                  fresh_first=os.environ.get('GITHUB_ACTIONS') == 'true')
    except (RuntimeError, subprocess.TimeoutExpired, OSError, ValueError) as error:
        sys.exit(str(error))
