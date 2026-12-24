#!/bin/bash
# Publish or remove links only; project activation and Herdr templates are separate.
set -euo pipefail
repo=$(cd "$(dirname "$0")" && pwd -P)
dest="$HOME/.local/bin"
usage() { echo "BLOCK: usage: install.sh [--uninstall | --link-skills [DIR...]]" >&2; exit 1; }
mode=${1-}
if [[ $mode == --link-skills ]]; then
    for dir in "${@:2}"; do
        [[ -n $dir && $dir != -* ]] || usage
    done
elif [[ $# != 0 && ( $# != 1 || $mode != --uninstall ) ]]; then
    usage
fi
[[ ! -L $HOME/.local && ! -L $dest ]] || { echo "BLOCK: local bin is redirected" >&2; exit 1; }
# A linked worktree has a .git file; its edits would change the installed tools.
[[ $mode == --uninstall || ! -f $repo/.git ]] || { echo "BLOCK: install from a standalone clone, not a linked worktree: $repo" >&2; exit 1; }

if [[ -n $mode ]]; then
    python3 -I - "$repo" "$@" <<'PY'
import os
import sys
from pathlib import Path

repo = Path(sys.argv[1])
remove = sys.argv[2] == "--uninstall"
home = Path(os.environ["HOME"])
defaults = [home / name / "skills" for name in (".agents", ".claude", ".gemini/antigravity-cli")]
custom = [Path(arg) for arg in sys.argv[3:]]
skills = [p.parent for p in (repo / "skills").glob("*/SKILL.md") if p.is_file()]
try:
    for directory in custom or defaults:
        if not custom and not directory.parent.is_dir():
            continue
        if not remove:
            directory.mkdir(parents=bool(custom), exist_ok=True)
        for source in skills:
            link = directory / source.name
            if link.is_symlink() and os.readlink(link) == str(source):
                if remove:
                    link.unlink()
                    print(f"removed {link}")
                else:
                    print(f"already linked {link}")
            elif not remove:
                # symlink(2) never replaces an entry or follows a directory at link.
                try:
                    link.symlink_to(source)
                    print(f"{link} -> {source}")
                except FileExistsError:
                    print(f"skip {link} (existing entry)")
except OSError as exc:
    sys.exit(f"BLOCK: {exc}")
PY
    if [[ $mode == --link-skills ]]; then
        exit 0
    fi
    echo "Remove skill links in custom directories manually."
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
