#!/bin/sh
# reach.sh - shared helpers for the reach providers (lib/reach/*.sh). POSIX sh.
# Sourced by cmd/reach after lib/common.sh.
#
# A published service is "name -> local port". Providers backed by a config file
# keep a services list (one "name port extra" per line) under $REACH_DIR and
# render their whole config from it.

REACH_DIR=${PS_REACH_DIR:-/etc/pocket-server/reach}

reach_dir_init() { mkdir -p "$REACH_DIR" && chmod 700 "$REACH_DIR"; }

# reach_name_ok NAME - a service name: lowercase letters, digits, dashes
reach_name_ok() {
    case "$1" in
        ''|-*|*-|*[!a-z0-9-]*) return 1 ;;
    esac
}

reach_port_ok() {
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

# ports sshd listens on, space separated (22 when its config cannot be read)
reach_sshd_ports() {
    _p=$(sshd -T 2>/dev/null | awk '$1 == "port" {printf "%s ", $2}')
    printf '%s\n' "${_p:-22}"
}

# reach_local_port PORT - validate a local port to publish; SSH is never published
reach_local_port() {
    reach_port_ok "$1" || { err "invalid port: $1"; return 1; }
    for _sp in $(reach_sshd_ports); do
        [ "$_sp" != "$1" ] || { err "port $1 is sshd; SSH is not published (use the tailnet)"; return 1; }
    done
    if has_cmd ss; then _l=$(ss -ltn 2>/dev/null); else _l=$(netstat -ltn 2>/dev/null); fi
    printf '%s\n' "$_l" | grep -Eq "[:.]$1[[:space:]]" \
        || warn "nothing is listening on port $1 yet; the URL answers once the app is up"
}

# --- services files: "name port extra" per line ---
# svc_set FILE NAME PORT [EXTRA]   add or replace
svc_set() {
    _sf=$1; _sn=$2
    [ -f "$_sf" ] || : > "$_sf"
    awk -v n="$_sn" '$1 != n' "$_sf" > "$_sf.tmp" || return 1
    printf '%s %s %s\n' "$_sn" "$3" "${4:--}" >> "$_sf.tmp"
    mv "$_sf.tmp" "$_sf"
}

# svc_del FILE NAME   fails when NAME is not there
svc_del() {
    grep -q "^$2 " "$1" 2>/dev/null || { err "no such service: $2"; return 1; }
    awk -v n="$2" '$1 != n' "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}

# conf_get FILE KEY   value of "key=value"
conf_get() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1; }

# reach_unit NAME DESCRIPTION COMMAND...   write + enable + (re)start pocket-NAME.service
reach_unit() {
    _un=$1; _ud=$2; shift 2
    cat > "/etc/systemd/system/pocket-$_un.service" <<EOF
[Unit]
Description=pocket-server: $_ud
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=$*
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload && systemctl enable "pocket-$_un.service" >/dev/null 2>&1 \
        && systemctl restart "pocket-$_un.service"
}

# reach_unit_off NAME   stop, disable and remove pocket-NAME.service
reach_unit_off() {
    systemctl disable --now "pocket-$1.service" >/dev/null 2>&1
    rm -f "/etc/systemd/system/pocket-$1.service"
    systemctl daemon-reload
}

# reach_secret PROMPT [ENVVAR]   read a secret (hidden) into $REACH_SECRET
reach_secret() {
    REACH_SECRET=
    if [ -n "${2:-}" ]; then eval "REACH_SECRET=\${$2:-}"; fi
    [ -z "$REACH_SECRET" ] || return 0
    [ -t 0 ] || { err "no terminal to read: $1"; return 1; }
    printf '%s (input hidden): ' "$1" >&2
    stty -echo; IFS= read -r REACH_SECRET; _rc=$?; stty echo; printf '\n' >&2
    [ "$_rc" = 0 ] && [ -n "$REACH_SECRET" ]
}

# reach_fetch URL [curl family flag -4|-6]   body on stdout
reach_fetch() {
    if has_cmd curl; then curl -fsS -m 10 ${2:-} "$1" 2>/dev/null
    elif [ -z "${2:-}" ]; then wget -qO- -T 10 "$1" 2>/dev/null
    else return 1
    fi
}

# warn when sshd still accepts passwords (call after making the device reachable)
reach_ssh_warn() {
    as_root sshd -T 2>/dev/null | grep -qi '^passwordauthentication yes' || return 0
    warn "sshd still accepts passwords. For a device reachable from outside, go key-only:"
    warn "  set 'PasswordAuthentication no' in ssh/sshd/10-pocket-server.conf, then: pocket-server ssh policy apply"
}

# reach_need PKG... - install what is missing, leaving its services disabled
reach_need() {
    _missing=
    for _pk in "$@"; do os_pkg_installed "$_pk" || _missing="$_missing $_pk"; done
    [ -z "$_missing" ] && return 0
    log "installing:$_missing"
    # shellcheck disable=SC2086
    pkg_install_quiet $_missing
}

# reach_pick_v6 - from `ip -6 addr show scope global` on stdin: the first stable,
# globally routable address (skips temporary/deprecated ones and ULA such as fd..)
reach_pick_v6() {
    awk '$1 == "inet6" && !/temporary/ && !/deprecated/ {
        split($2, a, "/"); if (a[1] ~ /^[23]/) { print a[1]; exit }
    }'
}

reach_public_v4() { reach_fetch https://ipv4.icanhazip.com | tr -d '[:space:]'; }
