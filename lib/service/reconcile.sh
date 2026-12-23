#!/bin/sh
# reconcile.sh - `service reconcile`: bring the device back to what was asked for.
#   --boot  once at startup: close operations a reboot interrupted, start the gateway,
#           run each project's active release, keep stopped projects stopped
#   --due   (default, scheduled) run the update checks that are due
# POSIX sh.

# reconcile_project PROJECT - one project after a restart; caller holds its lock
reconcile_project() {
    _rp=$1
    _op=$(sget "$_rp" operation)
    if [ -n "$_op" ] && [ "$_op" != idle ]; then
        # a candidate that never became active is abandoned, never half-applied
        for _rm in "$(project_dir "$_rp")"/releases/*/manifest; do
            [ -f "$_rm" ] && [ "$(kv_get "$_rm" status)" = candidate ] && kv_set "$_rm" status interrupted
        done
        hist_add "$_rp" "$_op" interrupted "the device restarted"
        sset "$_rp" operation idle
    fi
    _act=$(sget "$_rp" active_release)
    [ -n "$_act" ] || return 0
    if [ "$(sget "$_rp" desired)" = stopped ]; then
        # restart policies (always) bring containers back with the daemon
        release_compose "$_rp" "$_act" stop >/dev/null 2>&1
        sset "$_rp" runtime stopped
        return 0
    fi
    if release_up "$_rp" "$_act" >/dev/null 2>&1; then
        sset "$_rp" runtime "$(release_health "$_rp" "$_act")"
    else
        sset "$_rp" runtime failed
        hist_add "$_rp" boot failed "$_act did not start"
        return 1
    fi
}

reconcile_boot() {
    [ ! -f "$SVC_CONF" ] || infra_apply >/dev/null || warn "the gateway did not start"
    for _q in $(project_list); do
        ( trap 'st_unlock_all' EXIT
          st_lock "project-$_q" 30 || exit 0
          reconcile_project "$_q" ) </dev/null || warn "$_q did not start (service status $_q)"
    done
    return 0
}

svc_reconcile() {
    case "${1:---due}" in
        --boot) st_lock reconcile 60 || exit "$E_CONFLICT"; reconcile_boot ;;
        --due)  st_lock reconcile 0 2>/dev/null || exit 0; updates_due ;;
        *) ps_die "$E_USAGE" "usage: service reconcile [--boot|--due]" ;;
    esac
}
