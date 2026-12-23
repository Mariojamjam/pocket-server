#!/bin/sh
# local.sh - sources from a directory: on this device, from stdin (a tar stream
# pushed with --target), or pulled over SSH from another machine. Each copy is
# checked and kept as an immutable revision named after its content. POSIX sh.

# _stage_finish PROJECT STAGE - check STAGE, name it by content, keep it as a revision
_stage_finish() {
    tree_check "$2" || { rm -rf "$2"; return "$E_INVALID"; }
    _h=$(cd "$2" && find . -type f ! -name .pocket-revision | LC_ALL=C sort | while IFS= read -r _f; do
            printf '%s ' "$_f"; sha256sum < "$_f"
        done | sha256sum | cut -c1-12)
    _rid=l$_h
    _rd=$(project_dir "$1")/revisions/$_rid
    if [ -d "$_rd" ]; then rm -rf "$2"; else printf '%s\n' "$_rid" > "$2/.pocket-revision" && mv "$2" "$_rd" || return 1; fi
    printf '%s\n' "$_rid"
}

_stage_new() {
    _st=$(project_dir "$1")/revisions/.stage.$$
    rm -rf "$_st"; mkdir -p "$_st" && printf '%s\n' "$_st"
}

# local_sync PROJECT DIR
local_sync() {
    [ -d "$2" ] || { err "not a directory: $2"; return "$E_USAGE"; }
    _st=$(_stage_new "$1") || return 1
    tar -C "$2" -cf - --exclude=./.git . | tar -x -o -C "$_st" || { rm -rf "$_st"; return 1; }
    _stage_finish "$1" "$_st"
}

# stdin_sync PROJECT - a tar stream on stdin
stdin_sync() {
    _st=$(_stage_new "$1") || return 1
    tar -x -o -C "$_st" || { rm -rf "$_st"; err "could not read the tar stream"; return 1; }
    _stage_finish "$1" "$_st"
}
