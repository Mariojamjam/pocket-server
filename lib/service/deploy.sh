#!/bin/sh
# deploy.sh - `service deploy` and `service build`: lock, resolve the revision,
# validate configuration and secrets, prepare every image, record the candidate
# release, apply it, keep it only when healthy, otherwise restore the previous one.
# POSIX sh.

# deploy_prepare PROJECT REV - a candidate release with images, override and
# snapshot; prints its id on fd 3 (progress goes to stdout/stderr). Nothing running
# changes here. Call as: _rel=$(deploy_prepare P R 3>&1 1>&2)
deploy_prepare() {
    _dp=$1; _dr=$2
    _base=$(compose_base "$_dp" "$_dr"); _r=$?
    if [ "$_r" = 1 ] && [ -z "$_base" ]; then
        generate_base "$_dp" "$_dr" $DEPLOY_WITH || return
    elif [ "$_r" != 0 ]; then
        return "$_r"
    elif [ -n "$DEPLOY_WITH" ]; then
        warn "--with is ignored: $_dp has its own Compose file"
    fi
    _miss=$(compose_missing_vars "$_dp" "$_dr")
    if [ -n "$_miss" ]; then
        err "$_dp needs values before it can run:"
        printf '%s\n' "$_miss" | sed "s#^#   pocket-server service secret set $_dp #" >&2
        return "$E_INVALID"
    fi
    _j=$(mktemp) || return 1          # resolved config may contain secret values: 0600, removed below
    compose_json "$_dp" "$_dr" - > "$_j" 2>/dev/null || { rm -f "$_j"; err "docker compose rejected the configuration:"; pcompose "$_dp" "$_dr" - config --quiet; return "$E_INVALID"; }
    _viol=$(policy_check "$_j" "$(CDPATH= cd -- "$(rev_dir "$_dp" "$_dr")" && pwd -P)" "$(pget "$_dp" allow_ports)")
    if [ -n "$_viol" ]; then
        rm -f "$_j"
        err "$_dp asks for things this device does not allow:"
        printf '%s\n' "$_viol" | sed 's/^/   /' >&2
        return "$E_INVALID"
    fi
    _rel=$(release_new "$_dp" "$_dr") || { rm -f "$_j"; return 1; }
    _rd=$(release_dir "$_dp" "$_rel")
    rset "$_dp" "$_rel" tag "$_dr-$(date -u +%Y%m%d%H%M%S)"
    sset "$_dp" operation building
    build_images "$_dp" "$_dr" "$_j" "$(rget "$_dp" "$_rel" tag)" "$_rd/images"; _r=$?
    [ "$_r" = 0 ] || { rm -f "$_j"; rset "$_dp" "$_rel" status failed; return "$_r"; }
    override_render "$_dp" "$_j" "$_rd/images" > "$_rd/compose.pocket.yaml"
    rm -f "$_j"
    release_compose "$_dp" "$_rel" config --quiet || { rset "$_dp" "$_rel" status failed; err "the generated configuration is invalid"; return "$E_INVALID"; }
    release_compose "$_dp" "$_rel" config --no-interpolate > "$_rd/compose.effective.yaml" 2>/dev/null
    chmod 600 "$_rd/compose.effective.yaml"
    printf '%s\n' "$_rel" >&3
}

# deploy_apply PROJECT RELEASE - run it; keep it when healthy, else restore the active one
deploy_apply() {
    _ap=$1; _al=$2; _prev=$(sget "$_ap" active_release)
    sset "$_ap" operation deploying
    if release_up "$_ap" "$_al"; then
        _h=$(release_health "$_ap" "$_al")
        [ "$_h" = failed ] || release_probes "$_ap" "$_al" || _h=failed
        if [ "$_h" != failed ]; then
            release_activate "$_ap" "$_al"
            sset "$_ap" runtime "$_h"
            sset "$_ap" desired running
            sset "$_ap" failures 0
            sset "$_ap" operation idle
            hist_add "$_ap" deploy ok "$_al $(rget "$_ap" "$_al" revision) $_h"
            release_retain "$_ap"
            [ "$_h" = healthy ] || warn "some services have no healthcheck: running, but the app itself is not verified"
            return 0
        fi
    fi
    rset "$_ap" "$_al" status failed
    sset "$_ap" rejected_revision "$(rget "$_ap" "$_al" revision)"
    err "$_al did not become healthy"
    release_compose "$_ap" "$_al" ps -a 2>/dev/null | sed 's/^/   /' >&2
    if [ -n "$_prev" ] && release_up "$_ap" "$_prev"; then
        sset "$_ap" runtime "$(release_health "$_ap" "$_prev")"
        hist_add "$_ap" deploy failed "$_al; restored $_prev"
        warn "restored $_prev"
    else
        sset "$_ap" runtime failed
        hist_add "$_ap" deploy failed "$_al; nothing to restore"
    fi
    sset "$_ap" operation idle
    return 1
}

