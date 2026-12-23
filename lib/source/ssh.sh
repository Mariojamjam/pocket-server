#!/bin/sh
# ssh.sh - pull a directory from another machine over SSH (rsync, or tar when rsync
# is missing on either end). Host keys are checked as usual; nothing is prompted. POSIX sh.

# ssh_sync PROJECT [USER@]HOST:PATH
ssh_sync() {
    _sh=${2%%:*}; _sp=${2#*:}
    [ -n "$_sh" ] && [ -n "$_sp" ] || { err "expected [user@]host:/path, got: $2"; return "$E_USAGE"; }
    _st=$(_stage_new "$1") || return 1
    _ssh="ssh -o BatchMode=yes"
    if has_cmd rsync && $_ssh "$_sh" 'command -v rsync >/dev/null' 2>/dev/null; then
        rsync -a --no-owner --no-group --no-devices --no-specials --exclude=.git -e "$_ssh" "$_sh:$_sp/" "$_st/" \
            || { rm -rf "$_st"; err "rsync from $2 failed"; return 1; }
    else
        # shellcheck disable=SC2029
        $_ssh "$_sh" "tar -C '$(printf '%s' "$_sp" | sed "s/'/'\\\\''/g")' -cf - --exclude=./.git ." | tar -x -o -C "$_st" \
            || { rm -rf "$_st"; err "copy from $2 failed"; return 1; }
    fi
    _stage_finish "$1" "$_st"
}

# push_sync DIR HOST NAME ARGS... - from a dev machine: stream DIR to HOST's sync
push_sync() {
    [ -d "$1" ] || ps_die "$E_USAGE" "not a directory: $1"
    _ph=$2; _pn=$3; shift 3
    # the device's pocket-server is usually in ~/.local/bin, not on a non-interactive PATH
    _remote='PATH="$HOME/.local/bin:$PATH"; exec pocket-server service sync - --name'
    for _a in "$_pn" "$@"; do
        case "$_a" in *[!a-zA-Z0-9._:/=-]*) ps_die "$E_USAGE" "unsupported character in: $_a" ;; esac
        _remote="$_remote $_a"
    done
    log "sending $1 to $_ph as project $_pn"
    tar -C "$1" -cf - --exclude=./.git . | ssh -o BatchMode=yes "$_ph" "$_remote"
}
