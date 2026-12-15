#!/bin/sh
# notify.sh - battery-limit backend of last resort: no charge control, it only logs
# when the charger should be removed or plugged back in. POSIX sh, sourced.

BK_NOCONTROL=1
BK_LAST=allow

bk_available() { return 0; }
bk_describe()  { printf 'notify only (this device cannot stop charging)'; }
bk_init()      { return 0; }

bk_hold() {
    [ "$BK_LAST" = hold ] && return 0
    BK_LAST=hold
    bl_log "battery at ${BL_CAP:-?}% (limit $STOP%): unplug the charger"
}
bk_allow() {
    [ "$BK_LAST" = allow ] && return 0
    BK_LAST=allow
    bl_log "battery at ${BL_CAP:-?}% (resume $START%): plug the charger in"
}
bk_state() { printf '%s' "$BK_LAST"; }
