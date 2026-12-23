#!/bin/sh
# direct.sh - direct path: this device answers on its own public address. POSIX sh.
# Sourced by cmd/reach (as root) after lib/reach.sh. Needs systemd.
#
# Only works where the router lets traffic in: TCP 80 and 443 allowed (IPv6) or
# forwarded (IPv4) to this device. `pocket-server reach doctor` tells.
#   - a dynamic-DNS name (deSEC or dynv6) follows the device's address (systemd timer)
#   - the Traefik gateway of `pocket-server service setup` serves
#     https://<hostname>/<name>/ on 80/443 with automatic (ACME) certificates, same
#     path rules as the funnel provider: prefix kept, --strip, or / for the root
# Own domain: point a CNAME at the dynamic name. Needs the container runtime and
# the gateway (service setup --profile standard).

DIRECT_CONF=$REACH_DIR/direct.conf
DIRECT_SVC=$REACH_DIR/direct.services
DDNS_CURL=$REACH_DIR/ddns.curl          # curl config holding the token (mode 600)
DDNS_LAST=$REACH_DIR/ddns.last
CADDYFILE=/etc/caddy/Caddyfile          # used by earlier versions; migrated away on setup

_direct_ready() {
    [ -n "$(conf_get "$DIRECT_CONF" hostname)" ] \
        || { err "run first: pocket-server reach direct setup desec|dynv6 <hostname>"; return 1; }
}

