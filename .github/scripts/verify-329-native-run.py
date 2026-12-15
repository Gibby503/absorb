"""Require successful standard iPhone testing from this exact source and CI revision."""

import json
import re
import subprocess
import sys
from pathlib import Path


REPO = 'Gibby503/absorb'
BRANCH = 'iphone-duo-329-github-standard'
WORKFLOW = '.github/workflows/iphone-duo-native-media.yml'
JOB = 'Native Copy, privacy and standard iPhone'


def api(path):
    response = subprocess.check_output(['gh', 'api', f'repos/{REPO}/{path}'], timeout=30)
    return json.loads(response)


def verify(run_id, source, ci_commit, destination):
    if not re.fullmatch(r'[1-9][0-9]{0,19}', run_id):
        raise ValueError('Supply the successful GitHub native workflow run ID.')
    run = api(f'actions/runs/{run_id}')
    if not (
        run['status'] == 'completed' and run['conclusion'] == 'success'
        and run['event'] == 'workflow_dispatch' and run['head_branch'] == BRANCH
        and run['head_sha'] == ci_commit and run['path'].split('@', 1)[0] == WORKFLOW
    ):
        raise ValueError('The native run must pass on the same workflow branch and CI commit.')
    attempt = run['run_attempt']
    jobs = api(f'actions/runs/{run_id}/attempts/{attempt}/jobs')['jobs']
    if not any(job['name'] == JOB and job['conclusion'] == 'success' for job in jobs):
        raise ValueError('The Standard iPhone native test job has no successful result in this attempt.')

    artifact = f'absorb-329-standard-native-pass-{attempt}'
    evidence = destination.parent / 'github-native-evidence'
    evidence.mkdir()
    subprocess.run(
        ['gh', 'run', 'download', run_id, '--repo', REPO, '--name', artifact, '--dir', str(evidence)],
        check=True, timeout=45,
    )
    expected = f'absorb329-standard-copy:{source}:{ci_commit}:{run_id}:{attempt}\n'
    if (evidence / 'native-test-pass.txt').read_text() != expected:
        raise ValueError('The native test receipt does not match the requested build and attempt.')
    destination.write_text(expected)
    print(f'Verified standard iPhone native tests in GitHub run {run_id}, attempt {attempt}.')


if __name__ == '__main__':
    try:
        verify(sys.argv[1], sys.argv[2], sys.argv[3], Path(sys.argv[4]))
    except (ValueError, KeyError, OSError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
