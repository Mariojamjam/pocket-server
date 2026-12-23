#!/bin/sh
# tests/host.sh - the init/scheduler seam and the Alpine adapter, with fake tools.
#   sh tests/host.sh
set -u
. "$(dirname -- "$0")/helpers.sh"
. "$ROOT/lib/common.sh"
. "$ROOT/lib/host/services.sh"

PS_HOST_SYSTEMD_DIR=$T/systemd; PS_HOST_CRON_D=$T/cron.d; PS_HOST_CRONTABS=$T/crontabs; PS_HOST_LOCAL_D=$T/local.d
HOST_SYSTEMD_DIR=$PS_HOST_SYSTEMD_DIR; HOST_CRON_D=$PS_HOST_CRON_D; HOST_CRONTABS=$PS_HOST_CRONTABS; HOST_LOCAL_D=$PS_HOST_LOCAL_D
mkdir -p "$HOST_SYSTEMD_DIR"
fake systemctl; fake rc-service; fake rc-update; fake apk

check "intervals: 5m, 2h and bare minutes" sh -c ". '$ROOT/lib/host/services.sh'; [ \$(host_minutes 5m) = 5 ] && [ \$(host_minutes 2h) = 120 ] && [ \$(host_minutes 7) = 7 ]"
refuse "intervals: zero and garbage are refused" sh -c ". '$ROOT/lib/host/services.sh'; host_minutes 0m || host_minutes 5s || host_minutes m"

PS_HOST_INIT=systemd
reset_calls
host_svc enable docker; host_svc start docker
check "systemd: enable and start go through systemctl" is "$(calls)" "systemctl enable docker.service
systemctl start docker.service"
host_schedule reconcile 5m "/opt/ps/pocket-server service reconcile --due"
check "systemd: the timer runs every 5 minutes"  grep -qx 'OnUnitActiveSec=5min' "$HOST_SYSTEMD_DIR/pocket-reconcile.timer"
check "systemd: the service runs the command"    grep -qx 'ExecStart=/opt/ps/pocket-server service reconcile --due' "$HOST_SYSTEMD_DIR/pocket-reconcile.service"
host_unschedule reconcile
check "systemd: unschedule removes both units"  sh -c "[ ! -e '$HOST_SYSTEMD_DIR/pocket-reconcile.timer' ] && [ ! -e '$HOST_SYSTEMD_DIR/pocket-reconcile.service' ]"

PS_HOST_INIT=openrc
reset_calls
host_svc enable docker; host_svc restart docker
check "openrc: rc-update and rc-service" is "$(calls)" "rc-update add docker default
rc-service docker restart"
mkdir -p "$HOST_CRONTABS"; printf '0 3 * * * backup\n' > "$HOST_CRONTABS/root"
host_schedule reconcile 10m "ps reconcile"; host_schedule reconcile 5m "ps reconcile"
check "cron: one block, replaced on re-run, other jobs kept" is "$(cat "$HOST_CRONTABS/root")" "0 3 * * * backup
# >>> pocket-server reconcile >>>
*/5 * * * * ps reconcile
# <<< pocket-server reconcile <<<"
host_unschedule reconcile
check "cron: unschedule removes only our block" is "$(cat "$HOST_CRONTABS/root")" "0 3 * * * backup"
mkdir -p "$HOST_CRON_D"; host_schedule hourly 2h "ps x"
check "cron.d: preferred when present, hours as a step" grep -qx '0 \*/2 \* \* \* root ps x' "$HOST_CRON_D/pocket-hourly"
host_oneshot_boot reconcile-boot "ps reconcile --boot"
check "openrc: boot job in local.d" grep -qx 'ps reconcile --boot' "$HOST_LOCAL_D/pocket-reconcile-boot.start"

PS_HOST_INIT=none
check "no init: service calls fail with exit 3" rc_is 3 host_svc start docker

# the Alpine adapter goes through as_root, never a hardcoded sudo
. "$ROOT/os/alpine.sh"
as_root() { printf 'as_root %s\n' "$*" >> "$T/calls"; "$@"; }
reset_calls
os_pkg_install docker
check "alpine: packages are installed through as_root" is "$(calls)" "as_root apk add docker
apk add docker"
refuse "alpine: no hardcoded sudo left" grep -n 'sudo ' "$ROOT/os/alpine.sh"

done_tests
