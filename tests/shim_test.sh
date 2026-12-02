#!/usr/bin/env bash
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$ROOT/tests/lib.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
FAKE_HOME="$TMP/home"
mkdir -p "$FAKE_HOME"

for command_path in "$ROOT"/bin/*; do
  [ -f "$command_path" ] || continue
  command_name="${command_path##*/}"
  [ "$command_name" = tower ] && continue
  assert_true "reference names $command_name" grep -Fq -- "$command_name" "$ROOT/docs/REFERENCE.md"
done

make_root() {
  local dir="$1" version="$2"
  mkdir -p "$dir/bin" "$dir/lib" "$dir/.claude-plugin" "$dir/skills/tower-orchestrator"
  printf '{"name":"tower","version":"%s"}' "$version" > "$dir/.claude-plugin/plugin.json"
  cp "$ROOT/lib/tower-semver.sh" "$ROOT/lib/tower-meta.sh" "$dir/lib/"
  cp "$ROOT/bin/tower-version-check" "$dir/bin/"
  printf '#!/usr/bin/env bash\necho "locate from %s"\n' "$version" > "$dir/bin/tower-locate"
  printf '#!/usr/bin/env bash\necho "init %s args:$*"\n' "$version" > "$dir/bin/tower-init"
  printf '#!/usr/bin/env bash\nexit 42\n' > "$dir/bin/tower-watch"
  chmod +x "$dir/bin/"*
}

OLD="$FAKE_HOME/.claude/plugins/cache/tower/tower/0.9.0"
NEW="$FAKE_HOME/.claude/plugins/cache/tower/tower/0.10.0"
DEV="$TMP/checkout"
make_root "$OLD" 0.9.0
make_root "$NEW" 0.10.0
make_root "$DEV" 9.9.9

LIBEXEC="$TMP/libexec"
BINDIR="$TMP/bin"
cp "$ROOT/bin/tower-shim" "$DEV/bin/tower-shim"
cp "$ROOT/bin/tower-bootstrap" "$DEV/bin/tower-bootstrap"
chmod +x "$DEV/bin/tower-shim" "$DEV/bin/tower-bootstrap"
ln -s tower-shim "$DEV/bin/tower"
printf '#!/usr/bin/env bash\nexit 0\n' > "$DEV/bin/tower-fixture-only"
chmod +x "$DEV/bin/tower-fixture-only"
env TOWER_BIN_DIR="$BINDIR" TOWER_LIBEXEC_DIR="$LIBEXEC" HOME="$FAKE_HOME" \
    "$DEV/bin/tower-bootstrap" >/dev/null 2>&1

assert_true "shim copied to libexec" test -x "$LIBEXEC/tower-shim"
assert_true "tower-init linked" test -L "$BINDIR/tower-init"
assert_true "tower-locate linked" test -L "$BINDIR/tower-locate"
assert_true "tower-bootstrap linked" test -L "$BINDIR/tower-bootstrap"
assert_true "a command present only in bin/ gets linked" test -L "$BINDIR/tower-fixture-only"
assert_false "tower-shim is never linked into the bin dir" test -e "$BINDIR/tower-shim" -o -L "$BINDIR/tower-shim"
ROOT_BINDIR="$TMP/root-bin"
ROOT_LIBEXEC="$TMP/root-libexec"
OUT_ROOT_BOOTSTRAP="$(env TOWER_BIN_DIR="$ROOT_BINDIR" TOWER_LIBEXEC_DIR="$ROOT_LIBEXEC" HOME="$FAKE_HOME" "$ROOT/bin/tower-bootstrap" 2>&1)"
LINKED="$(ls "$ROOT_BINDIR" | sort | tr '\n' ' ')"
PRESENT="$(ls "$ROOT/bin" | grep -v '^tower-shim$' | sort | tr '\n' ' ')"
assert_eq "bootstrap links every command in bin/" "$LINKED" "$PRESENT"
assert_false "root bootstrap never links tower-shim" test -e "$ROOT_BINDIR/tower-shim" -o -L "$ROOT_BINDIR/tower-shim"
printf '%s\n' "$OUT_ROOT_BOOTSTRAP" > "$TMP/root-bootstrap.out"
assert_true "bootstrap reports the number of linked commands" grep -Fqx \
  "tower-bootstrap: linked $(printf '%s\n' "$PRESENT" | wc -w | tr -d ' ') commands into $ROOT_BINDIR" "$TMP/root-bootstrap.out"

