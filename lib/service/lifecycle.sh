#!/bin/sh
# lifecycle.sh - start, stop, restart, status, list, logs and remove. `stop` is
# remembered (desired state), so neither reboots nor updates bring a project back.
# POSIX sh.

svc_lifecycle() {
    _v=$1; _p=${2:-}; _force=0
    [ "${3:-}" != --force ] || _force=1
    project_require "$_p"
    project_owner_check "$_p" "$_force"
    st_lock "project-$_p" || exit "$E_CONFLICT"
    _act=$(sget "$_p" active_release)
    [ -n "$_act" ] || ps_die "$E_USAGE" "$_p was never deployed: pocket-server service deploy $_p"
    case "$_v" in
        stop)
            release_compose "$_p" "$_act" stop || exit 1
            sset "$_p" desired stopped; sset "$_p" runtime stopped ;;
        start)
            release_images_present "$_p" "$_act" || exit 1
            release_up "$_p" "$_act" || { sset "$_p" runtime failed; exit 1; }
            sset "$_p" desired running; sset "$_p" runtime "$(release_health "$_p" "$_act")" ;;
        restart)
            release_compose "$_p" "$_act" restart || exit 1
            sset "$_p" desired running; sset "$_p" runtime "$(release_health "$_p" "$_act")" ;;
    esac
    hist_add "$_p" "$_v" ok "$_act"
    log "$_p: $_v done ($(sget "$_p" runtime))"
}

# _observed PROJECT - runtime state read from Docker now (state files are not the truth)
_observed() {
    _act=$(sget "$1" active_release)
    [ -n "$_act" ] || { printf 'not_deployed\n'; return; }
    [ "$(sget "$1" desired)" != stopped ] || { printf 'stopped\n'; return; }
    release_health "$1" "$_act" 2>/dev/null || printf 'unknown\n'
}

svc_list() {
    printf '%-20s %-9s %-13s %-14s %-12s %s\n' PROJECT DESIRED RUNTIME UPDATES RELEASE ROUTES
    for _p in $(project_list); do
        printf '%-20s %-9s %-13s %-14s %-12s %s\n' "$_p" "$(sget "$_p" desired)" "$(sget "$_p" runtime)" \
            "$(sget "$_p" update)" "$(sget "$_p" active_release)" "$(routes_list "$_p" | awk '{printf "%s%s%s ", $1, $2, ($5 != "public" ? " (" $5 ")" : "")}')"
    done
}

