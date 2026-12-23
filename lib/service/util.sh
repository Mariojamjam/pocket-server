#!/bin/sh
# util.sh - small helpers shared by the service, auth and registry commands. POSIX sh.

# dk ARGS... - docker, through root when this account cannot reach the daemon
dk() {
    if [ "$(id -u)" = 0 ] || [ "${_DK_DIRECT:-}" = 1 ]; then docker "$@"; return; fi
    if docker info >/dev/null 2>&1; then _DK_DIRECT=1; docker "$@"; else as_root docker "$@"; fi
}

is_tty() { [ -t 0 ] && [ -t 2 ]; }

# progress_frame FILE FRAME - one line of a progress bar drawn from git's progress
# output in FILE: the bar fills with the percentage, or a block sweeps back and forth
# while git has not reported one yet
progress_frame() {
    _pl=$(tr '\r' '\n' < "$1" 2>/dev/null | grep -E '(objects|deltas): ' | tail -n 1)
    _pp=$(printf '%s\n' "$_pl" | sed -n 's/.*: *\([0-9]\{1,3\}\)% .*/\1/p')
    _pn=$(printf '%s\n' "$_pl" | sed -n 's/^remote: //; s/:.*//p')
    _pd=$(printf '%s\n' "$_pl" | sed -n 's/ *$//; s/.*), *//; s/,* *done\.$//; s/.*%.*//; p')
    case $(($2 % 4)) in 0) _ps='|' ;; 1) _ps='/' ;; 2) _ps='-' ;; *) _ps='\' ;; esac
    _sw=$(($2 % 38)); [ "$_sw" -le 19 ] || _sw=$((38 - _sw))
    _pb= _pi=1
    while [ "$_pi" -le 24 ]; do
        if [ -n "$_pp" ]; then
            if [ $((_pi * 100)) -le $((_pp * 24)) ]; then _pb="$_pb#"; else _pb="$_pb-"; fi
        elif [ "$_pi" -gt "$_sw" ] && [ "$_pi" -le $((_sw + 5)) ]; then _pb="$_pb="
        else _pb="$_pb "
        fi
        _pi=$((_pi + 1))
    done
    printf '%.78s' " $_ps [$_pb] ${_pp:+$_pp% }${_pn:-connecting}${_pd:+  $_pd}"
}

# progress_watch FILE PID - redraw the progress line on stderr until PID exits or
# this watcher is killed
progress_watch() {
    _pf=0
    while kill -0 "$2" 2>/dev/null; do
        printf '\r\033[K%s' "$(progress_frame "$1" "$_pf")" >&2
        _pf=$((_pf + 1))
        sleep 0.2 2>/dev/null || sleep 1
    done
}

# progress_strip FILE - drop git's progress lines, keeping its messages
progress_strip() {
    tr '\r' '\n' < "$1" | grep -vE '(objects|deltas): ' > "$1.tmp"
    mv "$1.tmp" "$1"
}

# ask_yes PROMPT - yes/no question on the terminal; no terminal means no
ask_yes() {
    is_tty || return 1
    printf '%s [y/N] ' "$1" >&2
    read -r _ay || return 1
    case "$_ay" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

# ask_line PROMPT - read one line from the terminal into $REPLY_LINE
ask_line() {
    REPLY_LINE=
    is_tty || return 1
    printf '%s ' "$1" >&2
    IFS= read -r REPLY_LINE
}

# read_secret PROMPT - value from stdin when it is not a terminal, else a hidden prompt.
# Sets $SECRET_VALUE; fails when empty.
read_secret() {
    SECRET_VALUE=
    if [ -t 0 ]; then
        printf '%s (input hidden): ' "$1" >&2
        stty -echo; IFS= read -r SECRET_VALUE; _rs=$?; stty echo; printf '\n' >&2
        [ "$_rs" = 0 ] || return 1
    else
        IFS= read -r SECRET_VALUE || [ -n "$SECRET_VALUE" ] || return 1
    fi
    [ -n "$SECRET_VALUE" ]
}

# name_ok NAME - lowercase letters, digits and inner dashes, at most 40 characters
name_ok() {
    case "$1" in ''|-*|*-|*[!a-z0-9-]*) return 1 ;; esac
    [ "${#1}" -le 40 ]
}

# need_arg OPTION VALUE - fail with a usage error when an option lacks its value
need_arg() { [ -n "${2:-}" ] || ps_die "$E_USAGE" "option $1 needs a value"; }

# ps_need_root SCRIPT ARGS... - check the operator, then re-run SCRIPT as root when needed
ps_need_root() {
    _nr=$1; shift
    ps_may_operate "$(ps_actor)" \
        || ps_die "$E_CAP" "$(ps_actor) is not in the $SVC_GROUP group; an admin can add it: $(os_group_add_hint "$(ps_actor)")"
    [ "$(id -u)" = 0 ] && return 0
    if has_cmd sudo; then exec sudo -- "$_nr" "$@"
    elif has_cmd doas; then exec doas "$_nr" "$@"
    else ps_die "$E_CAP" "need root: no sudo or doas found"
    fi
}