assert_eq "links point at the shim copy" "$(readlink "$BINDIR/tower-init")" "$LIBEXEC/tower-shim"

env TOWER_BIN_DIR="$BINDIR" TOWER_LIBEXEC_DIR="$LIBEXEC" HOME="$FAKE_HOME" \
    "$DEV/bin/tower-bootstrap" >/dev/null 2>&1
assert_status "bootstrap is idempotent" "$?" "0"

run_link() {
  local cmd="$1"; shift
  env HOME="$FAKE_HOME" TOWER_NO_VERSION_CHECK=1 "$@" "$BINDIR/$cmd" 2>&1
}

assert_eq "registry-free resolution picks the highest cache version" \
  "$(run_link tower-locate)" "locate from 0.10.0"

REG="$FAKE_HOME/.claude/plugins/installed_plugins.json"
mkdir -p "$(dirname "$REG")"
printf '{"version":2,"plugins":{"tower@tower":[{"installPath":"%s","version":"0.9.0"}]}}\n' "$OLD" > "$REG"
if command -v jq >/dev/null 2>&1; then
  assert_eq "registry wins over the cache glob" "$(run_link tower-locate)" "locate from 0.9.0"
fi

NOJQ="$TMP/nojq"
mkdir -p "$NOJQ"
for TOOL in bash basename dirname tail ls tr sort readlink sed; do
  TOOLPATH="$(type -P "$TOOL" 2>/dev/null)"
  [ -n "$TOOLPATH" ] && ln -sf "$TOOLPATH" "$NOJQ/$TOOL"
done
assert_eq "registry present but jq unavailable still falls through to the cache glob" \
  "$(run_link tower-locate env PATH="$NOJQ")" "locate from 0.10.0"

printf '{"version":2,"plugins":{"tower@tower":[{"installPath":"%s/gone","version":"0.9.0"}]}}\n' "$OLD" > "$REG"
assert_eq "dead registry path falls through to the cache glob" \
  "$(run_link tower-locate)" "locate from 0.10.0"

assert_eq "TOWER_ROOT overrides everything" \
  "$(run_link tower-locate env TOWER_ROOT="$DEV")" "locate from 9.9.9"

assert_eq "arguments reach the target" \
  "$(env HOME="$FAKE_HOME" TOWER_NO_VERSION_CHECK=1 TOWER_ROOT="$DEV" "$BINDIR/tower-init" a b 2>&1)" \
  "init 9.9.9 args:a b"

env HOME="$FAKE_HOME" TOWER_NO_VERSION_CHECK=1 TOWER_ROOT="$DEV" "$BINDIR/tower-watch" >/dev/null 2>&1
assert_status "exit status is preserved" "$?" "42"

OUT_ROOT_FILE="$(env HOME="$TMP/empty" TOWER_NO_VERSION_CHECK=1 "$BINDIR/tower-init" 2>&1)"
assert_status "bootstrap's recorded root resolves even when HOME points elsewhere" \
  "$(env HOME="$TMP/empty" TOWER_NO_VERSION_CHECK=1 "$BINDIR/tower-init" >/dev/null 2>&1; echo $?)" "0"
assert_eq "the recorded checkout root ran the command, not a plugin cache" "$OUT_ROOT_FILE" "init 9.9.9 args:"

OUT_NO_HOME="$(bash -c 'unset HOME; export TOWER_NO_VERSION_CHECK=1; exec "$1"' _ "$BINDIR/tower-init" 2>&1)"
STATUS_NO_HOME="$?"
assert_status "unset HOME still resolves through the recorded root file" "$STATUS_NO_HOME" "0"
assert_eq "unset HOME produces no unbound variable leakage" \
  "$(printf '%s' "$OUT_NO_HOME" | grep -c 'unbound variable')" "0"

NOT_TOWER="$TMP/nottower"
mkdir -p "$NOT_TOWER/bin"
printf '#!/usr/bin/env bash\necho wrong\n' > "$NOT_TOWER/bin/tower-locate"
chmod +x "$NOT_TOWER/bin/tower-locate"
OUT_NOT_TOWER="$(env HOME="$TMP/empty" TOWER_NO_VERSION_CHECK=1 TOWER_ROOT="$NOT_TOWER" "$BINDIR/tower-locate" 2>/dev/null)"
assert_eq "a directory without skills is not a tower root - falls through instead of using it" \
  "$OUT_NOT_TOWER" "locate from 9.9.9"

