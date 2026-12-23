#!/bin/sh
# common.sh - continuous updates: `service check`, `service update`, `service watch`
# and the scheduled `service reconcile --due`. Pocket's scheduler is the only thing
# that starts an update; each one runs under the project's lock, so a deploy, an
# update and a rollback never overlap. POSIX sh.
#
# Project state used here:
#   update      disabled | watching | paused | auth_required | failing
#   next_check  epoch seconds of the next scheduled check
#   failures    consecutive failed checks or updates (exponential backoff)
#   rejected_revision / blocked_revisions   never applied automatically

now() { date +%s; }

# update_latest PROJECT - the revision the source offers now ("" when it cannot say)
update_latest() {
    case "$(pget "$1" source_type)" in
        git)
            _u=$(pget "$1" source_url)
            _creds=$(pget "$1" auth)
            for _c in ${_creds:--}; do
                [ "$_c" != - ] || _c=
                [ -z "$_c" ] || cred_exists "$_c" || continue
                _rr=$(git_remote_rev "$_c" "$(url_for "$_c" "$_u")" "$(pget "$1" ref_type)" "$(pget "$1" ref)" 2>/dev/null) \
                    && { printf '%s\n' "$_rr" | cut -c1-12; return 0; }
            done
            return "$E_AUTH" ;;
        registry)
            _dg=$(oci_digest "$(pget "$1" source_url)")
            [ -n "$_dg" ] || return 1
            printf 'o%s\n' "$(printf '%s' "${_dg#sha256:}" | cut -c1-12)" ;;
        *)
            return "$E_CAP" ;;
    esac
}

# update_blocked PROJECT REV - refused revisions (failed health, or rolled back)
update_blocked() {
    [ "$2" = "$(sget "$1" rejected_revision)" ] && return 0
    case " $(sget "$1" blocked_revisions) " in *" $2 "*) return 0 ;; esac
    return 1
}

svc_check() {
    _p=; _json=0
    for _a in "$@"; do case "$_a" in --json) _json=1 ;; -*) ps_die "$E_USAGE" "unknown option: $_a" ;; *) _p=$_a ;; esac; done
    project_require "$_p"
    _act=$(sget "$_p" active_revision)
    _lat=$(update_latest "$_p"); _r=$?
    case "$_r" in
        0) ;;
        "$E_CAP")  ps_die "$E_CAP" "$_p comes from a $(pget "$_p" source_type) source: push a new revision with sync instead" ;;
        "$E_AUTH") ps_die "$E_AUTH" "no credential of $_p can read its source (service sync $_p --reauth)" ;;
        *) ps_die 1 "could not reach the source of $_p" ;;
    esac
    if [ "$_lat" = "$_act" ]; then _st=current
    elif update_blocked "$_p" "$_lat"; then _st=blocked
    else _st=available
    fi
    if [ "$_json" = 1 ]; then
        printf '{"project":%s,"active":%s,"latest":%s,"status":%s}\n' "$(json_str "$_p")" \
            "$(json_str "$_act")" "$(json_str "$_lat")" "$(json_str "$_st")"
    else
        case "$_st" in
            current)   log "$_p is up to date ($_act)" ;;
            blocked)   log "$_p: $_lat is available but blocked (it failed or was rolled back); deploy it explicitly with service deploy $_p --revision $_lat" ;;
            available) log "$_p: $_lat is available (active: ${_act:-none}); apply with: pocket-server service update $_p" ;;
        esac
    fi
}

