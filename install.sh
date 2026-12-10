#!/bin/bash
# Publish or remove links only; project activation and Herdr templates are separate.
set -euo pipefail
repo=$(cd "$(dirname "$0")" && pwd -P)
dest="$HOME/.local/bin"
[[ $# == 0 || ( $# == 1 && $1 == --uninstall ) ]] || { echo "BLOCK: usage: install.sh [--uninstall]" >&2; exit 1; }
[[ ! -L $HOME/.local && ! -L $dest ]] || { echo "BLOCK: local bin is redirected" >&2; exit 1; }

if [[ $# == 1 ]]; then
    # Match by target so links to commands dropped in later versions go too.
    for link in "$dest"/corral-*; do
        [[ -L $link && $(readlink "$link") == "$repo"/bin/corral-* ]] || continue
        rm -- "$link"
        printf 'removed %s\n' "$link"
    done
    printf 'Hooks in opted-in projects are not removed. Before deleting this copy, run in each of them:\n  %q uninstall\n' \
        "$repo/bin/corral-ref-guard"
    exit 0
fi

# A linked worktree has a .git file; its edits would change the installed tools.
[[ ! -f $repo/.git ]] || { echo "BLOCK: install from a standalone clone, not a linked worktree: $repo" >&2; exit 1; }
mkdir -p "$dest"
for source in "$repo"/bin/corral-*; do
    link="$dest/${source##*/}"
    [[ -x $source ]] || { echo "BLOCK: not executable: $source" >&2; exit 1; }
    if [[ -e $link || -L $link ]]; then
        [[ -L $link && $(readlink "$link") == "$source" ]] ||
            { echo "BLOCK: existing entry: $link" >&2; exit 1; }
    fi
    ln -sfn "$source" "$link"
    printf '%s -> %s\n' "$link" "$source"
done
