#!/bin/bash
# Publish links only; project activation and Herdr templates are separate.
set -euo pipefail
repo=$(cd "$(dirname "$0")" && pwd -P)
dest="$HOME/.local/bin"
[[ ! -L $HOME/.local && ! -L $dest ]] || { echo "BLOCK: local bin is redirected" >&2; exit 1; }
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
