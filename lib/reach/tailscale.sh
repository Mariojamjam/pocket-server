#!/bin/sh
# tailscale.sh - private remote access through a Tailscale tailnet. POSIX sh.
# Sourced by cmd/reach (expects lib/common.sh and the os/ profile). Needs systemd.
#
# The phone joins with a one-time auth key (tag it, so the node key never expires),
# read hidden from the terminal or from $TS_AUTHKEY and handed to tailscale as a
# root-only temp file, never on the command line. SSH keeps going through this
# device's own sshd (pocket-server ssh), so Tailscale SSH stays off.

_ts_running() {
    tailscale status --json 2>/dev/null | grep -q '"BackendState": *"Running"'
}

# this device's name in the tailnet (name.tailnet.ts.net)
_ts_dnsname() {
    _n=$(tailscale status --json 2>/dev/null \
        | sed -n '/"Self":/,$s/.*"DNSName": *"\([^"]*\)".*/\1/p' | head -n 1)
    printf '%s\n' "${_n%.}"
}

_ts_read_key() {
    if [ -n "${TS_AUTHKEY:-}" ]; then
        _ts_key=$TS_AUTHKEY
    else
        [ -t 0 ] || { err "no terminal to read the auth key (or set TS_AUTHKEY)"; return 1; }
        printf 'Tailscale auth key (tskey-auth-..., input hidden): ' >&2
        stty -echo; IFS= read -r _ts_key; _rc=$?; stty echo; printf '\n' >&2
        [ "$_rc" = 0 ] || return 1
    fi
    case "$_ts_key" in
        tskey-*) ;;
        *) err "that does not look like a Tailscale auth key (tskey-...)"; return 1 ;;
    esac
}

reach_tailscale_up() {
    has_systemd || { err "only systemd is supported for now"; return 1; }
    if ! has_cmd tailscale; then
        log "installing tailscale"
        pkg_install_quiet tailscale tailscale-systemd || return 1
    fi
    as_root systemctl enable --now tailscaled.service || return 1
    if _ts_running; then
        log "already in a tailnet"
        reach_tailscale_status
        return 0
    fi
    _ts_read_key || return 1
    _ts_f=$(umask 077; mktemp "${TMPDIR:-/tmp}/ps.ts.XXXXXX") || return 1
    printf '%s\n' "$_ts_key" > "$_ts_f"
    _ts_key=
    as_root tailscale up --auth-key="file:$_ts_f" --hostname="$(hostname)" --ssh=false
    _rc=$?
    rm -f "$_ts_f"
    [ "$_rc" = 0 ] || { err "tailscale up failed"; return 1; }
    log "joined the tailnet; tailscaled starts at boot"
    reach_tailscale_status
    reach_ssh_warn
}

reach_tailscale_status() {
    has_cmd tailscale || { log "tailscale not installed"; return 0; }
    printf 'service:  %s\n' "$(systemctl is-active tailscaled.service 2>/dev/null)"
    if _ts_running; then
        printf 'name:     %s\n' "$(_ts_dnsname)"
        printf 'ip:       %s\n' "$(tailscale ip -4 2>/dev/null)"
        printf 'ssh:      ssh %s@%s\n' "$(id -un)" "$(_ts_dnsname)"
    else
        printf 'state:    not logged in (run: pocket-server reach private tailscale up)\n'
    fi
}

reach_tailscale_off() {
    has_cmd tailscale || { log "tailscale not installed"; return 0; }
    _ts_running && as_root tailscale logout
    as_root systemctl disable --now tailscaled.service
    log "left the tailnet and disabled tailscaled"
}
