#!/usr/bin/env bash
set -uo pipefail

while IFS= read -r line || [ -n "$line" ]; do :; done

[ "${TOWER_ROLE:-}" = orchestrator ] || exit 0

case "${1:-}" in
  pre)
    printf '%s\n' 'Tower orchestrator: in the summary, keep verbatim every owner decision or answer from this conversation that is not yet written to .tower/ files; each card that is in flight, in review or blocked, with its last known state and next action; every question asked of the owner and not yet answered; each background command or watcher that is running and what it waits for; and every temporary permission or exception the owner gave in this conversation.'
    ;;
  post)
    CONTEXT='This tower orchestrator session was just compacted. Before your next action, run steps 1 to 5 of the rehydration ritual in the tower-orchestrator skill again. Step 0 is still valid. Then continue from the summary.'
    if command -v jq >/dev/null 2>&1; then
      ESCAPED="$(printf '%s' "$CONTEXT" | jq -Rs .)"
    else
      CLEANED="$(printf '%s' "$CONTEXT" | tr '\000-\037' ' ')"
      ESCAPED="\"$(printf '%s' "$CLEANED" | sed 's/\\/\\\\/g; s/"/\\"/g')\""
    fi
    printf '{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":%s}}\n' "$ESCAPED"
    ;;
esac

exit 0
