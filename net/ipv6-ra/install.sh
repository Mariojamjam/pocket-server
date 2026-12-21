#!/bin/sh
# install.sh - install the IPv6 autoconfiguration fix for iwd-managed WiFi on
# THIS device (systemd). Runs after every iwd (re)start.
#
#   sh net/ipv6-ra/install.sh            install + enable + apply now
#   sh net/ipv6-ra/install.sh uninstall  disable + remove (takes effect when iwd restarts)
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
BIN=/usr/local/bin/ipv6-ra
UNIT=/etc/systemd/system/ipv6-ra.service

log()  { printf '\033[1;32m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; }

[ "$(id -u)" = 0 ] || exec sudo -- sh "$0" "$@"

has_systemd() { command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; }

case "${1:-install}" in
    install)
        if ! sh "$HERE/ipv6-ra" needed; then
            log "iwd does not do the network config here; IPv6 fix not needed"
            exit 0
        fi
        has_systemd || { err "systemd not found; only systemd is supported for now"; exit 1; }
        install -D -m 0755 "$HERE/ipv6-ra" "$BIN"
        install -D -m 0644 "$HERE/ipv6-ra.service" "$UNIT"
        systemctl daemon-reload
        systemctl enable ipv6-ra.service
        "$BIN" apply --now
        systemctl start --no-block ipv6-ra.service
        log "installed $BIN + $UNIT (runs after every iwd start)"
        "$BIN" status
        ;;
    uninstall)
        has_systemd && { systemctl disable --now ipv6-ra.service 2>/dev/null; rm -f "$UNIT"; systemctl daemon-reload; }
        rm -f "$BIN"
        log "uninstalled; iwd resets accept_ra on its next start"
        ;;
    -h|--help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//' ;;
    *) err "usage: install.sh [install|uninstall]"; exit 2 ;;
esac