ISOLATED="$TMP/isolated"
mkdir -p "$ISOLATED"
cp "$ROOT/bin/tower-shim" "$ISOLATED/tower-init"
chmod +x "$ISOLATED/tower-init"
OUT_ISOLATED="$(env HOME="$TMP/empty" TOWER_NO_VERSION_CHECK=1 "$ISOLATED/tower-init" 2>&1)"
STATUS_ISOLATED="$?"
assert_status "a bare shim copy with no root file and no plugin still exits 127" "$STATUS_ISOLATED" "127"
assert_eq "the failure message does not tell the user to re-run bootstrap" \
  "$(printf '%s' "$OUT_ISOLATED" | grep -c 'run tower-bootstrap again')" "0"
assert_eq "the failure message names TOWER_ROOT as the fallback" \
  "$(printf '%s' "$OUT_ISOLATED" | grep -c 'TOWER_ROOT')" "1"

STALE="$TMP/staleroot"
mkdir -p "$STALE/bin" "$STALE/libexec"
cp "$ROOT/bin/tower-shim" "$STALE/libexec/tower-shim"
ln -sfn "$STALE/libexec/tower-shim" "$STALE/bin/tower-init"
printf '%s\n' "$TMP/deleted-checkout" > "$STALE/libexec/tower-root"
OUT_STALE="$(env HOME="$TMP/empty" TOWER_NO_VERSION_CHECK=1 "$STALE/bin/tower-init" 2>&1)"
STATUS_STALE="$?"
assert_status "a root file pointing at a deleted checkout falls through, not accepted" "$STATUS_STALE" "127"
assert_eq "the deleted-checkout case gets the corrected failure message" \
  "$(printf '%s' "$OUT_STALE" | grep -c 'install the tower plugin, or set TOWER_ROOT')" "1"

SPACE_HOME="$TMP/space-home"
mkdir -p "$SPACE_HOME"
SPACE_DEV="$TMP/my checkout"
make_root "$SPACE_DEV" 9.9.9
cp "$ROOT/bin/tower-shim" "$SPACE_DEV/bin/tower-shim"
cp "$ROOT/bin/tower-bootstrap" "$SPACE_DEV/bin/tower-bootstrap"
chmod +x "$SPACE_DEV/bin/tower-shim" "$SPACE_DEV/bin/tower-bootstrap"
SPACE_LIBEXEC="$TMP/space-libexec"
SPACE_BINDIR="$TMP/space-bin"
env TOWER_BIN_DIR="$SPACE_BINDIR" TOWER_LIBEXEC_DIR="$SPACE_LIBEXEC" HOME="$SPACE_HOME" \
    "$SPACE_DEV/bin/tower-bootstrap" >/dev/null 2>&1
OUT_SPACE="$(env HOME="$SPACE_HOME" TOWER_NO_VERSION_CHECK=1 "$SPACE_BINDIR/tower-init" 2>&1)"
STATUS_SPACE="$?"
assert_status "a checkout path containing a space still resolves, not 127" "$STATUS_SPACE" "0"
assert_eq "the space-containing checkout actually ran the command" "$OUT_SPACE" "init 9.9.9 args:"

REMOTE="$TMP/remote"
git init -q "$REMOTE"
git -C "$REMOTE" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$REMOTE" tag v99.0.0
CACHE="$TMP/shimcache"
env HOME="$FAKE_HOME" TOWER_ROOT="$DEV" TOWER_VERSION_REMOTE="$REMOTE" TOWER_CACHE_DIR="$CACHE" \
    "$DEV/bin/tower-version-check" >/dev/null 2>&1
OUT="$(env HOME="$FAKE_HOME" TOWER_ROOT="$DEV" TOWER_VERSION_REMOTE="$REMOTE" TOWER_CACHE_DIR="$CACHE" \
        "$BINDIR/tower-locate" 2>&1)"
assert_eq "shim prints the notice on stderr before running" \
  "$(printf '%s' "$OUT" | grep -c '99\.0\.0 available')" "1"
assert_eq "target stdout is unpolluted" \
  "$(env HOME="$FAKE_HOME" TOWER_ROOT="$DEV" TOWER_VERSION_REMOTE="$REMOTE" TOWER_CACHE_DIR="$CACHE" \
       "$BINDIR/tower-locate" 2>/dev/null)" "locate from 9.9.9"

