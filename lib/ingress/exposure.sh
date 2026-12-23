#!/bin/sh
# exposure.sh - make a public route reachable from the internet through the
# `reach` provider that is set up: Tailscale Funnel (this device's ts.net name), a
# Cloudflare tunnel (hostname in its zone), an FRP server (custom domain), or the
# direct path (Traefik on 80/443 with ACME). Each hostname entry records the project
# that owns it; only that project removes it. The Funnel mount is shared: it serves
# the gateway's funnel entry point and goes away with the last route on that name.
# POSIX sh.

_reach_load() {
    [ -n "${_REACH_LOADED:-}" ] && return 0
    . "$PS_ROOT/lib/reach.sh"
    . "$PS_ROOT/lib/reach/tailscale.sh"
    . "$PS_ROOT/lib/reach/cloudflare.sh"
    . "$PS_ROOT/lib/reach/frp.sh"
    _REACH_LOADED=1
}

# exposure_prepare HOST - what a public route needs before it is rendered: a tailnet
# name must be this device's own, and is remembered as the Funnel name
exposure_prepare() {
    case "$1" in *.ts.net) ;; *) return 0 ;; esac
    _reach_load
    has_cmd tailscale && _ts_running \
        || { err "$1 is a tailnet name: join first with pocket-server reach private tailscale up"; return "$E_CAP"; }
    _tn=$(_ts_dnsname)
    [ "$1" = "$_tn" ] || { err "Tailscale Funnel serves only this device's name: $_tn"; return "$E_USAGE"; }
    [ "$(conf funnel_host)" = "$1" ] || kv_set "$SVC_CONF" funnel_host "$1"
}

# _funnel_gateway_on FPORT - Funnel's root on that port serves the gateway's entry point for it
_funnel_gateway_on() {
    grep -q "entrypoints.$(funnel_entry "$1").address" "$INFRA_COMPOSE" 2>/dev/null || infra_apply >&2 || return 1
    tailscale funnel --bg --https="$1" --set-path=/ "http://127.0.0.1:$(funnel_local "$1")" >/dev/null
}

# exposure_provider HOST - funnel | cloudflare | frp | direct | none
exposure_provider() {
    _reach_load
    _cd=$(conf_get "$CF_CONF" domain)
    if [ -n "$(conf funnel_host)" ] && [ "$1" = "$(conf funnel_host)" ]; then
        printf 'funnel\n'
    elif [ -n "$(conf_get "$CF_CONF" tunnel)" ] && { [ "$1" = "$_cd" ] || case "$1" in *".$_cd") true ;; *) false ;; esac; }; then
        printf 'cloudflare\n'
    elif [ -n "$(conf_get "$FRP_CONF" server)" ] && [ -n "$(conf_get "$FRP_CONF" domain)" ]; then
        printf 'frp\n'
    elif [ -n "$(conf direct_domain)" ]; then
        printf 'direct\n'
    else
        printf 'none\n'
    fi
}

# exposure_publish PROJECT HOST [FPORT] - prints "via <provider>" or "pending: <reason>"
exposure_publish() {
    case "$(exposure_provider "$2")" in
        funnel)
            if _funnel_gateway_on "${3:-443}"; then printf 'via Tailscale Funnel\n'
            else printf 'pending: Tailscale Funnel refused the mount (is Funnel allowed for this device in the tailnet policy?)\n'
            fi ;;
        cloudflare)
            if ( cloudflare_host_add "$2" "$(conf public_port 8080)" "service:$1" ) >&2; then printf 'via cloudflare\n'
            else printf 'pending: the Cloudflare tunnel did not accept %s\n' "$2"
            fi ;;
        frp)
            if ( frp_host_add "$2" "$(conf public_port 8080)" "service:$1" ) >&2; then
                printf 'via frp (point the DNS of %s at your FRP server)\n' "$2"
            else printf 'pending: frpc did not accept %s\n' "$2"
            fi ;;
        direct)
            printf 'via direct (the DNS of %s must point at this device; the certificate is issued on the first visit)\n' "$2" ;;
        *)
            printf 'pending: no public provider; set one up, e.g. pocket-server reach public cloudflare setup your-domain.example\n' ;;
    esac
}

# exposure_unpublish PROJECT HOST [FPORT]
exposure_unpublish() {
    _reach_load
    if [ -n "$(conf funnel_host)" ] && [ "$2" = "$(conf funnel_host)" ]; then
        tailscale funnel --https="${3:-443}" --set-path=/ off >/dev/null 2>&1 \
            && log "Tailscale Funnel no longer serves the gateway on $(route_url "$2" / public "${3:-443}")"
        return 0
    fi
    if grep -q "^$2 [0-9]* service:$1\$" "$CF_SVC" 2>/dev/null; then ( cloudflare_host_remove "$2" "service:$1" ) >&2; fi
    if grep -q "^$2 [0-9]* service:$1\$" "$FRP_SVC" 2>/dev/null; then ( frp_host_remove "$2" "service:$1" ) >&2; fi
    return 0
}
