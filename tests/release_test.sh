#!/usr/bin/env bash
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$ROOT/tests/lib.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

new_repo() {
  local dir="$1"
  rm -rf "$dir"
  mkdir -p "$dir/.claude-plugin" "$dir/lib" "$dir/scripts"
  cp "$ROOT/lib/tower-semver.sh" "$ROOT/lib/tower-meta.sh" "$dir/lib/"
  cp "$ROOT/scripts/tower-release" "$dir/scripts/"
  chmod +x "$dir/scripts/tower-release"
  printf '{\n  "name": "tower",\n  "version": "0.1.0"\n}\n' > "$dir/.claude-plugin/plugin.json"
  printf '# Changelog\n\n## Unreleased\n\n- Something shipped.\n\n' > "$dir/CHANGELOG.md"
  git init -q "$dir"
  git -C "$dir" config user.email t@t
  git -C "$dir" config user.name t
  git -C "$dir" add -A
  git -C "$dir" commit -q -m init
}

add_index_fixture() {
  local dir="$1"
  mkdir -p "$dir/docs" "$dir/protocol.d" "$dir/reference.d"
  printf '# Protocol\n\nExisting protocol.\n\n## Protocol version\n\nVersion details.\n' > "$dir/PROTOCOL.md"
  printf '# Reference\n\nExisting reference.\n\n## Core ideas\n\nCore details.\n' > "$dir/docs/REFERENCE.md"
  : > "$dir/protocol.d/.gitkeep"
  : > "$dir/reference.d/.gitkeep"
}

R="$TMP/repo"
ORIGIN="$TMP/origin.git"

new_tag_repo() {
  local dir="$1" version="$2"
  rm -rf "$dir" "$ORIGIN"
  git init -q --bare "$ORIGIN"
  mkdir -p "$dir/.claude-plugin" "$dir/lib" "$dir/scripts"
  cp "$ROOT/lib/tower-semver.sh" "$ROOT/lib/tower-meta.sh" "$dir/lib/"
  cp "$ROOT/scripts/tower-release" "$dir/scripts/"
  chmod +x "$dir/scripts/tower-release"
  printf '{\n  "name": "tower",\n  "version": "%s"\n}\n' "$version" > "$dir/.claude-plugin/plugin.json"
  printf '# Changelog\n\n## Unreleased\n\n- Something shipped.\n\n' > "$dir/CHANGELOG.md"
  git init -q "$dir"
  git -C "$dir" symbolic-ref HEAD refs/heads/main
  git -C "$dir" config user.email t@t
  git -C "$dir" config user.name t
  git -C "$dir" remote add origin "$ORIGIN"
  git -C "$dir" add -A
  git -C "$dir" commit -q -m "version $version"
  git -C "$dir" push -q origin main
}

new_tag_repo_no_push() {
  local dir="$1" version="$2"
  rm -rf "$dir" "$ORIGIN"
  git init -q --bare "$ORIGIN"
  mkdir -p "$dir/.claude-plugin" "$dir/lib" "$dir/scripts"
  cp "$ROOT/lib/tower-semver.sh" "$ROOT/lib/tower-meta.sh" "$dir/lib/"
  cp "$ROOT/scripts/tower-release" "$dir/scripts/"
  chmod +x "$dir/scripts/tower-release"
  printf '{\n  "name": "tower",\n  "version": "%s"\n}\n' "$version" > "$dir/.claude-plugin/plugin.json"
  printf '# Changelog\n\n## Unreleased\n\n- Something shipped.\n\n' > "$dir/CHANGELOG.md"
  git init -q "$dir"
  git -C "$dir" symbolic-ref HEAD refs/heads/main
  git -C "$dir" config user.email t@t
  git -C "$dir" config user.name t
  git -C "$dir" remote add origin "$ORIGIN"
  git -C "$dir" add -A
  git -C "$dir" commit -q -m "version $version"
}

new_repo "$R"
"$R/scripts/tower-release" 0.0.9 >/dev/null 2>&1
assert_status "refuses a version that is not newer" "$?" "1"

new_repo "$R"
"$R/scripts/tower-release" 0.1.0 >/dev/null 2>&1
assert_status "refuses the same version" "$?" "1"

new_repo "$R"
"$R/scripts/tower-release" nonsense >/dev/null 2>&1
assert_status "refuses a malformed version" "$?" "1"

