#!/bin/sh
# funnel.sh - public HTTPS without a domain, through Tailscale Funnel. POSIX sh.
# Sourced by cmd/reach (as root) after lib/reach.sh and lib/reach/tailscale.sh.
#
# Every service is a path on this device's tailnet name:
#   https://<device>.<tailnet>.ts.net/<name>/  ->  http://127.0.0.1:<port>/<name>/
# The app sees the full path, so configure it with base path /<name>. With --strip
# it sees / instead (apps that only use relative links). NAME "/" mounts an app
# at the root of the port, for apps that cannot live under a subpath.
# Funnel only offers ports 443, 8443 and 10000, and everything mounted on a port
# is public. tailscale keeps the mounts; nothing is stored by pocket-server.

_funnel_ready() {
    has_cmd tailscale && _ts_running \
        || { err "join a tailnet first: pocket-server reach private tailscale up"; return 1; }
}

_funnel_port_ok() {
    case "$1" in
        443|8443|10000) ;;
        *) err "Funnel only offers ports 443, 8443 and 10000"; return 1 ;;
    esac
}

# _funnel_args "$@" - parse NAME [PORT] [--strip] [--port N] into _f_name _f_local _f_strip _f_pub
_funnel_args() {
    _f_name=; _f_local=; _f_strip=0; _f_pub=443
    while [ $# -gt 0 ]; do
        case "$1" in
            --strip) _f_strip=1 ;;
            --port)  [ $# -ge 2 ] || { err "--port needs a value"; return 1; }; _f_pub=$2; shift ;;
            -*)      err "unknown option: $1"; return 1 ;;
            *)       if [ -z "$_f_name" ]; then _f_name=$1
                     elif [ -z "$_f_local" ]; then _f_local=$1
                     else err "unexpected argument: $1"; return 1
                     fi ;;
        esac
        shift
    done
    [ "$_f_name" = / ] || reach_name_ok "$_f_name" \
        || { err "invalid name '$_f_name' (lowercase letters, digits, dashes; or / for the root)"; return 1; }
    _funnel_port_ok "$_f_pub"
}

# funnel_target NAME PORT STRIP - where a mount proxies to
funnel_target() {
    if [ "$1" = / ] || [ "$3" = 1 ]; then printf 'http://127.0.0.1:%s\n' "$2"
    else printf 'http://127.0.0.1:%s/%s\n' "$2" "$1"
    fi
}

_funnel_mount() { if [ "$1" = / ]; then printf '/\n'; else printf '/%s\n' "$1"; fi; }

_funnel_url() {
    _u="https://$(_ts_dnsname)"
    [ "$2" = 443 ] || _u="$_u:$2"
    if [ "$1" = / ]; then printf '%s/\n' "$_u"; else printf '%s/%s/\n' "$_u" "$1"; fi
}

funnel_add() {
    _funnel_args "$@" || return 1
    [ -n "$_f_local" ] || { err "usage: funnel add <name|/> <port> [--strip] [--port N]"; return 1; }
    reach_local_port "$_f_local" || return 1
    _funnel_ready || return 1
    tailscale funnel --bg --https="$_f_pub" --set-path="$(_funnel_mount "$_f_name")" \
        "$(funnel_target "$_f_name" "$_f_local" "$_f_strip")" || return 1
    log "public: $(_funnel_url "$_f_name" "$_f_pub")"
    log "the device and tailnet names are public (certificate transparency log)"
}

funnel_remove() {
    _funnel_args "$@" || return 1
    _funnel_ready || return 1
    tailscale funnel --https="$_f_pub" --set-path="$(_funnel_mount "$_f_name")" off || return 1
    log "removed $(_funnel_url "$_f_name" "$_f_pub")"
}

funnel_list() {
    _funnel_ready || return 1
    tailscale funnel status
}