# direct_render - Traefik routes for the direct hostname, from the services list.
# Each service gets an HTTPS router (ACME), an HTTP router redirecting to HTTPS,
# and, under a prefix, a redirect of the bare path (/app -> /app/).
direct_render() {
    _dh=$(conf_get "$DIRECT_CONF" hostname)
    printf '# managed by pocket-server reach direct; edits are overwritten\nhttp:\n  routers:\n'
    [ ! -f "$DIRECT_SVC" ] || while read -r _n _p _m; do
        _id=reach-direct-$_n; [ "$_n" != / ] || _id=reach-direct--root
        if [ "$_n" = / ]; then _rule="Host(\`$_dh\`)"; _prio=1
        else _rule="Host(\`$_dh\`) \&\& (Path(\`/$_n\`) || PathPrefix(\`/$_n/\`))"; _prio=$((100 + ${#_n}))
        fi
        _mw=
        [ "$_n" = / ] || _mw="$_id-slash"
        [ "$_m" != strip ] || [ "$_n" = / ] || _mw="$_mw, $_id-strip"
        printf '    %s:\n      rule: "%s"\n      entryPoints: [websecure]\n      service: %s\n      priority: %s\n      tls:\n        certResolver: pocket\n' \
            "$_id" "$_rule" "$_id" "$_prio" | sed 's/\\&/\&/g'
        [ -z "$_mw" ] || printf '      middlewares: [%s]\n' "$_mw"
        printf '    %s-http:\n      rule: "%s"\n      entryPoints: [web]\n      service: %s\n      priority: %s\n      middlewares: [reach-direct-https]\n' \
            "$_id" "$_rule" "$_id" "$_prio" | sed 's/\\&/\&/g'
    done < "$DIRECT_SVC"
    printf '  middlewares:\n    reach-direct-https:\n      redirectScheme:\n        scheme: https\n'
    [ ! -f "$DIRECT_SVC" ] || while read -r _n _p _m; do
        [ "$_n" != / ] || continue
        printf '    reach-direct-%s-slash:\n      redirectRegex:\n        regex: "^(https?://[^/]+/%s)$"\n        replacement: "${1}/"\n' "$_n" "$_n"
        [ "$_m" != strip ] || printf '    reach-direct-%s-strip:\n      stripPrefix:\n        prefixes: ["/%s"]\n' "$_n" "$_n"
    done < "$DIRECT_SVC"
    printf '  services:\n'
    [ ! -f "$DIRECT_SVC" ] || while read -r _n _p _m; do
        printf '    reach-direct-%s:\n      loadBalancer:\n        servers:\n          - url: "http://127.0.0.1:%s"\n' \
            "$( [ "$_n" = / ] && printf -- '-root' || printf '%s' "$_n")" "$_p"
    done < "$DIRECT_SVC"
}

# _direct_gateway - the Traefik gateway is running and serves 80/443 for the hostname
_direct_gateway() {
    [ "$(conf ingress none)" = traefik ] \
        || { err "the direct path is served by the gateway: run pocket-server service setup --profile standard"; return 3; }
    _dh=$(conf_get "$DIRECT_CONF" hostname)
    [ "$(conf direct_domain)" = "$_dh" ] && return 0
    kv_set "$SVC_CONF" direct_domain "$_dh" && infra_apply
}

# _direct_caddy_migrate - earlier versions served the direct path with Caddy
_direct_caddy_migrate() {
    grep -qs '^# managed by pocket-server reach direct' "$CADDYFILE" || return 0
    systemctl disable --now caddy.service >/dev/null 2>&1
    if [ -e "$CADDYFILE.orig" ]; then mv "$CADDYFILE.orig" "$CADDYFILE"; else rm -f "$CADDYFILE"; fi
    log "Caddy stopped and disabled; the gateway (Traefik) now serves the direct path"
}

_direct_apply() {
    _direct_gateway || return
    _direct_caddy_migrate
    direct_render | write_atomic "$TRAEFIK_DYNAMIC/reach-direct.yaml"
}

# ddns_query PROVIDER HOSTNAME V4 V6 - query arguments for curl, one per line.
# V4 empty: no A record (removed). V6 empty: leave the AAAA record as it is.
ddns_query() {
    case "$1" in
        desec) printf 'hostname=%s\nmyipv4=%s\nmyipv6=%s\n' "$2" "$3" "${4:-preserve}" ;;
        dynv6) printf 'zone=%s\nipv4=%s\n' "$2" "${3:--}"
               [ -z "$4" ] || printf 'ipv6=%s\n' "$4" ;;
    esac
}

# direct_ddns_update - send the current addresses when they changed (run by the timer)
direct_ddns_update() {
    _direct_ready || return 1
    _v6=$(ip -6 addr show scope global 2>/dev/null | reach_pick_v6)
    _v4=
    [ "$(conf_get "$DIRECT_CONF" ipv4)" != yes ] || _v4=$(reach_public_v4)
    [ "$_v4 $_v6" != "$(cat "$DDNS_LAST" 2>/dev/null)" ] || return 0
    set --
    for _q in $(ddns_query "$(conf_get "$DIRECT_CONF" provider)" "$(conf_get "$DIRECT_CONF" hostname)" "$_v4" "$_v6"); do
        set -- "$@" --data-urlencode "$_q"
    done
    curl -fsS -m 20 -G -K "$DDNS_CURL" "$@" >/dev/null || { err "dynamic DNS update failed"; return 1; }
    printf '%s\n' "$_v4 $_v6" > "$DDNS_LAST"
    log "dynamic DNS updated: ${_v4:-no IPv4} ${_v6:-no IPv6}"
}

_direct_timer() {
    cat > /etc/systemd/system/pocket-ddns.service <<EOF2
[Unit]
Description=pocket-server: dynamic DNS update
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=$PS_ROOT/pocket-server reach direct ddns-update
EOF2
    cat > /etc/systemd/system/pocket-ddns.timer <<EOF2
[Unit]
Description=pocket-server: dynamic DNS update

[Timer]
OnBootSec=1min
OnUnitActiveSec=5min

[Install]
WantedBy=timers.target
EOF2
    systemctl daemon-reload && systemctl enable --now pocket-ddns.timer >/dev/null 2>&1
}

# allow web ports when the pocket-server firewall is loaded
_direct_firewall() {
    [ -d /etc/nftables.d ] && has_cmd nft && nft list table inet filter >/dev/null 2>&1 || return 0
    cat > /etc/nftables.d/20-pocket-server-web.nft <<'EOF2'
table inet filter {
    chain input {
        tcp dport { 80, 443 } accept comment "pocket-server: web (reach direct)"
        udp dport 443 accept comment "pocket-server: web, HTTP/3 (reach direct)"
    }
}
EOF2
    nft -c -f /etc/nftables.nft && nft -f /etc/nftables.nft && log "firewall: opened 80 and 443" \
        || { rm -f /etc/nftables.d/20-pocket-server-web.nft; warn "could not open 80/443 in the firewall"; }
}

direct_setup() {
    _pr=; _h=; _4=no
    while [ $# -gt 0 ]; do
        case "$1" in
            --ipv4) _4=yes ;;
            -*)     err "unknown option: $1"; return 1 ;;
            *)      if [ -z "$_pr" ]; then _pr=$1; else _h=$1; fi ;;
        esac
        shift
    done
    case "$_pr" in desec|dynv6) ;; *) err "usage: direct setup desec|dynv6 <hostname> [--ipv4]"; return 1 ;; esac
    case "$_h" in ''|*[!a-z0-9.-]*|*.) err "invalid hostname: $_h"; return 1 ;; esac
    has_systemd || { err "only systemd is supported for now"; return 1; }
    [ "$(conf ingress none)" = traefik ] \
        || { err "the direct path is served by the gateway: run pocket-server service setup --profile standard first"; return 3; }
    reach_need curl || return 1
    reach_dir_init || return 1
    reach_secret "$_pr token for $_h" DDNS_TOKEN || return 1
    case "$REACH_SECRET" in *'"'*|*'\'*) err "the token cannot contain quotes or backslashes"; return 1 ;; esac
    ( umask 077
      case "$_pr" in
          desec) printf 'url = "https://update.dedyn.io/"\nuser = "%s:%s"\n' "$_h" "$REACH_SECRET" ;;
          dynv6) printf 'url = "https://dynv6.com/api/update"\ndata-urlencode = "token=%s"\n' "$REACH_SECRET" ;;
      esac > "$DDNS_CURL" )
    REACH_SECRET=
    printf 'provider=%s\nhostname=%s\nipv4=%s\n' "$_pr" "$_h" "$_4" > "$DIRECT_CONF"
    rm -f "$DDNS_LAST"
    direct_ddns_update || return 1
    _direct_timer || return 1
    _direct_firewall
    _direct_apply || return 1
    log "https://$_h/ is served by this device once the router lets TCP 80 and 443 in"
    log "publish: pocket-server reach direct add <name> <port>    check: pocket-server reach doctor"
    reach_ssh_warn
}

