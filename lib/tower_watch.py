"""Report durable changes to tower cards, handoffs, messages, and pull requests."""

import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

import tower_msg


PR_FIELDS = 'url,state,headRefOid,statusCheckRollup,reviews,comments'
FAILED_CHECKS = {'FAILURE', 'CANCELLED', 'TIMED_OUT', 'ERROR', 'STARTUP_FAILURE'}
PENDING_CHECKS = {'PENDING', 'EXPECTED', 'QUEUED', 'IN_PROGRESS', 'WAITING', 'REQUESTED'}


def nonnegative(value):
    if not re.fullmatch(r'[0-9]+', value):
        raise argparse.ArgumentTypeError('expected a non-negative integer')
    return int(value)


def positive(value):
    number = nonnegative(value)
    if number == 0:
        raise argparse.ArgumentTypeError('expected a positive integer')
    return number


def arguments(argv):
    parser = argparse.ArgumentParser(prog='tower-watch', allow_abbrev=False)
    parser.add_argument('--interval', type=nonnegative, default=120)
    parser.add_argument('--on-merge', default='')
    parser.add_argument('--no-merge-wake', action='store_true')
    parser.add_argument('--until-event', action='store_true')
    parser.add_argument('--max-wait', type=positive)
    parser.add_argument('--max-polls', type=positive)
    return parser.parse_args(argv)


def project_dir():
    lines = subprocess.check_output([str(tower_msg.BIN / 'tower-locate')], text=True).splitlines()
    if len(lines) < 2 or lines[1] == 'copy':
        raise ValueError('no canonical tower project')
    return Path(lines[0]).resolve()


def card_fields(path):
    front = path.read_text(encoding='utf-8').split('---', 2)[1]
    fields = {}
    for line in front.splitlines():
        name, separator, value = line.partition(':')
        if separator:
            fields[name] = value.strip().strip('"')
    return fields


def command(argv, project):
    return subprocess.run(argv, cwd=project, capture_output=True, text=True, check=True).stdout


def github_prs(project, cards):
    try:
        rows = json.loads(command(['gh', 'pr', 'list', '--state', 'all', '--limit', '100',
                                   '--json', PR_FIELDS], project))
        by_url = {row['url']: row for row in rows}
        for card in cards:
            url = card.get('pr', '')
            if card.get('status') == 'in-review' and url and url not in by_url:
                detail = command(['gh', 'pr', 'view', url, '--json', PR_FIELDS], project)
                by_url[url] = json.loads(detail)
        return by_url
    except (subprocess.CalledProcessError, OSError, ValueError, KeyError, TypeError):
        print('tower-watch: gh failed; PR events skipped this poll', file=sys.stderr)
        return None


def check_result(checks):
    if not checks:
        return None
    for check in checks:
        if check.get('status') not in (None, 'COMPLETED'):
            return None
        if check.get('state') in PENDING_CHECKS:
            return None
        if check.get('conclusion') is None and check.get('state') is None:
            return None
    return ('pr-checks-failed' if any(check.get('conclusion', check.get('state')) in FAILED_CHECKS
                                      for check in checks) else 'pr-checks-passed')


def record(state, events, kind, card_id, detail, key):
    if key not in state['seen']:
        state['seen'].add(key)
        events.append((kind, card_id, detail))


def observe(project, state):
    events = []
    cards = [card_fields(path) for path in sorted((project / '.tower/tasks').glob('*.md'))]
    prs = github_prs(project, cards)
    for card in cards:
        card_id = card['id']
        status = card.get('status', '')
        previous = state['cards'].get(card_id)
        if previous is None and status in ('blocked', 'in-review', 'merged'):
            state['seen'].add(f'card:{card_id}:{status}')
        if (previous is not None and status != previous
                and status in ('blocked', 'in-review', 'merged')):
            record(state, events, status, card_id, previous, f'card:{card_id}:{status}')
        state['cards'][card_id] = status
        if status in ('in-flight', 'in-review', 'blocked'):
            path = project / '.tower/handoffs' / f'{card_id}-handoff.md'
            if path.is_file():
                digest = command(['git', 'hash-object', str(path)], project).strip()
                record(state, events, 'draft-handoff', card_id, digest[:7],
                       f'draft-handoff:{card_id}:{digest}')
        if prs is None or status != 'in-review' or not card.get('pr'):
            continue
        pr = prs[card['pr']]
        old = state['prs'].get(card_id, {})
        head = pr.get('headRefOid') or ''
        if head and head != old.get('head'):
            record(state, events, 'pr-head', card_id, head[:7], f'head:{card_id}:{head}')
        result = check_result(pr.get('statusCheckRollup'))
        if result and (head != old.get('head') or result != old.get('checks')):
            record(state, events, result, card_id, head[:7], f'checks:{card_id}:{head}:{result}')
        pr_state = pr.get('state')
        if pr_state in ('MERGED', 'CLOSED') and pr_state != old.get('state'):
            kind = 'pr-merged' if pr_state == 'MERGED' else 'pr-closed'
            record(state, events, kind, card_id, card['pr'], f'{kind}:{card_id}:{card["pr"]}')
        reviews = len(pr.get('reviews') or [])
        comments = len(pr.get('comments') or [])
        activity = old.get('activity', 0)
        if reviews > old.get('reviews', 0) or comments > old.get('comments', 0):
            activity += 1
            detail = f'{reviews} reviews, {comments} comments'
            record(state, events, 'pr-activity', card_id, detail,
                   f'activity:{card_id}:{activity}')
        state['prs'][card_id] = {'head': head, 'checks': result, 'state': pr_state,
                                 'reviews': reviews, 'comments': comments, 'activity': activity}

    handoffs_result = subprocess.run([str(tower_msg.BIN / 'tower-handoffs')], cwd=project,
                                     capture_output=True, text=True)
    if handoffs_result.returncode not in (0, 1):
        raise subprocess.CalledProcessError(handoffs_result.returncode, 'tower-handoffs')
    if handoffs_result.stderr:
        sys.stderr.write(handoffs_result.stderr)
    handoffs = handoffs_result.stdout.splitlines()
    for card_id in handoffs:
        path = project / '.tower/handoffs' / f'{card_id}-handoff.md'
        digest = command(['git', 'hash-object', str(path)], project).strip()
        record(state, events, 'handoff', card_id, digest, f'handoff:{card_id}:{digest}')

    for path in sorted((project / '.tower/comments').rglob('*')):
        if path.is_file():
            relative = path.relative_to(project).as_posix()
            card_id = path.relative_to(project / '.tower/comments').parts[0]
            record(state, events, 'comment', card_id, relative, f'comment:{relative}')

    directory = tower_msg.mailbox('orchestrator')
    for message_id in tower_msg.message_ids(directory, ('queued', 'submitted')):
        record(state, events, 'message', 'orchestrator', message_id, f'message:{message_id}')
    return events