new_repo "$R"
printf 'dirt\n' > "$R/dirty.txt"
git -C "$R" add dirty.txt
"$R/scripts/tower-release" 0.2.0 >/dev/null 2>&1
assert_status "refuses a dirty tree with a staged change" "$?" "1"

new_repo "$R"
printf 'dirt\n' >> "$R/CHANGELOG.md"
"$R/scripts/tower-release" 0.2.0 >/dev/null 2>&1
assert_status "refuses a dirty tree with an unstaged change" "$?" "1"

new_repo "$R"
git -C "$R" tag v0.2.0
"$R/scripts/tower-release" 0.2.0 >/dev/null 2>&1
assert_status "refuses an existing tag" "$?" "1"

new_repo "$R"
printf '# Changelog\n\n## Unreleased\n\n## v0.1.0 — 2026-01-01\n\n- First.\n' > "$R/CHANGELOG.md"
git -C "$R" add -A
git -C "$R" commit -q -m changelog
"$R/scripts/tower-release" 0.2.0 >/dev/null 2>&1
assert_status "refuses an empty Unreleased section" "$?" "1"

new_repo "$R"
printf '# Changelog\n\n## Unreleased\n\n- First unreleased.\n\n## Unreleased\n\n- Second unreleased.\n' > "$R/CHANGELOG.md"
git -C "$R" add -A
git -C "$R" commit -q -m "duplicate unreleased heading"
"$R/scripts/tower-release" 0.2.0 >/dev/null 2>&1
assert_status "refuses a changelog with more than one Unreleased heading" "$?" "1"

new_repo "$R"
printf '# Changelog\n\n## v0.1.0 — 2026-01-01\n\n- First.\n' > "$R/CHANGELOG.md"
git -C "$R" add -A
git -C "$R" commit -q -m "changelog with zero Unreleased headings"
OUT="$("$R/scripts/tower-release" 0.2.0 2>&1)"
assert_status "refuses a changelog with zero Unreleased headings" "$?" "1"
assert_eq "the zero-heading refusal names itself instead of dying silently" \
  "$(printf '%s' "$OUT" | grep -c "tower-release: CHANGELOG.md has 0 '## Unreleased' headings")" "1"

new_repo "$R"
printf '{\n  "name": "tower",\n  "version": "0.1.0",\n  "engines": {\n    "version": "0a1a0"\n  }\n}\n' > "$R/.claude-plugin/plugin.json"
git -C "$R" add -A
git -C "$R" commit -q -m "nested version key with an unrelated value"
"$R/scripts/tower-release" 0.2.0 >/dev/null 2>&1
assert_status "happy path succeeds with a differently-valued nested version key" "$?" "0"
assert_eq "top-level version bumped despite the nested key" "$(. "$ROOT/lib/tower-meta.sh"; tower_version "$R")" "0.2.0"
assert_eq "differently-valued nested version key left untouched" "$(grep -c '\"version\": \"0a1a0\"' "$R/.claude-plugin/plugin.json")" "1"

new_repo "$R"
printf '{\n  "name": "tower",\n  "version": "0.1.0",\n  "engines": {\n    "version": "0.1.0"\n  }\n}\n' > "$R/.claude-plugin/plugin.json"
git -C "$R" add -A
git -C "$R" commit -q -m "nested version key with the same value"
"$R/scripts/tower-release" 0.2.0 >/dev/null 2>&1
assert_status "happy path succeeds with a same-valued nested version key" "$?" "0"
assert_eq "top-level version bumped, not the nested one" "$(. "$ROOT/lib/tower-meta.sh"; tower_version "$R")" "0.2.0"
assert_eq "exactly one line reads the new version" "$(grep -c '\"version\": \"0.2.0\"' "$R/.claude-plugin/plugin.json")" "1"
assert_eq "the same-valued nested key still reads the old version" "$(grep -c '\"version\": \"0.1.0\"' "$R/.claude-plugin/plugin.json")" "1"

new_repo "$R"
printf '{\n  "name": "tower",\n  "version":\n    "0.1.0"\n}\n' > "$R/.claude-plugin/plugin.json"
git -C "$R" add -A
git -C "$R" commit -q -m "version split across lines"
BEFORE_LOG="$(git -C "$R" log --format=%H)"
"$R/scripts/tower-release" 0.2.0 >/dev/null 2>&1
assert_status "refuses when the manifest rewrite does not take" "$?" "1"
assert_eq "no commit was made" "$(git -C "$R" log --format=%H)" "$BEFORE_LOG"
assert_eq "no tag was created" "$(git -C "$R" tag --list v0.2.0)" ""

