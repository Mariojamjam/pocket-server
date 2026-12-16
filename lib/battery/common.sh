#!/bin/sh
# common.sh - battery-limit core: config, sysfs access, decision logic, self-test.
# POSIX sh. Sourced by bin/battery-limit; needs lib/common.sh (log/warn/err) loaded first.
#
# Backends live in lib/battery/<name>.sh and provide:
#   bk_available   0 if usable on this device
#   bk_describe    one-line description
#   bk_init        once, before the loop              (optional)
#   bk_hold        stop charging (idempotent; called every cycle while holding)
#   bk_allow       allow charging
#   bk_state       prints hold | allow | other
#   BK_HW=1        hardware applies the thresholds itself, no control loop needed
#   BK_NOCONTROL=1 cannot stop charging (notify only)

BL_SYSFS=${BL_SYSFS:-/sys/class/power_supply}
BL_CONF=${BL_CONF:-/etc/battery-limit.conf}
BL_STATE_DIR=${BL_STATE_DIR:-/var/lib/battery-limit}
BL_DRAIN_UA=50000        # current_now below -50 mA while holding on USB = the battery is feeding the system

bl_defaults() {
    STOP=60 START=50 MIN_FORCE=20 TEMP_MAX=40 TEMP_RESUME=38 POLL=30 DRAIN_GRACE=60 BACKEND=auto
}

bl_isnum() { case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }

bl_validate() {
    for _k in STOP START MIN_FORCE TEMP_MAX TEMP_RESUME POLL DRAIN_GRACE; do
        eval "_v=\$$_k"
        bl_isnum "$_v" || { err "config: $_k must be a number (got '$_v')"; return 1; }
    done
    [ "$MIN_FORCE" -lt "$START" ] && [ "$START" -lt "$STOP" ] && [ "$STOP" -le 100 ] \
        || { err "config: need MIN_FORCE < START < STOP <= 100 (got $MIN_FORCE/$START/$STOP)"; return 1; }
    [ "$TEMP_RESUME" -lt "$TEMP_MAX" ] || { err "config: TEMP_RESUME must be below TEMP_MAX"; return 1; }
    [ "$POLL" -ge 5 ] || { err "config: POLL must be at least 5 seconds"; return 1; }
    case "$BACKEND" in auto|behaviour|thresholds|notify) ;; *) err "config: unknown BACKEND '$BACKEND'"; return 1 ;; esac
}

# the conf file is sourced as root: keep it root-owned (/etc)
bl_load_conf() {
    bl_defaults
    # shellcheck disable=SC1090
    [ -r "$BL_CONF" ] && . "$BL_CONF"
    bl_validate
}

bl_log() {
    has_cmd logger && logger -t battery-limit -- "$*"
    [ -t 2 ] && log "$*"
    return 0
}

bl_sleep() { sleep "$1"; }
bl_now()   { date +%s; }

# read the first line of a file ("" if unreadable)
bl_rd() {
    _v=
    [ -r "$1" ] && IFS= read -r _v < "$1"
    printf '%s' "$_v"
}

