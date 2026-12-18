#!/bin/bash
# Scope gate integration tests against disposable commits, not the worktree.
set -euo pipefail
gate=$(cd "$(dirname "$0")/../bin" && pwd -P)/corral-scope
fixture=$(mktemp -d "${TMPDIR:-/tmp}/scope-fixture.XXXXXX")
echo "Fixture: $fixture"
export HOME="$fixture/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$fixture/home/gitconfig"
mkdir -p "$HOME" "$fixture/repo"
cd "$fixture/repo"
git init -q --template=
git config --local user.name ScopeFixture
git config --local user.email scope@example.invalid

ticket="$fixture/current contract.md"
mkdir -p docs src
cat > "$ticket" <<'MD'
# Fixture

Allowed paths:
- exact.md
- docs/
- src/example.ts

Other text.
MD
echo old > exact.md
echo old > docs/old.md
echo old > outside.md
git add -- .
git commit -qm base
base=$(git rev-parse HEAD)

commit() {
    git add -A
    git commit -qm "$1"
    git rev-parse HEAD
}
expect() {
    local verdict=$1 name=$2 rc=0
    shift 2
    "$gate" "$@" > "$fixture/$name.log" 2>&1 || rc=$?
    cat "$fixture/$name.log"
    if [[ $verdict == PASS ]]; then
        [[ $rc == 0 ]] || { echo "$name: expected PASS, exit=$rc" >&2; exit 1; }
    else
        [[ $rc == 1 ]] || { echo "$name: expected BLOCK, exit=$rc" >&2; exit 1; }
    fi
    grep -q "^${verdict} scope" "$fixture/$name.log"
}

echo new > exact.md
echo new > 'docs/with space.md'
echo new > src/example.ts
good=$(commit allowed)
refs_before=$(git show-ref)
head_before=$(git symbolic-ref HEAD)
cp "$ticket" "$fixture/original-contract.md"
expect PASS external-contract "$ticket" "$base" "$good"
if grep -q '^ADVISORY risk:' "$fixture/external-contract.log"; then
    echo "unexpected project-specific advisory" >&2
    exit 1
fi
[[ $(git show-ref) == "$refs_before" ]]
[[ $(git symbolic-ref HEAD) == "$head_before" ]]
[[ $(git rev-parse HEAD) == "$good" ]]
[[ -z $(git status --porcelain --untracked-files=all) ]]
cmp "$ticket" "$fixture/original-contract.md"
# The current file, not a version frozen at either commit, determines scope.
printf 'Allowed paths:\n- exact.md\n' > "$ticket"
expect BLOCK narrowed-contract "$ticket" "$base" "$good"
cp "$fixture/original-contract.md" "$ticket"
expect PASS restored-contract "$ticket" "$base" "$good"
# NUL-delimited names, delete and mode-only changes in scope.
printf '%s\n' new > "docs/"$'with\nnewline.md'
git rm -q docs/old.md
chmod +x exact.md
good=$(commit allowed-more)
expect PASS allowed-more "$ticket" "$base" "$good"
grep -qxF "WARN deleted: 'docs/old.md'" "$fixture/allowed-more.log"
expect PASS empty-diff "$ticket" "$good" "$good"
grep -qxF 'WARN empty diff: base equals candidate content' "$fixture/empty-diff.log"
git commit -q --allow-empty -m empty
expect PASS empty-commit "$ticket" "$good" "$(git rev-parse HEAD)"
grep -qxF 'WARN empty diff: base equals candidate content' "$fixture/empty-commit.log"
# --no-renames splits an in-scope rename into a deletion and an addition.
git mv 'docs/with space.md' docs/moved.md
expect PASS rename-inside "$ticket" "$good" "$(commit rename-inside)"
grep -qxF "WARN deleted: 'docs/with space.md'" "$fixture/rename-inside.log"
git checkout -q --detach "$good"
if grep -q '^WARN' "$fixture/external-contract.log"; then
    echo "unexpected warning without deletions" >&2
    exit 1
fi
# A dirty unapproved path cannot redefine the committed diff.
echo dirty > outside.md
expect PASS dirty-worktree "$ticket" "$base" "$good"
git checkout -q -- outside.md
(
    cd docs
    expect PASS from-subdir '../../current contract.md' "$base" "$good"
)

