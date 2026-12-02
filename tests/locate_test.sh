#!/usr/bin/env bash
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$ROOT/tests/lib.sh"
. "$ROOT/tests/tower-fixtures.sh"

TMP="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT

MAIN="$TMP/main"
new_repo "$MAIN"
mkdir "$MAIN/.tower"

WT="$TMP/worktree"
git -C "$MAIN" worktree add -q -b feature "$WT"
mkdir "$WT/.tower" "$WT/src"

OUTSIDE="$TMP/outside"
mkdir -p "$OUTSIDE/.tower" "$OUTSIDE/src"
ln -s "$OUTSIDE/src" "$MAIN/link"
mkdir -p "$TMP/links/.tower"
ln -s "$WT/src" "$TMP/links/shortcut"

mkdir "$TMP/fake-bin"
cat > "$TMP/fake-bin/git" <<'EOF'
#!/bin/sh
printf '%s\n' 'fatal: fake git failure' 'hint: second line' >&2
if [ "${LONG_GIT_ERR:-0}" = 1 ]; then
  i=0
  while [ "$i" -lt 16384 ]; do
    printf 'hint: extra detail %05d\n' "$i" >&2
    i=$((i + 1))
  done
fi
exit 1
EOF
chmod +x "$TMP/fake-bin/git"

cat > "$TMP/fake-bin/worktree-fail-git" <<'EOF'
#!/bin/sh
case " $* " in
  *' worktree list --porcelain '*)
    printf '%s\n' 'fatal: fake worktree failure' 'hint: second line' >&2
    exit 1
    ;;
  *) exec "$REAL_GIT" "$@" ;;
esac
EOF
chmod +x "$TMP/fake-bin/worktree-fail-git"
mkdir "$TMP/worktree-fail-bin"
ln -s "$TMP/fake-bin/worktree-fail-git" "$TMP/worktree-fail-bin/git"

cat > "$TMP/fake-bin/long-git" <<'EOF'
#!/bin/sh
case " $* " in
  *' worktree list --porcelain '*)
    "$REAL_GIT" "$@" | sed -n '1,/^$/p'
    i=0
    while [ "$i" -lt 8192 ]; do
      printf 'worktree %s/fake-%05d\n' "$MAIN" "$i"
      i=$((i + 1))
    done
    ;;
  *) exec "$REAL_GIT" "$@" ;;
esac
EOF
chmod +x "$TMP/fake-bin/long-git"
mkdir "$TMP/long-git-bin"
ln -s "$TMP/fake-bin/long-git" "$TMP/long-git-bin/git"
REAL_GIT="$(command -v git)"
export REAL_GIT MAIN

run_locate() {
  local path="$1"
  shift
  LOCATE_OUT="$(PATH="$path" "$ROOT/bin/tower-locate" "$@" 2> "$TMP/locate.stderr")"
  LOCATE_STATUS=$?
  LOCATE_ERR="$(cat "$TMP/locate.stderr")"
}

FAILING_GIT_PATH="$TMP/fake-bin:$PATH"
run_locate "$FAILING_GIT_PATH" --from "$WT/src"
assert_eq 'worktree git failure warns with the first stderr line' "$LOCATE_ERR" "tower-locate: git failed in $WT/src: fatal: fake git failure; worktree mapping skipped"
assert_eq 'guard: failing git keeps the per-branch ancestor resolution' "$LOCATE_OUT" "$WT"$'\n'ancestor
assert_status 'guard: failing git keeps the successful exit status' "$LOCATE_STATUS" 0

run_locate "$FAILING_GIT_PATH" --from "$MAIN"
assert_eq 'main checkout git failure warns when .git is a directory' "$LOCATE_ERR" "tower-locate: git failed in $MAIN: fatal: fake git failure; worktree mapping skipped"

run_locate "$FAILING_GIT_PATH" --from "$TMP/links/shortcut"
assert_eq 'failing git warns when a symlinked start directory is inside a worktree' "$LOCATE_ERR" "tower-locate: git failed in $TMP/links/shortcut: fatal: fake git failure; worktree mapping skipped"

run_locate "$FAILING_GIT_PATH" --from "$WT/src" --quiet
assert_empty 'guard: quiet suppresses the git failure warning' "$LOCATE_ERR"
assert_eq 'guard: quiet keeps the per-branch ancestor resolution' "$LOCATE_OUT" "$WT"$'\n'ancestor
assert_status 'guard: quiet keeps the successful exit status' "$LOCATE_STATUS" 0

run_locate "$FAILING_GIT_PATH" --from "$OUTSIDE/src"
assert_empty 'guard: no git entry produces no warning' "$LOCATE_ERR"
assert_eq 'guard: outside repository resolves its ancestor' "$LOCATE_OUT" "$OUTSIDE"$'\n'ancestor
assert_status 'guard: outside repository exits successfully' "$LOCATE_STATUS" 0

run_locate "$TMP/worktree-fail-bin:$PATH" --from "$WT/src"
assert_eq 'failed worktree list warns with the first stderr line' "$LOCATE_ERR" "tower-locate: git worktree list failed in $WT/src: fatal: fake worktree failure; worktree mapping skipped"
assert_eq 'failed worktree list keeps the per-branch ancestor resolution' "$LOCATE_OUT" "$WT"$'\n'ancestor
assert_status 'failed worktree list keeps the successful exit status' "$LOCATE_STATUS" 0

run_locate "$TMP/worktree-fail-bin:$PATH" --from "$WT/src" --quiet
assert_empty 'quiet suppresses the worktree list warning' "$LOCATE_ERR"
assert_eq 'quiet keeps the per-branch ancestor resolution after worktree list failure' "$LOCATE_OUT" "$WT"$'\n'ancestor
assert_status 'quiet keeps the successful exit status after worktree list failure' "$LOCATE_STATUS" 0

run_locate "$PATH" --from "$WT/src"
assert_eq 'guard: working git reports the per-branch copy' "$LOCATE_ERR" "tower-locate: $WT/.tower is a per-branch copy in a linked worktree (non-sidecar mode) - preferring the main checkout"
assert_eq 'guard: working git maps to the main checkout' "$LOCATE_OUT" "$MAIN"$'\n'worktree
assert_status 'guard: working git exits successfully' "$LOCATE_STATUS" 0

run_locate "$TMP/long-git-bin:$PATH" --from "$WT/src"
assert_status 'long worktree list exits successfully' "$LOCATE_STATUS" 0
assert_eq 'long worktree list keeps the real git result' "$LOCATE_OUT" "$MAIN"$'\n'worktree

export LONG_GIT_ERR=1
run_locate "$FAILING_GIT_PATH" --from "$WT/src"
unset LONG_GIT_ERR
assert_status 'long git error keeps the successful exit status' "$LOCATE_STATUS" 0
assert_eq 'long git error warns with the first stderr line' "$LOCATE_ERR" "tower-locate: git failed in $WT/src: fatal: fake git failure; worktree mapping skipped"

run_locate "$PATH" --from "$MAIN/link"
assert_empty 'guard: working git prints no warning for a symlink that leaves the repository' "$LOCATE_ERR"

summary