new_repo "$R"
OUT="$("$R/scripts/tower-release" 0.2.0 2>&1)"
assert_status "phase 1 happy path succeeds" "$?" "0"
assert_eq "manifest bumped" "$(. "$ROOT/lib/tower-meta.sh"; tower_version "$R")" "0.2.0"
assert_eq "phase 1 creates no tag" "$(git -C "$R" tag --list v0.2.0)" ""
assert_eq "phase 1 switches to the release branch" "$(git -C "$R" symbolic-ref --short -q HEAD)" "release-v0.2.0"
assert_eq "release heading written" "$(grep -c '^## v0\.2\.0 — [0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}$' "$R/CHANGELOG.md")" "1"
assert_eq "fresh Unreleased inserted" "$(grep -c '^## Unreleased$' "$R/CHANGELOG.md")" "1"
assert_eq "entry kept under the release heading" "$(grep -c 'Something shipped' "$R/CHANGELOG.md")" "1"
assert_eq "tree is clean after the commit" "$(git -C "$R" status --porcelain | wc -l | tr -d ' ')" "0"
assert_eq "push of the branch is suggested, not run" "$(printf '%s' "$OUT" | grep -c 'git push')" "1"
assert_eq "nothing was pushed" "$(git -C "$R" remote | wc -l | tr -d ' ')" "0"
assert_eq "next step names the publish command" "$(printf '%s' "$OUT" | grep -c 'tower-release --tag 0.2.0')" "1"

new_repo "$R"
printf '\n## v0.0.9 — 2026-01-01\n\n- Old.\n' >> "$R/CHANGELOG.md"
mkdir -p "$R/changelog.d"
printf '%s\n' '- From T031.' '  continued line.' '' > "$R/changelog.d/T031.md"
printf '%s\n' '- From T030.' > "$R/changelog.d/T030.md"
: > "$R/changelog.d/.gitkeep"
git -C "$R" add -A
git -C "$R" commit -q -m "two fragments and placeholder"
install_mktemp_logger "$TMP/release-mktemp-bin" "$TMP/release-mktemp.log"
OUT="$(PATH="$TMP/release-mktemp-bin:$PATH" "$R/scripts/tower-release" 0.7.0 2>&1)"
assert_status "a release with two tracked fragments succeeds" "$?" "0"
assert_true "a release that folds fragments creates temp files" test -s "$TMP/release-mktemp.log"
assert_empty "a release that folds fragments leaves no temp files behind" "$(while IFS= read -r path; do [ ! -e "$path" ] || printf '%s\n' "$path"; done < "$TMP/release-mktemp.log")"
SECTION="$(awk '/^## v0.7.0 — /{f=1;next} /^## /{f=0} f' "$R/CHANGELOG.md")"
EXPECTED="$(printf '\n- Something shipped.\n\n- From T030.\n\n- From T031.\n  continued line.')"
assert_eq "the version section keeps Unreleased entries before sorted fragments" "$SECTION" "$EXPECTED"
assert_eq "the old version follows one blank line after fragments" \
  "$(awk '/continued line\./{getline; if ($0 == "") {getline; print}}' "$R/CHANGELOG.md")" "## v0.0.9 — 2026-01-01"
assert_eq "folded fragments are absent from the working tree" \
  "$(find "$R/changelog.d" -name '*.md' -print)" ""
assert_eq "folded fragments are absent from the release commit" \
  "$(git -C "$R" ls-tree -r --name-only HEAD -- changelog.d/ | grep '\.md$')" ""
assert_eq "the placeholder remains tracked" \
  "$(git -C "$R" ls-files -- changelog.d/.gitkeep)" "changelog.d/.gitkeep"
assert_eq "the release commit deletes both fragments" \
  "$(git -C "$R" diff --name-status HEAD~1 HEAD -- changelog.d/ | grep '^D')" \
  "$(printf 'D\tchangelog.d/T030.md\nD\tchangelog.d/T031.md')"
assert_eq "the tree is clean after folding fragments" "$(git -C "$R" status --porcelain)" ""