def read_state(path):
    if not path.exists():
        return {'seen': set(), 'cards': {}, 'prs': {}}, True
    data = json.loads(path.read_text(encoding='utf-8'))
    data['seen'] = set(data['seen'])
    return data, False


def write_state(path, state):
    data = dict(state, seen=sorted(state['seen']))
    descriptor, temporary = tempfile.mkstemp(prefix='state.', dir=path.parent)
    try:
        with os.fdopen(descriptor, 'w', encoding='utf-8') as stream:
            json.dump(data, stream, sort_keys=True)
            stream.write('\n')
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def notify_and_callback(events, args, project):
    for kind, card_id, detail in events:
        if kind == 'blocked':
            subprocess.run([str(tower_msg.BIN / 'tower-notify'), 'task blocked',
                            f'{card_id} is blocked - check its handoff for the escalation'],
                           cwd=project, check=False)
        if kind == 'pr-merged':
            message = (f'{card_id} (PR {detail}) merged - finalize the handoff '
                       'before marking the card merged and ingesting')
            subprocess.run([str(tower_msg.BIN / 'tower-notify'), 'PR merged',
                            message], cwd=project, check=False)
            if args.on_merge:
                environment = dict(os.environ, TOWER_TASK=card_id, TOWER_PR=detail)
                subprocess.run(['bash', '-c', args.on_merge], cwd=project,
                               env=environment, check=False)


def send_merge_wakes(events, state, project, state_path):
    wakes = []
    for kind, card_id, url in events:
        if kind != 'pr-merged':
            continue
        key = f'wake:{card_id}:{url}'
        if key in state['seen']:
            continue
        role = f'implementor-{card_id}'
        directory = tower_msg.mailbox(role)
        pending = tower_msg.message_ids(directory, ('queued', 'claimed', 'submitted'))
        state['seen'].add(key)
        write_state(state_path, state)
        if pending:
            result = 'pending'
        else:
            message = f'PR {url} merged. Finalize your handoff per the tower-implementor skill.'
            result = str(subprocess.run([str(tower_msg.BIN / 'tower-send'), role, message],
                                        cwd=project, capture_output=True, text=True,
                                        check=False).returncode)
        wakes.append(('wake', card_id, result))
    return wakes


def watch(args):
    project = project_dir()
    watch_dir = tower_msg.runtime_root() / 'watch'
    watch_dir.mkdir(parents=True, exist_ok=True)
    lock_path = watch_dir / 'lock'
    with lock_path.open('a+') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print(f'tower-watch: another watcher holds {lock_path}', file=sys.stderr)
            return 4
        path = watch_dir / 'state.json'
        state, first = read_state(path)
        deadline = None if args.max_wait is None else time.monotonic() + args.max_wait
        polls = 0
        while True:
            before = json.dumps(dict(state, seen=sorted(state['seen'])), sort_keys=True)
            events = observe(project, state)
            if not first and not args.no_merge_wake:
                events.extend(send_merge_wakes(events, state, project, path))
            polls += 1
            after = json.dumps(dict(state, seen=sorted(state['seen'])), sort_keys=True)
            if first or events or before != after:
                write_state(path, state)
            if first:
                events = []
                first = False
            for kind, card_id, detail in events:
                print(f'{kind}\t{card_id}\t{detail}', flush=True)
            if events and args.until_event:
                return 0
            if events and not args.until_event:
                notify_and_callback(events, args, project)
            if args.max_polls is not None and polls >= args.max_polls:
                return 3 if args.until_event else 0
            if deadline is not None and time.monotonic() >= deadline:
                return 3 if args.until_event else 0
            delay = args.interval
            if deadline is not None:
                delay = min(delay, max(0, deadline - time.monotonic()))
            time.sleep(delay)


def main(argv):
    args = arguments(argv)
    try:
        return watch(args)
    except (OSError, ValueError, KeyError, IndexError, subprocess.CalledProcessError) as failure:
        print(f'tower-watch: {failure}', file=sys.stderr)
        return 1
