#!/usr/bin/env bash
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$ROOT/tests/lib.sh"
. "$ROOT/tests/tower-fixtures.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PROJECT="$TMP/project"
new_repo "$PROJECT"
new_project "$PROJECT"
new_card "$PROJECT" T001
sed -i.bak 's/status: ready/status: in-flight/' "$PROJECT/.tower/tasks/T001-test.md"
rm "$PROJECT/.tower/tasks/T001-test.md.bak"
printf 'initial draft\n' > "$PROJECT/.tower/handoffs/T001-handoff.md"
mkdir "$TMP/fakebin"
cat > "$TMP/fakebin/gh" <<'GH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_CALLS"
cat "$GH_REPLY"
GH
chmod +x "$TMP/fakebin/gh"
export GH_CALLS="$TMP/gh.calls" GH_REPLY="$TMP/gh.reply" PATH="$TMP/fakebin:$PATH"
printf '[]\n' > "$GH_REPLY"

run_watch() {
  (cd "$PROJECT" && "$ROOT/bin/tower-watch" "$@") > "$TMP/watch.out" 2> "$TMP/watch.err"
  WATCH_STATUS=$?
  WATCH_OUT="$(cat "$TMP/watch.out")"
  WATCH_ERR="$(cat "$TMP/watch.err")"
}

run_watch --until-event --interval 0 --max-polls 1
assert_status 'first poll has no event' "$WATCH_STATUS" 3
assert_empty 'first poll prints nothing' "$WATCH_OUT"
INITIAL_HASH="$(git hash-object "$PROJECT/.tower/handoffs/T001-handoff.md")"
assert_true 'first poll seeds draft handoff hash' grep -Fq "draft-handoff:T001:$INITIAL_HASH" "$PROJECT/.git/tower/root/watch/state.json"
printf 'in-flight draft\n' > "$PROJECT/.tower/handoffs/T001-handoff.md"
DRAFT_HASH="$(git hash-object "$PROJECT/.tower/handoffs/T001-handoff.md")"
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'in-flight handoff change wakes watcher' "$WATCH_OUT" "$(printf 'draft-handoff\tT001\t%s' "${DRAFT_HASH:0:7}")"
sed -i.bak 's/status: in-flight/status: blocked/' "$PROJECT/.tower/tasks/T001-test.md"
rm "$PROJECT/.tower/tasks/T001-test.md.bak"
run_watch --until-event --interval 0 --max-polls 1
assert_status 'blocked change wakes watcher' "$WATCH_STATUS" 0
assert_eq 'blocked event names prior status' "$WATCH_OUT" $'blocked\tT001\tin-flight'
run_watch --until-event --interval 0 --max-polls 1
assert_status 'restart has no duplicate' "$WATCH_STATUS" 3
assert_empty 'restart prints nothing' "$WATCH_OUT"
assert_eq 'one gh list per poll' "$(wc -l < "$GH_CALLS" | tr -d ' ')" 4

