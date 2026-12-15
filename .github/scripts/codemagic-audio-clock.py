"""Build and run a small foreground AVFoundation control on the test simulator."""

import hashlib
import http.client
import json
import os
import plistlib
import runpy
import subprocess
import sys
import tempfile
import time
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
ARTIFACTS = ROOT / 'artifacts' / 'audio-clock'
BUNDLE_ID = 'com.gibby503.absorbduo.audio-clock-control'
EXECUTABLE = 'AudioClockControl'
GITHUB_BRANCH = 'iphone-duo-329-github-audio-clock'


def run(*args, timeout=25):
    return subprocess.check_output(args, timeout=timeout, text=True).strip()


def timed_simctl(stage, *args, timeout):
    print(f'{stage} started (limit {timeout}s).', flush=True)
    transcript = ARTIFACTS / f'{stage}.log'
    started = time.monotonic()
    with transcript.open('w') as log:
        try:
            completed = subprocess.run(('xcrun', 'simctl', *args), stdout=log,
                                       stderr=subprocess.STDOUT, timeout=timeout)
        except subprocess.TimeoutExpired:
            raise RuntimeError(f'{stage} timed out after {timeout}s. See {transcript.name}.') from None
    print(f'{stage} returned {completed.returncode} in {time.monotonic() - started:.1f}s.', flush=True)
    return transcript.read_text(), completed.returncode


def boot_github_device():
    runtime_id = 'com.apple.CoreSimulator.SimRuntime.iOS-27-2'
    device_type = 'com.apple.CoreSimulator.SimDeviceType.iPhone-17'
    inventory = json.loads(run('xcrun', 'simctl', 'list', '-j', timeout=25))
    runtime = next((r for r in inventory['runtimes'] if r['identifier'] == runtime_id and r['isAvailable']), None)
    device = next((d for d in inventory['devices'].get(runtime_id, [])
                   if d['isAvailable'] and d['deviceTypeIdentifier'] == device_type), None)
    if runtime is None or device is None:
        raise RuntimeError('This runner lacks the preinstalled iOS 27.2 iPhone 17.')
    selection = {'runtime': runtime, 'device': device}
    (ARTIFACTS / 'simulator.json').write_text(json.dumps(selection, indent=2) + '\n')
    print(f'Selected {device["name"]}, iOS {runtime["version"]} ({runtime.get("buildversion")}), {device["udid"]}.', flush=True)
    boot_result = runpy.run_path(str(ROOT / '.github/scripts/codemagic-standard-simulator.py'))['boot_result']
    output, code = timed_simctl('boot', 'bootstatus', device['udid'], '-b', timeout=210)
    print(output, end='', flush=True)
    state = boot_result(output, code)
    print(f'Boot reported {state}; testing readiness by installing the control app.', flush=True)
    return device['udid']


def download_fixture(destination):
    with (ARTIFACTS / 'fixture.log').open('w') as log:
        server = subprocess.Popen(
            [sys.executable, '-u', str(ROOT / '.github/fixtures/audiobookshelf.py')],
            stdout=log, stderr=subprocess.STDOUT, env={**os.environ, 'ABSORB_SMOKE_PORT': '8765'},
        )
        try:
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline and server.poll() is None:
                connection = http.client.HTTPConnection('127.0.0.1', 8765, timeout=2)
                try:
                    connection.request('GET', '/public/session/local-session/track/1',
                                       headers={'User-Agent': 'Absorb-CI-range-audit'})
                    response = connection.getresponse()
                    if response.status != 200 or response.getheader('Content-Type') != 'audio/mp4':
                        raise RuntimeError(f'The fixture returned {response.status} instead of AAC media.')
                    data = response.read()
                    if not data or len(data) != int(response.getheader('Content-Length', '0')):
                        raise RuntimeError('The fixture download was empty or incomplete.')
                    destination.write_bytes(data)
                    return {'bytes': len(data), 'sha256': hashlib.sha256(data).hexdigest()}
                except OSError:
                    time.sleep(0.25)
                finally:
                    connection.close()
            raise RuntimeError('The AAC fixture did not become available. See audio-clock/fixture.log.')
        finally:
            server.terminate()
            try:
                server.wait(timeout=3)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait()


