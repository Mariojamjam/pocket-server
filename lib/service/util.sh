#!/bin/sh
# util.sh - small helpers shared by the service, auth and registry commands. POSIX sh.

# dk ARGS... - docker, through root when this account cannot reach the daemon
dk() {
    if [ "$(id -u)" = 0 ] || [ "${_DK_DIRECT:-}" = 1 ]; then docker "$@"; return; fi
    if docker info >/dev/null 2>&1; then _DK_DIRECT=1; docker "$@"; else as_root docker "$@"; fi
}

is_tty() { [ -t 0 ] && [ -t 2 ]; }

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