export GH_FAIL="$TMP/gh.fail"
cat > "$TMP/fakebin/gh" <<'GH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_CALLS"
[ ! -f "$GH_FAIL" ] || exit 1
cat "$GH_REPLY"
GH
chmod +x "$TMP/fakebin/gh"
set_pr() {
  python3 - "$GH_REPLY" "$1" "$2" "$3" "$4" "$5" <<'PY'
import json, sys
path, state, head, conclusion, reviews, comments = sys.argv[1:]
checks = [] if conclusion == 'NONE' else [dict(status='IN_PROGRESS' if conclusion == 'PENDING' else 'COMPLETED',
                                                   conclusion=None if conclusion == 'PENDING' else conclusion)]
row = dict(url='https://github.com/example/repo/pull/42', state=state, headRefOid=head,
           statusCheckRollup=checks, reviews=[{}] * int(reviews), comments=[{}] * int(comments))
with open(path, 'w') as stream:
    json.dump([row], stream)
PY
}
CARD="$PROJECT/.tower/tasks/T001-test.md"
sed -i.bak -e 's/status: blocked/status: in-review/' -e 's/pr: ""/pr: "https:\/\/github.com\/example\/repo\/pull\/42"/' "$CARD"
rm "$CARD.bak"
set_pr OPEN aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa PENDING 0 0
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'review transition and first head' "$WATCH_OUT" $'in-review\tT001\tblocked\npr-head\tT001\taaaaaaa'
set_pr OPEN aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa SUCCESS 1 0
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'finished checks and review activity' "$WATCH_OUT" $'pr-checks-passed\tT001\taaaaaaa\npr-activity\tT001\t1 reviews, 0 comments'
run_watch --until-event --interval 0 --max-polls 1
assert_status 'completed checks do not repeat' "$WATCH_STATUS" 3
set_pr OPEN aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa SUCCESS 0 0
run_watch --until-event --interval 0 --max-polls 1
assert_status 'a deleted review has no activity event' "$WATCH_STATUS" 3
set_pr OPEN aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa SUCCESS 1 0
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'activity reports a rise after deletion' "$WATCH_OUT" $'pr-activity\tT001\t1 reviews, 0 comments'
set_pr OPEN bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb FAILURE 1 1
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'new head, failed checks and comment' "$WATCH_OUT" $'pr-head\tT001\tbbbbbbb\npr-checks-failed\tT001\tbbbbbbb\npr-activity\tT001\t1 reviews, 1 comments'
set_pr OPEN dddddddddddddddddddddddddddddddddddddddd NONE 1 1
python3 - "$GH_REPLY" <<'PY'
import json, sys
with open(sys.argv[1]) as stream:
    rows = json.load(stream)
rows[0]['statusCheckRollup'] = [{'state': 'ERROR'}]
with open(sys.argv[1], 'w') as stream:
    json.dump(rows, stream)
PY
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'errored commit status fails checks' "$WATCH_OUT" $'pr-head\tT001\tddddddd\npr-checks-failed\tT001\tddddddd'
set_pr OPEN eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee STARTUP_FAILURE 1 1
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'failed check startup fails checks' "$WATCH_OUT" $'pr-head\tT001\teeeeeee\npr-checks-failed\tT001\teeeeeee'
touch "$GH_FAIL"
set_pr MERGED cccccccccccccccccccccccccccccccccccc SUCCESS 1 1
run_watch --until-event --interval 0 --max-polls 1
assert_status 'gh failure has no event' "$WATCH_STATUS" 3
assert_empty 'gh failure emits no PR event' "$WATCH_OUT"
assert_eq 'gh failure has one diagnostic' "$WATCH_ERR" 'tower-watch: gh failed; PR events skipped this poll'
rm "$GH_FAIL"
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'recovery reports merge and wake result' "$WATCH_OUT" $'pr-head\tT001\tccccccc\npr-checks-passed\tT001\tccccccc\npr-merged\tT001\thttps://github.com/example/repo/pull/42\nwake\tT001\t3'
WAKE_DIR="$PROJECT/.git/tower/root/mailbox/implementor-T001"
assert_eq 'merge stores one wake' "$(find "$WAKE_DIR/queued" -type f | wc -l | tr -d ' ')" 1
assert_eq 'merge stores exact wake text' "$(tail -n 1 "$WAKE_DIR"/queued/*)" 'PR https://github.com/example/repo/pull/42 merged. Finalize your handoff per the tower-implementor skill.'
assert_true 'merge wake key persists' grep -Fq 'wake:T001:https://github.com/example/repo/pull/42' "$PROJECT/.git/tower/root/watch/state.json"
run_watch --until-event --interval 0 --max-polls 1
assert_status 'merged PR does not repeat' "$WATCH_STATUS" 3
assert_empty 'restart prints no wake' "$WATCH_OUT"
assert_eq 'restart stores no second wake' "$(find "$WAKE_DIR/queued" -type f | wc -l | tr -d ' ')" 1

