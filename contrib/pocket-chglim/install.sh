#!/bin/sh
# install.sh - install the pocket_chglim kernel module on THIS device (opt-in).
# The module adds a standard "charge_behaviour" switch that battery-limit uses.
# Build it first on your PC (./build.sh) and push with pocket-server deploy.
#
#   sh contrib/pocket-chglim/install.sh            install + load now + load at boot
#   sh contrib/pocket-chglim/install.sh try        load once read-only (dry_run), then unload
#   sh contrib/pocket-chglim/install.sh uninstall  allow charging, unload, remove
#
# Refuses when the kernel would reject it (enforced signatures, lockdown, version mismatch).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REL=$(uname -r)
KO=$HERE/out/$REL/pocket_chglim.ko
DEST=/lib/modules/$REL/extra/pocket_chglim.ko
PSY=/sys/class/power_supply/pocket-chglim
LOAD_SYSTEMD=/etc/modules-load.d/pocket-chglim.conf
OPTIONS=/etc/modprobe.d/pocket-chglim.conf

log()  { printf '\033[1;32m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; }

[ "$(id -u)" = 0 ] || exec sudo -- "$0" "$@"

loaded() { grep -q '^pocket_chglim ' /proc/modules; }

preflight() {
    [ -f "$KO" ] || { err "no module for kernel $REL at $KO"; err "build it on the PC:  contrib/pocket-chglim/build.sh <ssh-target>   then pocket-server deploy <ssh-target>"; exit 1; }
    [ "$(cat /proc/sys/kernel/modules_disabled 2>/dev/null)" = 1 ] && { err "module loading is disabled (kernel.modules_disabled=1)"; exit 1; }
    case "$(cat /sys/kernel/security/lockdown 2>/dev/null)" in
        *'[integrity]'*|*'[confidentiality]'*) err "kernel lockdown is active: unsigned modules cannot load"; exit 1 ;;
    esac
    if zcat /proc/config.gz 2>/dev/null | grep -q '^CONFIG_MODULE_SIG_FORCE=y'; then
        err "this kernel only loads signed modules (CONFIG_MODULE_SIG_FORCE=y)"; exit 1
    fi
    have=$(modinfo -F vermagic "$KO" 2>/dev/null)
    want=$(modinfo -F vermagic "$(find "/lib/modules/$REL" -name '*.ko*' | head -1)" 2>/dev/null)
    [ -n "$have" ] && [ "$have" = "$want" ] || { err "vermagic mismatch: module '$have' vs kernel '$want': rebuild for $REL"; exit 1; }
}

unload() {
    if loaded; then
        [ -w "$PSY/charge_behaviour" ] && printf '%s\n' auto > "$PSY/charge_behaviour"
        rmmod pocket_chglim || { err "could not unload pocket_chglim"; exit 1; }
    fi
}

case "${1:-install}" in
    try)
        preflight
        unload
        insmod "$KO" dry_run=1 || { err "module did not load (see: journalctl -k | tail)"; exit 1; }
        if [ -e "$PSY/charge_behaviour" ]; then
            log "ok: $PSY/charge_behaviour = $(cat "$PSY/charge_behaviour"); firmware answered the charge-current properties"
        else
            warn "loaded but $PSY is missing"
        fi
        rmmod pocket_chglim
        log "unloaded; nothing was written to the firmware (dry_run)"
        ;;
    install)
        preflight
        unload
        install -D -m 0644 "$KO" "$DEST"
        depmod -a "$REL"
        [ -e "$OPTIONS" ] || printf '# hold_timeout_s: inhibit-charge expires unless rewritten (seconds, 0 = never)\noptions pocket_chglim hold_timeout_s=300\n' > "$OPTIONS"
        if [ -d /etc/modules-load.d ] && [ -d /run/systemd/system ]; then
            printf 'pocket_chglim\n' > "$LOAD_SYSTEMD"
        elif [ -f /etc/modules ] || command -v rc-update >/dev/null 2>&1; then
            grep -qx pocket_chglim /etc/modules 2>/dev/null || printf 'pocket_chglim\n' >> /etc/modules
        else
            warn "unknown boot-time module mechanism: load it yourself with: modprobe pocket_chglim"
        fi
        modprobe pocket_chglim || { err "modprobe failed (see: journalctl -k | tail)"; exit 1; }
        [ -e "$PSY/charge_behaviour" ] || { err "module loaded but $PSY is missing"; exit 1; }
        log "installed: $PSY/charge_behaviour = $(cat "$PSY/charge_behaviour")"
        log "next: sh contrib/battery-limit/install.sh"
        ;;
    uninstall)
        unload
        rm -f "$DEST" "$LOAD_SYSTEMD" "$OPTIONS"
        [ -f /etc/modules ] && sed -i '/^pocket_chglim$/d' /etc/modules
        depmod -a "$REL"
        log "uninstalled"
        ;;
    -h|--help)
        sed -n '2,10p' "$0" ;;
    *)
        err "usage: install.sh [install|try|uninstall]"; exit 2 ;;
esac