# Each forbidden change is independently compared to the same good commit.
fresh() {
    git checkout -q --detach "$good"
}
fresh
mkdir docs-old
echo no > docs-old/file.md
expect BLOCK directory-boundary "$ticket" "$good" "$(commit prefix)"
fresh
echo no > exactXmd
expect BLOCK literal-dot "$ticket" "$good" "$(commit literal)"
fresh
git mv exact.md renamed.md
expect BLOCK rename-to-outside "$ticket" "$good" "$(commit rename-to)"
fresh
git mv outside.md docs/moved.md
expect BLOCK rename-from-outside "$ticket" "$good" "$(commit rename-from)"
fresh
git rm -q outside.md
expect BLOCK deletion "$ticket" "$good" "$(commit deletion)"
fresh
chmod +x outside.md
expect BLOCK mode "$ticket" "$good" "$(commit mode)"
fresh
rm outside.md
ln -s exact.md outside.md
expect BLOCK type "$ticket" "$good" "$(commit type)"
fresh
echo no > package-lock.json
expect BLOCK lockfile "$ticket" "$good" "$(commit lock)"
fresh
printf 'Allowed paths:\n- docs/\n- outside.md\n' > docs/candidate-contract.md
echo no > outside.md
expect BLOCK candidate-contract-not-authority "$ticket" "$good" "$(commit candidate-contract)"
fresh
expect BLOCK missing-ticket "$fixture/does-not-exist.md" "$base" "$good"
expect BLOCK directory-ticket "$fixture" "$base" "$good"
expect BLOCK short-sha "$ticket" "${base:0:7}" "$good"
expect BLOCK wrong-sha "$ticket" "$base" 0000000000000000000000000000000000000000
expect BLOCK tree-sha "$ticket" "$base" "$(git rev-parse "$good^{tree}")"
expect BLOCK nonancestor "$ticket" "$good" "$base"

# The supplied current contract must have a valid block.
bad_block() {
    printf '%s\n' "$2" > "$ticket"
    expect BLOCK "$1" "$ticket" "$base" "$good"
    expect BLOCK "$1-contract" --check-contract "$ticket"
}
bad_block missing-block 'no list'
bad_block empty-block 'Allowed paths:'
bad_block duplicate-block $'Allowed paths:\n- exact.md\n\nAllowed paths:\n- docs/'
bad_block empty-item $'Allowed paths:\n- '
bad_block invalid-list $'Allowed paths:\nexact.md'
bad_block escape $'Allowed paths:\n- exact.md\n- ../exact.md'
bad_block absolute $'Allowed paths:\n- exact.md\n- /exact.md'
bad_block invalid-pattern $'Allowed paths:\n- exact.md\n- docs/.*'
bad_block markdown-wrapper $'Allowed paths:\n- exact.md\n- `docs/`'
bad_block control-character $'Allowed paths:\n- exact.md\v- docs/'
expect PASS valid-contract --check-contract "$fixture/original-contract.md"
expect BLOCK missing-contract --check-contract "$fixture/does-not-exist.md"

# Parallel tickets: every pair of Allowed paths must be disjoint.
disjoint() {
    local verdict=$1 name=$2 n=0 tickets=()
    shift 2
    for paths in "$@"; do
        n=$((n + 1))
        printf 'Allowed paths:\n%s\n' "$paths" > "$fixture/$name-$n.md"
        tickets+=("$fixture/$name-$n.md")
    done
    expect "$verdict" "disjoint-$name" --disjoint "${tickets[@]}"
}
disjoint PASS separate $'- src/a/\n- a.md' $'- src/b/\n- src/ab.md' '- docs/'
disjoint PASS sibling-prefix '- src/a/' '- src/ab/'
disjoint BLOCK same-file '- a.md' $'- b.md\n- a.md'
disjoint BLOCK dir-contains-file '- src/' '- src/x.ts'
disjoint BLOCK file-vs-child '- foo' '- foo/bar.ts'
disjoint BLOCK case-only '- Src/X.ts' '- src/x.ts'
disjoint BLOCK nfc-vs-nfd $'- caf\xc3\xa9.md' $'- cafe\xcc\x81.md'
disjoint BLOCK third-ticket '- a/' '- b/' '- a/deep/'
disjoint BLOCK invalid-ticket '- a/' 'no list'
disjoint BLOCK single-ticket '- a/'
expect BLOCK disjoint-missing --disjoint "$fixture/does-not-exist.md" "$fixture/original-contract.md"
# git diff output that is not whole <status> NUL <path> NUL records must block, not be truncated.
cp "$fixture/original-contract.md" "$ticket"
real_git=$(command -v git)
mkdir -p "$fixture/shim"
cat > "$fixture/shim/git" <<SH
#!/bin/bash
if [[ \$1 == diff && -n \${FAKE_DIFF+x} ]]; then printf "\$FAKE_DIFF"; exit 0; fi
exec "$real_git" "\$@"
SH
chmod +x "$fixture/shim/git"
PATH="$fixture/shim:$PATH" FAKE_DIFF='M\0exact.md\0' expect PASS shim-control "$ticket" "$base" "$good"
for diff in 'M\0exact.md' 'M\0exact.md\0D\0' 'R\0exact.md\0' 'M\0\0'; do
    PATH="$fixture/shim:$PATH" FAKE_DIFF="$diff" expect BLOCK malformed-diff "$ticket" "$base" "$good"
done
echo "PASS scope fixtures; logs=$fixture"