PLUGIN_HOME="$TMP/plugin-home"
mkdir -p "$PLUGIN_HOME"
PLUGIN_ROOT="$PLUGIN_HOME/.claude/plugins/cache/tower/tower/0.3.0"
make_root "$PLUGIN_ROOT" 0.3.0
cp "$ROOT/bin/tower-shim" "$PLUGIN_ROOT/bin/tower-shim"
cp "$ROOT/bin/tower-bootstrap" "$PLUGIN_ROOT/bin/tower-bootstrap"
chmod +x "$PLUGIN_ROOT/bin/tower-shim" "$PLUGIN_ROOT/bin/tower-bootstrap"
PLUGIN_LIBEXEC="$TMP/plugin-libexec"
PLUGIN_BINDIR="$TMP/plugin-bin"
OUT_PLUGIN_BOOTSTRAP="$(env TOWER_BIN_DIR="$PLUGIN_BINDIR" TOWER_LIBEXEC_DIR="$PLUGIN_LIBEXEC" HOME="$PLUGIN_HOME" \
    "$PLUGIN_ROOT/bin/tower-bootstrap" 2>&1)"
assert_true "bootstrap from a plugin cache path writes no tower-root" \
  test ! -e "$PLUGIN_LIBEXEC/tower-root"
assert_eq "bootstrap from a plugin cache path with no prior tower-root says so in its output" \
  "$(printf '%s' "$OUT_PLUGIN_BOOTSTRAP" | grep -c 'not recording tower-root')" "1"
assert_eq "bootstrap from a plugin cache path with no prior tower-root does not claim a removal" \
  "$(printf '%s' "$OUT_PLUGIN_BOOTSTRAP" | grep -c 'removed the stale tower-root')" "0"

STALE_LIBEXEC="$TMP/stale-libexec"
mkdir -p "$STALE_LIBEXEC"
printf '%s\n' "$TMP/some-old-checkout" > "$STALE_LIBEXEC/tower-root"
OUT_STALE_REMOVED="$(env TOWER_BIN_DIR="$TMP/stale-bin" TOWER_LIBEXEC_DIR="$STALE_LIBEXEC" HOME="$PLUGIN_HOME" \
    "$PLUGIN_ROOT/bin/tower-bootstrap" 2>&1)"
assert_true "bootstrap from a plugin cache path removes a stale tower-root left by an earlier clone-route bootstrap" \
  test ! -e "$STALE_LIBEXEC/tower-root"
assert_eq "removing a stale tower-root gets its own message" \
  "$(printf '%s' "$OUT_STALE_REMOVED" | grep -c 'removed the stale tower-root')" "1"
assert_eq "removing a stale tower-root does not also print the no-prior-file message" \
  "$(printf '%s' "$OUT_STALE_REMOVED" | grep -c 'not recording tower-root')" "0"
assert_eq "the two tower-root outcomes are worded differently" \
  "$([ "$OUT_PLUGIN_BOOTSTRAP" != "$OUT_STALE_REMOVED" ] && echo yes || echo no)" "yes"

IMMUTABLE_LIBEXEC="$TMP/immutable-libexec"
mkdir -p "$IMMUTABLE_LIBEXEC"
printf '%s\n' "$TMP/some-old-checkout" > "$IMMUTABLE_LIBEXEC/tower-root"
if command -v chflags >/dev/null 2>&1 && chflags uchg "$IMMUTABLE_LIBEXEC/tower-root" 2>/dev/null; then
  IMMUTABLE_BINDIR="$TMP/immutable-bin"
  OUT_IMMUTABLE="$(env TOWER_BIN_DIR="$IMMUTABLE_BINDIR" TOWER_LIBEXEC_DIR="$IMMUTABLE_LIBEXEC" HOME="$PLUGIN_HOME" \
      "$PLUGIN_ROOT/bin/tower-bootstrap" 2>&1)"
  STATUS_IMMUTABLE="$?"
  chflags nouchg "$IMMUTABLE_LIBEXEC/tower-root" 2>/dev/null || true
  assert_status "a stale tower-root that cannot be deleted does not abort the bootstrap" "$STATUS_IMMUTABLE" "0"
  assert_true "the shim still gets installed when the stale tower-root cannot be deleted" \
    test -x "$IMMUTABLE_LIBEXEC/tower-shim"
  assert_true "commands still get linked when the stale tower-root cannot be deleted" \
    test -L "$IMMUTABLE_BINDIR/tower-init"
else
  chflags nouchg "$IMMUTABLE_LIBEXEC/tower-root" 2>/dev/null || true
  echo "  SKIP: chflags unavailable, cannot construct a permission failure on the tower-root removal here" >&2
