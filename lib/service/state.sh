#!/bin/sh
# state.sh - paths, key=value state files, locks, history and exit codes for
# `pocket-server service`. POSIX sh; sourced after lib/common.sh.
#
# Every root can be moved (tests): PS_SERVICE_ETC, PS_SERVICE_LIB, PS_SERVICE_RUN,
# PS_SERVICE_CACHE.

SVC_ETC=${PS_SERVICE_ETC:-/etc/pocket-server}
SVC_LIB=${PS_SERVICE_LIB:-/var/lib/pocket-server}
SVC_RUN=${PS_SERVICE_RUN:-/run/pocket-server}
SVC_CACHE=${PS_SERVICE_CACHE:-/var/cache/pocket-server}
SVC_CONF=$SVC_ETC/service.conf
SVC_PROJECTS=$SVC_LIB/projects
SVC_GROUP=pocket-deployers

# exit codes shared by service, auth and registry
E_FAIL=1; E_USAGE=2; E_CAP=3; E_AUTH=4; E_CONFLICT=5; E_INVALID=6

# ps_die CODE MESSAGE
ps_die() { _dc=$1; shift; err "$*"; exit "$_dc"; }

# --- key=value files (one key per line, values without newlines) ---
kv_get() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1; }

# kv_set FILE KEY VALUE - replace or add, atomically
kv_set() {
    case "$3" in *'
'*) err "kv_set: newline in value of $2"; return 1 ;; esac
    _kf=$1
    mkdir -p "$(dirname "$_kf")" || return 1
    _kt=$(mktemp "$_kf.XXXXXX") || return 1
    { [ ! -f "$_kf" ] || awk -v k="$2" 'index($0, k "=") != 1' "$_kf"
      printf '%s=%s\n' "$2" "$3"; } > "$_kt" && chmod 644 "$_kt" && mv "$_kt" "$_kf"
}

kv_del() {
    [ -f "$1" ] || return 0
    _kt=$(mktemp "$1.XXXXXX") || return 1
    awk -v k="$2" 'index($0, k "=") != 1' "$1" > "$_kt" && chmod 644 "$_kt" && mv "$_kt" "$1"
}

# write_atomic FILE [MODE] - stdin to FILE through a temp file in the same directory
# (mktemp creates it 0600, so secrets never sit readable; MODE defaults to 644)
write_atomic() {
    mkdir -p "$(dirname "$1")" || return 1
    _wt=$(mktemp "$1.XXXXXX") || return 1
    cat > "$_wt" || { rm -f "$_wt"; return 1; }
    chmod "${2:-644}" "$_wt" && mv "$_wt" "$1"
}

# --- locks: a directory per name holding the owner pid ---
_LOCKS_HELD=

# st_lock NAME [WAIT_SECONDS] - take the lock (re-entrant in this process); 5 when busy
st_lock() {
    case " $_LOCKS_HELD " in *" $1 "*) return 0 ;; esac
    _ld=$SVC_RUN/locks/$1.lock
    _lw=${2:-0}
    mkdir -p "$SVC_RUN/locks" || return 1
    while :; do
        if mkdir "$_ld" 2>/dev/null; then
            printf '%s\n' "$$" > "$_ld/pid"
            _LOCKS_HELD="$_LOCKS_HELD $1"
            return 0
        fi
        _lp=$(cat "$_ld/pid" 2>/dev/null)
        if [ -n "$_lp" ] && ! kill -0 "$_lp" 2>/dev/null; then
            rm -rf "$_ld"           # owner is gone: stale lock
            continue
        fi
        [ "$_lw" -gt 0 ] || { err "busy: another operation holds '$1' (pid ${_lp:-?})"; return "$E_CONFLICT"; }
        _lw=$((_lw - 1)); sleep 1
    done
}

st_unlock() {
    _ld=$SVC_RUN/locks/$1.lock
    [ "$(cat "$_ld/pid" 2>/dev/null)" = "$$" ] && rm -rf "$_ld"
    _nl=
    for _h in $_LOCKS_HELD; do [ "$_h" = "$1" ] || _nl="$_nl $_h"; done
    _LOCKS_HELD=$_nl
}

st_unlock_all() { for _h in $_LOCKS_HELD; do st_unlock "$_h"; done; }

# --- who runs the command ---
# ps_actor - the account that started the command (before sudo/doas)
ps_actor() {
    if [ -n "${PS_ACTOR:-}" ]; then printf '%s\n' "$PS_ACTOR"
    elif [ -n "${SUDO_USER:-}" ]; then printf '%s\n' "$SUDO_USER"
    elif [ -n "${DOAS_USER:-}" ]; then printf '%s\n' "$DOAS_USER"
    else id -un
    fi
}

# ps_may_operate ACCOUNT - root, or a member of pocket-deployers (any account
# while the group does not exist yet, so the first setup can run)
ps_may_operate() {
    [ "$1" = root ] && return 0
    _gr=${PS_GROUP_FILE:-/etc/group}
    grep -q "^$SVC_GROUP:" "$_gr" 2>/dev/null || return 0
    id -nG "$1" 2>/dev/null | tr ' ' '\n' | grep -qx "$SVC_GROUP"
}

# --- history: one tab-separated line per operation ---
# hist_add PROJECT OPERATION RESULT [DETAIL]
hist_add() {
    mkdir -p "$SVC_PROJECTS/$1" || return 1
    printf '%s\t%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(ps_actor)" "$2" "$3" "${4:-}" \
        >> "$SVC_PROJECTS/$1/history"
}

# json_str VALUE - VALUE as a JSON string literal
json_str() {
    printf '"%s"' "$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/	/\\t/g')"
}
