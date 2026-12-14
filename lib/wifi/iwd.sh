#!/bin/sh
# iwd.sh - pocket-server wifi backend for iwd (iwctl). POSIX sh only.
# Implements the wifi_* contract consumed by bin/wifi.
#
# Contract (all functions normalized, iwd-specific details hidden here):
#   wifi_available            -> 0 if this backend can drive wifi on this host
#   wifi_device               -> prints the wireless station device name
#   wifi_scan                 -> triggers a scan (returns once kicked off)
#   wifi_list                 -> one network per line, TAB-separated fields:
#                                  connected(0|1) <TAB> ssid <TAB> security <TAB> signal(0-4)
#   wifi_current              -> prints the connected SSID, or nothing
#   wifi_connect SSID         -> connect to a visible network (iwctl prompts for the
#                                passphrase itself, hidden; never passed via argv)
#   wifi_connect_hidden SSID  -> connect to a hidden network by name
#   wifi_disconnect           -> disconnect the station
#   wifi_forget SSID          -> remove a saved network
#   wifi_hidden_count         -> prints how many hidden APs are nearby
#
# security tokens are iwd's own: psk | open | 8021x | wep

_IWD_ESC=$(printf '\033')
_IWD_DEV=""

# strip ANSI SGR escape sequences from stdin
_iwd_strip() { sed "s/${_IWD_ESC}\[[0-9;]*m//g"; }

wifi_device() {
    if [ -z "$_IWD_DEV" ]; then
        _IWD_DEV=$(iwctl device list 2>/dev/null | _iwd_strip \
            | awk '/station[ \t]*$/ { print $1; exit }')
    fi
    printf '%s\n' "$_IWD_DEV"
}

wifi_available() {
    command -v iwctl >/dev/null 2>&1 || return 1
    [ -n "$(wifi_device)" ] || return 1
    return 0
}

wifi_scan() {
    dev=$(wifi_device)
    [ -n "$dev" ] || return 1
    # scan runs asynchronously in iwd; "already in progress" is harmless
    iwctl station "$dev" scan >/dev/null 2>&1
    return 0
}

# parse `iwctl station <dev> get-networks` (raw, with colors) into the
# normalized TAB-separated form. Reads raw because signal strength is encoded
# as filled vs. gray stars, which only the escape positions reveal.
wifi_list() {
    dev=$(wifi_device)
    [ -n "$dev" ] || return 1
    iwctl station "$dev" get-networks 2>/dev/null | awk -v ESC="$_IWD_ESC" '
    {
        raw = $0
        clean = raw
        gsub(ESC "\\[[0-9;]*m", "", clean)

        if (clean ~ /Network name/)        next
        if (clean ~ /Available networks/)  next
        if (clean ~ /^[ \t]*-+[ \t]*$/)    next
        if (clean ~ /^[ \t]*$/)            next

        connected = (clean ~ /^[ \t]*>/) ? 1 : 0

        # signal: drop the connected-marker escapes, then count the stars that
        # appear before the first remaining gray (empty-bar) escape.
        sig = raw
        gsub(ESC "\\[1;90m> " ESC "\\[0m", "", sig)
        gi = index(sig, ESC "[1;90m")
        pre = (gi > 0) ? substr(sig, 1, gi - 1) : sig
        strength = gsub(/\*/, "*", pre)
        if (strength > 4) strength = 4

        # ssid + security from the de-colored line
        line = clean
        sub(/^[ \t]*>?[ \t]*/, "", line)   # drop marker + leading spaces
        sub(/[ \t*]+$/, "", line)          # drop trailing stars + spaces
        if (match(line, /[ \t]+[^ \t]+$/)) {
            security = substr(line, RSTART, RLENGTH)
            sub(/^[ \t]+/, "", security)
            ssid = substr(line, 1, RSTART - 1)
        } else {
            security = ""
            ssid = line
        }
        sub(/[ \t]+$/, "", ssid)
        if (ssid == "") next

        printf "%d\t%s\t%s\t%d\n", connected, ssid, security, strength
    }'
}

wifi_current() {
    dev=$(wifi_device)
    [ -n "$dev" ] || return 1
    iwctl station "$dev" show 2>/dev/null | _iwd_strip | awk '
        /Connected network/ {
            sub(/^.*Connected network[ \t]+/, "")
            sub(/[ \t]+$/, "")
            print
            exit
        }'
}

# connect runs iwctl on the controlling terminal so iwctl can prompt for the
# passphrase itself (hidden). The passphrase never passes through this script.
wifi_connect() {
    dev=$(wifi_device)
    [ -n "$dev" ] || return 1
    iwctl station "$dev" connect "$1"
}

wifi_connect_hidden() {
    dev=$(wifi_device)
    [ -n "$dev" ] || return 1
    iwctl station "$dev" connect-hidden "$1"
}

wifi_disconnect() {
    dev=$(wifi_device)
    [ -n "$dev" ] || return 1
    iwctl station "$dev" disconnect >/dev/null 2>&1
}

wifi_forget() {
    iwctl known-networks "$1" forget >/dev/null 2>&1
}

wifi_hidden_count() {
    dev=$(wifi_device)
    [ -n "$dev" ] || return 1
    iwctl station "$dev" get-hidden-access-points 2>/dev/null | _iwd_strip \
        | grep -cE '^[ ]*([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}'
}
