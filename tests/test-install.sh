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
mkdir -p "$copy/skills/alpha" "$copy/skills/beta" "$copy/skills/notes"
touch "$copy/skills/alpha/SKILL.md" "$copy/skills/beta/SKILL.md"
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

agents="$HOME/.agents/skills"
claude="$HOME/.claude/skills"
gemini="$HOME/.gemini/antigravity-cli/skills"
custom="$tmp/custom skills"
mkdir "$HOME/.agents" "$HOME/.gemini"
"$copy/install.sh" --link-skills >/dev/null
[[ ! -e $bin && ! -e $HOME/.claude && ! -e $HOME/.gemini/antigravity-cli ]] ||
    fail "skill install created commands or agent homes"
[[ $(readlink "$agents/alpha") == "$copy/skills/alpha" &&
   $(readlink "$agents/beta") == "$copy/skills/beta" && ! -L $agents/notes ]] ||
    fail "wrong default skills"
"$copy/install.sh" --uninstall >/dev/null
[[ ! -L $agents/alpha && ! -L $agents/beta && ! -e $HOME/.claude ]] || fail "skill uninstall"

mkdir -p "$claude"
ln -s "$copy/skills/alpha" "$claude/beta"
"$copy/install.sh" --link-skills "$claude" >/dev/null
[[ $(readlink "$claude/alpha") == "$copy/skills/alpha" ]] || fail "missing skill link"
"$copy/install.sh" --uninstall >/dev/null
[[ ! -L $claude/alpha && $(readlink "$claude/beta") == "$copy/skills/alpha" ]] ||
    fail "uninstall must match both skill name and target"
rm "$claude/beta"

"$copy/install.sh" >/dev/null && linked
"$copy/install.sh" >/dev/null && linked
[[ ! -L $agents/alpha && ! -L $agents/beta ]] || fail "default install linked skills"
[[ -x $bin/corral-templates && $(readlink "$bin/corral-templates") == "$copy/bin/corral-templates" ]] ||
    fail "missing corral-templates link"

# Arguments are exact; a typo must not install or uninstall.
blocked usage "$copy/install.sh" --remove
blocked usage "$copy/install.sh" --uninstall extra
blocked usage "$copy/install.sh" --link-skills "$custom" --uninstall
blocked usage "$copy/install.sh" --link-skills ""
linked

# Explicit directories replace the defaults. Never follow a conflicting entry.
"$copy/install.sh" --link-skills "$custom" "$tmp/second" >/dev/null
[[ $(readlink "$custom/alpha") == "$copy/skills/alpha" &&
   $(readlink "$tmp/second/beta") == "$copy/skills/beta" && ! -L $agents/alpha ]] ||
    fail "custom skill install"
mkdir -p "$claude/alpha" "$gemini" "$tmp/foreign"
echo mine >"$agents/alpha"
ln -s "$tmp/missing" "$claude/beta"
ln -s "$tmp/foreign" "$gemini/alpha"
ln -s "$copy/skills/alpha" "$agents/alias"
for pass in 1 2; do
    out=$("$copy/install.sh" --link-skills)
    for conflict in "$agents/alpha" "$claude/alpha" "$claude/beta" "$gemini/alpha"; do
        [[ $out == *"skip $conflict"* ]] || fail "missing conflict: $conflict in $out"
    done
    [[ $(readlink "$agents/beta") == "$copy/skills/beta" &&
       $(readlink "$gemini/beta") == "$copy/skills/beta" && $out != *"skip $agents/beta"* ]] ||
        fail "skill links on pass $pass"
done

# A linked worktree cannot install, and leaves the existing links alone.
git -C "$copy" worktree add -q -b task "$tmp/wt"
blocked "install from a standalone clone" "$tmp/wt/install.sh"
blocked "install from a standalone clone" "$tmp/wt/install.sh" --link-skills
"$tmp/wt/install.sh" --uninstall >/dev/null
[[ -L $agents/beta && -L $gemini/beta ]] || fail "other copy removed skills"
linked

# Uninstall removes this copy's links, including stale ones, and nothing else.
rm "$bin/corral-ff" "$bin/corral-scope"
ln -s /elsewhere/bin/corral-ff "$bin/corral-ff"
echo mine >"$bin/corral-scope"
ln -s "$copy/bin/corral-retired" "$bin/corral-retired"
ln -s "$copy/bin/corral-report" "$bin/unrelated"
out=$("$copy/install.sh" --uninstall)
[[ $out == *"corral-ref-guard uninstall"* ]] || fail "missing hook reminder: $out"
[[ $out == *custom* && $out == *manually* ]] || fail "missing custom skills reminder: $out"
[[ ! -L $agents/beta && ! -L $gemini/beta && -L $custom/alpha && -L $tmp/second/beta &&
   $(readlink "$agents/alias") == "$copy/skills/alpha" ]] || fail "wrong skill removal"
[[ $(cat "$agents/alpha") == mine && -d $claude/alpha && ! -L $claude/alpha &&
   $(readlink "$claude/beta") == "$tmp/missing" && $(readlink "$gemini/alpha") == "$tmp/foreign" &&
   ! -L $claude/alpha/alpha && ! -L $tmp/foreign/alpha ]] || fail "skill conflict changed"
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
blocked "local bin is redirected" "$copy/install.sh" --link-skills
blocked "local bin is redirected" "$copy/install.sh" --uninstall

echo "PASS install fixtures"