printf 'fix-1 answer\n' > "$PROJECT/.tower/handoffs/T001-handoff.md"
DRAFT_HASH="$(git hash-object "$PROJECT/.tower/handoffs/T001-handoff.md")"
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'changed in-review handoff wakes watcher' "$WATCH_OUT" "$(printf 'draft-handoff\tT001\t%s' "${DRAFT_HASH:0:7}")"
assert_true 'draft handoff key persists' grep -Fq "draft-handoff:T001:$DRAFT_HASH" "$PROJECT/.git/tower/root/watch/state.json"
run_watch --until-event --interval 0 --max-polls 1
assert_status 'draft handoff does not repeat after restart' "$WATCH_STATUS" 3
assert_empty 'draft handoff restart prints nothing' "$WATCH_OUT"
printf 'fix-2 answer\n' > "$PROJECT/.tower/handoffs/T001-handoff.md"
DRAFT_HASH="$(git hash-object "$PROJECT/.tower/handoffs/T001-handoff.md")"
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'second in-review handoff change wakes watcher' "$WATCH_OUT" "$(printf 'draft-handoff\tT001\t%s' "${DRAFT_HASH:0:7}")"

new_card "$PROJECT" T002
sed -i.bak -e 's/status: ready/status: in-review/' -e 's/pr: ""/pr: "https:\/\/github.com\/example\/repo\/pull\/43"/' "$PROJECT/.tower/tasks/T002-test.md"
rm "$PROJECT/.tower/tasks/T002-test.md.bak"
set_pr OPEN cccccccccccccccccccccccccccccccccccc NONE 1 1
# A PR absent from the list is resolved through one view call.
cat > "$TMP/fakebin/gh" <<'GH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_CALLS"
[ ! -f "$GH_FAIL" ] || exit 1
if [ "$2" = view ]; then
  cat "$GH_VIEW_REPLY"
else
  cat "$GH_REPLY"
fi
GH
chmod +x "$TMP/fakebin/gh"
export GH_VIEW_REPLY="$TMP/view.reply"
python3 - "$GH_VIEW_REPLY" <<'PY'
import json, sys
with open(sys.argv[1], 'w') as stream:
    json.dump(dict(url='https://github.com/example/repo/pull/43', state='OPEN', headRefOid='ddddddd',
                   statusCheckRollup=[], reviews=[], comments=[]), stream)
PY
LIST_BEFORE="$(grep -c '^pr list ' "$GH_CALLS")"
VIEW_BEFORE="$(grep -c '^pr view ' "$GH_CALLS" || true)"
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'missing list entry uses view' "$WATCH_OUT" $'pr-head\tT002\tddddddd'
assert_eq 'two cards use one list call' "$(( $(grep -c '^pr list ' "$GH_CALLS") - LIST_BEFORE ))" 1
assert_eq 'only missing PR uses view' "$(( $(grep -c '^pr view ' "$GH_CALLS") - VIEW_BEFORE ))" 1
python3 - "$GH_VIEW_REPLY" <<'PY'
import json, sys
with open(sys.argv[1]) as stream:
    row = json.load(stream)
row['state'] = 'CLOSED'
with open(sys.argv[1], 'w') as stream:
    json.dump(row, stream)
PY
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'closed PR event' "$WATCH_OUT" $'pr-closed\tT002\thttps://github.com/example/repo/pull/43'

mkdir -p "$PROJECT/.tower/comments/T001" "$PROJECT/.tower/comments/T073a" "$PROJECT/.git/tower/root/mailbox/orchestrator/queued"
printf 'comment\n' > "$PROJECT/.tower/comments/T001/review.md"
printf 'comment\n' > "$PROJECT/.tower/comments/T073a/review.md"
MESSAGE_ID='m-20261129T123456Z-0123456789abcdef0123456789abcdef'
printf 'message\n' > "$PROJECT/.git/tower/root/mailbox/orchestrator/queued/$MESSAGE_ID"
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'comment and mailbox event' "$WATCH_OUT" "$(printf 'comment\tT001\t.tower/comments/T001/review.md\ncomment\tT073a\t.tower/comments/T073a/review.md\nmessage\torchestrator\t%s' "$MESSAGE_ID")"
run_watch --until-event --interval 0 --max-polls 1
assert_status 'local events survive restart' "$WATCH_STATUS" 3

