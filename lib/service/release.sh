#!/bin/sh
# release.sh - releases: an immutable record of what ran (revision, image ids,
# generated override, effective configuration without secrets), applying one,
# judging its health, history and rollback. POSIX sh.
#
# releases/release-NNN/
#   manifest              id revision created actor status tag
#   images                "service image_ref image_id [registry_ref digest]"
#   compose.pocket.yaml   the generated integration layer
#   compose.effective.yaml  `docker compose config --no-interpolate` (no secret values)

WAIT_TIMEOUT=${PS_WAIT_TIMEOUT:-180}

release_dir() { printf '%s/releases/%s\n' "$(project_dir "$1")" "$2"; }
rget() { kv_get "$(release_dir "$1" "$2")/manifest" "$3"; }
rset() { kv_set "$(release_dir "$1" "$2")/manifest" "$3" "$4"; }

# release_new PROJECT REV - next release id (directory created)
release_new() {
    _n=$(ls -1 "$(project_dir "$1")/releases" 2>/dev/null | sed -n 's/^release-0*\([0-9][0-9]*\)$/\1/p' | sort -n | tail -n 1)
    _id=$(printf 'release-%03d' "$(( ${_n:-0} + 1 ))")
    mkdir -p "$(release_dir "$1" "$_id")" || return 1
    printf 'id=%s\nrevision=%s\ncreated=%s\nactor=%s\nstatus=candidate\n' \
        "$_id" "$2" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(ps_actor)" > "$(release_dir "$1" "$_id")/manifest"
    printf '%s\n' "$_id"
}

# release_compose PROJECT RELEASE ARGS... - docker compose for that release
release_compose() {
    _rp=$1; _rl=$2; shift 2
    pcompose "$_rp" "$(rget "$_rp" "$_rl" revision)" "$(release_dir "$_rp" "$_rl")/compose.pocket.yaml" "$@"
}

# release_images_present PROJECT RELEASE - every image of the release is still on the device
release_images_present() {
    while read -r _s _ref _id _rest; do
        dk image inspect "$_id" >/dev/null 2>&1 || dk image inspect "$_ref" >/dev/null 2>&1 || {
            [ -n "${_rest:-}" ] && DOCKER_CONFIG=$REG_DOCKER_CONFIG dk pull -q "${_rest%% *}" >/dev/null 2>&1 \
                && dk tag "${_rest%% *}" "$_ref"
        } || { err "image of $_s is gone: $_ref"; return 1; }
    done < "$(release_dir "$1" "$2")/images"
}

# release_up PROJECT RELEASE - start it and wait for health
release_up() {
    release_compose "$1" "$2" up -d --no-build --pull never --remove-orphans --wait --wait-timeout "$WAIT_TIMEOUT"
}

# release_probes PROJECT RELEASE - optional checks declared by the app in pocket.yaml:
#   health:
#     web: http://:3000/healthz
#     db: tcp://:5432
# Each runs in the service container's own network namespace (so nothing is exposed for it),
# retried for about 30 seconds. Prints what failed; returns 1 when anything did.
release_probes() {
    _pyf=$(rev_dir "$1" "$(rget "$1" "$2" revision)")/pocket.yaml
    [ -f "$_pyf" ] && has_cmd yq || return 0
    _plist=$(yq -r '.health // {} | to_entries | .[] | .key + " " + .value' "$_pyf" 2>/dev/null) || return 0
    [ -n "$_plist" ] || return 0
    _pfail=0
    while read -r _ps _pu; do
        [ -n "$_ps" ] || continue
        case "$_pu" in
            http://:[0-9]*/*|http://:[0-9]*)
                _prb=${_pu#http://:}; _pport=${_prb%%/*}; _ppath=${_prb#"$_pport"}; _ppath=${_ppath:-/}
                _pcmd="wget -q -T 5 -O /dev/null 'http://127.0.0.1:$_pport$_ppath'" ;;
            tcp://:[0-9]*)
                _pport=${_pu#tcp://:}; _ppath=; _pcmd="nc -z -w 5 127.0.0.1 $_pport" ;;
            *) err "health.$_ps: expected http://:PORT/PATH or tcp://:PORT, got: $_pu"; _pfail=1; continue ;;
        esac
        case "$_pport$_ppath" in *[!A-Za-z0-9/._~-]*) err "health.$_ps: unsupported characters in $_pu"; _pfail=1; continue ;; esac
        _pc=$(release_compose "$1" "$2" ps -q "$_ps" 2>/dev/null | head -n 1)
        [ -n "$_pc" ] || { err "health.$_ps: no running container"; _pfail=1; continue; }
        if dk run --rm --network "container:$_pc" "$(image_of probe)" \
            sh -c "i=0; while [ \$i -lt 15 ]; do $_pcmd && exit 0; i=\$((i + 1)); sleep 2; done; exit 1" >/dev/null 2>&1; then
            log "probe ok: $_ps $_pu"
        else
            err "probe failed: $_ps $_pu"; _pfail=1
        fi
    done <<EOF
$_plist
EOF
    return "$_pfail"
}

