#!/bin/sh
# doctor.sh - what can reach this device from outside? Read-only. POSIX sh.
# Sourced by cmd/reach after lib/reach.sh. Asks two outside services: icanhazip.com
# (public address) and ifconfig.co (is a port reachable from the internet).

# _doctor_probe PORT FAMILY(-4|-6) -> yes | no | unknown
_doctor_probe() {
    has_cmd curl || { printf 'unknown\n'; return; }
    case "$(reach_fetch "https://ifconfig.co/port/$1" "$2")" in
        *'"reachable": true'*|*'"reachable":true'*)   printf 'yes\n' ;;
        *'"reachable": false'*|*'"reachable":false'*) printf 'no\n' ;;
        *) printf 'unknown\n' ;;
    esac
}

# doctor_recommend IN4 IN6 TAILNET(yes|no) - advice from the probe results
doctor_recommend() {
    printf '\nrecommended:\n'
    if [ "$3" = yes ]; then
        printf '  ssh from anywhere:  already on a tailnet (pocket-server reach private tailscale status)\n'
    else
        printf '  ssh from anywhere:  pocket-server reach private tailscale up\n'
    fi
    printf '  public web, no domain:    pocket-server reach public funnel add <name> <port>\n'
    printf '  public web, own domain:   pocket-server reach public cloudflare setup <domain>\n'
    if [ "$1" = yes ] || [ "$2" = yes ]; then
        printf '  direct path is open:      pocket-server reach direct setup desec|dynv6 <hostname>\n'
        [ "$1" = yes ] || printf '    (IPv6 only: clients on IPv4-only networks will not connect)\n'
    else
        printf '  direct path: closed (router firewall, NAT or CGNAT). Tunnels above do not need it.\n'
        printf '    to open it: forward/allow TCP 80 and 443 to this device on the router, then re-run doctor\n'
    fi
}

reach_doctor() {
    _port=$(reach_sshd_ports | awk '{print $1}')
    printf 'local IPv4:   %s\n' "$(ip -4 addr show scope global 2>/dev/null | awk '$1 == "inet" {printf "%s(%s) ", $2, $NF}')"
    _v6=$(ip -6 addr show scope global 2>/dev/null | reach_pick_v6)
    printf 'global IPv6:  %s\n' "${_v6:-none (on iwd WiFi see: pocket-server ipv6-ra)}"
    _p4=$(reach_public_v4)
    printf 'public IPv4:  %s\n' "${_p4:-unknown}"
    _in4=$(_doctor_probe "$_port" -4)
    if [ -n "$_v6" ]; then _in6=$(_doctor_probe "$_port" -6); else _in6=no; fi
    printf 'inbound from the internet (sshd port %s):  IPv4 %s, IPv6 %s\n' "$_port" "$_in4" "$_in6"
    if has_cmd tailscale && tailscale status --json 2>/dev/null | grep -q '"BackendState": *"Running"'; then
        _ts=yes
    else
        _ts=no
    fi
    printf 'tailnet:      %s\n' "$_ts"
    doctor_recommend "$_in4" "$_in6" "$_ts"
}