new_repo "$R"
printf '# Changelog\n\n## Unreleased\n\n' > "$R/CHANGELOG.md"
mkdir -p "$R/changelog.d"
printf '%s\n' '- Fragment only.' > "$R/changelog.d/T030.md"
git -C "$R" add -A
git -C "$R" commit -q -m "fragment without Unreleased content"
"$R/scripts/tower-release" 0.7.0 >/dev/null 2>&1
assert_status "a fragment alone permits a release" "$?" "0"
assert_eq "a fragment alone lands under the version heading" \
  "$(awk '/^## v0.7.0 — /{getline; getline; print}' "$R/CHANGELOG.md")" "- Fragment only."

new_repo "$R"
printf '# Changelog\n\n## Unreleased\n\n' > "$R/CHANGELOG.md"
mkdir -p "$R/changelog.d"
printf '  \n\t\n' > "$R/changelog.d/T030.md"
git -C "$R" add -A
git -C "$R" commit -q -m "whitespace-only fragment"
BEFORE_LOG="$(git -C "$R" rev-parse HEAD)"
install_mktemp_logger "$TMP/refused-release-mktemp-bin" "$TMP/refused-release-mktemp.log"
OUT="$(PATH="$TMP/refused-release-mktemp-bin:$PATH" "$R/scripts/tower-release" 0.7.0 2>&1)"
assert_status "a whitespace-only fragment cannot permit an empty release" "$?" "1"
assert_true "a refused release creates temp files" test -s "$TMP/refused-release-mktemp.log"
assert_empty "a refused release leaves no temp files behind" "$(while IFS= read -r path; do [ ! -e "$path" ] || printf '%s\n' "$path"; done < "$TMP/refused-release-mktemp.log")"
assert_eq "an empty release refusal names both empty sources" \
  "$(printf '%s' "$OUT" | grep -c "tower-release: CHANGELOG.md has nothing under '## Unreleased' and no changelog.d/, protocol.d/ or reference.d/ fragment has an entry")" "1"
assert_eq "a refused empty release makes no commit" "$(git -C "$R" rev-parse HEAD)" "$BEFORE_LOG"
assert_eq "a refused empty release keeps the old manifest version" \
  "$(. "$ROOT/lib/tower-meta.sh"; tower_version "$R")" "0.1.0"

new_repo "$R"
mkdir -p "$R/changelog.d"
printf '%s\n' '- Untracked entry.' > "$R/changelog.d/T040.md"
"$R/scripts/tower-release" 0.7.0 >/dev/null 2>&1
assert_status "an untracked fragment does not prevent a release" "$?" "0"
assert_eq "an untracked fragment is not folded" \
  "$(grep -c 'Untracked entry' "$R/CHANGELOG.md")" "0"
assert_eq "an untracked fragment stays in the working tree" \
  "$(cat "$R/changelog.d/T040.md")" "- Untracked entry."
assert_eq "an untracked fragment stays outside the release commit" \
  "$(git -C "$R" ls-tree -r --name-only HEAD -- changelog.d/T040.md)" ""

new_repo "$R"
add_index_fixture "$R"
printf '\n## Protocol T9\n\nNinth.\n  \n' > "$R/protocol.d/T9.md"
printf '## Protocol T10\nTenth.\n' > "$R/protocol.d/T10.md"
printf '\n## Reference T9\nNinth.\n\n' > "$R/reference.d/T9.md"
printf '## Reference T10\nTenth.\n' > "$R/reference.d/T10.md"
git -C "$R" add -A
git -C "$R" commit -q -m "index fragments"
OUT="$("$R/scripts/tower-release" 0.7.0 2>&1)"
assert_status "release folds both index fragment sets" "$?" "0"
assert_eq "complete protocol keeps sorted fragments and exact spacing" "$(cat "$R/PROTOCOL.md")" \
  "$(printf '# Protocol\n\nExisting protocol.\n\n## Protocol T10\nTenth.\n\n## Protocol T9\n\nNinth.\n\n## Protocol version\n\nVersion details.\n')"
assert_eq "complete reference keeps sorted fragments and exact spacing" "$(cat "$R/docs/REFERENCE.md")" \
  "$(printf '# Reference\n\nExisting reference.\n\n## Reference T10\nTenth.\n\n## Reference T9\nNinth.\n\n## Core ideas\n\nCore details.\n')"
assert_empty "folded index fragments leave the working tree" \
  "$(find "$R/protocol.d" "$R/reference.d" -name '*.md' -print)"
