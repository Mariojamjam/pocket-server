#!/bin/sh
# behaviour.sh - battery-limit backend: standard power_supply "charge_behaviour".
# Works on any supply that lists "inhibit-charge" (mainline drivers, or the
# pocket_chglim module on Qualcomm pmic_glink phones). POSIX sh, sourced.

BK_PSY=

bk_find() {
    for _d in "$BL_SYSFS"/*; do
        [ -r "$_d/charge_behaviour" ] || continue
        _c=$(bl_rd "$_d/charge_behaviour" | tr -d '[]')
        case " $_c " in *" inhibit-charge "*) BK_PSY=$_d; return 0 ;; esac
    done
    return 1
}

bk_available() { bk_find; }
bk_describe()  { printf 'charge_behaviour on %s' "$(basename "$BK_PSY")"; }
bk_init()      { return 0; }
bk_hold()      { printf '%s\n' inhibit-charge > "$BK_PSY/charge_behaviour"; }
bk_allow()     { printf '%s\n' auto > "$BK_PSY/charge_behaviour"; }

bk_state() {
    _raw=$(bl_rd "$BK_PSY/charge_behaviour")
    _cur=$(printf '%s' "$_raw" | sed -n 's/.*\[\(.*\)\].*/\1/p')
    [ -n "$_cur" ] || _cur=$_raw
    case "$_cur" in
        inhibit-charge) printf hold ;;
        auto)           printf allow ;;
        *)              printf other ;;
    esac
}