def build_control(app):
    app.mkdir()
    info = {
        'CFBundleIdentifier': BUNDLE_ID, 'CFBundleName': EXECUTABLE, 'CFBundleExecutable': EXECUTABLE,
        'CFBundleInfoDictionaryVersion': '6.0', 'CFBundlePackageType': 'APPL', 'CFBundleVersion': '1',
        'CFBundleShortVersionString': '1.0', 'CFBundleSupportedPlatforms': ['iPhoneSimulator'],
        'MinimumOSVersion': '27.0', 'LSRequiresIPhoneOS': True, 'UIDeviceFamily': [1],
        'UILaunchScreen': {},
        'UIApplicationSceneManifest': {'UISceneConfigurations': {'UIWindowSceneSessionRoleApplication': [
            {'UISceneConfigurationName': 'Audio clock', 'UISceneDelegateClassName': 'AudioClockSceneDelegate'},
        ]}},
    }
    (app / 'Info.plist').write_bytes(plistlib.dumps(info))
    sdk = run('xcrun', '--sdk', 'iphonesimulator', '--show-sdk-path')
    run('xcrun', '--sdk', 'iphonesimulator', 'swiftc', '-swift-version', '5', '-parse-as-library',
        '-sdk', sdk, '-target', 'arm64-apple-ios27.0-simulator', '-module-name', EXECUTABLE,
        str(ROOT / '.github/fixtures/AudioClockControl.swift'), '-o', str(app / EXECUTABLE), timeout=90)
    return download_fixture(app / 'harbor.m4a')


def measure(device, container, mode, expected_runtime):
    name = f'audio-clock-{mode}.json'
    result = container / 'Library' / 'Caches' / name
    if result.exists():
        raise RuntimeError(f'The simulator contains stale {mode} evidence.')
    _, code = timed_simctl(f'launch-{mode}', 'launch', '--terminate-running-process', device, BUNDLE_ID,
                          f'--{mode}-control', timeout=25)
    if code != 0:
        raise RuntimeError(f'The {mode} launch failed; see launch-{mode}.log.')
    try:
        deadline = time.monotonic() + 32
        while not result.is_file():
            if time.monotonic() >= deadline:
                raise RuntimeError(f'The {mode} control produced no result while the app was open.')
            time.sleep(0.25)
        evidence = result.read_bytes()
        (ARTIFACTS / name).write_bytes(evidence)
        report = json.loads(evidence)
        if report['mode'] != mode or report['iOS'].split('.')[:2] != expected_runtime.split('.'):
            raise RuntimeError(f'The {mode} control ran on an unexpected profile or runtime.')
        return report
    finally:
        try:
            run('xcrun', 'simctl', 'terminate', device, BUNDLE_ID, timeout=5)
        except subprocess.SubprocessError:
            pass


def main():
    github = os.environ.get('GITHUB_ACTIONS') == 'true'
    if github:
        if (os.environ.get('GITHUB_REPOSITORY') != 'Gibby503/absorb' or
                os.environ.get('GITHUB_REF') != f'refs/heads/{GITHUB_BRANCH}' or
                os.environ.get('GITHUB_EVENT_NAME') != 'workflow_dispatch'):
            raise RuntimeError('Use the manual GitHub audio control on the designated CI branch.')
    elif os.environ.get('CM_BRANCH') != 'iphone-duo-read-along-codemagic' or os.environ.get('CM_TRIGGER_SOURCE') != 'api':
        raise RuntimeError('Use the manual Codemagic audio control on the designated CI branch.')
    ARTIFACTS.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='absorb-audio-clock-') as temporary:
        app = Path(temporary) / f'{EXECUTABLE}.app'
        fixture = build_control(app)
        (ARTIFACTS / 'fixture.json').write_text(json.dumps(fixture, indent=2) + '\n')
        device = boot_github_device() if github else (ROOT / '.absorb-codemagic-329' / 'device').read_text().strip()
        _, code = timed_simctl('install', 'install', device, str(app), timeout=60)
        if code != 0:
            raise RuntimeError('The simulator install failed; see install.log.')
        container = Path(run('xcrun', 'simctl', 'get_app_container', device, BUNDLE_ID, 'data'))
        measurements = {}
        for mode in ('reference', 'queue'):
            try:
                measurements[mode] = measure(device, container, mode, '27.2' if github else '27.0')
            except (OSError, ValueError, KeyError, RuntimeError, subprocess.SubprocessError) as error:
                measurements[mode] = {'outcome': 'control-error', 'error': str(error)}
        summary = {'fixture': fixture, 'controls': measurements}
        (ARTIFACTS / 'summary.json').write_text(json.dumps(summary, indent=2) + '\n')
        print(f'Bundled AAC: {fixture["bytes"]} bytes, SHA-256 {fixture["sha256"]}', flush=True)
        for mode, report in measurements.items():
            last = (report.get('samples') or [{}])[-1]
            print(f'{mode}: {report["outcome"]}, last observation {json.dumps(last)}', flush=True)
        if any(report['outcome'] not in ('advanced', 'did-not-advance') or not report.get('samples') or
               not all(sample.get('foreground') is True for sample in report['samples'])
               for report in measurements.values()):
            raise RuntimeError('One or more controls could not complete a foreground measurement.')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