assert_empty "folded index fragments leave HEAD" \
  "$(git -C "$R" ls-tree -r --name-only HEAD -- protocol.d/ reference.d/ | grep '\.md$')"
assert_eq "release commit deletes exactly the folded index fragments" \
  "$(git -C "$R" diff --name-status HEAD~1 HEAD -- protocol.d/ reference.d/ | grep '^D')" \
  "$(printf 'D\tprotocol.d/T10.md\nD\tprotocol.d/T9.md\nD\treference.d/T10.md\nD\treference.d/T9.md')"
assert_eq "both index placeholders remain tracked" \
  "$(git -C "$R" ls-files -- protocol.d/.gitkeep reference.d/.gitkeep)" \
  "$(printf 'protocol.d/.gitkeep\nreference.d/.gitkeep')"
assert_empty "index folding leaves a clean tree" "$(git -C "$R" status --porcelain)"
assert_eq "release output states the review duty before push" \
  "$(printf '%s\n' "$OUT" | awk '/read the folded PROTOCOL.md and docs\/REFERENCE.md text/{d=NR} /git push/{p=NR} END{print (d < p && d > 0)}')" "1"

new_repo "$R"
add_index_fixture "$R"
printf '## Tracked protocol\n' > "$R/protocol.d/T9.md"
printf ' \n' > "$R/reference.d/T9.md"
git -C "$R" add -A
git -C "$R" commit -q -m "index fixture"
printf '## Untracked protocol\n' > "$R/protocol.d/T40.md"
"$R/scripts/tower-release" 0.7.0 >/dev/null 2>&1
assert_status "untracked protocol fragment permits a normal release" "$?" "0"
assert_eq "untracked protocol fragment does not enter the document" \
  "$(cat "$R/PROTOCOL.md")" "$(printf '# Protocol\n\nExisting protocol.\n\n## Tracked protocol\n\n## Protocol version\n\nVersion details.\n')"
assert_empty "blank tracked reference fragment is deleted" "$(git -C "$R" ls-files -- reference.d/T9.md)"
assert_eq "blank reference fragment does not rewrite the document" "$(cat "$R/docs/REFERENCE.md")" \
  "$(printf '# Reference\n\nExisting reference.\n\n## Core ideas\n\nCore details.\n')"
assert_eq "untracked protocol fragment stays outside the commit" \
  "$(git -C "$R" ls-tree -r --name-only HEAD -- protocol.d/T40.md)" ""
assert_eq "untracked protocol fragment stays in the working tree" "$(cat "$R/protocol.d/T40.md")" "## Untracked protocol"

new_repo "$R"
add_index_fixture "$R"
printf '# Changelog\n\n## Unreleased\n\n' > "$R/CHANGELOG.md"
printf ' \n\t\n' > "$R/protocol.d/T9.md"
git -C "$R" add -A
git -C "$R" commit -q -m "blank protocol fragment"
BEFORE_LOG="$(git -C "$R" rev-parse HEAD)"
OUT="$("$R/scripts/tower-release" 0.7.0 2>&1)"
assert_status "blank protocol fragment cannot permit an empty release" "$?" "1"
assert_eq "empty refusal names protocol fragments" "$(printf '%s' "$OUT" | grep -c 'protocol.d/')" "1"
assert_eq "blank protocol refusal makes no commit" "$(git -C "$R" rev-parse HEAD)" "$BEFORE_LOG"
assert_eq "blank protocol refusal keeps the manifest" \
  "$(. "$ROOT/lib/tower-meta.sh"; tower_version "$R")" "0.1.0"

new_repo "$R"
add_index_fixture "$R"
printf '# Changelog\n\n## Unreleased\n\n' > "$R/CHANGELOG.md"
printf '## Reference only\nA new idea.\n' > "$R/reference.d/T9.md"
git -C "$R" add -A
git -C "$R" commit -q -m "reference entry only"
OUT="$("$R/scripts/tower-release" 0.7.0 2>&1)"
assert_status "reference fragment alone permits release" "$?" "0"
assert_eq "reference-only release names only the folded reference" \
  "$(printf '%s\n' "$OUT" | grep -cxF 'tower-release: read the folded docs/REFERENCE.md text before tagging, and rewrite it where two fragments disagree')" "1"
assert_eq "reference-only entry lands before Core ideas" \
  "$(grep -B 2 -xF '## Core ideas' "$R/docs/REFERENCE.md")" "$(printf 'A new idea.\n\n## Core ideas')"

