"""Read tower card and agent usage without changing agent transcripts."""

import argparse
from collections import Counter, defaultdict
from datetime import date, datetime, timedelta, timezone
import fcntl
import json
import os
from pathlib import Path
import re
import statistics
import subprocess
import sys

import tower_msg


CARD_ID = re.compile(r'T\d+')
STATUS = re.compile(r'^\+status: (in-flight|in-review|merged)\s*$')


def parse_date(value):
    try:
        if re.fullmatch(r'\d{4}-\d{2}-\d{2}', value):
            return date.fromisoformat(value)
    except ValueError:
        pass
    raise argparse.ArgumentTypeError('expected YYYY-MM-DD')


def arguments(argv):
    parser = argparse.ArgumentParser(prog='tower-usage', allow_abbrev=False)
    parser.add_argument('--since', type=parse_date)
    parser.add_argument('--until', type=parse_date)
    parser.add_argument('--note-orchestrator', action='store_true')
    args = parser.parse_args(argv)
    if args.note_orchestrator and len(argv) != 1:
        parser.error('--note-orchestrator must be used alone')
    for option in ('--since', '--until'):
        if sum(arg == option or arg.startswith(option + '=') for arg in argv) > 1:
            parser.error(option + ' can be used once')
    return args


def config_dir(name, default):
    return Path(os.environ.get(name) or Path.home() / default)


def read_json_lines(path):
    with path.open(encoding='utf-8') as stream:
        for line in stream:
            try:
                yield json.loads(line)
            except json.JSONDecodeError:
                continue


def note_orchestrator():
    pid = os.environ.get('CLAUDE_PID', '')
    registry = config_dir('CLAUDE_CONFIG_DIR', '.claude') / 'sessions' / (pid + '.json')
    try:
        if not pid.isdecimal():
            raise ValueError('invalid pid')
        session_id = json.loads(registry.read_text(encoding='utf-8'))['sessionId']
        if not session_id:
            raise ValueError('empty session id')
    except (OSError, ValueError, KeyError, TypeError):
        print('tower-usage: no Claude session registry; nothing noted', file=sys.stderr)
        return 1
    path = tower_msg.runtime_root() / 'usage' / 'orchestrator.jsonl'
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open('a+', encoding='utf-8') as stream:
        fcntl.flock(stream, fcntl.LOCK_EX)
        stream.seek(0)
        if any(item.get('session_id') == session_id for item in read_json_lines(path)):
            return 0
        item = {'session_id': session_id, 'started_at': datetime.now(timezone.utc).isoformat(),
                'compact_window': (os.environ.get('CLAUDE_CODE_AUTO_COMPACT_WINDOW')
                                   if 'CLAUDE_CODE_AUTO_COMPACT_WINDOW' in os.environ
                                   else os.environ.get('TOWER_ORCH_CONTEXT_LIMIT'))}
        stream.write(json.dumps(item) + '\n')
    return 0


def project_dir():
    lines = subprocess.check_output([str(tower_msg.BIN / 'tower-locate')], text=True).splitlines()
    if len(lines) < 2 or lines[1] == 'copy':
        raise ValueError('no canonical tower project')
    return Path(lines[0]).resolve()


def card_fields(path):
    text = path.read_text(encoding='utf-8')
    front = text.split('---', 2)[1]
    fields = {}
    for line in front.splitlines():
        key, separator, value = line.partition(':')
        if separator:
            fields[key] = value.strip().strip('"')
    corrections = text.partition('\n## Corrections\n')[2].split('\n## ', 1)[0]
    return fields, sum(line.startswith('- ') for line in corrections.splitlines())


def status_times(sidecar, relative):
    output = subprocess.check_output(['git', '-C', str(sidecar), 'log', '--follow',
                                      '--format=%x1e%cI', '-p', '--', relative], text=True)
    found = {}
    card_id = CARD_ID.match(Path(relative).name).group()
    for part in output.split('\x1e')[1:]:
        timestamp, _, patch = part.partition('\n')
        lines = patch.splitlines()
        for line in lines:
            if line.startswith('copy from '):
                return found
            if line.startswith('rename from '):
                source_id = CARD_ID.match(Path(line[len('rename from '):]).name)
                if source_id and source_id.group() != card_id:
                    return found
        for line in lines:
            match = STATUS.match(line)
            if match:
                found[match.group(1)] = datetime.fromisoformat(timestamp.strip())
    return found