sed -i.bak 's/status: in-review/status: merged/' "$PROJECT/.tower/tasks/T002-test.md"
rm "$PROJECT/.tower/tasks/T002-test.md.bak"
printf 'first\n' > "$PROJECT/.tower/handoffs/T002-handoff.md"
run_watch --until-event --interval 0 --max-polls 1
FIRST_HASH="$(git hash-object "$PROJECT/.tower/handoffs/T002-handoff.md")"
assert_eq 'merged status and handoff hash' "$WATCH_OUT" "$(printf 'merged\tT002\tin-review\nhandoff\tT002\t%s' "$FIRST_HASH")"
printf 'second\n' > "$PROJECT/.tower/handoffs/T002-handoff.md"
run_watch --until-event --interval 0 --max-polls 1
SECOND_HASH="$(git hash-object "$PROJECT/.tower/handoffs/T002-handoff.md")"
assert_eq 'changed handoff hash' "$WATCH_OUT" "$(printf 'handoff\tT002\t%s' "$SECOND_HASH")"

LOCK="$(python3 -c 'from pathlib import Path; import sys; print(Path(sys.argv[1]).resolve())' "$PROJECT/.git/tower/root/watch/lock")"
python3 - "$LOCK" "$TMP/locked" <<'PY' &
import fcntl, pathlib, sys, time
with open(sys.argv[1], 'a+') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    pathlib.Path(sys.argv[2]).touch()
    time.sleep(3)
PY
LOCKER=$!
while [ ! -f "$TMP/locked" ]; do sleep 0.01; done
run_watch --until-event --interval 0 --max-polls 1
assert_status 'second watcher cannot take lock' "$WATCH_STATUS" 4
assert_eq 'lock diagnostic names path' "$WATCH_ERR" "tower-watch: another watcher holds $LOCK"
wait "$LOCKER"

sed -i.bak 's/status: merged/status: in-review/' "$PROJECT/.tower/tasks/T002-test.md"
rm "$PROJECT/.tower/tasks/T002-test.md.bak"
python3 - "$GH_VIEW_REPLY" <<'PY'
import json, sys
with open(sys.argv[1]) as stream:
    row = json.load(stream)
row['state'] = 'OPEN'
with open(sys.argv[1], 'w') as stream:
    json.dump(row, stream)
PY
run_watch --interval 0 --max-polls 1
python3 - "$GH_VIEW_REPLY" <<'PY'
import json, sys
with open(sys.argv[1]) as stream:
    row = json.load(stream)
row['state'] = 'MERGED'
with open(sys.argv[1], 'w') as stream:
    json.dump(row, stream)
PY
cat > "$TMP/fakebin/notify" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$NOTIFY_CALLS"
SH
chmod +x "$TMP/fakebin/notify"
export TOWER_NOTIFY_COMMAND="$TMP/fakebin/notify" NOTIFY_CALLS="$TMP/notify.calls"
BEFORE="$(git -C "$PROJECT/.tower" rev-parse HEAD)"
run_watch --interval 0 --max-polls 1 --on-merge 'printf "%s %s" "$TOWER_TASK" "$TOWER_PR" > callback.txt'
assert_eq 'loop mode reports merge and wake' "$WATCH_OUT" $'pr-merged\tT002\thttps://github.com/example/repo/pull/43\nwake\tT002\t3'
assert_eq 'merge callback receives task and PR' "$(cat "$PROJECT/callback.txt")" 'T002 https://github.com/example/repo/pull/43'
assert_true 'loop mode notifies merge' test -s "$NOTIFY_CALLS"
assert_eq 'watcher leaves card unchanged' "$(card_field "$PROJECT" T002 status)" in-review
assert_eq 'watcher never commits' "$(git -C "$PROJECT/.tower" rev-parse HEAD)" "$BEFORE"