# _deploy_args ARGS... - sets _p _rev _dry _force DEPLOY_WITH
_deploy_args() {
    _p=; _rev=; _dry=0; _force=0; DEPLOY_WITH=
    while [ $# -gt 0 ]; do
        case "$1" in
            --revision) need_arg "$1" "${2:-}"; _rev=$2; shift ;;
            --dry-run) _dry=1 ;;
            --force) _force=1 ;;
            --with) need_arg "$1" "${2:-}"; DEPLOY_WITH="$DEPLOY_WITH $2"; shift ;;
            --allow-ports) _allow=1 ;;
            --compose-file) need_arg "$1" "${2:-}"; _cfile=$2; shift ;;
            -*) ps_die "$E_USAGE" "unknown option: $1" ;;
            *) [ -z "$_p" ] || ps_die "$E_USAGE" "one project at a time"; _p=$1 ;;
        esac
        shift
    done
    project_require "$_p"
    project_owner_check "$_p" "$_force"
    st_lock "project-$_p" || exit "$E_CONFLICT"
    [ "${_allow:-0}" = 0 ] || { pset "$_p" allow_ports yes; hist_add "$_p" allow-ports ok; }
    [ -z "${_cfile:-}" ] || pset "$_p" compose_file "$_cfile"
    _rev=${_rev:-$(sget "$_p" synced_revision)}
    [ -n "$_rev" ] || ps_die "$E_USAGE" "$_p has no revision yet: pocket-server service sync $_p"
    [ -d "$(rev_dir "$_p" "$_rev")" ] || ps_die "$E_USAGE" "no such revision of $_p: $_rev"
}

svc_deploy() {
    _allow=0; _cfile=
    _deploy_args "$@"
    _rel=$(deploy_prepare "$_p" "$_rev" 3>&1 1>&2); _r=$?
    if [ "$_r" != 0 ]; then
        sset "$_p" operation idle
        hist_add "$_p" deploy failed "prepare $_rev (exit $_r)"
        exit "$_r"
    fi
    if [ "$_dry" = 1 ]; then
        log "dry run: $_p revision $_rev would run as $_rel with:"
        sed 's/^/   /' "$(release_dir "$_p" "$_rel")/images"
        rm -rf "$(release_dir "$_p" "$_rel")"
        sset "$_p" operation idle
        return 0
    fi
    deploy_apply "$_p" "$_rel" || exit 1
    log "$_p is running $_rel ($(sget "$_p" runtime))"
    if [ "$(pget "$_p" watch)" = yes ] && [ "$(sget "$_p" update)" != paused ]; then
        updates_arm "$_p"
    fi
    [ -n "${SVC_IN_UP:-}" ] || [ -n "$(routes_list "$_p")" ] || log "next: pocket-server service link $_p   (a form asks the rest)"
}

svc_build() {
    _allow=0; _cfile=
    _deploy_args "$@"
    _rel=$(deploy_prepare "$_p" "$_rev" 3>&1 1>&2); _r=$?
    sset "$_p" operation idle
    [ "$_r" = 0 ] || { hist_add "$_p" build failed "$_rev (exit $_r)"; exit "$_r"; }
    rset "$_p" "$_rel" status prepared
    hist_add "$_p" build ok "$_rel $_rev"
    log "$_rel prepared for $_rev (not running; deploy applies a new release)"
}