svc_status() {
    _p=; _json=0
    for _a in "$@"; do case "$_a" in --json) _json=1 ;; -*) ps_die "$E_USAGE" "unknown option: $_a" ;; *) _p=$_a ;; esac; done
    if [ -z "$_p" ]; then
        if [ "$_json" = 1 ]; then
            printf '['; _sep=
            for _q in $(project_list); do printf '%s' "$_sep"; svc_status "$_q" --json; _sep=,; done
            printf ']\n'
        else
            svc_list
        fi
        return 0
    fi
    project_require "$_p"
    _obs=$(_observed "$_p")
    [ "$_obs" = unknown ] || [ "$_obs" = "$(sget "$_p" runtime)" ] || sset "$_p" runtime "$_obs" 2>/dev/null
    if [ "$_json" = 1 ]; then
        printf '{"project":%s,"owner":%s,"source":%s,"desiredState":%s,"runtimeState":%s,"operationState":%s,"updateState":%s,' \
            "$(json_str "$_p")" "$(json_str "$(pget "$_p" owner)")" "$(json_str "$(pget "$_p" source_url)")" \
            "$(json_str "$(sget "$_p" desired)")" "$(json_str "$_obs")" "$(json_str "$(sget "$_p" operation)")" \
            "$(json_str "$(sget "$_p" update)")"
        printf '"revisions":{"remote":%s,"synced":%s,"active":%s},"activeRelease":%s,"previousRelease":%s,"routes":[' \
            "$(json_str "$(sget "$_p" remote_revision)")" "$(json_str "$(sget "$_p" synced_revision)")" \
            "$(json_str "$(sget "$_p" active_revision)")" "$(json_str "$(sget "$_p" active_release)")" \
            "$(json_str "$(sget "$_p" previous_release)")"
        routes_list "$_p" | { _sep=; while read -r _h _pa _s _po _vi; do
            printf '%s{"host":%s,"path":%s,"service":%s,"port":%s,"visibility":%s}' "$_sep" "$(json_str "$_h")" \
                "$(json_str "$_pa")" "$(json_str "$_s")" "$_po" "$(json_str "$_vi")"; _sep=,; done; }
        printf ']}\n'
        return 0
    fi
    printf 'project:    %s (owner %s)\n' "$_p" "$(pget "$_p" owner)"
    printf 'source:     %s %s%s\n' "$(pget "$_p" source_type)" "$(pget "$_p" source_url)" \
        "$( [ -z "$(pget "$_p" ref)" ] || printf ' (%s %s)' "$(pget "$_p" ref_type)" "$(pget "$_p" ref)")"
    printf 'state:      desired %s, running %s, operation %s\n' "$(sget "$_p" desired)" "$_obs" "$(sget "$_p" operation)"
    printf 'revisions:  remote %s, synced %s, active %s\n' "$(sget "$_p" remote_revision | cut -c1-12)" \
        "$(sget "$_p" synced_revision)" "$(sget "$_p" active_revision)"
    printf 'release:    %s (previous %s)\n' "$(sget "$_p" active_release)" "$(sget "$_p" previous_release)"
    printf 'updates:    %s%s\n' "$(sget "$_p" update)" \
        "$( [ "$(pget "$_p" watch)" != yes ] || printf ' via %s every %s' "$(pget "$_p" watch_provider)" "$(pget "$_p" interval)")"
    [ -z "$(pget "$_p" auth)" ] || printf 'auth:       %s (last used %s)\n' "$(pget "$_p" auth)" "$(sget "$_p" last_auth)"
    routes_list "$_p" | while read -r _h _pa _s _po _vi; do
        printf 'route:      %s%s -> %s:%s (%s)\n' "$_h" "$_pa" "$_s" "$_po" "$_vi"
    done
    _act=$(sget "$_p" active_release)
    [ -z "$_act" ] || release_compose "$_p" "$_act" ps -a 2>/dev/null
}

svc_logs() {
    _p=${1:-}; project_require "$_p"; shift
    _act=$(sget "$_p" active_release)
    [ -n "$_act" ] || ps_die "$E_USAGE" "$_p was never deployed"
    release_compose "$_p" "$_act" logs --tail "${LOG_LINES:-200}" "$@"
}

svc_remove() {
    _p=; _purge=0; _yes=0; _force=0
    for _a in "$@"; do
        case "$_a" in
            --purge-data) _purge=1 ;; --yes) _yes=1 ;; --force) _force=1 ;;
            -*) ps_die "$E_USAGE" "unknown option: $_a" ;;
            *) _p=$_a ;;
        esac
    done
    project_require "$_p"
    project_owner_check "$_p" "$_force"
    if [ "$_purge" = 1 ] && [ "$_yes" = 0 ]; then
        ask_yes "delete $_p AND its data volumes for good?" || ps_die "$E_USAGE" "not confirmed (add --yes to confirm without a terminal)"
    fi
    st_lock "project-$_p" || exit "$E_CONFLICT"
    updates_disarm "$_p"
    routes_remove_all "$_p"
    _act=$(sget "$_p" active_release)
    if [ -n "$_act" ]; then
        if [ "$_purge" = 1 ]; then release_compose "$_p" "$_act" down --remove-orphans --volumes
        else release_compose "$_p" "$_act" down --remove-orphans
        fi || warn "docker compose down reported an error; check: docker ps -a --filter label=com.docker.compose.project=$(pget "$_p" compose_project)"
        for _rl in "$(project_dir "$_p")"/releases/*/images; do
            [ -f "$_rl" ] || continue
            awk '$2 ~ /^pocket\// {print $2}' "$_rl" | while read -r _i; do dk image rm "$_i" >/dev/null 2>&1; done
        done
    fi
    if [ "$_purge" = 1 ]; then
        rm -rf "${CRED_GIT:?}/project-$_p"
        log "$_p removed with its data and its deploy keys"
    else
        log "$_p removed; its data volumes are kept (same name again reuses them; delete: docker volume ls --filter label=com.docker.compose.project=$(pget "$_p" compose_project))"
        [ ! -d "$CRED_GIT/project-$_p" ] || log "its deploy key stays in $CRED_GIT/project-$_p until --purge-data"
    fi
    rm -rf "$(project_dir "$_p")"
}