# release_health PROJECT RELEASE - healthy | unverified | failed (from the running containers)
release_health() {
    release_compose "$1" "$2" ps -a --format json 2>/dev/null | jq -rs '
        flatten
        | if length == 0 then "failed"
          elif any(.[]; .State != "running" and (.State != "exited" or .ExitCode != 0)) then "failed"
          elif any(.[]; .Health == "unhealthy") then "failed"
          elif all(.[]; .Health == "healthy" or .State == "exited") then "healthy"
          else "unverified" end'
}

# release_activate PROJECT RELEASE - make it active; the old active one becomes previous
release_activate() {
    _old=$(sget "$1" active_release)
    if [ -n "$_old" ] && [ "$_old" != "$2" ]; then
        rset "$1" "$_old" status superseded
        sset "$1" previous_release "$_old"
    fi
    rset "$1" "$2" status active
    sset "$1" active_release "$2"
    sset "$1" active_revision "$(rget "$1" "$2" revision)"
}

# release_retain PROJECT - keep the newest N releases plus the active and previous ones
release_retain() {
    _keep=$(conf retain_releases 3)
    _act=$(sget "$1" active_release); _prev=$(sget "$1" previous_release)
    ls -1 "$(project_dir "$1")/releases" 2>/dev/null | sort -r | awk -v k="$_keep" 'NR > k' | while read -r _rl; do
        [ "$_rl" = "$_act" ] || [ "$_rl" = "$_prev" ] && continue
        while read -r _s _ref _id _rest; do
            case "$_ref" in pocket/*) dk image rm "$_ref" >/dev/null 2>&1 ;; esac
        done < "$(release_dir "$1" "$_rl")/images"
        _rv=$(rget "$1" "$_rl" revision)
        rm -rf "$(release_dir "$1" "$_rl")"
        # the revision goes too when no kept release and no sync points at it
        grep -qs "^revision=$_rv\$" "$(project_dir "$1")"/releases/*/manifest \
            || [ "$_rv" = "$(sget "$1" synced_revision)" ] || rm -rf "$(rev_dir "$1" "$_rv")"
    done
}

svc_history() {
    project_require "${1:-}"
    printf 'releases:\n'
    for _m in "$(project_dir "$1")"/releases/*/manifest; do
        [ -f "$_m" ] || continue
        printf '  %-12s %-14s %-11s %s by %s\n' "$(kv_get "$_m" id)" "$(kv_get "$_m" revision)" \
            "$(kv_get "$_m" status)" "$(kv_get "$_m" created)" "$(kv_get "$_m" actor)"
    done
    printf '\noperations (time, account, operation, result, detail):\n'
    tail -n "${HISTORY_LINES:-30}" "$(project_dir "$1")/history" 2>/dev/null | sed 's/^/  /'
}

svc_rollback() {
    _p=; _to=; _force=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --revision|--release) need_arg "$1" "${2:-}"; _to=$2; shift ;;
            --force) _force=1 ;;
            -*) ps_die "$E_USAGE" "unknown option: $1" ;;
            *) _p=$1 ;;
        esac
        shift
    done
    project_require "$_p"
    project_owner_check "$_p" "$_force"
    st_lock "project-$_p" || exit "$E_CONFLICT"
    _from=$(sget "$_p" active_release)
    _to=${_to:-$(sget "$_p" previous_release)}
    [ -n "$_to" ] || ps_die "$E_USAGE" "$_p has no previous release to go back to"
    [ -f "$(release_dir "$_p" "$_to")/manifest" ] || ps_die "$E_USAGE" "no such release: $_to (see: service history $_p)"
    [ "$_to" != "$_from" ] || ps_die "$E_USAGE" "$_to is already active"
    release_images_present "$_p" "$_to" || exit 1
    sset "$_p" operation rolling_back
    log "rolling back $_p: $_from -> $_to (images and configuration only; data in volumes is not reverted)"
    if release_up "$_p" "$_to"; then
        release_activate "$_p" "$_to"
        sset "$_p" runtime "$(release_health "$_p" "$_to")"
        sset "$_p" desired running
        # do not let the watcher bring back what was just rolled back
        _bad=$(rget "$_p" "${_from:-none}" revision 2>/dev/null)
        [ -z "$_bad" ] || sset "$_p" blocked_revisions "$(sget "$_p" blocked_revisions) $_bad"
        [ "$(pget "$_p" watch)" != yes ] || { sset "$_p" update paused; warn "automatic updates paused; resume with: pocket-server service watch $_p"; }
        sset "$_p" operation idle
        hist_add "$_p" rollback ok "$_from -> $_to"
        log "$_p runs $_to again"
    else
        sset "$_p" operation idle
        sset "$_p" runtime failed
        hist_add "$_p" rollback failed "$_from -> $_to"
        ps_die 1 "rollback to $_to failed; containers left as they are for diagnosis (service status $_p)"
    fi
}