# update_run PROJECT MODE - sync and deploy the latest revision; caller holds the lock.
# MODE manual reports "nothing to do"; MODE auto skips blocked revisions silently.
update_run() {
    _up=$1
    sset "$_up" operation syncing
    sync_fetch "$_up" 0; _r=$?
    sset "$_up" operation idle
    [ "$_r" = 0 ] || return "$_r"
    if [ "$SYNC_REV" = "$(sget "$_up" active_revision)" ]; then
        [ "$2" = auto ] || log "$_up is up to date ($SYNC_REV)"
        return 0
    fi
    if update_blocked "$_up" "$SYNC_REV"; then
        [ "$2" = auto ] || log "$_up: $SYNC_REV is blocked; deploy it explicitly with service deploy $_up --revision $SYNC_REV"
        return 0
    fi
    hist_add "$_up" sync ok "$SYNC_REV (update)"
    DEPLOY_WITH=
    _rel=$(deploy_prepare "$_up" "$SYNC_REV" 3>&1 1>&2); _r=$?
    if [ "$_r" != 0 ]; then
        sset "$_up" operation idle
        sset "$_up" rejected_revision "$SYNC_REV"
        hist_add "$_up" update failed "prepare $SYNC_REV (exit $_r)"
        return "$_r"
    fi
    deploy_apply "$_up" "$_rel" || return 1
    hist_add "$_up" update ok "$_rel $SYNC_REV"
    log "$_up updated to $SYNC_REV ($_rel)"
}

svc_update() {
    _p=; _force=0
    for _a in "$@"; do case "$_a" in --force) _force=1 ;; -*) ps_die "$E_USAGE" "unknown option: $_a" ;; *) _p=$_a ;; esac; done
    project_require "$_p"
    project_owner_check "$_p" "$_force"
    [ -n "$(sget "$_p" active_release)" ] || ps_die "$E_USAGE" "deploy $_p first: pocket-server service deploy $_p"
    [ "$(pget "$_p" watch_provider)" != watchtower ] || ps_die "$E_USAGE" "$_p is updated by Watchtower: service unwatch $_p first, or wait for the next check"
    st_lock "project-$_p" || exit "$E_CONFLICT"
    update_run "$_p" manual || exit
}

# updates_arm PROJECT - watching from now (only once a release runs)
updates_arm() {
    [ -n "$(sget "$1" active_release)" ] || return 0
    sset "$1" update watching
    sset "$1" next_check "$(now)"
}
updates_disarm() { sset "$1" update disabled; sset "$1" next_check ""; }

# watch_interval INTERVAL - the interval as stored (a bare number is minutes); fails, with
# the reason, when it is invalid or shorter than the scheduler's period, which bounds it
watch_interval() {
    _wm=$(host_minutes "$1") || { err "invalid interval: $1 (minutes, or like 15m, 2h)"; return "$E_USAGE"; }
    _wsch=$(host_minutes "$(conf interval 5m)") || _wsch=5
    [ "$_wm" -ge "$_wsch" ] || { err "updates are checked every $(conf interval 5m) at most: use $_wsch minutes or more, or shorten that with service setup --interval ${_wm}m"; return "$E_USAGE"; }
    case "$1" in *[mh]) printf '%s\n' "$1" ;; *) printf '%sm\n' "$1" ;; esac
}

# watch_source_ok PROJECT - whether its source has anything to watch (git, registry)
watch_source_ok() {
    case "$(pget "$1" source_type)" in git|registry) return 0 ;; esac
    err "$1 comes from a $(pget "$1" source_type) source: nothing to watch; push new revisions with sync"
    return "$E_CAP"
}