for document in PROTOCOL.md docs/REFERENCE.md; do
  case "$document" in
    PROTOCOL.md) fragment_dir=protocol.d; anchor='## Protocol version'; replacement='## Renamed version' ;;
    docs/REFERENCE.md) fragment_dir=reference.d; anchor='## Core ideas'; replacement='## Renamed ideas' ;;
  esac
  for anchor_count in 0 2; do
    new_repo "$R"
    add_index_fixture "$R"
    printf '## New entry\n' > "$R/$fragment_dir/T9.md"
    if [ "$anchor_count" = 0 ]; then
      sed "s/$anchor/$replacement/" "$R/$document" > "$R/anchor.tmp"
    else
      { cat "$R/$document"; printf '%s\n' "$anchor"; } > "$R/anchor.tmp"
    fi
    mv "$R/anchor.tmp" "$R/$document"
    git -C "$R" add -A
    git -C "$R" commit -q -m "bad $document anchor"
    BEFORE_LOG="$(git -C "$R" rev-parse HEAD)"
    OUT="$("$R/scripts/tower-release" 0.7.0 2>&1)"
    assert_status "refuses $document anchor count $anchor_count" "$?" "1"
    assert_eq "anchor refusal names $document and $anchor ($anchor_count)" \
      "$(printf '%s' "$OUT" | grep -cF "$document must contain '$anchor'")" "1"
    assert_eq "anchor refusal leaves $document manifest unchanged ($anchor_count)" \
      "$(. "$ROOT/lib/tower-meta.sh"; tower_version "$R")" "0.1.0"
    assert_eq "anchor refusal makes no $document commit ($anchor_count)" "$(git -C "$R" rev-parse HEAD)" "$BEFORE_LOG"
  done
done

for fragment_dir in protocol.d reference.d; do
  case "$fragment_dir" in
    protocol.d) anchor='## Protocol version' ;;
    reference.d) anchor='## Core ideas' ;;
  esac
  for position in first later; do
    new_repo "$R"
    add_index_fixture "$R"
    if [ "$position" = first ]; then
      printf '%s\nText.\n' "$anchor" > "$R/$fragment_dir/T9.md"
    else
      printf '## New entry\n\n%s\n' "$anchor" > "$R/$fragment_dir/T9.md"
    fi
    git -C "$R" add -A
    git -C "$R" commit -q -m "fragment with $fragment_dir anchor"
    BEFORE_LOG="$(git -C "$R" rev-parse HEAD)"
    BEFORE_PROTOCOL="$(cat "$R/PROTOCOL.md")"
    BEFORE_REFERENCE="$(cat "$R/docs/REFERENCE.md")"
    BEFORE_FRAGMENT="$(cat "$R/$fragment_dir/T9.md")"
    OUT="$("$R/scripts/tower-release" 0.7.0 2>&1)"
    assert_status "refuses $fragment_dir anchor on $position line" "$?" "1"
    assert_eq "anchor refusal names $fragment_dir/T9.md on $position line" \
      "$(printf '%s\n' "$OUT" | grep -cxF "tower-release: $fragment_dir/T9.md must not contain the line '$anchor'")" "1"
    assert_eq "anchor refusal keeps manifest ($fragment_dir, $position)" \
      "$(. "$ROOT/lib/tower-meta.sh"; tower_version "$R")" "0.1.0"
    assert_eq "anchor refusal keeps HEAD ($fragment_dir, $position)" "$(git -C "$R" rev-parse HEAD)" "$BEFORE_LOG"
    assert_eq "anchor refusal keeps protocol ($fragment_dir, $position)" "$(cat "$R/PROTOCOL.md")" "$BEFORE_PROTOCOL"
    assert_eq "anchor refusal keeps reference ($fragment_dir, $position)" "$(cat "$R/docs/REFERENCE.md")" "$BEFORE_REFERENCE"
    assert_eq "anchor refusal keeps fragment ($fragment_dir, $position)" \
      "$(cat "$R/$fragment_dir/T9.md")" "$BEFORE_FRAGMENT"
    assert_empty "anchor refusal keeps tree clean ($fragment_dir, $position)" "$(git -C "$R" status --porcelain)"
  done
done

