#!/bin/sh
# services.sh - init system and scheduler seam (systemd or OpenRC). POSIX sh.
# Sourced after lib/common.sh. Callers run as root.
#
# Unit and cron locations can be moved for tests with PS_HOST_SYSTEMD_DIR,
# PS_HOST_CRON_D, PS_HOST_CRONTABS and PS_HOST_LOCAL_D; PS_HOST_INIT forces the
# detected init (systemd | openrc | none).

HOST_SYSTEMD_DIR=${PS_HOST_SYSTEMD_DIR:-/etc/systemd/system}
HOST_CRON_D=${PS_HOST_CRON_D:-/etc/cron.d}
HOST_CRONTABS=${PS_HOST_CRONTABS:-/etc/crontabs}
HOST_LOCAL_D=${PS_HOST_LOCAL_D:-/etc/local.d}

# host_init - print systemd | openrc | none
host_init() {
    if [ -n "${PS_HOST_INIT:-}" ]; then printf '%s\n' "$PS_HOST_INIT"
    elif has_systemd; then printf 'systemd\n'
    elif has_cmd rc-service && [ -d /run/openrc ]; then printf 'openrc\n'
    else printf 'none\n'
    fi
}

_host_need_init() {
    _hi=$(host_init)
    [ "$_hi" != none ] || { err "no supported init system (systemd or OpenRC) found"; return 3; }
}

# host_svc VERB NAME - enable | disable | start | stop | restart | is-active
host_svc() {
    _host_need_init || return
    case "$(host_init) $1" in
        "systemd is-active") systemctl is-active --quiet "$2.service" ;;
        "systemd "*)         systemctl "$1" "$2.service" >/dev/null ;;
        "openrc enable")     rc-update add "$2" default >/dev/null ;;
        "openrc disable")    rc-update del "$2" default >/dev/null ;;
        "openrc is-active")  rc-service "$2" status >/dev/null 2>&1 ;;
        "openrc "*)          rc-service "$2" "$1" >/dev/null ;;
    esac
}

# host_minutes INTERVAL - "5m", "2h" or a number of minutes -> minutes
host_minutes() {
    case "$1" in
        *[!0-9mh]*|''|m|h) return 1 ;;
        *h) _hm=${1%h}; _hm=$((_hm * 60)) ;;
        *m) _hm=${1%m} ;;
        *)  _hm=$1 ;;
    esac
    case "$_hm" in ''|*[!0-9]*) return 1 ;; esac
    [ "$_hm" -ge 1 ] || return 1
    printf '%s\n' "$_hm"
}

# host_schedule NAME INTERVAL COMMAND - run COMMAND every INTERVAL (systemd timer or cron)
host_schedule() {
    _sn=$1; _sc=$3
    _sm=$(host_minutes "$2") || { err "invalid interval: $2"; return 2; }
    if [ "$(host_init)" = systemd ]; then
        cat > "$HOST_SYSTEMD_DIR/pocket-$_sn.service" <<EOF
[Unit]
Description=pocket-server: $_sn
After=network-online.target docker.service

[Service]
Type=oneshot
ExecStart=$_sc
EOF
        cat > "$HOST_SYSTEMD_DIR/pocket-$_sn.timer" <<EOF
[Unit]
Description=pocket-server: $_sn every ${_sm}min

[Timer]
OnBootSec=2min
OnUnitActiveSec=${_sm}min
RandomizedDelaySec=30

[Install]
WantedBy=timers.target
EOF
        systemctl daemon-reload && systemctl enable --now "pocket-$_sn.timer" >/dev/null 2>&1
        return
    fi
    if [ "$_sm" -lt 60 ]; then _cron="*/$_sm * * * *"; else _cron="0 */$((_sm / 60)) * * *"; fi
    if [ -d "$HOST_CRON_D" ]; then
        printf '# managed by pocket-server\n%s root %s\n' "$_cron" "$_sc" > "$HOST_CRON_D/pocket-$_sn"
    elif [ -d "$HOST_CRONTABS" ]; then
        inject_block "$HOST_CRONTABS/root" "pocket-server $_sn" "$_cron $_sc"
    else
        err "no cron directory ($HOST_CRON_D or $HOST_CRONTABS); install a cron daemon"
        return 3
    fi
}

# host_unschedule NAME
host_unschedule() {
    if [ "$(host_init)" = systemd ]; then
        systemctl disable --now "pocket-$1.timer" >/dev/null 2>&1
        rm -f "$HOST_SYSTEMD_DIR/pocket-$1.timer" "$HOST_SYSTEMD_DIR/pocket-$1.service"
        systemctl daemon-reload
        return 0
    fi
    rm -f "$HOST_CRON_D/pocket-$1"
    if [ -f "$HOST_CRONTABS/root" ]; then
        _hb="# >>> pocket-server $1 >>>"; _he="# <<< pocket-server $1 <<<"
        awk -v b="$_hb" -v e="$_he" '$0==b{s=1} !s{print} s&&$0==e{s=0}' \
            "$HOST_CRONTABS/root" > "$HOST_CRONTABS/root.tmp" && mv "$HOST_CRONTABS/root.tmp" "$HOST_CRONTABS/root"
    fi
    return 0
}

# host_oneshot_boot NAME COMMAND - run COMMAND once at every boot, after Docker
host_oneshot_boot() {
    _host_need_init || return
    if [ "$(host_init)" = systemd ]; then
        cat > "$HOST_SYSTEMD_DIR/pocket-$1.service" <<EOF
[Unit]
Description=pocket-server: $1 at boot
After=docker.service network-online.target
Wants=docker.service

[Service]
Type=oneshot
ExecStart=$2

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload && systemctl enable "pocket-$1.service" >/dev/null 2>&1
    else
        mkdir -p "$HOST_LOCAL_D" || return 1
        printf '#!/bin/sh\n# managed by pocket-server\n%s\n' "$2" > "$HOST_LOCAL_D/pocket-$1.start"
        chmod 755 "$HOST_LOCAL_D/pocket-$1.start"
        rc-update add local default >/dev/null 2>&1
    fi
}
