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
mkdir -p "$TMP/bin"
cat > "$TMP/bin/claude" <<'SH'
#!/usr/bin/env bash
printf 'role=%s\n' "${TOWER_ROLE:-}" > "$CLAUDE_CAPTURE"
printf 'limit=%s\n' "${TOWER_ORCH_CONTEXT_LIMIT:-}" >> "$CLAUDE_CAPTURE"
printf 'arg=%s\n' "$@" >> "$CLAUDE_CAPTURE"
SH
chmod +x "$TMP/bin/claude"
export PATH="$TMP/bin:$PATH" CLAUDE_CAPTURE="$TMP/claude-args"
PROMPT="Invoke the tower-orchestrator skill (listed as tower:tower-orchestrator when tower is installed as a Claude Code plugin) and assume the orchestrator role for this project. Follow the skill fully: run the rehydration ritual including registering your address in .tower/orchestrator, then start the standing loop."
SESSION_NAME="$("$ROOT/bin/tower-session-name" --orch --from "$PROJECT")"

unset TOWER_ORCH_CONTEXT_LIMIT CLAUDE_CODE_AUTO_COMPACT_WINDOW
"$ROOT/bin/tower-orchestrate" "$PROJECT" > "$TMP/out" 2> "$TMP/err"
assert_status 'unset limit launches' "$?" 0
assert_eq 'unset limit keeps launch arguments and adds role' "$(cat "$CLAUDE_CAPTURE")" \
  "$(printf 'role=orchestrator\nlimit=\narg=-n\narg=%s\narg=%s' "$SESSION_NAME" "$PROMPT")"

TOWER_ORCH_CONTEXT_LIMIT='' "$ROOT/bin/tower-orchestrate" "$PROJECT" > "$TMP/out" 2> "$TMP/err"
assert_status 'empty limit launches' "$?" 0
assert_eq 'empty limit keeps arguments' "$(cat "$CLAUDE_CAPTURE")" \
  "$(printf 'role=orchestrator\nlimit=\narg=-n\narg=%s\narg=%s' "$SESSION_NAME" "$PROMPT")"

TOWER_ORCH_CONTEXT_LIMIT=200000 "$ROOT/bin/tower-orchestrate" "$PROJECT" > "$TMP/out" 2> "$TMP/err"
assert_status 'valid limit launches' "$?" 0
assert_eq 'valid limit precedes prompt and reaches environment' "$(cat "$CLAUDE_CAPTURE")" \
  "$(printf 'role=orchestrator\nlimit=200000\narg=-n\narg=%s\narg=--autocompact\narg=200000\narg=%s' "$SESSION_NAME" "$PROMPT")"

for value in 99999 1000001 200k abc; do
  rm -f "$CLAUDE_CAPTURE"
  TOWER_ORCH_CONTEXT_LIMIT="$value" "$ROOT/bin/tower-orchestrate" "$PROJECT" > "$TMP/out" 2> "$TMP/err"
  assert_status "$value exits two" "$?" 2
  assert_eq "$value reports one validation error" "$(cat "$TMP/err")" \
    'tower-orchestrate: TOWER_ORCH_CONTEXT_LIMIT must be a token count from 100000 to 1000000'
  assert_false "$value does not launch" test -e "$CLAUDE_CAPTURE"
done

CLAUDE_CODE_AUTO_COMPACT_WINDOW=100000 TOWER_ORCH_CONTEXT_LIMIT=200000 \
  "$ROOT/bin/tower-orchestrate" "$PROJECT" > "$TMP/out" 2> "$TMP/err"
assert_status 'different environment window still launches' "$?" 0
assert_eq 'different environment window warns' "$(cat "$TMP/err")" \
  'tower-orchestrate: CLAUDE_CODE_AUTO_COMPACT_WINDOW=100000 overrides TOWER_ORCH_CONTEXT_LIMIT=200000 (Claude Code gives the variable priority)'
assert_true 'different environment window calls Claude' test -e "$CLAUDE_CAPTURE"

mkdir -p "$TMP/config/sessions"
printf '%s\n' '{"sessionId":"environment-wins"}' > "$TMP/config/sessions/41.json"
printf '%s\n' '{"sessionId":"tower-wins"}' > "$TMP/config/sessions/42.json"
printf '%s\n' '{"sessionId":"default-window"}' > "$TMP/config/sessions/43.json"
export TOWER_PROJECT_DIR="$PROJECT" CLAUDE_CONFIG_DIR="$TMP/config"
CLAUDE_PID=41 CLAUDE_CODE_AUTO_COMPACT_WINDOW=100000 TOWER_ORCH_CONTEXT_LIMIT=200000 \
  "$ROOT/bin/tower-usage" --note-orchestrator
assert_status 'environment window note succeeds' "$?" 0
CLAUDE_PID=42 TOWER_ORCH_CONTEXT_LIMIT=200000 "$ROOT/bin/tower-usage" --note-orchestrator
assert_status 'tower window note succeeds' "$?" 0
CLAUDE_PID=43 "$ROOT/bin/tower-usage" --note-orchestrator
assert_status 'default window note succeeds' "$?" 0
NOTES="$(git -C "$PROJECT" rev-parse --path-format=absolute --git-common-dir)/tower/root/usage/orchestrator.jsonl"
WINDOWS="$(python3 - "$NOTES" <<'PY'
import json
import sys
with open(sys.argv[1], encoding='utf-8') as stream:
    print('\n'.join(f"{item['session_id']}:{item['compact_window']}" for item in map(json.loads, stream)))
PY
)"
assert_eq 'usage notes effective windows in precedence order' "$WINDOWS" \
  "$(printf 'environment-wins:100000\ntower-wins:200000\ndefault-window:None')"
summary