for fragment_dir in protocol.d reference.d; do
  new_repo "$R"
  add_index_fixture "$R"
  case "$fragment_dir" in
    protocol.d) printf '## Protocol versions\n' > "$R/$fragment_dir/T9.md" ;;
    reference.d) printf '## New entry\nSee ## Core ideas\n' > "$R/$fragment_dir/T9.md" ;;
  esac
  git -C "$R" add -A
  git -C "$R" commit -q -m "near-match $fragment_dir anchor"
  "$R/scripts/tower-release" 0.7.0 >/dev/null 2>&1
  assert_status "releases $fragment_dir near-match anchor" "$?" "0"
done

new_repo "$R"
add_index_fixture "$R"
printf '## New entry\n## Protocol version\n' > "$R/reference.d/T9.md"
git -C "$R" add -A
git -C "$R" commit -q -m "other document's anchor"
"$R/scripts/tower-release" 0.7.0 >/dev/null 2>&1
assert_status "releases a reference fragment with the protocol anchor" "$?" "0"
assert_eq "the protocol anchor lands in the reference" \
  "$(grep -cxF '## Protocol version' "$R/docs/REFERENCE.md")" "1"

new_repo "$R"
add_index_fixture "$R"
printf '\nNot a heading\n## Protocol version\n' > "$R/protocol.d/T9.md"
git -C "$R" add -A
git -C "$R" commit -q -m "bad protocol heading"
BEFORE_LOG="$(git -C "$R" rev-parse HEAD)"
OUT="$("$R/scripts/tower-release" 0.7.0 2>&1)"
assert_status "refuses a protocol fragment without a heading" "$?" "1"
assert_eq "heading refusal takes priority over the fragment anchor" \
  "$(printf '%s\n' "$OUT" | grep -cxF "tower-release: protocol.d/T9.md must start with a '## ' heading")" "1"
assert_eq "heading refusal leaves manifest unchanged" \
  "$(. "$ROOT/lib/tower-meta.sh"; tower_version "$R")" "0.1.0"
assert_eq "heading refusal makes no commit" "$(git -C "$R" rev-parse HEAD)" "$BEFORE_LOG"

assert_eq "the real protocol has one exact version anchor" \
  "$(grep -cxF '## Protocol version' "$ROOT/PROTOCOL.md")" "1"
assert_eq "the real reference has one exact core ideas anchor" \
  "$(grep -cxF '## Core ideas' "$ROOT/docs/REFERENCE.md")" "1"

new_repo "$R"
git -C "$R" branch release-v0.2.0
BEFORE_LOG="$(git -C "$R" log --format=%H)"
BEFORE_BRANCH="$(git -C "$R" symbolic-ref --short -q HEAD)"
OUT="$("$R/scripts/tower-release" 0.2.0 2>&1)"
assert_status "phase 1 refuses when the release branch already exists" "$?" "1"
assert_eq "the branch-exists refusal names itself" \
  "$(printf '%s' "$OUT" | grep -c 'tower-release: branch release-v0.2.0 already exists')" "1"
assert_eq "no commit was made when the release branch already exists" "$(git -C "$R" log --format=%H)" "$BEFORE_LOG"
assert_eq "still on the original branch when the release branch already exists" \
  "$(git -C "$R" symbolic-ref --short -q HEAD)" "$BEFORE_BRANCH"
assert_eq "manifest untouched when the release branch already exists" \
  "$(. "$ROOT/lib/tower-meta.sh"; tower_version "$R")" "0.1.0"

new_tag_repo "$R" "0.2.0"
printf 'dirt\n' >> "$R/CHANGELOG.md"
OUT="$("$R/scripts/tower-release" --tag 0.2.0 2>&1)"
assert_status "phase 2 refuses an unstaged change" "$?" "1"
assert_eq "the unstaged-change refusal names itself" \
  "$(printf '%s' "$OUT" | grep -c 'tower-release: working tree has unstaged changes')" "1"
assert_eq "no tag created when the tree is dirty" "$(git -C "$R" tag --list v0.2.0)" ""

new_tag_repo "$R" "0.2.0"
git -C "$R" checkout -q -b other
OUT="$("$R/scripts/tower-release" --tag 0.2.0 2>&1)"
assert_status "phase 2 refuses when not on main" "$?" "1"
assert_eq "the wrong-branch refusal names itself" \
  "$(printf '%s' "$OUT" | grep -c 'tower-release: current branch is other, not main')" "1"
assert_eq "no tag created off main" "$(git -C "$R" tag --list v0.2.0)" ""

