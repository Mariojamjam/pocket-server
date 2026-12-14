#!/bin/sh
# deploy.sh - push pocket-server to a phone over ssh. Runs on your dev machine.
#
#   ./deploy.sh [ssh-target] [dest-dir]
#   defaults: edge30-usb  pocket-server
#
# Uses rsync when both ends have it; otherwise falls back to tar over ssh,
# so it works on a bare system before rsync is installed.
# Then, on the phone:  cd <dest-dir> && ./bootstrap.sh
set -u

TARGET=${1:-edge30-usb}
DEST=${2:-pocket-server}
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)

EXCLUDES='.git .claude CLAUDE.md AGENTS.md GEMINI.md .forge'

printf ':: syncing %s -> %s:%s\n' "$HERE" "$TARGET" "$DEST"

if command -v rsync >/dev/null 2>&1 && ssh "$TARGET" 'command -v rsync >/dev/null 2>&1'; then
    set --
    for e in $EXCLUDES; do set -- "$@" --exclude "$e"; done
    rsync -a --delete "$@" "$HERE/" "$TARGET:$DEST/"
    printf ':: synced with rsync\n'
else
    set --
    for e in $EXCLUDES; do set -- "$@" --exclude "$e"; done
    tar -C "$HERE" -cf - "$@" . | ssh "$TARGET" "mkdir -p '$DEST' && tar -C '$DEST' -xf -"
    printf ':: synced with tar over ssh (no rsync on remote)\n'
fi

printf ':: done. on the phone:  cd %s && ./bootstrap.sh\n' "$DEST"
