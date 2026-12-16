#!/bin/sh
# thresholds.sh - battery-limit backend: charge_control_{start,end}_threshold.
# The hardware does the hysteresis, so the daemon only programs the thresholds once.
# POSIX sh, sourced.

BK_HW=1

bk_available() {
    bl_find_battery && [ -r "$BL_BAT/charge_control_end_threshold" ] \
        && [ -r "$BL_BAT/charge_control_start_threshold" ]
}
bk_describe() { printf 'charge_control thresholds on %s (hardware hysteresis)' "$(basename "$BL_BAT")"; }

bk_init() {
    printf '%s\n' "$STOP" > "$BL_BAT/charge_control_end_threshold" || return 1
    printf '%s\n' "$START" > "$BL_BAT/charge_control_start_threshold"
}
bk_hold()  { bk_init; }
bk_allow() { printf '%s\n' 100 > "$BL_BAT/charge_control_end_threshold"; }

bk_state() {
    _e=$(bl_rd "$BL_BAT/charge_control_end_threshold")
    if bl_isnum "$_e" && [ "$_e" -lt 100 ]; then printf hold; else printf allow; fi
}
