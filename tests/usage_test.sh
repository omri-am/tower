#!/usr/bin/env bash
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
python3 - "$ROOT" <<'PY'
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
checks = 0


def check(name, actual, expected):
    global checks
    checks += 1
    if actual != expected:
        raise AssertionError(f'{name}: expected {expected!r}, got {actual!r}')


def git(directory, *args, when=None):
    env = os.environ.copy()
    env.update(GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1',
               GIT_AUTHOR_NAME='Test', GIT_AUTHOR_EMAIL='test@example.invalid',
               GIT_COMMITTER_NAME='Test', GIT_COMMITTER_EMAIL='test@example.invalid')
    if when:
        env['GIT_AUTHOR_DATE'] = env['GIT_COMMITTER_DATE'] = when
    subprocess.run(['git', '-C', str(directory), *args], env=env, check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def json_line(path, item):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open('a', encoding='utf-8') as stream:
        stream.write(json.dumps(item) + '\n')


def claude_call(path, message_id, uncached, read, write, output, branch=None, timestamp=None):
    row = {'type': 'assistant', 'message': {'id': message_id, 'model': 'claude-test',
           'usage': {'input_tokens': uncached, 'cache_read_input_tokens': read,
                     'cache_creation_input_tokens': write, 'output_tokens': output}}}
    if branch:
        row['gitBranch'] = branch
    if timestamp:
        row['timestamp'] = timestamp
    json_line(path, row)


def codex_rollout(path, branch, input_tokens, cached, output):
    json_line(path, {'type': 'session_meta', 'payload': {'git': {'branch': branch}}})
    json_line(path, {'type': 'turn_context', 'payload': {'model': 'gpt-test'}})
    count = {'type': 'event_msg', 'payload': {'type': 'token_count', 'info': {
        'total_token_usage': {'total_tokens': input_tokens + output},
        'last_token_usage': {'input_tokens': input_tokens,
                             'cached_input_tokens': cached, 'output_tokens': output}}}}
    json_line(path, count)
    json_line(path, count)


def checksum_tree(directory):
    return [(str(path.relative_to(directory)), hashlib.sha256(path.read_bytes()).hexdigest())
            for path in sorted(directory.rglob('*')) if path.is_file()]


with tempfile.TemporaryDirectory() as temporary:
    work = Path(temporary)
    project = work / 'project'
    project.mkdir()
    git(project, 'init', '-q', '-b', 'main')
    git(project, 'commit', '-q', '--allow-empty', '-m', 'init')
    sidecar = project / '.tower'
    tasks = sidecar / 'tasks'
    tasks.mkdir(parents=True)
    git(sidecar, 'init', '-q')
    git(sidecar, 'commit', '-q', '--allow-empty', '-m', 'init')
    branches = {name: f'tower/root/{name}-test' for name in
                ('T001', 'T002', 'T003', 'T004', 'T005', 'T006')}
    for name, branch in branches.items():
        (tasks / f'{name}-test.md').write_text(
            f'---\nid: {name}\nstatus: ready\nbranch: "{branch}"\n---\n\n## Corrections\n'
            + ('- First correction\n- Second correction\n' if name == 'T001' else ''), encoding='utf-8')
    git(sidecar, 'add', '--', 'tasks')
    git(sidecar, 'commit', '-q', '-m', 'planned')

    def status(name, value, when):
        card = tasks / f'{name}-test.md'
        text = card.read_text(encoding='utf-8')
        current = next(line for line in text.splitlines() if line.startswith('status: '))
        card.write_text(text.replace(current, f'status: {value}', 1), encoding='utf-8')
        git(sidecar, 'add', '--', f'tasks/{card.name}')
        git(sidecar, 'commit', '-q', '-m', 'state', when=when)

    status('T001', 'in-flight', '2026-11-20T12:00:00+02:00')
    status('T001', 'in-review', '2026-11-20T15:00:00+02:00')
    status('T001', 'merged', '2026-11-20T18:00:00+02:00')
    status('T002', 'in-flight', '2026-11-20T12:00:00+02:00')
    status('T003', 'in-flight', '2026-11-19T12:00:00+02:00')
    status('T004', 'in-flight', '2026-11-20T12:00:00+02:00')
    status('T004', 'blocked', '2026-11-20T12:30:00+02:00')
    status('T004', 'ready', '2026-11-20T13:00:00+02:00')
    status('T004', 'in-flight', '2026-11-20T14:00:00+02:00')
    status('T004', 'in-review', '2026-11-20T15:00:00+02:00')
    status('T004', 'merged', '2026-11-20T16:00:00+02:00')
    status('T005', 'in-flight', '2026-11-20T12:00:00+02:00')
    status('T005', 'in-review', '2026-11-20T13:00:00+02:00')
    status('T005', 'merged', '2026-11-20T14:00:00+02:00')
    git(sidecar, 'mv', 'tasks/T005-test.md', 'tasks/T005-renamed.md')
    git(sidecar, 'commit', '-q', '-m', 'rename after dispatch', when='2026-11-20T15:00:00+02:00')
    status('T006', 'in-flight', '2026-11-21T00:00:00+02:00')
    fixes = sidecar / 'reviews' / 'T001'
    fixes.mkdir(parents=True)
    (fixes / 'fix-1.md').write_text('fixed\n', encoding='utf-8')
    (fixes / 'fix-2.md').write_text('fixed\n', encoding='utf-8')

    config = work / 'claude'
    codex = work / 'codex'
    first = config / 'projects' / 'one' / 'session-one.jsonl'
    claude_call(first, 'call-one', 1, 2, 0, 1, branches['T001'], '2026-11-20T12:03:00Z')
    claude_call(first, 'call-one', 10, 20, 5, 7, timestamp='2026-11-20T12:02:00Z')
    duplicate = config / 'projects' / 'two' / 'session-one.jsonl'
    claude_call(duplicate, 'call-one', 1, 2, 0, 1, branches['T001'], '2026-11-20T12:00:00Z')
    subagent = duplicate.parent / 'session-one' / 'subagents' / 'agent-1.jsonl'
    claude_call(subagent, 'call-two', 3, 4, 1, 2)
    branchless_copy = config / 'projects' / 'four' / 'session-one.jsonl'
    claude_call(branchless_copy, 'call-one', 1, 2, 0, 1, timestamp='2026-11-20T12:00:00Z')
    claude_call(branchless_copy, 'call-branchless', 2, 1, 0, 1)
    claude_call(config / 'projects' / 'three' / 'session-one.jsonl', 'wrong-copy', 99, 0, 0, 1,
                branches['T003'])
    claude_call(config / 'projects' / 'one' / 'session-two.jsonl', 'call-three', 4, 0, 0, 1,
                branches['T002'])
    claude_call(config / 'projects' / 'one' / 'session-three.jsonl', 'call-four', 99, 0, 0, 1,
                branches['T003'])
    late_branch = config / 'projects' / 'one' / 'session-five.jsonl'
    for _ in range(70):
        json_line(late_branch, {'type': 'metadata'})
    claude_call(late_branch, 'call-five', 5, 5, 0, 1, branches['T005'])
    claude_call(config / 'projects' / 'one' / 'session-six.jsonl', 'call-six', 99, 0, 0, 1,
                branches['T006'])
    claude_call(config / 'projects' / 'one' / 'wrong-branch.jsonl', 'wrong', 100, 0, 0, 1,
                'other-branch')
    claude_call(config / 'projects' / 'one' / 'orchestrator-id.jsonl', 'orch-call', 2, 3, 1, 1)
    rollout_dir = codex / 'sessions' / '2026' / '11' / '20'
    codex_rollout(rollout_dir / 'rollout-one.jsonl', branches['T001'], 30, 10, 6)
    codex_rollout(rollout_dir / 'rollout-four.jsonl', branches['T004'], 40, 10, 5)
    codex_rollout(rollout_dir / 'rollout-other.jsonl', 'other-branch', 100, 0, 1)
    codex_rollout(codex / 'sessions' / '2026' / '11' / '18' / 'rollout-old.jsonl',
                  branches['T001'], 100, 0, 1)
    (config / 'sessions').mkdir()
    (config / 'sessions' / '42.json').write_text('{"sessionId":"orchestrator-id"}', encoding='utf-8')
    env = os.environ.copy()
    env.update(TOWER_PROJECT_DIR=str(project), CLAUDE_CONFIG_DIR=str(config), CODEX_HOME=str(codex),
               CLAUDE_PID='42', CLAUDE_CODE_AUTO_COMPACT_WINDOW='200000', TZ='Asia/Jerusalem')

    def usage(*args, environment=env):
        return subprocess.run([str(root / 'bin/tower-usage'), *args], cwd=project,
                              env=environment, capture_output=True, text=True)

    before = (checksum_tree(config), checksum_tree(codex))
    result = usage('--since', '2026-11-20', '--until', '2026-11-21')
    check('report exits successfully: ' + result.stderr, result.returncode, 0)
    rows = {parts[1]: parts for line in result.stdout.splitlines()
            if (parts := line.split('\t'))[0] == 'card'}
    check('window excludes T003 and T006', sorted(rows), ['T001', 'T002', 'T004', 'T005'])
    check('mixed card counts branchless copy and each call once', rows['T001'],
          ['card', 'T001', 'mixed', 'claude-test', 'merged', '2', '4', '35', '35', '6',
           '16', '19.0', '3.0', '6.0', '2', '2'])
    check('unreviewed card has unknown times', rows['T002'][12:14], ['-', '-'])
    check('repeated dispatch counts from first in-flight', rows['T004'][12:14], ['3.0', '4.0'])
    check('rename keeps review and merge times', rows['T005'][12:14], ['1.0', '2.0'])
    check('agent trees stay byte-identical after report',
          (checksum_tree(config), checksum_tree(codex)), before)

    note = usage('--note-orchestrator')
    check('note exits successfully', note.returncode, 0)
    runtime = Path(subprocess.check_output(['git', '-C', str(project), 'rev-parse',
                                            '--path-format=absolute', '--git-common-dir'], text=True).strip())
    notes = runtime / 'tower' / 'root' / 'usage' / 'orchestrator.jsonl'
    recorded = [json.loads(line) for line in notes.read_text(encoding='utf-8').splitlines()]
    check('note stores id and window', (recorded[0]['session_id'], recorded[0]['compact_window']),
          ('orchestrator-id', '200000'))
    check('note uses UTC time', datetime.fromisoformat(recorded[0]['started_at']).utcoffset().total_seconds(), 0)
    check('note is idempotent', usage('--note-orchestrator').returncode, 0)
    check('note count remains one', len(notes.read_text(encoding='utf-8').splitlines()), 1)
    without_pid = env.copy()
    without_pid.pop('CLAUDE_PID')
    missing = usage('--note-orchestrator', environment=without_pid)
    check('missing PID exits one', missing.returncode, 1)
    check('missing PID error', missing.stderr.strip(),
          'tower-usage: no Claude session registry; nothing noted')
    check('agent trees stay byte-identical after note',
          (checksum_tree(config), checksum_tree(codex)), before)
    no_registry = env.copy()
    no_registry['CLAUDE_PID'] = '43'
    check('missing registry exits one', usage('--note-orchestrator', environment=no_registry).returncode, 1)
    (config / 'sessions' / '43.json').write_text('{}', encoding='utf-8')
    check('missing session ID exits one', usage('--note-orchestrator', environment=no_registry).returncode, 1)
    json_line(notes, {'session_id': 'missing-id', 'started_at': recorded[0]['started_at'],
                      'compact_window': None})

    # The note has today's date; run an unrestricted report to include it.
    report = usage('--since', '2026-11-20')
    lines = [line.split('\t') for line in report.stdout.splitlines()]
    orchestrator = next(line for line in lines if line[0] == 'orchestrator')
    check('noted session is counted', orchestrator[1:4] + orchestrator[4:],
          ['orchestrator-id', recorded[0]['started_at'], '200000', '1', '2', '3', '1', '1', '6.0'])
    check('missing transcript has unknown values',
          next(line for line in lines if line[:2] == ['orchestrator', 'missing-id'])[3:],
          ['-'] * 7)
    check('single-vendor averages', [line for line in lines if line[0] == 'vendor'],
          [['vendor', 'claude', '1', '10.0', '0.0', '0.0'],
           ['vendor', 'codex', '1', '40.0', '0.0', '0.0']])
    check('coordination share', lines[-1], ['total', '6', '229', '2.6%'])
    check('bad date is usage error', usage('--since=bad').returncode, 2)
    check('abbreviated note is a usage error', usage('--note').returncode, 2)
    check('repeated date is usage error', usage('--since', '2026-11-20', '--since', '2026-11-21').returncode, 2)
    check('note cannot combine with report', usage('--note-orchestrator', '--since', '2026-11-20').returncode, 2)
    empty = usage('--since', '2026-11-18', '--until', '2026-11-19')
    check('empty window succeeds without rows', (empty.returncode, empty.stdout), (0, ''))

    copy_project = work / 'copy-project'
    copy_project.mkdir()
    git(copy_project, 'init', '-q', '-b', 'main')
    git(copy_project, 'commit', '-q', '--allow-empty', '-m', 'init')
    copy_sidecar = copy_project / '.tower'
    copy_tasks = copy_sidecar / 'tasks'
    copy_tasks.mkdir(parents=True)
    git(copy_sidecar, 'init', '-q')
    git(copy_sidecar, 'config', 'diff.renames', 'copies')
    git(copy_sidecar, 'commit', '-q', '--allow-empty', '-m', 'init')
    original = copy_tasks / 'T001-original.md'
    original.write_text('---\nid: T001\nstatus: ready\nbranch: "tower/root/T001-original"\n---\n'
                        + '\nShared card text that Git can detect as a copy.\n' * 30,
                        encoding='utf-8')
    git(copy_sidecar, 'add', '--', 'tasks/T001-original.md')
    git(copy_sidecar, 'commit', '-q', '-m', 'plan original', when='2026-11-09T12:00:00+02:00')

    def copy_status(card, value, when):
        text = card.read_text(encoding='utf-8')
        current = next(line for line in text.splitlines() if line.startswith('status: '))
        card.write_text(text.replace(current, f'status: {value}', 1), encoding='utf-8')
        git(copy_sidecar, 'add', '--', f'tasks/{card.name}')
        git(copy_sidecar, 'commit', '-q', '-m', 'state', when=when)

    copy_status(original, 'in-flight', '2026-11-10T12:00:00+02:00')
    copy_status(original, 'in-review', '2026-11-10T15:00:00+02:00')
    copy_status(original, 'merged', '2026-11-10T18:00:00+02:00')
    copied = copy_tasks / 'T002-copied.md'
    copied.write_text(original.read_text(encoding='utf-8').replace('id: T001', 'id: T002')
                      .replace('status: merged', 'status: ready')
                      .replace('tower/root/T001-original', branches['T002']), encoding='utf-8')
    git(copy_sidecar, 'add', '--', 'tasks/T002-copied.md')
    git(copy_sidecar, 'commit', '-q', '-m', 'copy card', when='2026-11-19T12:00:00+02:00')
    copy_status(copied, 'in-flight', '2026-11-20T12:00:00+02:00')
    copy_status(copied, 'in-review', '2026-11-20T14:00:00+02:00')
    history = subprocess.check_output(['git', '-C', str(copy_sidecar), 'log', '--follow', '-p',
                                       '--', 'tasks/T002-copied.md'], text=True)
    check('copy fixture reaches older card history', 'copy from tasks/T001-original.md' in history, True)
    copy_env = env.copy()
    copy_env['TOWER_PROJECT_DIR'] = str(copy_project)
    for bounds in ((), ('--since', '2026-11-20', '--until', '2026-11-21')):
        copied_report = usage(*bounds, environment=copy_env)
        check('copied card report succeeds', copied_report.returncode, 0)
        copied_row = next(line.split('\t') for line in copied_report.stdout.splitlines()
                          if line.startswith('card\tT002\t'))
        check('copy does not import old status times', copied_row[12:14], ['2.0', '-'])

    lower = copy_tasks / 't007-lower.md'
    lower.write_text('---\nid: T007\nstatus: ready\nbranch: "tower/root/T007-lower"\n---\n',
                     encoding='utf-8')
    git(copy_sidecar, 'add', '--', 'tasks/t007-lower.md')
    git(copy_sidecar, 'commit', '-q', '-m', 'plan lower-case card', when='2026-11-19T12:00:00+02:00')
    copy_status(lower, 'in-flight', '2026-11-20T12:00:00+02:00')
    copy_status(lower, 'in-review', '2026-11-20T15:00:00+02:00')
    claude_call(config / 'projects' / 'lower' / 'session-lower.jsonl', 'lower-call',
                1, 0, 0, 1, 'tower/root/T007-lower')
    lower_report = usage('--since', '2026-11-20', '--until', '2026-11-21', environment=copy_env)
    check('lower-case card report succeeds: ' + lower_report.stderr, lower_report.returncode, 0)
    lower_row = next(line.split('\t') for line in lower_report.stdout.splitlines()
                     if line.startswith('card\tT007\t'))
    check('lower-case card uses its own status times', lower_row[12:14], ['3.0', '-'])

    for source_name in ('T001-original.md', 't001-x.md'):
        rename_project = work / ('rename-' + source_name)
        rename_project.mkdir()
        git(rename_project, 'init', '-q', '-b', 'main')
        git(rename_project, 'commit', '-q', '--allow-empty', '-m', 'init')
        rename_sidecar = rename_project / '.tower'
        rename_tasks = rename_sidecar / 'tasks'
        rename_tasks.mkdir(parents=True)
        git(rename_sidecar, 'init', '-q')
        git(rename_sidecar, 'commit', '-q', '--allow-empty', '-m', 'init')
        source = rename_tasks / source_name
        source.write_text('---\nid: T001\nstatus: ready\nbranch: "tower/root/T001-original"\n---\n'
                          + '\nShared card text that Git can detect as a rename.\n' * 22,
                          encoding='utf-8')
        git(rename_sidecar, 'add', '--', f'tasks/{source_name}')
        git(rename_sidecar, 'commit', '-q', '-m', 'plan source', when='2026-11-09T12:00:00+02:00')

        def rename_status(card, value, when):
            text = card.read_text(encoding='utf-8')
            current = next(line for line in text.splitlines() if line.startswith('status: '))
            card.write_text(text.replace(current, f'status: {value}', 1), encoding='utf-8')
            git(rename_sidecar, 'add', '--', f'tasks/{card.name}')
            git(rename_sidecar, 'commit', '-q', '-m', 'state', when=when)

        rename_status(source, 'in-flight', '2026-11-10T12:00:00+02:00')
        rename_status(source, 'in-review', '2026-11-10T15:00:00+02:00')
        rename_status(source, 'merged', '2026-11-10T18:00:00+02:00')
        renamed = rename_tasks / 'T002-renamed.md'
        git(rename_sidecar, 'mv', f'tasks/{source_name}', 'tasks/T002-renamed.md')
        renamed.write_text(renamed.read_text(encoding='utf-8').replace('id: T001', 'id: T002')
                           .replace('status: merged', 'status: ready')
                           .replace('tower/root/T001-original', branches['T002']),
                           encoding='utf-8')
        git(rename_sidecar, 'add', '--', 'tasks/T002-renamed.md')
        git(rename_sidecar, 'commit', '-q', '-m', 'rename and change id',
            when='2026-11-19T12:00:00+02:00')
        rename_status(renamed, 'in-flight', '2026-11-20T12:00:00+02:00')
        rename_status(renamed, 'in-review', '2026-11-20T14:00:00+02:00')
        history = subprocess.check_output(['git', '-C', str(rename_sidecar), 'log',
                                           '--follow', '--name-status', '--',
                                           'tasks/T002-renamed.md'], text=True)
        check(f'{source_name} rename is R095', f'R095\ttasks/{source_name}\ttasks/T002-renamed.md' in history, True)
        rename_env = env.copy()
        rename_env['TOWER_PROJECT_DIR'] = str(rename_project)
        for bounds in ((), ('--since', '2026-11-20', '--until', '2026-11-21')):
            renamed_report = usage(*bounds, environment=rename_env)
            check(f'{source_name} renamed report succeeds: ' + renamed_report.stderr,
                  renamed_report.returncode, 0)
            renamed_row = next(line.split('\t') for line in renamed_report.stdout.splitlines()
                               if line.startswith('card\tT002\t'))
            check(f'{source_name} rename stops at another id {bounds}',
                  renamed_row[12:14], ['2.0', '-'])

print(f'  {checks} checks, 0 failed')
PY