svc_watch() {
    _p=; _prov=; _svcs=; _iv=; _force=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --provider) need_arg "$1" "${2:-}"; _prov=$2; shift ;;
            --services) need_arg "$1" "${2:-}"; _svcs=$(printf '%s' "$2" | tr ',' ' '); shift ;;
            --interval) need_arg "$1" "${2:-}"; _iv=$2; shift ;;
            --force) _force=1 ;;
            -*) ps_die "$E_USAGE" "unknown option: $1" ;;
            *) _p=$1 ;;
        esac
        shift
    done
    project_require "$_p"
    project_owner_check "$_p" "$_force"
    [ -z "$_iv" ] || _iv=$(watch_interval "$_iv") || exit
    st_lock "project-$_p" || exit "$E_CONFLICT"
    _prov=${_prov:-$(pget "$_p" watch_provider)}
    case "$_prov" in
        managed)
            watch_source_ok "$_p" || exit
            [ -z "$_svcs" ] || ps_die "$E_USAGE" "--services is for --provider watchtower" ;;
        watchtower)
            watchtower_validate "$_p" "$_svcs" || exit
            pset "$_p" watchtower_services "$_svcs" ;;
        *) ps_die "$E_USAGE" "unknown provider: $_prov (managed or watchtower)" ;;
    esac
    pset "$_p" watch_provider "$_prov"
    pset "$_p" watch yes
    [ -z "$_iv" ] || pset "$_p" interval "$_iv"
    sset "$_p" failures 0
    hist_add "$_p" watch ok "$_prov${_svcs:+ ($_svcs)}"
    if [ -n "$(sget "$_p" active_release)" ]; then
        # the managed override carries Watchtower's labels: re-apply it on the running release
        [ "$_prov" != watchtower ] || watchtower_relabel "$_p" || exit
        updates_arm "$_p"
        _iv=$(pget "$_p" interval); log "$_p: watching for updates every ${_iv:-$(conf interval 5m)} ($_prov)"
    else
        sset "$_p" update disabled
        log "$_p: updates will be watched after its first successful deploy"
    fi
}

svc_unwatch() {
    _p=; _force=0
    for _a in "$@"; do case "$_a" in --force) _force=1 ;; -*) ps_die "$E_USAGE" "unknown option: $_a" ;; *) _p=$_a ;; esac; done
    project_require "$_p"
    project_owner_check "$_p" "$_force"
    st_lock "project-$_p" || exit "$E_CONFLICT"
    _was=$(pget "$_p" watch_provider)
    pset "$_p" watch no
    updates_disarm "$_p"
    if [ "$_was" = watchtower ]; then
        pset "$_p" watch_provider managed; pset "$_p" watchtower_services ""
        [ -z "$(sget "$_p" active_release)" ] || watchtower_relabel "$_p" || exit
    fi
    hist_add "$_p" unwatch ok ""
    log "$_p: no longer watched (update manually with service update $_p)"
}

# update_due_one PROJECT - one scheduled check; caller holds the lock
update_due_one() {
    _dp=$1
    if [ "$(pget "$_dp" watch_provider)" = watchtower ]; then
        watchtower_run "$_dp"; _r=$?
    else
        update_run "$_dp" auto; _r=$?
    fi
    _iv=$(pget "$_dp" interval)
    _iv=$(host_minutes "${_iv:-$(conf interval 5m)}") || _iv=5
    if [ "$_r" = 0 ]; then
        sset "$_dp" failures 0
        [ "$(sget "$_dp" update)" = paused ] || sset "$_dp" update watching
        sset "$_dp" next_check $(( $(now) + _iv * 60 ))
        return 0
    fi
    _f=$(sget "$_dp" failures); _f=$(( ${_f:-0} + 1 ))
    sset "$_dp" failures "$_f"
    if [ "$_r" = "$E_AUTH" ]; then sset "$_dp" update auth_required; else sset "$_dp" update failing; fi
    # backoff: interval x 2^failures, at most 6 doublings
    _b=$_f; [ "$_b" -le 6 ] || _b=6
    sset "$_dp" next_check $(( $(now) + _iv * 60 * (1 << _b) ))
    hist_add "$_dp" update-check failed "exit $_r, attempt $_f"
    return "$_r"
}

# updates_due - every watched project whose check is due (run by the scheduler)
updates_due() {
    _t=$(now)
    for _q in $(project_list); do
        [ "$(pget "$_q" watch)" = yes ] || continue
        case "$(sget "$_q" update)" in watching|auth_required|failing) ;; *) continue ;; esac
        [ "$(sget "$_q" desired)" = running ] || continue
        [ -n "$(sget "$_q" active_release)" ] || continue
        _nc=$(sget "$_q" next_check)
        [ -z "$_nc" ] || [ "$_nc" -le "$_t" ] || continue
        # each project in its own process: one failure, or a busy lock, never stops the rest
        ( trap 'st_unlock_all' EXIT
          st_lock "project-$_q" 0 2>/dev/null || exit 0
          update_due_one "$_q" ) </dev/null
    done
    return 0
}
