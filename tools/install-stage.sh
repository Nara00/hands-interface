#!/bin/zsh
set -euo pipefail

src="${0:A:h:h}/apps/AirControlLab/Workspaces/Stage.json"
dest="$HOME/Library/Application Support/AirControlLab/workspaces/Stage.json"
mkdir -p "${dest:h}"
# Save in the editor may have changed the stage machine's copy.
if [[ -e "$dest" || -L "$dest" ]]; then
    cmp -s "$src" "$dest" || { print -ru2 -- "Move the existing workspace aside first: $dest"; exit 1; }
else
    cp "$src" "$dest"
fi
print -r -- "Stage is ready at $dest"