def in_window(day, since, until):
    return (since is None or day >= since) and (until is None or day < until)


def claude_branch(path):
    with path.open(encoding='utf-8') as stream:
        for line in stream:
            try:
                row = json.loads(line)
            except json.JSONDecodeError:
                continue
            if 'gitBranch' in row:
                return row['gitBranch']
    return None


def claude_sessions(config):
    by_branch = defaultdict(lambda: defaultdict(list))
    by_id = defaultdict(list)
    branchless = defaultdict(list)
    for path in config.glob('projects/*/*.jsonl'):
        branch = claude_branch(path)
        by_id[path.stem].append(path)
        if branch is None:
            branchless[path.stem].append(path)
        else:
            by_branch[branch][path.stem].append(path)
    for sessions in by_branch.values():
        for session_id, paths in sessions.items():
            paths.extend(branchless[session_id])
    return by_branch, by_id


def codex_sessions(home, since):
    by_branch = defaultdict(list)
    threshold = since - timedelta(days=1) if since else None
    for day_dir in home.glob('sessions/*/*/*'):
        if not day_dir.is_dir():
            continue
        try:
            day = date(int(day_dir.parts[-3]), int(day_dir.parts[-2]), int(day_dir.parts[-1]))
        except ValueError:
            continue
        if threshold and day < threshold:
            continue
        for path in day_dir.glob('rollout-*.jsonl'):
            with path.open(encoding='utf-8') as stream:
                try:
                    head = json.loads(stream.readline())
                except json.JSONDecodeError:
                    continue
            branch = head.get('payload', {}).get('git', {}).get('branch') if head.get('type') == 'session_meta' else None
            if branch:
                by_branch[branch].append(path)
    return by_branch


def claude_usage(paths):
    calls = {}
    for path in paths:
        for transcript in [path, *path.parent.glob(path.stem + '/subagents/*.jsonl')]:
            file_calls = {}
            for row in read_json_lines(transcript):
                message = row.get('message') or {}
                if message.get('id') and message.get('usage'):
                    file_calls[message['id']] = (row.get('timestamp') or '', message)
            for message_id, candidate in file_calls.items():
                previous = calls.get(message_id)
                if previous is None or candidate[0] >= previous[0]:
                    calls[message_id] = candidate
    usage = []
    models = Counter()
    for _, message in calls.values():
        counts = message['usage']
        uncached = counts.get('input_tokens', 0)
        read = counts.get('cache_read_input_tokens', 0)
        write = counts.get('cache_creation_input_tokens', 0)
        usage.append((uncached, read, write, counts.get('output_tokens', 0), uncached + read + write))
        if message.get('model'):
            models[message['model']] += 1
    return usage, models


def codex_usage(path):
    calls = []
    models = Counter()
    previous = None
    for row in read_json_lines(path):
        payload = row.get('payload') or {}
        if row.get('type') == 'turn_context' and payload.get('model'):
            models[payload['model']] += 1
        if row.get('type') != 'event_msg' or payload.get('type') != 'token_count':
            continue
        info = payload.get('info') or {}
        total = (info.get('total_token_usage') or {}).get('total_tokens')
        last = info.get('last_token_usage') or {}
        if total is None or total == previous or not last:
            continue
        previous = total
        input_tokens = last.get('input_tokens', 0)
        cached = last.get('cached_input_tokens', 0)
        calls.append((input_tokens - cached, cached, 0, last.get('output_tokens', 0), input_tokens))
    return calls, models


def totals(calls):
    values = [sum(call[index] for call in calls) for index in range(4)]
    return values + [f'{statistics.median(call[4] for call in calls):.1f}' if calls else '-']


def hours(start, end):
    return f'{(end - start).total_seconds() / 3600:.1f}' if end else '-'


