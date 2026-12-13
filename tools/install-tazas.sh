#!/bin/zsh
# Puts the "Tazas" workspace (a button area in front of each of three cups, and a trackpad) where the app
# finds workspaces. Never overwrites: a copy changed in the editor is the person's own.
set -euo pipefail

src="${0:A:h:h}/apps/AirControlLab/Workspaces/Tazas.json"
dest="$HOME/Library/Application Support/AirControlLab/workspaces/Tazas.json"
mkdir -p "${dest:h}"
if [[ -e "$dest" || -L "$dest" ]]; then
    cmp -s "$src" "$dest" || { print -ru2 -- "Move the existing workspace aside first: $dest"; exit 1; }
else
    cp "$src" "$dest"
fi
print -r -- "Tazas is ready at $dest"
