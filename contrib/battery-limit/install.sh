#!/bin/sh
# install.sh - optionally install the battery-limit service on THIS device.
# Opt-in: nothing else in pocket-server installs it. Detects systemd or OpenRC.
#
#   sh contrib/battery-limit/install.sh              self-test, install, enable, start
#   sh contrib/battery-limit/install.sh --no-test    skip the self-test
#   sh contrib/battery-limit/install.sh uninstall    stop, allow charging, remove
#
# The self-test holds and releases charging for ~1 minute; a FAIL aborts the install.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
LIBDIR=/usr/local/lib/battery-limit
BIN=/usr/local/bin/battery-limit
CONF=/etc/battery-limit.conf
UNIT_SYSTEMD=/etc/systemd/system/battery-limit.service
UNIT_OPENRC=/etc/init.d/battery-limit

log()  { printf '\033[1;32m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; }

[ "$(id -u)" = 0 ] || exec sudo -- "$0" "$@"

has_systemd() { command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; }
has_openrc()  { command -v rc-update >/dev/null 2>&1; }

stop_service() {
    has_systemd && systemctl disable --now battery-limit.service 2>/dev/null
    has_openrc  && { rc-service battery-limit stop 2>/dev/null; rc-update del battery-limit 2>/dev/null; }
    return 0
}

ARG=${1:-install}
case "$ARG" in
    install|--no-test)
        # self-contained copy, so the service does not depend on the repo checkout
        install -D -m 0755 "$ROOT/bin/battery-limit"  "$LIBDIR/bin/battery-limit"
        install -D -m 0644 "$ROOT/lib/common.sh"      "$LIBDIR/lib/common.sh"
        for f in "$ROOT"/lib/battery/*.sh; do
            install -D -m 0644 "$f" "$LIBDIR/lib/battery/$(basename "$f")"
        done
        ln -sf "$LIBDIR/bin/battery-limit" "$BIN"
        [ -e "$CONF" ] || install -D -m 0644 "$HERE/battery-limit.conf.example" "$CONF"

        if [ "$ARG" != --no-test ]; then
            stop_service
            "$BIN" test
            rc=$?
            case "$rc" in
                0) ;;
                3) warn "self-test PARTIAL: continuing; the service locks itself if holding ever drains the battery" ;;
                *) err "self-test failed: service NOT enabled (files stay in $LIBDIR; remove with: uninstall)"; exit 1 ;;
            esac
        fi

        if has_systemd; then
            install -D -m 0644 "$HERE/battery-limit.service" "$UNIT_SYSTEMD"
            systemctl daemon-reload
            systemctl enable battery-limit.service
            systemctl restart battery-limit.service
            log "installed $BIN + $UNIT_SYSTEMD (systemd; enabled and started)"
        elif has_openrc; then
            install -D -m 0755 "$HERE/battery-limit.openrc" "$UNIT_OPENRC"
            rc-update add battery-limit default 2>/dev/null
            rc-service battery-limit restart 2>/dev/null || rc-service battery-limit start
            log "installed $BIN + $UNIT_OPENRC (OpenRC; added to default and started)"
        else
            warn "no systemd or OpenRC detected; installed $BIN only."
            warn "run it yourself in the background:  setsid battery-limit run >/dev/null 2>&1 &"
        fi
        "$BIN" status
        ;;
    uninstall)
        stop_service
        [ -x "$BIN" ] && "$BIN" allow 2>/dev/null
        rm -f "$UNIT_SYSTEMD" "$UNIT_OPENRC" "$BIN"
        rm -rf "$LIBDIR"
        has_systemd && systemctl daemon-reload
        log "uninstalled (kept $CONF and /var/lib/battery-limit)"
        ;;
    -h|--help)
        sed -n '2,9p' "$0" ;;
    *)
        err "usage: install.sh [install|--no-test|uninstall]"; exit 2 ;;
esac
