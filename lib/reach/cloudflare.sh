#!/bin/sh
# cloudflare.sh - public HTTPS on your own domain, through a Cloudflare named tunnel.
# POSIX sh. Sourced by cmd/reach (as root) after lib/reach.sh. Needs systemd.
#
# Every service is a subdomain:  https://<name>.<domain>  ->  http://127.0.0.1:<port>
# The domain must be a zone in your Cloudflare account. `setup` logs in (prints a
# URL to open in any browser), creates the tunnel and starts it; add/remove edit
# the services list, re-render the config and restart the tunnel.

CF_CONF=$REACH_DIR/cloudflare.conf
CF_SVC=$REACH_DIR/cloudflare.services
CF_YML=$REACH_DIR/cloudflared.yml
CF_CERT=$REACH_DIR/cloudflare-cert.pem      # account login (needed by create / route dns)
CF_CRED=$REACH_DIR/cloudflare-tunnel.json   # tunnel credentials (needed by run)

_cf() { TUNNEL_ORIGIN_CERT=$CF_CERT cloudflared "$@"; }

_cf_ready() {
    [ -n "$(conf_get "$CF_CONF" tunnel)" ] \
        || { err "run first: pocket-server reach public cloudflare setup <domain>"; return 1; }
}

# cloudflare_render - the tunnel config, from the conf and the services list
cloudflare_render() {
    _t=$(conf_get "$CF_CONF" tunnel); _d=$(conf_get "$CF_CONF" domain)
    printf 'tunnel: %s\ncredentials-file: %s\ningress:\n' "$_t" "$CF_CRED"
    [ ! -f "$CF_SVC" ] || awk -v d="$_d" \
        '{h = (index($1, ".") ? $1 : $1 "." d); printf "  - hostname: %s\n    service: http://127.0.0.1:%s\n", h, $2}' "$CF_SVC"
    printf '  - service: http_status:404\n'
}

_cf_apply() {
    cloudflare_render > "$CF_YML.new" || return 1
    _cf tunnel --config "$CF_YML.new" ingress validate >/dev/null \
        || { err "cloudflared rejected the config; nothing changed"; rm -f "$CF_YML.new"; return 1; }
    mv "$CF_YML.new" "$CF_YML"
    reach_unit cloudflared "Cloudflare tunnel" \
        "$(command -v cloudflared) tunnel --no-autoupdate --config $CF_YML run"
}

cloudflare_setup() {
    _d=${1:-}
    case "$_d" in ''|*[!a-z0-9.-]*|*.) err "usage: cloudflare setup <domain>   (e.g. example.com)"; return 1 ;; esac
    has_systemd || { err "only systemd is supported for now"; return 1; }
    reach_need cloudflared || return 1
    reach_dir_init || return 1
    if [ ! -s "$CF_CERT" ]; then
        # login always writes ~/.cloudflared/cert.pem; keep it with the rest of our state
        _login=$HOME/.cloudflared/cert.pem
        [ ! -e "$_login" ] || { err "$_login already exists; move it away (or to $CF_CERT) and run setup again"; return 1; }
        log "open the URL below in any browser and authorize the zone $_d"
        cloudflared tunnel login && [ -s "$_login" ] || { err "login did not complete"; return 1; }
        mv "$_login" "$CF_CERT" && chmod 600 "$CF_CERT" || return 1
    fi
    if [ ! -s "$CF_CRED" ]; then
        _cf tunnel create --credentials-file "$CF_CRED" "pocket-$(hostname)" || return 1
    fi
    _t=$(sed -n 's/.*"TunnelID": *"\([^"]*\)".*/\1/p' "$CF_CRED")
    [ -n "$_t" ] || { err "no TunnelID in $CF_CRED"; return 1; }
    printf 'domain=%s\ntunnel=%s\n' "$_d" "$_t" > "$CF_CONF"
    _cf_apply || return 1
    log "tunnel running and enabled at boot. Publish: pocket-server reach public cloudflare add <name> <port>"
}

cloudflare_add() {
    [ $# = 2 ] || { err "usage: cloudflare add <name> <port>"; return 1; }
    reach_name_ok "$1" || { err "invalid name '$1' (lowercase letters, digits, dashes)"; return 1; }
    _cf_ready && reach_local_port "$2" || return 1
    _h="$1.$(conf_get "$CF_CONF" domain)"
    _cf tunnel route dns "$(conf_get "$CF_CONF" tunnel)" "$_h" || return 1
    svc_set "$CF_SVC" "$1" "$2" && _cf_apply || return 1
    log "public: https://$_h/"
}

cloudflare_remove() {
    [ $# = 1 ] || { err "usage: cloudflare remove <name>"; return 1; }
    _cf_ready && svc_del "$CF_SVC" "$1" && _cf_apply || return 1
    log "removed $1.$(conf_get "$CF_CONF" domain) from the tunnel"
    log "its DNS record stays; delete it in the Cloudflare dashboard if you want"
}

# cloudflare_host_add FQDN PORT OWNER - a full hostname in the zone (from service link)
cloudflare_host_add() {
    _cf_ready || return 1
    _d=$(conf_get "$CF_CONF" domain)
    case "$1" in "$_d"|*".$_d") ;; *) err "$1 is not in the zone $_d"; return 1 ;; esac
    _o=$(awk -v h="$1" '$1 == h {print $3}' "$CF_SVC" 2>/dev/null)
    [ -z "$_o" ] || [ "$_o" = "$3" ] || { err "$1 is already published by $_o"; return 1; }
    [ -n "$_o" ] || _cf tunnel route dns "$(conf_get "$CF_CONF" tunnel)" "$1" || return 1
    svc_set "$CF_SVC" "$1" "$2" "$3" && _cf_apply || return 1
    log "public: https://$1/ (Cloudflare tunnel)"
}

# cloudflare_host_remove FQDN OWNER - only when OWNER published it
cloudflare_host_remove() {
    [ "$(awk -v h="$1" '$1 == h {print $3}' "$CF_SVC" 2>/dev/null)" = "$2" ] || return 0
    svc_del "$CF_SVC" "$1" && _cf_apply || return 1
    log "removed $1 from the tunnel (its DNS record stays; delete it in the Cloudflare dashboard if you want)"
}

cloudflare_list() {
    _cf_ready || return 1
    _d=$(conf_get "$CF_CONF" domain)
    printf 'tunnel:  %s (%s)\n' "$(conf_get "$CF_CONF" tunnel)" "$(systemctl is-active pocket-cloudflared.service 2>/dev/null)"
    [ ! -f "$CF_SVC" ] || awk -v d="$_d" '{h = (index($1, ".") ? $1 : $1 "." d); printf "https://%s/  ->  127.0.0.1:%s%s\n", h, $2, ($3 ~ /^service:/ ? " (" $3 ")" : "")}' "$CF_SVC"
}

cloudflare_off() {
    reach_unit_off cloudflared
    log "tunnel stopped and disabled (config kept in $REACH_DIR; setup starts it again)"
}

# cloudflare_quick PORT - temporary public URL without account or domain (foreground)
cloudflare_quick() {
    [ $# = 1 ] || { err "usage: quick <port>"; return 1; }
    reach_local_port "$1" || return 1
    reach_need cloudflared || return 1
    log "temporary URL below; it changes on every run. Ctrl-C stops it."
    cloudflared tunnel --no-autoupdate --url "http://127.0.0.1:$1"
}
