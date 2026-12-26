"""Continue the last automatic xcmutate report for one branch and profile."""

import io
import json
import os
import subprocess
import sys
from urllib.parse import urlencode
import zipfile


def download(path):
    url = f"{os.environ['GITHUB_API_URL']}/repos/{os.environ['GITHUB_REPOSITORY']}/actions/{path}"
    return subprocess.check_output([
        'curl', '--fail', '--silent', '--show-error', '--location', '--retry', '3',
        '--header', 'Authorization: Bearer ' + os.environ['GH_TOKEN'], url,
    ])


def previous_report(profile, branch, current, repository):
    page = 1
    while True:
        query = urlencode(dict(branch=branch, per_page=100, page=page))
        runs = json.loads(download('workflows/mutations.yml/runs?' + query))['workflow_runs']
        for run in runs:
            if run['id'] == current or (run.get('head_repository') or {}).get('id') != repository:
                continue
            if run['event'] != 'schedule' and not (
                run['event'] == 'workflow_dispatch' and run['display_title'] == f'Idle mutations ({profile})'
            ):
                continue
            # Rerunning failed jobs leaves successful siblings on their original attempt.
            attempt = None
            job_page = 1
            while True:
                jobs = json.loads(download(
                    f"runs/{run['id']}/jobs?filter=all&per_page=100&page={job_page}"))['jobs']
                for job in jobs:
                    if job['name'] == f'Mutation report ({profile})' and job['conclusion'] == 'success':
                        attempt = max(attempt or 0, job['run_attempt'])
                if len(jobs) < 100:
                    break
                job_page += 1
            if attempt is None:
                continue
            if run['id'] > current:
                print(f"::notice::Run {run['id']} already advanced {profile}.", file=sys.stderr)
                with open(os.environ['GITHUB_OUTPUT'], 'a') as output:
                    print('superseded=true', file=output)
                sys.exit(0)
            name = f'mutations-{profile}-{attempt}'
            artifacts = json.loads(download(f"runs/{run['id']}/artifacts?name={name}"))['artifacts']
            if not artifacts or artifacts[0]['expired']:
                print(f"::warning::Run {run['id']} has no retained {name} report. Starting a new rotation.",
                      file=sys.stderr)
                return None
            archive = download(f"artifacts/{artifacts[0]['id']}/zip")
            with zipfile.ZipFile(io.BytesIO(archive)) as bundle:
                return json.loads(bundle.read('mutation.json'))
        if len(runs) < 100:
            return None
        page += 1


def selection(report, files):
    if report is None:
        return ['--shard', '1/256']
    shard = report['shard']
    index, count = shard['index'], shard['count']
    pending = report['pendingKeys']
    if pending:
        # A subsequent run may be testing a newer checkout.
        manifest = json.loads(subprocess.check_output(['xcmutate', 'list', '--format', 'json', *files]))
        available = {m['key'] for f in manifest['files'] for m in f['mutants']}
        remaining = [key for key in pending if key in available]
        if len(remaining) != len(pending):
            print(f'::notice::{len(pending) - len(remaining)} pending keys no longer exist.', file=sys.stderr)
        if remaining:
            return ['--shard', f'{index}/{count}'] + [arg for key in remaining for arg in ('--only', key)]
    return ['--shard', f'{index % count + 1}/{count}']


if __name__ == '__main__':
    report = previous_report(os.environ['PROFILE'], os.environ['GITHUB_REF_NAME'],
                             int(os.environ['GITHUB_RUN_ID']), int(os.environ['GITHUB_REPOSITORY_ID']))
    for argument in selection(report, json.loads(os.environ['FILES'])):
        sys.stdout.buffer.write(argument.encode() + b'\0')
