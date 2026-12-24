#!/bin/bash
# Uses a disposable HOME and repository; never touches the real ~/.local/bin.
set -euo pipefail
source_root=$(cd "$(dirname "$0")/.." && pwd -P)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/corral-install-tests.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf -- "$tmp"' EXIT
for key in $(compgen -e GIT_ || true); do unset "$key"; done
export HOME="$tmp/home dir" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
bin="$HOME/.local/bin"
copy="$tmp/stable copy"
mkdir -p "$HOME" "$copy"
cp -R "$source_root/bin" "$source_root/hooks" "$source_root/install.sh" "$copy/"
git init -q --template= -b main "$copy"
git -C "$copy" add -A
git -C "$copy" -c user.name=Test -c user.email=test@example.invalid commit -qm base

fail() { echo "FAIL: $*" >&2; exit 1; }
blocked() { # <expected message> <command...>
    local expected=$1 out rc=0
    shift
    out=$("$@" 2>&1) || rc=$?
    [[ $rc == 1 && $out == *"BLOCK: $expected"* ]] || fail "expected BLOCK $expected, got rc=$rc: $out"
}
linked() { # every command links to this copy
    local source
    for source in "$copy"/bin/corral-*; do
        [[ $(readlink "$bin/${source##*/}") == "$source" ]] || fail "not linked: $source"
    done
}

# Uninstall before any install is a no-op.
"$copy/install.sh" --uninstall >/dev/null
[[ ! -e $bin ]] || fail "uninstall created $bin"

"$copy/install.sh" >/dev/null && linked
"$copy/install.sh" >/dev/null && linked
[[ -x $bin/corral-templates && $(readlink "$bin/corral-templates") == "$copy/bin/corral-templates" ]] ||
    fail "missing corral-templates link"

# Arguments are exact; a typo must not install or uninstall.
blocked usage "$copy/install.sh" --remove
blocked usage "$copy/install.sh" --uninstall extra
linked

# A linked worktree cannot install, and leaves the existing links alone.
git -C "$copy" worktree add -q -b task "$tmp/wt"
blocked "install from a standalone clone" "$tmp/wt/install.sh"
"$tmp/wt/install.sh" --uninstall >/dev/null
linked

# Uninstall removes this copy's links, including stale ones, and nothing else.
rm "$bin/corral-ff" "$bin/corral-scope"
ln -s /elsewhere/bin/corral-ff "$bin/corral-ff"
echo mine >"$bin/corral-scope"
ln -s "$copy/bin/corral-retired" "$bin/corral-retired"
ln -s "$copy/bin/corral-report" "$bin/unrelated"
out=$("$copy/install.sh" --uninstall)
[[ $out == *"corral-ref-guard uninstall"* ]] || fail "missing hook reminder: $out"
[[ $(cd "$bin" && printf '%s ' *) == "corral-ff corral-scope unrelated " ]] || fail "unexpected entries: $(/bin/ls "$bin")"
[[ $(readlink "$bin/corral-ff") == /elsewhere/bin/corral-ff && $(cat "$bin/corral-scope") == mine ]] ||
    fail "foreign entries changed"
[[ -x $copy/bin/corral-ff ]] || fail "uninstall removed command files"

# Foreign entries still block install.
blocked "existing entry" "$copy/install.sh"

# A redirected local bin is refused in both directions.
mv "$bin" "$tmp/real-bin"
ln -s "$tmp/real-bin" "$bin"
blocked "local bin is redirected" "$copy/install.sh"
blocked "local bin is redirected" "$copy/install.sh" --uninstall

echo "PASS install fixtures"