new_tag_repo "$R" "0.2.0"
printf 'x\n' > "$R/extra.txt"
git -C "$R" add extra.txt
git -C "$R" commit -q -m "local-only commit"
OUT="$("$R/scripts/tower-release" --tag 0.2.0 2>&1)"
assert_status "phase 2 refuses when local main is out of sync with origin/main" "$?" "1"
assert_eq "the out-of-sync refusal names itself" \
  "$(printf '%s' "$OUT" | grep -c 'tower-release: local main does not match origin/main')" "1"
assert_eq "no tag created when out of sync with origin" "$(git -C "$R" tag --list v0.2.0)" ""

new_tag_repo_no_push "$R" "0.2.0"
OUT="$("$R/scripts/tower-release" --tag 0.2.0 2>&1)"
assert_status "phase 2 refuses cleanly when origin has no main - exit 1, not git's raw 128" "$?" "1"
assert_eq "the no-origin-main refusal names itself" \
  "$(printf '%s' "$OUT" | grep -c 'tower-release: cannot resolve origin/main')" "1"
assert_eq "every line of the refusal carries the tower-release prefix" \
  "$(printf '%s\n' "$OUT" | grep -vc '^tower-release:')" "0"
assert_eq "no tag created when origin has no main" "$(git -C "$R" tag --list v0.2.0)" ""

new_tag_repo "$R" "0.1.0"
OUT="$("$R/scripts/tower-release" --tag 0.2.0 2>&1)"
assert_status "phase 2 refuses when the manifest does not read the tagged version" "$?" "1"
assert_eq "the manifest-mismatch refusal names itself" \
  "$(printf '%s' "$OUT" | grep -c 'tower-release: manifest reads 0.1.0, not 0.2.0')" "1"
assert_eq "no tag created on manifest mismatch" "$(git -C "$R" tag --list v0.2.0)" ""

new_tag_repo "$R" "0.2.0"
git -C "$R" tag v0.2.0
OUT="$("$R/scripts/tower-release" --tag 0.2.0 2>&1)"
assert_status "phase 2 refuses an existing tag" "$?" "1"
assert_eq "the existing-tag refusal names itself" \
  "$(printf '%s' "$OUT" | grep -c 'tower-release: tag v0.2.0 already exists')" "1"

new_tag_repo "$R" "0.2.0"
OUT="$("$R/scripts/tower-release" --tag 0.2.0 2>&1)"
assert_status "phase 2 happy path succeeds" "$?" "0"
assert_eq "tag created" "$(git -C "$R" tag --list v0.2.0)" "v0.2.0"
assert_eq "tag points at main's tip" "$(git -C "$R" rev-parse v0.2.0)" "$(git -C "$R" rev-parse main)"
assert_eq "push of the tag is suggested, not run" "$(printf '%s' "$OUT" | grep -c 'git push')" "1"
assert_eq "nothing was pushed to origin" "$(git --git-dir="$ORIGIN" tag --list v0.2.0)" ""
assert_eq "tree is clean after tagging" "$(git -C "$R" status --porcelain | wc -l | tr -d ' ')" "0"

new_tag_repo "$R" "0.1.0"
"$R/scripts/tower-release" 0.2.0 >/dev/null 2>&1
RELEASE_COMMIT="$(git -C "$R" rev-parse release-v0.2.0)"
git -C "$R" checkout -q main
printf '{\n  "name": "tower",\n  "version": "0.2.0"\n}\n' > "$R/.claude-plugin/plugin.json"
printf '# Changelog\n\n## Unreleased\n\n## v0.2.0 — 2026-01-01\n\n- Something shipped.\n\n' > "$R/CHANGELOG.md"
git -C "$R" add -A
git -C "$R" commit -q -m "Release v0.2.0 (#1)"
git -C "$R" branch -q -D release-v0.2.0
git -C "$R" push -q origin main
assert_false "the original release commit is not an ancestor of main after a simulated squash merge" \
  git -C "$R" merge-base --is-ancestor "$RELEASE_COMMIT" main
OUT="$("$R/scripts/tower-release" --tag 0.2.0 2>&1)"
assert_status "phase 2 tags correctly after a simulated squash merge" "$?" "0"
assert_eq "tag points at main's tip, not at the unreachable release commit" \
  "$(git -C "$R" rev-parse v0.2.0)" "$(git -C "$R" rev-parse main)"

summary
