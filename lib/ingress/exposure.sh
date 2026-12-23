#!/bin/sh
# exposure.sh - make a public route reachable from the internet through the
# `reach` provider that is set up: a Cloudflare tunnel (hostname in its zone), an
# FRP server (custom domain), or the direct path (Traefik on 80/443 with ACME).
# Each hostname entry records the project that owns it; only that project removes it.
# POSIX sh.

_reach_load() {
    [ -n "${_REACH_LOADED:-}" ] && return 0
    . "$PS_ROOT/lib/reach.sh"
    . "$PS_ROOT/lib/reach/cloudflare.sh"
    . "$PS_ROOT/lib/reach/frp.sh"
    _REACH_LOADED=1
}

# exposure_provider HOST - cloudflare | frp | direct | none
exposure_provider() {
    _reach_load
    _cd=$(conf_get "$CF_CONF" domain)
    if [ -n "$(conf_get "$CF_CONF" tunnel)" ] && { [ "$1" = "$_cd" ] || case "$1" in *".$_cd") true ;; *) false ;; esac; }; then
        printf 'cloudflare\n'
    elif [ -n "$(conf_get "$FRP_CONF" server)" ] && [ -n "$(conf_get "$FRP_CONF" domain)" ]; then
        printf 'frp\n'
    elif [ -n "$(conf direct_domain)" ]; then
        printf 'direct\n'
    else
        printf 'none\n'
    fi
}

# exposure_publish PROJECT HOST - prints "via <provider>" or "pending: <reason>"
exposure_publish() {
    case "$(exposure_provider "$2")" in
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

# exposure_unpublish PROJECT HOST
exposure_unpublish() {
    _reach_load
    if grep -q "^$2 [0-9]* service:$1\$" "$CF_SVC" 2>/dev/null; then ( cloudflare_host_remove "$2" "service:$1" ) >&2; fi
    if grep -q "^$2 [0-9]* service:$1\$" "$FRP_SVC" 2>/dev/null; then ( frp_host_remove "$2" "service:$1" ) >&2; fi
    return 0
}
