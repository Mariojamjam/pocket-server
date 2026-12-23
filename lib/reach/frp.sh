#!/bin/sh
# frp.sh - publish through your own server (VPS) running frps. POSIX sh.
# Sourced by cmd/reach (as root) after lib/reach.sh. Needs systemd.
#
# A service is either a web site on a subdomain the VPS answers for
#   http://<name>.<domain>  ->  http://127.0.0.1:<port>        (setup --domain)
# or a raw TCP port on the VPS
#   <server>:<remote-port>  ->  127.0.0.1:<port>               (add --remote-port)
# Server side: config/reach/frps.toml.example.

FRP_CONF=$REACH_DIR/frp.conf
FRP_SVC=$REACH_DIR/frp.services
FRP_TOKEN=$REACH_DIR/frp.token
FRP_TOML=$REACH_DIR/frpc.toml

_frp_ready() {
    [ -n "$(conf_get "$FRP_CONF" server)" ] \
        || { err "run first: pocket-server reach public frp setup <server>"; return 1; }
}

# frp_render - frpc.toml from the conf, the token and the services list
frp_render() {
    _d=$(conf_get "$FRP_CONF" domain)
    printf 'serverAddr = "%s"\nserverPort = %s\nauth.method = "token"\nauth.token = "%s"\n' \
        "$(conf_get "$FRP_CONF" server)" "$(conf_get "$FRP_CONF" port)" "$(cat "$FRP_TOKEN")"
    [ -f "$FRP_SVC" ] || return 0
    while read -r _n _p _r; do
        printf '\n[[proxies]]\nname = "%s"\nlocalIP = "127.0.0.1"\nlocalPort = %s\n' "$_n" "$_p"
        if [ "${_r#service:}" != "$_r" ]; then printf 'type = "http"\ncustomDomains = ["%s"]\n' "$_n"
        elif [ "$_r" = - ]; then printf 'type = "http"\ncustomDomains = ["%s.%s"]\n' "$_n" "$_d"
        else printf 'type = "tcp"\nremotePort = %s\n' "$_r"
        fi
    done < "$FRP_SVC"
}

_frp_apply() {
    ( umask 077; frp_render > "$FRP_TOML.new" ) || return 1
    frpc verify -c "$FRP_TOML.new" >/dev/null \
        || { err "frpc rejected the config; nothing changed"; rm -f "$FRP_TOML.new"; return 1; }
    mv "$FRP_TOML.new" "$FRP_TOML"
    reach_unit frpc "frp client" "$(command -v frpc) -c $FRP_TOML"
}

frp_setup() {
    _s=; _p=7000; _d=
    while [ $# -gt 0 ]; do
        case "$1" in
            --port)   [ $# -ge 2 ] || { err "--port needs a value"; return 1; }; _p=$2; shift ;;
            --domain) [ $# -ge 2 ] || { err "--domain needs a value"; return 1; }; _d=$2; shift ;;
            -*)       err "unknown option: $1"; return 1 ;;
            *)        _s=$1 ;;
        esac
        shift
    done
    case "$_s" in ''|*[!A-Za-z0-9.:-]*) err "usage: frp setup <server> [--port N] [--domain D]"; return 1 ;; esac
    case "$_d" in *[!a-z0-9.-]*) err "invalid domain: $_d"; return 1 ;; esac
    reach_port_ok "$_p" || { err "invalid port: $_p"; return 1; }
    has_systemd || { err "only systemd is supported for now"; return 1; }
    reach_need frp || return 1
    reach_dir_init || return 1
    reach_secret "frp token (auth.token of your frps)" FRP_AUTH_TOKEN || return 1
    case "$REACH_SECRET" in *'"'*|*'\'*) err "the token cannot contain quotes or backslashes"; return 1 ;; esac
    ( umask 077; printf '%s\n' "$REACH_SECRET" > "$FRP_TOKEN" ); REACH_SECRET=
    printf 'server=%s\nport=%s\ndomain=%s\n' "$_s" "$_p" "$_d" > "$FRP_CONF"
    _frp_apply || return 1
    log "frp client running and enabled at boot. Publish: pocket-server reach public frp add <name> <port>"
}

frp_add() {
    _n=; _l=; _r=-
    while [ $# -gt 0 ]; do
        case "$1" in
            --remote-port) [ $# -ge 2 ] || { err "--remote-port needs a value"; return 1; }; _r=$2; shift ;;
            -*) err "unknown option: $1"; return 1 ;;
            *)  if [ -z "$_n" ]; then _n=$1; else _l=$1; fi ;;
        esac
        shift
    done
    [ -n "$_l" ] || { err "usage: frp add <name> <port> [--remote-port N]"; return 1; }
    reach_name_ok "$_n" || { err "invalid name '$_n' (lowercase letters, digits, dashes)"; return 1; }
    _frp_ready && reach_local_port "$_l" || return 1
    _d=$(conf_get "$FRP_CONF" domain)
    if [ "$_r" = - ]; then
        [ -n "$_d" ] || { err "no domain set (frp setup --domain D); or publish a TCP port with --remote-port N"; return 1; }
    else
        reach_port_ok "$_r" || { err "invalid remote port: $_r"; return 1; }
    fi
    svc_set "$FRP_SVC" "$_n" "$_l" "$_r" && _frp_apply || return 1
    if [ "$_r" = - ]; then log "published: http://$_n.$_d/ (through the vhost port of your frps)"
    else log "published: $(conf_get "$FRP_CONF" server):$_r"
    fi
}

frp_remove() {
    [ $# = 1 ] || { err "usage: frp remove <name>"; return 1; }
    _frp_ready && svc_del "$FRP_SVC" "$1" && _frp_apply || return 1
    log "removed $1"
}

frp_list() {
    _frp_ready || return 1
    _d=$(conf_get "$FRP_CONF" domain); _s=$(conf_get "$FRP_CONF" server)
    printf 'server:  %s:%s (%s)\n' "$_s" "$(conf_get "$FRP_CONF" port)" "$(systemctl is-active pocket-frpc.service 2>/dev/null)"
    [ -f "$FRP_SVC" ] || return 0
    while read -r _n _p _r; do
        if [ "$_r" = - ]; then printf 'http://%s.%s/  ->  127.0.0.1:%s\n' "$_n" "$_d" "$_p"
        else printf '%s:%s  ->  127.0.0.1:%s\n' "$_s" "$_r" "$_p"
        fi
    done < "$FRP_SVC"
}

frp_off() {
    reach_unit_off frpc
    log "frp client stopped and disabled (config kept in $REACH_DIR; setup starts it again)"
}

# frp_host_add FQDN PORT OWNER - a full hostname served over HTTP by frps (from service link)
frp_host_add() {
    _frp_ready || return 1
    [ -n "$(conf_get "$FRP_CONF" domain)" ] || { err "frp was set up without --domain: it cannot serve hostnames"; return 1; }
    _o=$(awk -v h="$1" '$1 == h {print $3}' "$FRP_SVC" 2>/dev/null)
    [ -z "$_o" ] || [ "$_o" = "$3" ] || { err "$1 is already published by $_o"; return 1; }
    svc_set "$FRP_SVC" "$1" "$2" "$3" && _frp_apply || return 1
    log "public: http://$1/ (FRP)"
}

# frp_host_remove FQDN OWNER - only when OWNER published it
frp_host_remove() {
    [ "$(awk -v h="$1" '$1 == h {print $3}' "$FRP_SVC" 2>/dev/null)" = "$2" ] || return 0
    svc_del "$FRP_SVC" "$1" && _frp_apply
}