new_card "$PROJECT" T006
sed -i.bak -e 's/status: ready/status: in-review/' -e 's/pr: ""/pr: "https:\/\/github.com\/example\/repo\/pull\/43"/' "$PROJECT/.tower/tasks/T006-test.md"
rm "$PROJECT/.tower/tasks/T006-test.md.bak"
sed -i.bak 's/"state": "MERGED"/"state": "OPEN"/' "$GH_VIEW_REPLY"
rm "$GH_VIEW_REPLY.bak"
run_watch --until-event --interval 0 --max-polls 1
sed -i.bak 's/"state": "OPEN"/"state": "MERGED"/' "$GH_VIEW_REPLY"
rm "$GH_VIEW_REPLY.bak"
run_watch --until-event --interval 0 --max-polls 1 --no-merge-wake
assert_eq 'opt out reports merge without wake' "$WATCH_OUT" $'pr-merged\tT006\thttps://github.com/example/repo/pull/43'
assert_false 'opt out stores no wake' test -d "$PROJECT/.git/tower/root/mailbox/implementor-T006"

new_card "$PROJECT" T007
sed -i.bak -e 's/status: ready/status: merged/' -e 's/pr: ""/pr: "https:\/\/github.com\/example\/repo\/pull\/43"/' "$PROJECT/.tower/tasks/T007-test.md"
rm "$PROJECT/.tower/tasks/T007-test.md.bak"
run_watch --until-event --interval 0 --max-polls 1
assert_false 'merged card gets no wake' test -d "$PROJECT/.git/tower/root/mailbox/implementor-T007"

new_card "$PROJECT" T008
sed -i.bak -e 's/status: ready/status: in-review/' -e 's/pr: ""/pr: "https:\/\/github.com\/example\/repo\/pull\/43"/' "$PROJECT/.tower/tasks/T008-test.md"
rm "$PROJECT/.tower/tasks/T008-test.md.bak"
sed -i.bak 's/"state": "MERGED"/"state": "OPEN"/' "$GH_VIEW_REPLY"
rm "$GH_VIEW_REPLY.bak"
run_watch --until-event --interval 0 --max-polls 1
(cd "$PROJECT" && "$ROOT/bin/tower-send" implementor-T008 'already pending') > "$TMP/send.out" 2> "$TMP/send.err"
assert_status 'pending setup stores message' "$?" 3
sed -i.bak 's/"state": "OPEN"/"state": "MERGED"/' "$GH_VIEW_REPLY"
rm "$GH_VIEW_REPLY.bak"
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'pending message suppresses wake' "$WATCH_OUT" $'pr-merged\tT008\thttps://github.com/example/repo/pull/43\nwake\tT008\tpending'
assert_eq 'pending role keeps one message' "$(find "$PROJECT/.git/tower/root/mailbox/implementor-T008/queued" -type f | wc -l | tr -d ' ')" 1
assert_true 'pending wake key persists' grep -Fq 'wake:T008:https://github.com/example/repo/pull/43' "$PROJECT/.git/tower/root/watch/state.json"

