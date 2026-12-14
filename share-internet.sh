#!/bin/sh
# share-internet.sh - share this PC's internet with a USB-connected phone.
# pocket-server, PC side. Linux + iptables only. POSIX sh.
#
#   ./share-internet.sh up     [target]   enable sharing (PC NAT + phone side)
#   ./share-internet.sh down   [target]   disable and clean everything up
#   ./share-internet.sh status [target]   show the current state
#
# target: the phone's SSH host (default: edge30-usb, like deploy.sh).
#
# Run as your NORMAL user, not with sudo, so SSH keeps your config and keys;
# the script calls sudo only for the privileged PC-side bits, and configures
# the phone side by invoking its usb-net over SSH. You will be asked for your
# PC password (NAT) and then the phone's password (its route) once each.
set -u

TARGET=${2:-${PS_TARGET:-edge30-usb}}
SUBNET=${USB_SUBNET:-172.16.42.0/24}
STATE="${XDG_RUNTIME_DIR:-/tmp}/pocket-server-usbnat.state"

log()  { printf '\033[1;32m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; }

usage() {
    cat <<EOF
share-internet.sh - share this PC's internet with a USB-connected phone

  ./share-internet.sh up     [target]   enable sharing
  ./share-internet.sh down   [target]   disable and clean up
  ./share-internet.sh status [target]   show the current state

target: phone SSH host (default: edge30-usb). Run as your normal user.
Env overrides: USB_SUBNET=$SUBNET  PS_TARGET=$TARGET
EOF
}

# interface of the default route (the internet-facing side)
wan_iface() {
    ip route show default 2>/dev/null \
        | awk '/^default/{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}'
}
# PC interface holding an address on the phone's USB subnet
usb_iface() {
    _pfx=$(printf '%s' "${SUBNET%/*}" | cut -d. -f1-3)
    ip -4 -o addr show 2>/dev/null | awk -v p="inet ${_pfx}." 'index($0,p){print $2; exit}'
}

# run the phone's usb-net <subcmd> over SSH, with a tty so its sudo can prompt
remote() {
    ssh -t "$TARGET" "~/.local/bin/usb-net $1"
}

add_rule() {  # TABLE CHAIN args...  (idempotent)
    _t=$1; shift
    sudo iptables -t "$_t" -C "$@" 2>/dev/null || sudo iptables -t "$_t" -A "$@"
}
del_rule() {  # TABLE CHAIN args...
    _t=$1; shift
    sudo iptables -t "$_t" -D "$@" 2>/dev/null || true
}

cmd_up() {
    wan=$(wan_iface); usb=$(usb_iface)
    [ -n "$wan" ] || { err "no default-route (internet) interface found"; exit 1; }
    [ -n "$usb" ] || { err "USB interface (on $SUBNET) not found - phone connected?"; exit 1; }
    log "WAN=$wan  USB=$usb  subnet=$SUBNET  phone=$TARGET"

    prior=$(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null || echo 0)
    sudo sysctl -q -w net.ipv4.ip_forward=1

    add_rule nat    POSTROUTING -s "$SUBNET" -o "$wan" -j MASQUERADE
    add_rule filter FORWARD -i "$usb" -o "$wan" -j ACCEPT
    add_rule filter FORWARD -i "$wan" -o "$usb" -m state --state RELATED,ESTABLISHED -j ACCEPT

    printf 'WAN=%s\nUSB=%s\nSUBNET=%s\nPRIOR_FORWARD=%s\n' "$wan" "$usb" "$SUBNET" "$prior" > "$STATE"
    log "PC NAT up. configuring the phone side..."

    if remote up; then
        log "done. verify:  ssh $TARGET usb-net status"
    else
        usb_addr=$(ip -4 -o addr show dev "$usb" 2>/dev/null | awk '{print $4}' | cut -d/ -f1)
        warn "could not set the phone side automatically (usb-net missing? deploy first)."
        warn "on the phone, run:  sudo ip route replace default via ${usb_addr:-172.16.42.2} dev usb0"
        warn "then:  printf 'nameserver 1.1.1.1\\n' | sudo tee /etc/resolv.conf"
    fi
}

cmd_down() {
    remote down || warn "could not reach the phone to undo its side (clean PC side anyway)"
    if [ -r "$STATE" ]; then
        # shellcheck disable=SC1090
        . "$STATE"; wan=$WAN; usb=$USB; sub=$SUBNET; prior=${PRIOR_FORWARD:-0}
    else
        wan=$(wan_iface); usb=$(usb_iface); sub=$SUBNET; prior=0
    fi
    del_rule nat    POSTROUTING -s "$sub" -o "$wan" -j MASQUERADE
    del_rule filter FORWARD -i "$usb" -o "$wan" -j ACCEPT
    del_rule filter FORWARD -i "$wan" -o "$usb" -m state --state RELATED,ESTABLISHED -j ACCEPT
    sudo sysctl -q -w net.ipv4.ip_forward="$prior"
    rm -f "$STATE"
    log "PC NAT down. ip_forward restored to $prior."
}

cmd_status() {
    wan=$(wan_iface); usb=$(usb_iface)
    printf 'wan iface:  %s\n' "${wan:-<none>}"
    printf 'usb iface:  %s\n' "${usb:-<none>}"
    printf 'ip_forward: %s\n' "$(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null)"
    if sudo -n true 2>/dev/null; then
        if sudo -n iptables -t nat -C POSTROUTING -s "$SUBNET" -o "$wan" -j MASQUERADE 2>/dev/null; then
            printf 'nat rule:   active\n'
        else
            printf 'nat rule:   absent\n'
        fi
    else
        printf 'nat rule:   (need sudo to check)\n'
    fi
    printf 'state file: %s\n' "$( [ -r "$STATE" ] && echo "$STATE" || echo '(none)' )"
    printf 'phone (%s):\n' "$TARGET"
    ssh -o BatchMode=yes -o ConnectTimeout=5 "$TARGET" \
        'ping -c1 -W3 1.1.1.1 >/dev/null 2>&1 && echo "  internet: OK" || echo "  internet: no"' \
        2>/dev/null || echo "  (phone unreachable without a key / not connected)"
}

case "${1:-}" in
    up)         cmd_up ;;
    down)       cmd_down ;;
    status|'')  cmd_status ;;
    -h|--help)  usage ;;
    *)          err "unknown argument: $1"; usage; exit 2 ;;
esac
