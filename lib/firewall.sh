#!/bin/sh
# firewall.sh - turn the nftables firewall on without locking the device out.
# POSIX sh; sourced by cmd/firewall (expects lib/common.sh). Needs systemd.
#
# The distro ruleset (/etc/nftables.nft) drops all inbound traffic, SSH included,
# and includes /etc/nftables.d/*.nft at the end. We add a snippet there that
# keeps SSH and the USB link's DHCP open, load it, and arm a timer that removes
# the firewall again unless `confirm` runs (from a NEW session) before it fires.

FW_RULESET=/etc/nftables.nft
FW_SNIPPET=/etc/nftables.d/10-pocket-server.nft
FW_SERVICES=/etc/nftables.d/30-pocket-server-services.nft
FW_REVERT=pocket-firewall-revert
FW_CONFIRM_SECS=${FW_CONFIRM_SECS:-120}

# ports sshd listens on (from its effective config; 22 if unknown)
_fw_ssh_ports() {
    _p=$(as_root sshd -T 2>/dev/null | awk '$1 == "port" {printf "%s%s", s, $2; s = ", "}')
    printf '%s\n' "${_p:-22}"
}

_fw_snippet() {
    cat <<EOF
# pocket-server: keep the device reachable (managed by: pocket-server firewall)
table inet filter {
    chain input {
        tcp dport { $(_fw_ssh_ports) } accept comment "pocket-server: ssh"
        iifname "usb*" udp dport 67 accept comment "pocket-server: DHCP for the USB link"
    }
}
EOF
}

_fw_check() {
    has_systemd || { err "the firewall command needs systemd"; return 1; }
    has_cmd nft || { err "nftables is not installed (pick it in the package step, or: sudo apk add nftables)"; return 1; }
    as_root test -r "$FW_RULESET" || { err "missing $FW_RULESET"; return 1; }
}

# remove our ruleset now (the distro ruleset defines table inet filter)
_fw_unload() { as_root nft delete table inet filter 2>/dev/null; return 0; }

# nftables.service has no [Install] section (Alpine); "at boot" means a link in
# some *.wants/ dir, as postmarketOS creates in sysinit.target.wants/
_fw_boot_links() { find /etc/systemd/system -type l -name nftables.service 2>/dev/null; }

fw_enable() {
    _fw_check || return 1
    as_root mkdir -p "$(dirname "$FW_SNIPPET")" || return 1
    _fw_snippet | as_root tee "$FW_SNIPPET" >/dev/null || return 1
    # containers and the service gateway, when `pocket-server service setup` ran
    [ ! -f "${PS_SERVICE_ETC:-/etc/pocket-server}/service.conf" ] \
        || _fw_services_snippet | as_root tee "$FW_SERVICES" >/dev/null || return 1
    as_root nft -c -f "$FW_RULESET" || { err "ruleset rejected by nft; firewall not loaded"; return 1; }
    as_root systemctl stop "$FW_REVERT.timer" 2>/dev/null
    as_root systemd-run --quiet --unit="$FW_REVERT" --on-active="$FW_CONFIRM_SECS" \
        --description="pocket-server: undo firewall unless confirmed" \
        nft delete table inet filter || { err "could not arm the safety timer; firewall not loaded"; return 1; }
    as_root nft -f "$FW_RULESET" || { err "loading the ruleset failed"; _fw_unload; return 1; }
    log "firewall loaded; it is NOT enabled at boot yet"
    log "within ${FW_CONFIRM_SECS}s, open a NEW ssh session and run:  pocket-server firewall confirm"
    log "if you can't get in, do nothing: it is removed automatically"
}

fw_confirm() {
    _fw_check || return 1
    as_root systemctl stop "$FW_REVERT.timer" 2>/dev/null
    as_root nft list table inet filter >/dev/null 2>&1 \
        || { err "no firewall loaded (timer already fired?); run: pocket-server firewall enable"; return 1; }
    as_root systemctl add-wants sysinit.target nftables.service || return 1
    log "firewall confirmed and enabled at boot"
}

fw_disable() {
    has_systemd || { err "the firewall command needs systemd"; return 1; }
    as_root systemctl stop "$FW_REVERT.timer" 2>/dev/null
    _l=$(_fw_boot_links)
    # shellcheck disable=SC2086
    [ -z "$_l" ] || { as_root rm -f $_l && as_root systemctl daemon-reload; }
    _fw_unload
    log "firewall removed and disabled at boot"
}

fw_status() {
    has_systemd || { err "the firewall command needs systemd"; return 1; }
    if [ -n "$(_fw_boot_links)" ]; then printf 'at boot:  yes\n'; else printf 'at boot:  no\n'; fi
    if as_root nft list table inet filter >/dev/null 2>&1; then
        printf 'loaded:   yes\n'
    else
        printf 'loaded:   no\n'
    fi
    if systemctl is-active --quiet "$FW_REVERT.timer" 2>/dev/null; then
        printf 'pending:  auto-undo armed (run: pocket-server firewall confirm)\n'
    fi
    if as_root test -f "$FW_SNIPPET"; then
        printf 'rules:    %s\n' "$FW_SNIPPET"
    fi
}

# fw_containers_allow - when the firewall is loaded: let container traffic through
# the forward chain, and open the gateway's private entry point on the tailnet
# interface and its local entry point on LAN interfaces only (service setup).
fw_containers_allow() {
    [ -d /etc/nftables.d ] && has_cmd nft && nft list table inet filter >/dev/null 2>&1 || return 0
    _fw_services_snippet > "$FW_SERVICES.new" || return 1
    mv "$FW_SERVICES.new" "$FW_SERVICES"
    if nft -c -f "$FW_RULESET" && nft -f "$FW_RULESET"; then
        log "firewall: containers and the gateway's private/local entry points allowed"
    else
        rm -f "$FW_SERVICES"; warn "firewall: could not add the container rules; containers may lack network"
    fi
}

_fw_services_snippet() {
    _sc=${PS_SERVICE_ETC:-/etc/pocket-server}/service.conf
    _pp=$(sed -n 's/^private_port=//p' "$_sc" 2>/dev/null); _lp=$(sed -n 's/^local_port=//p' "$_sc" 2>/dev/null)
    {
        printf '# pocket-server: containers and the gateway (managed by: pocket-server service setup)\n'
        printf 'table inet filter {\n    chain forward {\n'
        for _if in docker0 'br-*'; do
            printf '        iifname "%s" accept comment "pocket-server: containers"\n' "$_if"
            printf '        oifname "%s" ct state established,related accept comment "pocket-server: containers"\n' "$_if"
            printf '        oifname "%s" ct status dnat accept comment "pocket-server: published ports"\n' "$_if"
        done
        printf '    }\n    chain input {\n'
        printf '        iifname "tailscale0" tcp dport %s accept comment "pocket-server: gateway, private"\n' "${_pp:-8081}"
        for _if in 'wlan*' 'eth*' 'en*' 'usb*'; do
            printf '        iifname "%s" tcp dport %s accept comment "pocket-server: gateway, local"\n' "$_if" "${_lp:-8082}"
        done
        printf '    }\n}\n'
    }
}
