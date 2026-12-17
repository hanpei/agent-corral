#!/bin/bash
# Exercise the public gate in disposable checkouts without project opt-in.
set -euo pipefail
verify=$(cd "$(dirname "$0")/../bin" && pwd -P)/corral-verify
root=$(mktemp -d "${TMPDIR:-/tmp}/corral-verify.XXXXXX")
root=$(cd "$root" && pwd -P)
for key in $(compgen -e GIT_ || true); do unset "$key"; done
export HOME="$root/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
mkdir "$HOME"
git init -q --template= -b main "$root/repo"
cd "$root/repo"
echo base > tracked
echo '*.ignored' > .gitignore
git add .
git config user.name Fixture
git config user.email fixture@example.invalid
git commit -qm base
base=$(git rev-parse HEAD)
wt="$root/linked checkout"
git worktree add -q --detach "$wt" "$base"

expect() {
    local code=$1 message=$2 out rc=0
    shift 2
    out=$("$verify" "$@" 2>&1) || rc=$?
    echo "$out"
    [[ $rc == "$code" && $out == *"$message"* ]] || exit 1
    if [[ $code == 1 ]]; then [[ $out == "BLOCK verify:"* ]] || exit 1; fi
}

touch "$wt/build.ignored"
expect 0 "PASS verify" "$wt" "$base"
expect 0 "PASS verify" . "$base"

expect 1 "usage" .
expect 1 "full commit" . "${base:0:7}"
expect 1 "full commit" . HEAD
expect 1 "exact commit" . 0000000000000000000000000000000000000000
expect 1 "exact commit" . "$(git rev-parse HEAD:tracked)"
git tag -a -m release release "$base" --no-sign
expect 1 "exact commit" . "$(git rev-parse release)"
git commit --allow-empty -qm next
expect 1 "HEAD" "$wt" "$(git rev-parse HEAD)"

mkdir "$wt/sub"
git clone -q --no-local . "$root/other"
expect 1 "root" "$wt/sub" "$base"
expect 1 "checkout" "$root/absent" "$base"
expect 1 "repository" "$root/other" "$(git rev-parse HEAD)"
GIT_DIR="$PWD/.git" GIT_WORK_TREE="$PWD" expect 1 "repository" "$root/other" "$(git rev-parse HEAD)"

# Git keeps in-progress state per checkout, even with a clean index.
admin=$(git -C "$wt" rev-parse --absolute-git-dir)
for marker in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD REBASE_HEAD; do
    echo "$base" > "$admin/$marker"
    expect 1 "$marker" "$wt" "$base"
    mv "$admin/$marker" "$root/$marker"
done
for marker in rebase-merge rebase-apply sequencer; do
    mkdir "$admin/$marker"
    expect 1 "$marker" "$wt" "$base"
    rmdir "$admin/$marker"
done

for flag in assume-unchanged skip-worktree; do
    git -C "$wt" update-index "--$flag" tracked
    expect 1 "tracked" "$wt" "$base"
    echo hidden > "$wt/tracked"
    expect 1 "tracked" "$wt" "$base"
    echo base > "$wt/tracked"
    git -C "$wt" update-index "--no-$flag" tracked
    expect 0 "PASS verify" "$wt" "$base"
done

git config status.showUntrackedFiles no
echo new > "$wt/untracked"
expect 1 "untracked" "$wt" "$base"
mv "$wt/untracked" "$wt/tracked"
expect 1 "tracked" "$wt" "$base"
git -C "$wt" add tracked
expect 1 "tracked" "$wt" "$base"
[[ $(cat "$wt/tracked") == new && $(git -C "$wt" show :tracked) == new ]]
echo broken > "$admin/index"
expect 1 "git status" "$wt" "$base"
echo "PASS verify fixtures"