for state in claimed submitted; do
  case "$state" in
    claimed) card_id=T009 ;;
    submitted) card_id=T010 ;;
  esac
  new_card "$PROJECT" "$card_id"
  card="$PROJECT/.tower/tasks/$card_id-test.md"
  sed -i.bak -e 's/status: ready/status: in-review/' -e 's/pr: ""/pr: "https:\/\/github.com\/example\/repo\/pull\/43"/' "$card"
  rm "$card.bak"
  sed -i.bak 's/"state": "MERGED"/"state": "OPEN"/' "$GH_VIEW_REPLY"
  rm "$GH_VIEW_REPLY.bak"
  run_watch --until-event --interval 0 --max-polls 1
  (cd "$PROJECT" && "$ROOT/bin/tower-send" "implementor-$card_id" 'already pending') > "$TMP/send.out" 2> "$TMP/send.err"
  assert_status "$state setup stores message" "$?" 3
  role_dir="$PROJECT/.git/tower/root/mailbox/implementor-$card_id"
  mv "$role_dir"/queued/* "$role_dir/$state/"
  sed -i.bak 's/"state": "OPEN"/"state": "MERGED"/' "$GH_VIEW_REPLY"
  rm "$GH_VIEW_REPLY.bak"
  run_watch --until-event --interval 0 --max-polls 1
  assert_eq "$state message suppresses wake" "$WATCH_OUT" "$(printf 'pr-merged\t%s\thttps://github.com/example/repo/pull/43\nwake\t%s\tpending' "$card_id" "$card_id")"
  assert_eq "$state role keeps one message" "$(find "$role_dir/$state" -type f | wc -l | tr -d ' ')" 1
done

new_card "$PROJECT" T003
run_watch --until-event --interval 0 --max-polls 1
sed -i.bak 's/status: ready/status: blocked/' "$PROJECT/.tower/tasks/T003-test.md"
rm "$PROJECT/.tower/tasks/T003-test.md.bak"
run_watch --interval 0 --max-polls 1
assert_eq 'loop mode reports blocked status' "$WATCH_OUT" $'blocked\tT003\tready'
assert_true 'loop mode notifies blocked status' grep -q 'task blocked' "$NOTIFY_CALLS"
run_watch --until-event --interval 0 --max-polls 1
assert_status 'loop event is durable' "$WATCH_STATUS" 3
printf 'blocked draft\n' > "$PROJECT/.tower/handoffs/T003-handoff.md"
DRAFT_HASH="$(git hash-object "$PROJECT/.tower/handoffs/T003-handoff.md")"
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'blocked handoff change wakes watcher' "$WATCH_OUT" "$(printf 'draft-handoff\tT003\t%s' "${DRAFT_HASH:0:7}")"
run_watch --until-event --interval 5 --max-wait 1
assert_status 'max wait exits with no event' "$WATCH_STATUS" 3
run_watch --interval -1
assert_status 'invalid interval is usage error' "$WATCH_STATUS" 2

new_card "$PROJECT" T004
run_watch --until-event --interval 0 --max-polls 1
(cd "$PROJECT" && "$ROOT/bin/tower-watch" --until-event --interval 0 --max-wait 5) > "$TMP/live.out" 2> "$TMP/live.err" &
WATCHER=$!
sleep 0.1
sed -i.bak 's/status: ready/status: blocked/' "$PROJECT/.tower/tasks/T004-test.md"
rm "$PROJECT/.tower/tasks/T004-test.md.bak"
wait "$WATCHER"
assert_status 'live watcher exits when card changes' "$?" 0
assert_eq 'live watcher reports status change' "$(cat "$TMP/live.out")" $'blocked\tT004\tready'

new_card "$PROJECT" T005
run_watch --until-event --interval 0 --max-polls 1
sed -i.bak 's/status: ready/status: merged/' "$PROJECT/.tower/tasks/T005-test.md"
rm "$PROJECT/.tower/tasks/T005-test.md.bak"
mkdir -p "$PROJECT/.tower/comments/T005"
printf 'comment\n' > "$PROJECT/.tower/comments/T005/review.md"
run_watch --until-event --interval 0 --max-polls 1
assert_status 'missing handoff does not stop independent events' "$WATCH_STATUS" 0
assert_eq 'missing handoff leaves card and comment visible' "$WATCH_OUT" $'merged\tT005\tready\ncomment\tT005\t.tower/comments/T005/review.md'
assert_true 'missing handoff diagnostic stays visible' grep -q 'T005 is merged but has no non-empty handoff' "$TMP/watch.err"

new_card "$PROJECT" T012
CARD="$PROJECT/.tower/tasks/T012-test.md"
run_watch --until-event --interval 0 --max-polls 1
sed -i.bak 's/status: ready/status: in-flight/' "$CARD"
rm "$CARD.bak"
run_watch --until-event --interval 0 --max-polls 1
assert_status 'in-flight transition has no event' "$WATCH_STATUS" 3
sed -i.bak 's/status: in-flight/status: blocked/' "$CARD"
rm "$CARD.bak"
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'first block reports prior status' "$WATCH_OUT" $'blocked\tT012\tin-flight'
run_watch --until-event --interval 0 --max-polls 1
assert_status 'first block does not repeat after restart' "$WATCH_STATUS" 3
sed -i.bak 's/status: blocked/status: in-flight/' "$CARD"
rm "$CARD.bak"
run_watch --until-event --interval 0 --max-polls 1
assert_status 'return to in-flight has no event' "$WATCH_STATUS" 3
python3 - "$PROJECT/.git/tower/root/watch/state.json" <<'PY'
import json, sys
path = sys.argv[1]
with open(path) as stream:
    state = json.load(stream)
state['seen'].append('card:T012:blocked')
with open(path, 'w') as stream:
    json.dump(state, stream)
PY
sed -i.bak 's/status: in-flight/status: blocked/' "$CARD"
rm "$CARD.bak"
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'second block ignores legacy seen key' "$WATCH_OUT" $'blocked\tT012\tin-flight'
run_watch --until-event --interval 0 --max-polls 1
assert_status 'second block does not repeat after restart' "$WATCH_STATUS" 3

new_card "$PROJECT" T013
CARD="$PROJECT/.tower/tasks/T013-test.md"
run_watch --until-event --interval 0 --max-polls 1
sed -i.bak 's/status: ready/status: in-review/' "$CARD"
rm "$CARD.bak"
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'first review reports prior status' "$WATCH_OUT" $'in-review\tT013\tready'
sed -i.bak 's/status: in-review/status: in-flight/' "$CARD"
rm "$CARD.bak"
run_watch --until-event --interval 0 --max-polls 1
assert_status 'return from review has no event' "$WATCH_STATUS" 3
sed -i.bak 's/status: in-flight/status: in-review/' "$CARD"
rm "$CARD.bak"
run_watch --until-event --interval 0 --max-polls 1
assert_eq 'second review reports prior status' "$WATCH_OUT" $'in-review\tT013\tin-flight'
assert_false 'review status has no permanent seen key' grep -Fq 'card:T013:in-review' "$PROJECT/.git/tower/root/watch/state.json"
run_watch --until-event --interval 0 --max-polls 1
assert_status 'second review does not repeat after restart' "$WATCH_STATUS" 3

python3 -B - "$ROOT/lib" "$TMP" <<'PY'
import sys
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, sys.argv[1])
import tower_msg
import tower_watch

state_path = Path(sys.argv[2]) / 'interrupted-wake.json'
mailbox = Path(sys.argv[2]) / 'interrupted-mailbox'
for status in ('queued', 'claimed', 'submitted'):
    (mailbox / status).mkdir(parents=True)
url = 'https://github.com/example/repo/pull/44'
event = ('pr-merged', 'T011', url)
key = f'wake:T011:{url}'
state = {'seen': {f'pr-merged:T011:{url}'}, 'cards': {'T011': 'in-review'},
         'prs': {'T011': {'state': 'MERGED'}}}
with patch.object(tower_msg, 'mailbox', return_value=mailbox):
    with patch.object(tower_watch.subprocess, 'run', side_effect=RuntimeError('interrupted send')):
        try:
            tower_watch.send_merge_wakes([event], state, Path(sys.argv[2]), state_path)
        except RuntimeError as failure:
            assert str(failure) == 'interrupted send'
        else:
            raise AssertionError('send was not attempted')
    saved, _ = tower_watch.read_state(state_path)
    assert key in saved['seen'], 'wake key was not saved before send'
    with patch.object(tower_watch.subprocess, 'run', side_effect=AssertionError('duplicate send')):
        assert tower_watch.send_merge_wakes([event], saved, Path(sys.argv[2]), state_path) == []
PY
assert_status 'interrupted send keeps durable wake key' "$?" 0
summary
