"""Run the standalone player via Xcode's UI test installation and launch path."""

import json
import os
import runpy
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
ARTIFACTS = ROOT / 'artifacts' / 'audio-xctest'
RUNTIME = 'com.apple.CoreSimulator.SimRuntime.iOS-26-5'
BUNDLE = 'com.gibby503.absorbduo.audio-clock-control'


def recorded(command, name, timeout, directory):
    print(f'{name} started (limit {timeout}s).', flush=True)
    log = ARTIFACTS / f'{name}.log'
    with log.open('w') as output:
        try:
            code = subprocess.run(command, cwd=directory, stdout=output,
                                  stderr=subprocess.STDOUT, timeout=timeout).returncode
        except subprocess.TimeoutExpired:
            print(log.read_text(errors='replace'), flush=True)
            raise RuntimeError(f'{name} timed out after {timeout}s.') from None
    print(log.read_text(errors='replace'), flush=True)
    return code


def main():
    if (os.environ.get('GITHUB_REPOSITORY') != 'Gibby503/absorb' or
            os.environ.get('GITHUB_REF') != 'refs/heads/iphone-duo-329-github-audio-xctest' or
            os.environ.get('GITHUB_EVENT_NAME') != 'workflow_dispatch'):
        raise RuntimeError('Use the manual GitHub XCTest run on the designated CI branch.')
    ARTIFACTS.mkdir(parents=True, exist_ok=True)
    # Reuse the very same synthetic sound and save the exact media fingerprint.
    fixture = runpy.run_path(str(ROOT / '.github/scripts/codemagic-audio-clock.py'))
    fixture['ARTIFACTS'].mkdir(parents=True, exist_ok=True)
    parse = runpy.run_path(str(ROOT / '.github/scripts/codemagic-standard-simulator.py'))['boot_result']
    with tempfile.TemporaryDirectory(prefix='absorb-audio-xctest-') as work:
        directory = Path(work)
        for source in ('AudioClockControl.swift', 'AudioClockControlUITests.swift'):
            shutil.copyfile(ROOT / '.github/fixtures' / source, directory / source)
        media = fixture['download_fixture'](directory / 'harbor.m4a')
        (ARTIFACTS / 'fixture.json').write_text(json.dumps(media, indent=2) + '\n')
        subprocess.run(['ruby', str(ROOT / '.github/scripts/make-audio-clock-xcodeproj.rb')],
                       cwd=directory, timeout=25, check=True)
        inventory = json.loads(subprocess.check_output(['xcrun', 'simctl', 'list', '-j'], timeout=25, text=True))
        runtime = next(r for r in inventory['runtimes'] if r['identifier'] == RUNTIME and r['isAvailable'])
        device = next(d for d in inventory['devices'].get(RUNTIME, []) if d['isAvailable'] and d['name'] == 'iPhone 17')
        (ARTIFACTS / 'simulator.json').write_text(json.dumps({'runtime': runtime, 'device': device}, indent=2) + '\n')
        code = recorded(['xcrun', 'simctl', 'bootstatus', device['udid'], '-b'], 'boot', 180, directory)
        state = parse((ARTIFACTS / 'boot.log').read_text(), code)
        print(f'{state}; handing install and launch to XCTest.', flush=True)
        command = ['xcodebuild', 'test', '-project', 'AudioClockControl.xcodeproj', '-scheme', 'AudioClockControl',
                   '-configuration', 'Debug', '-destination', f'platform=iOS Simulator,id={device["udid"]}',
                   '-parallel-testing-enabled', 'NO', '-resultBundlePath', str(ARTIFACTS / 'Control.xcresult'),
                   '-derivedDataPath', str(directory / 'DerivedData'), 'CODE_SIGNING_ALLOWED=NO']
        try:
            code = recorded(command, 'xctest', 360, directory)
        finally:
            try:
                container = Path(subprocess.check_output(['xcrun', 'simctl', 'get_app_container', device['udid'], BUNDLE, 'data'],
                                                        timeout=12, text=True).strip())
                for report in (container / 'Library' / 'Caches').glob('audio-clock-*.json'):
                    shutil.copyfile(report, ARTIFACTS / report.name)
            except (OSError, subprocess.SubprocessError):
                print('The simulator container could not be read; see the XCTest log and result bundle.', flush=True)
        if code:
            raise RuntimeError(f'Xcode test returned {code}; see xctest.log.')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, RuntimeError, StopIteration, subprocess.SubprocessError) as error:
        sys.exit(str(error) or 'The documented iOS 26.5 iPhone 17 was unavailable on this runner.')