bl_find_battery() {
    BL_BAT=
    for _d in "$BL_SYSFS"/*; do
        [ "$(bl_rd "$_d/type")" = Battery ] && [ -r "$_d/capacity" ] && { BL_BAT=$_d; return 0; }
    done
    return 1
}

# 1 if any external supply (USB, mains, wireless) is online
bl_online() {
    for _d in "$BL_SYSFS"/*; do
        case "$(bl_rd "$_d/type")" in Battery|Unknown|'') continue ;; esac
        [ "$(bl_rd "$_d/online")" = 1 ] && { printf 1; return; }
    done
    printf 0
}

# sets BL_CAP, BL_TEMP (tenths of C), BL_STATUS, BL_CUR (uA), BL_ONLINE
bl_read_state() {
    [ -n "${BL_BAT:-}" ] || bl_find_battery || return 1
    BL_CAP=$(bl_rd "$BL_BAT/capacity")
    BL_TEMP=$(bl_rd "$BL_BAT/temp")
    BL_STATUS=$(bl_rd "$BL_BAT/status")
    BL_CUR=$(bl_rd "$BL_BAT/current_now")
    BL_ONLINE=$(bl_online)
    bl_isnum "$BL_CAP" || return 1
    bl_isnum "$BL_TEMP" || BL_TEMP=0
    case "$BL_CUR" in ''|*[!0-9-]*) BL_CUR=0 ;; esac
}

# --- decision -------------------------------------------------------------
# State kept between calls: BL_SOC (HOLD|ALLOW by charge level), BL_THERMAL (0|1).
# bl_decide sets BL_NEXT (HOLD|ALLOW) from BL_CAP, BL_TEMP, BL_ONLINE.
BL_SOC=${BL_SOC:-ALLOW}
BL_THERMAL=${BL_THERMAL:-0}
bl_decide() {
    if [ "$BL_CAP" -ge "$STOP" ]; then BL_SOC=HOLD
    elif [ "$BL_CAP" -le "$START" ]; then BL_SOC=ALLOW; fi

    if [ "$BL_TEMP" -ge $((TEMP_MAX * 10)) ]; then BL_THERMAL=1
    elif [ "$BL_TEMP" -le $((TEMP_RESUME * 10)) ]; then BL_THERMAL=0; fi

    if [ "$BL_ONLINE" != 1 ] || [ "$BL_CAP" -le "$MIN_FORCE" ]; then BL_NEXT=ALLOW
    elif [ "$BL_THERMAL" = 1 ]; then BL_NEXT=HOLD
    else BL_NEXT=$BL_SOC; fi
}

# --- drain guard ----------------------------------------------------------
# While holding on an external supply, the battery must not feed the system.
# If it does for DRAIN_GRACE seconds, holding makes things worse: give up.
BL_DRAIN_SINCE=
# Only the current counts: with charging inhibited the firmware reports "Discharging"
# even when the battery is idle (a few hundred uA), which is the normal held state.
bl_draining() {
    [ "$BL_ONLINE" = 1 ] && [ "$BL_CUR" -lt "-$BL_DRAIN_UA" ]
}
# bl_guard HOLDING(0|1): returns 1 when the drain persisted past the grace period
bl_guard() {
    if [ "$1" = 1 ] && bl_draining; then
        [ -n "$BL_DRAIN_SINCE" ] || BL_DRAIN_SINCE=$(bl_now)
        [ $(($(bl_now) - BL_DRAIN_SINCE)) -ge "$DRAIN_GRACE" ] && return 1
    else
        BL_DRAIN_SINCE=
    fi
    return 0
}

# --- backend loading ------------------------------------------------------
bl_load_backend() {
    _want=$BACKEND
    [ "$_want" = auto ] && _want="behaviour thresholds notify"
    for _b in $_want; do
        _f=$PS_ROOT/lib/battery/$_b.sh
        [ -r "$_f" ] || continue
        BK_HW=0 BK_NOCONTROL=0
        # shellcheck disable=SC1090
        . "$_f"
        if bk_available; then BL_BACKEND=$_b; return 0; fi
    done
    err "no usable backend (BACKEND=$BACKEND)"
    return 1
}

# --- self-test ------------------------------------------------------------
# Returns 0 PASS, 3 PARTIAL (battery full: proves "no drain" only), 1 FAIL.
# Always leaves charging allowed.
bl_selftest() {
    bl_read_state || { err "cannot read the battery"; return 1; }
    [ "$BL_ONLINE" = 1 ] || { err "no external power: connect the charger first"; return 1; }
    _charging=0
    [ "$BL_STATUS" = Charging ] && [ "$BL_CAP" -lt 100 ] && _charging=1
    trap 'bk_allow >/dev/null 2>&1; exit 1' INT TERM
    _rc=0

    if ! bk_hold; then err "backend refused to hold"; bk_allow >/dev/null 2>&1; trap - INT TERM; return 1; fi
    _i=0; _ok=0
    while [ "$_i" -lt 10 ]; do
        [ "$(bk_state)" = hold ] && { _ok=1; break; }
        bl_sleep 1; _i=$((_i + 1))
    done
    [ "$_ok" = 1 ] || { err "hold was not confirmed by the device"; _rc=1; }

    if [ "$_rc" = 0 ]; then
        bl_sleep 10
        _i=0
        while [ "$_i" -lt 6 ]; do
            bk_hold >/dev/null 2>&1                # refresh the module's dead-man
            bl_read_state
            log "hold: cap=$BL_CAP% status=$BL_STATUS current=${BL_CUR}uA"
            if bl_draining; then err "the battery feeds the system while holding (drain)"; _rc=1; break; fi
            bl_sleep 5; _i=$((_i + 1))
        done
    fi
    if [ "$_rc" = 0 ] && [ "$_charging" = 1 ]; then
        { [ "$BL_STATUS" != Charging ] && [ "$BL_CUR" -le 50000 ]; } \
            || { err "charging did not stop (status=$BL_STATUS current=${BL_CUR}uA)"; _rc=1; }
    fi

    bk_allow >/dev/null 2>&1
    _i=0; _ok=0
    while [ "$_i" -lt 10 ]; do
        [ "$(bk_state)" = allow ] && { _ok=1; break; }
        bl_sleep 1; _i=$((_i + 1))
    done
    [ "$_ok" = 1 ] || { err "charging was NOT restored: run 'battery-limit allow' or reboot"; _rc=1; }
    if [ "$_rc" = 0 ] && [ "$_charging" = 1 ]; then
        _i=0; _ok=0
        while [ "$_i" -lt 20 ]; do
            bl_read_state
            [ "$BL_STATUS" = Charging ] && { _ok=1; break; }
            bl_sleep 1; _i=$((_i + 1))
        done
        [ "$_ok" = 1 ] || { err "charging did not resume after allow"; _rc=1; }
    fi
    trap - INT TERM

    if [ "$_rc" != 0 ]; then return 1; fi
    if [ "$_charging" = 1 ]; then return 0; fi
    return 3
}
