#!/bin/sh
# install.sh - optionally install the USB-gadget replug fix on THIS device.
# Targets Linux phone-servers with a configfs USB gadget (postmarketOS, Mobian,
# SBCs in gadget mode). Detects systemd or OpenRC. Nothing else in pocket-server
# installs this; it is opt-in.
#
#   sh recovery/usb-gadget/install.sh            install + enable + start
#   sh recovery/usb-gadget/install.sh uninstall  stop + remove
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
BIN=/usr/local/bin/usb-gadget
UNIT_SYSTEMD=/etc/systemd/system/usb-gadget-watch.service
UNIT_OPENRC=/etc/init.d/usb-gadget-watch

log()  { printf '\033[1;32m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; }

[ "$(id -u)" = 0 ] || exec sudo -- "$0" "$@"

has_systemd() { command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; }
has_openrc()  { command -v rc-update >/dev/null 2>&1; }

case "${1:-install}" in
    install)
        [ -d /sys/kernel/config/usb_gadget ] || warn "no configfs usb_gadget found (installing anyway)"
        install -D -m 0755 "$HERE/usb-gadget" "$BIN"
        if has_systemd; then
            install -D -m 0644 "$HERE/usb-gadget-watch.service" "$UNIT_SYSTEMD"
            systemctl daemon-reload
            systemctl enable usb-gadget-watch.service
            systemctl restart usb-gadget-watch.service    # pick up a new binary on reinstall
            log "installed $BIN + $UNIT_SYSTEMD (systemd; enabled & (re)started)"
            systemctl --no-pager status usb-gadget-watch.service 2>/dev/null | head -4 || true
        elif has_openrc; then
            install -D -m 0755 "$HERE/usb-gadget-watch.openrc" "$UNIT_OPENRC"
            rc-update add usb-gadget-watch default 2>/dev/null
            rc-service usb-gadget-watch restart 2>/dev/null || rc-service usb-gadget-watch start
            log "installed $BIN + $UNIT_OPENRC (OpenRC; added to default & (re)started)"
        else
            warn "no systemd or OpenRC detected; installed $BIN only."
            warn "run it yourself in the background, e.g.:  setsid $BIN watch >/dev/null 2>&1 &"
        fi
        ;;
    uninstall)
        has_systemd && { systemctl disable --now usb-gadget-watch.service 2>/dev/null; rm -f "$UNIT_SYSTEMD"; systemctl daemon-reload; }
        has_openrc  && { rc-service usb-gadget-watch stop 2>/dev/null; rc-update del usb-gadget-watch 2>/dev/null; rm -f "$UNIT_OPENRC"; }
        rm -f "$BIN"
        log "uninstalled"
        ;;
    -h|--help)
        sed -n '2,10p' "$0" ;;
    *)
        err "usage: install.sh [install|uninstall]"; exit 2 ;;
esac