direct_add() {
    _n=; _l=; _m=keep
    while [ $# -gt 0 ]; do
        case "$1" in
            --strip) _m=strip ;;
            -*)      err "unknown option: $1"; return 1 ;;
            *)       if [ -z "$_n" ]; then _n=$1; else _l=$1; fi ;;
        esac
        shift
    done
    [ -n "$_l" ] || { err "usage: direct add <name|/> <port> [--strip]"; return 1; }
    [ "$_n" = / ] || reach_name_ok "$_n" \
        || { err "invalid name '$_n' (lowercase letters, digits, dashes; or / for the root)"; return 1; }
    _direct_ready && reach_local_port "$_l" || return 1
    svc_set "$DIRECT_SVC" "$_n" "$_l" "$_m" && _direct_apply || return 1
    if [ "$_n" = / ]; then log "public: https://$(conf_get "$DIRECT_CONF" hostname)/"
    else log "public: https://$(conf_get "$DIRECT_CONF" hostname)/$_n/"
    fi
}

direct_remove() {
    [ $# = 1 ] || { err "usage: direct remove <name|/>"; return 1; }
    _direct_ready && svc_del "$DIRECT_SVC" "$1" && _direct_apply || return 1
    log "removed $1"
}

direct_list() {
    _direct_ready || return 1
    _h=$(conf_get "$DIRECT_CONF" hostname)
    [ -f "$DIRECT_SVC" ] || return 0
    while read -r _n _p _m; do
        if [ "$_n" = / ]; then printf 'https://%s/  ->  127.0.0.1:%s\n' "$_h" "$_p"
        else printf 'https://%s/%s/  ->  127.0.0.1:%s (%s)\n' "$_h" "$_n" "$_p" "$_m"
        fi
    done < "$DIRECT_SVC"
}

direct_status() {
    _direct_ready || return 1
    printf 'hostname:  %s (%s, IPv4 published: %s)\n' "$(conf_get "$DIRECT_CONF" hostname)" \
        "$(conf_get "$DIRECT_CONF" provider)" "$(conf_get "$DIRECT_CONF" ipv4)"
    printf 'last sent: %s\n' "$(cat "$DDNS_LAST" 2>/dev/null)"
    printf 'timer:     %s\n' "$(systemctl is-active pocket-ddns.timer 2>/dev/null)"
    printf 'gateway:   %s\n' "$(docker inspect --format '{{.State.Status}}' pocket-infrastructure-traefik-1 2>/dev/null || printf 'not running')"
}

direct_off() {
    systemctl disable --now pocket-ddns.timer >/dev/null 2>&1
    rm -f "$TRAEFIK_DYNAMIC/reach-direct.yaml"
    if [ -n "$(conf direct_domain)" ]; then kv_del "$SVC_CONF" direct_domain; infra_apply >/dev/null; fi
    rm -f /etc/systemd/system/pocket-ddns.timer /etc/systemd/system/pocket-ddns.service
    systemctl daemon-reload
    if [ -f /etc/nftables.d/20-pocket-server-web.nft ]; then
        rm -f /etc/nftables.d/20-pocket-server-web.nft
        ! nft list table inet filter >/dev/null 2>&1 || nft -f /etc/nftables.nft
    fi
    log "direct path off: DDNS timer stopped, the gateway no longer answers on 80/443 (config kept in $REACH_DIR; the DNS record stays as last sent)"
}