fi

cp "$ROOT/bin/tower-shim" "$ISOLATED/tower-doctor"
cp "$ROOT/bin/tower-doctor" "$DEV/bin/tower-doctor"
cp "$ROOT/lib/tower-doctor.sh" "$DEV/lib/tower-doctor.sh"
cp "$ROOT/bin/tower-locate" "$DEV/bin/tower-locate"
chmod +x "$ISOLATED/tower-doctor" "$DEV/bin/tower-doctor"
mkdir -p "$TMP/doctor-project/.tower/tasks"
git init -q "$TMP/doctor-project"
printf '#!/usr/bin/env bash\ntouch "%s"\n' "$TMP/notice-invoked" > "$DEV/bin/tower-version-check"
env HOME="$FAKE_HOME" TOWER_ROOT="$DEV" "$ISOLATED/tower-doctor" --from "$TMP/doctor-project" > "$TMP/doctor.out" 2>&1
assert_status 'doctor runs through resolver shim' "$?" 0
assert_true 'shim doctor reaches real diagnostic command' grep -q 'no issues found' "$TMP/doctor.out"
assert_false 'doctor does not trigger background update side effects' test -e "$TMP/notice-invoked"

assert_true 'tower entry point linked by bootstrap' test -L "$BINDIR/tower"
OUT="$(env HOME="$FAKE_HOME" TOWER_NO_VERSION_CHECK=1 TOWER_ROOT="$NEW" "$BINDIR/tower" init --sidecar 2>&1)"
assert_status 'tower subcommand runs through the installed resolver' "$?" 0
assert_eq 'tower subcommand forwards flags' "$OUT" 'init 0.10.0 args:--sidecar'
OUT="$(env HOME="$FAKE_HOME" TOWER_NO_VERSION_CHECK=1 "$BINDIR/tower" locate 2>&1)"
assert_eq 'tower subcommands resolve the newest plugin without relinking' "$OUT" 'locate from 0.10.0'
env HOME="$FAKE_HOME" TOWER_NO_VERSION_CHECK=1 TOWER_ROOT="$NEW" "$BINDIR/tower" watch >/dev/null 2>&1
assert_status 'tower subcommand preserves failure status' "$?" 42
printf '#!/usr/bin/env bash\nprintf "<%%s>\\n" "$@"\n' > "$NEW/bin/tower-future"
chmod +x "$NEW/bin/tower-future"
OUT="$(env HOME="$FAKE_HOME" TOWER_NO_VERSION_CHECK=1 TOWER_ROOT="$NEW" "$BINDIR/tower" future 'two words' '' '*')"
assert_eq 'new commands work without bootstrap and preserve argument boundaries' "$OUT" "<two words>
<>
<*>"
OUT="$(env HOME="$FAKE_HOME" TOWER_ROOT="$NEW" "$BINDIR/tower" --help 2>&1)"
assert_status 'tower help succeeds' "$?" 0
assert_true 'tower help lists available subcommands' grep -q 'future' <<< "$OUT"
for INVALID in missing ../init shim; do
  env HOME="$FAKE_HOME" TOWER_ROOT="$NEW" "$BINDIR/tower" "$INVALID" >/dev/null 2>&1
  assert_status "tower rejects $INVALID" "$?" 127
done
env HOME="$FAKE_HOME" TOWER_ROOT="$DEV" "$BINDIR/tower" doctor --from "$TMP/doctor-project" > "$TMP/doctor.out" 2>&1
assert_status 'tower doctor runs through resolver' "$?" 0
assert_false 'tower doctor skips version notice side effects' test -e "$TMP/notice-invoked"
env HOME="$TMP/empty" TOWER_NO_VERSION_CHECK=1 "$ROOT/bin/tower" ui --help > "$TMP/ui-help.out" 2>&1
assert_status 'checkout tower entry point supports ui' "$?" 0
assert_true 'tower ui forwards help to the dashboard command' grep -q 'Review, approve, and dispatch' "$TMP/ui-help.out"
env HOME="$FAKE_HOME" TOWER_ROOT="$DEV" TOWER_BIN_DIR="$TMP/nested-bin" TOWER_LIBEXEC_DIR="$TMP/nested-libexec" "$BINDIR/tower" bootstrap >/dev/null 2>&1
assert_status 'tower bootstrap registers commands' "$?" 0
assert_true 'tower bootstrap includes the unified entry point' test -L "$TMP/nested-bin/tower"

summary