def report(args):
    project = project_dir()
    sidecar = project / '.tower'
    top = Path(subprocess.check_output(['git', '-C', str(project), 'rev-parse', '--show-toplevel'], text=True).strip()).resolve()
    relative = project.relative_to(top)
    project_key = 'root' if relative == Path('.') else 'projects/' + str(relative)
    cards = []
    for path in sorted((sidecar / 'tasks').glob('*.md')):
        if not path.is_file() or path.is_symlink():
            continue
        fields, corrections = card_fields(path)
        if not CARD_ID.fullmatch(fields.get('id', '')):
            continue
        times = status_times(sidecar, 'tasks/' + path.name)
        dispatch = times.get('in-flight')
        if not dispatch or not in_window(dispatch.astimezone().date(), args.since, args.until):
            continue
        branch = fields.get('branch') or f'tower/{project_key}/{path.stem}'
        fixes = len(list((sidecar / 'reviews' / fields['id']).glob('fix-*.md')))
        cards.append((fields, branch, times, corrections, fixes))

    claude, claude_by_id = claude_sessions(config_dir('CLAUDE_CONFIG_DIR', '.claude'))
    codex = codex_sessions(config_dir('CODEX_HOME', '.codex'), args.since)
    card_rows = []
    vendors = defaultdict(list)
    card_input = 0
    for fields, branch, times, corrections, fixes in cards:
        claude_paths = list(claude[branch].values())
        codex_paths = codex[branch]
        if not claude_paths and not codex_paths:
            continue
        calls = []
        models = Counter()
        for paths in claude_paths:
            new_calls, new_models = claude_usage(paths)
            calls.extend(new_calls)
            models.update(new_models)
        for path in codex_paths:
            new_calls, new_models = codex_usage(path)
            calls.extend(new_calls)
            models.update(new_models)
        vendor = 'mixed' if claude_paths and codex_paths else 'claude' if claude_paths else 'codex'
        uncached, read, write, output, median = totals(calls)
        card_input += uncached + read + write
        status = fields.get('status', '-')
        card_rows.append((fields['id'], ['card', fields['id'], vendor,
                          models.most_common(1)[0][0] if models else '-', status,
                          len(claude_paths) + len(codex_paths), len(calls), uncached, read,
                          write if claude_paths else '-', output, median,
                          hours(times['in-flight'], times.get('in-review')),
                          hours(times['in-flight'], times.get('merged')), corrections, fixes]))
        if status == 'merged' and vendor != 'mixed':
            vendors[vendor].append((uncached + read + write, corrections, fixes))

    for _, row in sorted(card_rows):
        print(*row, sep='\t')

    notes = tower_msg.runtime_root() / 'usage' / 'orchestrator.jsonl'
    orchestrator_input = 0
    row_count = len(card_rows)
    if notes.exists():
        records = sorted(read_json_lines(notes), key=lambda row: row['started_at'])
        for record in records:
            started = datetime.fromisoformat(record['started_at'].replace('Z', '+00:00'))
            if not in_window(started.astimezone().date(), args.since, args.until):
                continue
            path = claude_by_id.get(record['session_id'])
            if path:
                calls, _ = claude_usage(path)
                uncached, read, write, output, median = totals(calls)
                orchestrator_input += uncached + read + write
                values = [len(calls), uncached, read, write, output, median]
            else:
                values = ['-'] * 6
            print('orchestrator', record['session_id'], record['started_at'],
                  record.get('compact_window') or '-', *values, sep='\t')
            row_count += 1

    if not row_count:
        return 0

    for vendor, entries in sorted(vendors.items()):
        count = len(entries)
        values = [f'{sum(row[index] for row in entries) / count:.1f}' for index in range(3)]
        print('vendor', vendor, count, *values, sep='\t')
    denominator = orchestrator_input + card_input
    share = f'{100 * orchestrator_input / denominator:.1f}%' if denominator else '-'
    print('total', orchestrator_input, card_input, share, sep='\t')
    return 0


def main(argv):
    args = arguments(argv)
    try:
        return note_orchestrator() if args.note_orchestrator else report(args)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f'tower-usage: {error}', file=sys.stderr)
        return 1
