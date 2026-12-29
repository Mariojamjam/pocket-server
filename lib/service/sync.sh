#!/bin/sh
# sync.sh - `service sync`: register where a project comes from and fetch the
# candidate revision. Never builds, runs or deploys anything. POSIX sh.

# detect_source SOURCE - git | local | ssh | registry | stdin (empty when ambiguous)
detect_source() {
    case "$1" in
        -) printf 'stdin\n' ;;
        https://*|http://*|git://*|ssh://*) printf 'git\n' ;;
        *@*:*.git|git@*:*) printf 'git\n' ;;
        *:/*) [ -d "$1" ] && printf 'local\n' || printf 'ssh\n' ;;
        *)  if [ -d "$1" ]; then printf 'local\n'
            elif printf '%s' "$1" | grep -Eq '^[a-z0-9.-]+\.[a-z]{2,}(:[0-9]+)?/[^ ]+$'; then printf 'registry\n'
            fi ;;
    esac
}

# https_url URL - the HTTPS form of an scp-like or ssh:// Git URL
https_url() {
    case "$1" in
        ssh://*) printf '%s\n' "$1" | sed -E 's#^ssh://([^/@]*@)?([^/:]+)(:[0-9]+)?/#https://\2/#' ;;
        *://*)   printf '%s\n' "$1" ;;
        *@*:*)   printf '%s\n' "$1" | sed -E 's#^[^@]*@([^:]+):#https://\1/#' ;;
        *)       printf '%s\n' "$1" ;;
    esac
}

# url_for CRED URL - the URL form a credential works with
url_for() {
    if [ -n "$1" ] && [ "$(cred_get "$1" type)" = ssh ]; then ssh_url "$2"; else https_url "$2"; fi
}

# _git_watch_end - stop the progress line of _git_try, if one is drawn
_git_watch_end() {
    [ -n "$_gw" ] || return 0
    kill "$_gw" 2>/dev/null; wait "$_gw" 2>/dev/null
    printf '\r\033[K' >&2
    progress_strip "$_ef"
    _gw=
}

# _git_try PROJECT CRED - resolve and fetch with one credential; sets _try_kind on failure
_git_try() {
    _u=$(url_for "$2" "$(pget "$1" source_url)")
    _ef=$(mktemp) || return 1
    _gw=
    if _rev=$(git_remote_rev "$2" "$_u" "$(pget "$1" ref_type)" "$(pget "$1" ref)" 2>"$_ef") \
        && { ! is_tty || {
                log "fetching $(pget "$1" source_url) (large repositories take a while)"
                progress_watch "$_ef" $$ & _gw=$!; }; } \
        && _commit=$(GIT_FETCH_PROGRESS=${_gw:+1} git_fetch "$2" "$1" "$_u" "$(pget "$1" ref_type)" "$(pget "$1" ref)" 2>>"$_ef"); then
        _git_watch_end
        rm -f "$_ef"
        sset "$1" remote_revision "$_rev"
        SYNC_COMMIT=$_commit
        return 0
    fi
    _git_watch_end
    _try_kind=$(auth_failure_kind "$_ef")
    [ "$_try_kind" != other ] || sed 's/^/   git: /' "$_ef" >&2
    rm -f "$_ef"
    return 1
}

# _auth_offer PROJECT - create a credential interactively; prints its reference
_auth_offer() {
    _u=$(pget "$1" source_url); _h=$(url_host "$_u")
    {
        printf '\n%s needs credentials to read %s. Choose one:\n' "$1" "$_u"
        printf '  1) deploy key: read-only SSH key for this repository only, never expires (recommended)\n'
        printf '  2) access token: paste a read-only token (expires; renew it by hand)\n'
        [ "$_h" != github.com ] || [ -z "$(github_client_id)" ] \
            || printf '  3) GitHub App: authorize in a browser; renews on its own for up to 6 months\n'
        ! has_cmd gh || [ "$_h" != github.com ] || printf '  4) GitHub CLI login (gh)\n'
    } >&2
    ask_line "choice [1]:" || return "$E_AUTH"
    case "${REPLY_LINE:-1}" in
        1) auth_deploy_key "$1" "$_u" ;;
        2) ( auth_token_login "$_h" --name "$1-token" ) | tail -n 1 ;;
        3) ( auth_github_login "$_h" --name "github-app" ) | tail -n 1 ;;
        4) ( auth_gh_login "$_h" --name "$1-gh" ) | tail -n 1 ;;
        *) err "no such choice"; return "$E_USAGE" ;;
    esac
}

# project_auth_add PROJECT REF
project_auth_add() {
    case " $(pget "$1" auth) " in *" $2 "*) return 0 ;; esac
    _l=$(pget "$1" auth); pset "$1" auth "${_l:+$_l }$2"
}

# sync_git PROJECT REAUTH - try the project's credentials in order (anonymous when
# it has none), then offer a new one on a terminal; 4 without one
sync_git() {
    git_unlock "$1"
    _creds=$(pget "$1" auth)
    if [ "$2" = 0 ]; then
        for _c in ${_creds:--}; do
            [ "$_c" != - ] || _c=
            [ -z "$_c" ] || cred_exists "$_c" || { warn "credential $_c no longer exists; skipping"; continue; }
            if _git_try "$1" "$_c"; then
                [ -z "$_c" ] || { cred_set "$_c" failed ""; sset "$1" last_auth "$_c"; }
                return 0
            fi
            case "$_try_kind" in
                network) err "network error reaching $(pget "$1" source_url)"; return 1 ;;
                other)   err "git could not read $(pget "$1" source_url)"; return 1 ;;
            esac
            [ -z "$_c" ] || { cred_set "$_c" failed "$(date -u +%Y-%m-%d) access refused"; warn "credential $_c was refused"; }
        done
    fi
    if ! is_tty; then
        sset "$1" update auth_required
        err "$1: no credential can read $(pget "$1" source_url) (the repository is private or missing)"
        err "on a terminal: pocket-server service sync $1 --reauth"
        return "$E_AUTH"
    fi
    _new=$(_auth_offer "$1") || return
    [ -n "$_new" ] || return "$E_AUTH"
    project_auth_add "$1" "$_new"
    if _git_try "$1" "$_new"; then sset "$1" last_auth "$_new"; return 0; fi
    err "the new credential cannot read the repository either ($_try_kind)"
    return "$E_AUTH"
}

# sync_fetch PROJECT REAUTH [STDIN] - fetch the candidate; sets SYNC_REV
sync_fetch() {
    SYNC_REV=
    case "$(pget "$1" source_type)" in
        git)
            sync_git "$1" "$2" || return
            git_unsupported "$1" "$SYNC_COMMIT" || return
            SYNC_REV=$(git_materialize "$1" "$SYNC_COMMIT") || return ;;
        local)
            SYNC_REV=$(local_sync "$1" "$(pget "$1" source_url)") || return ;;
        stdin)
            [ "${3:-0}" = 1 ] || { err "$1 was pushed from another machine; push it again with --target"; return "$E_USAGE"; }
            SYNC_REV=$(stdin_sync "$1") || return ;;
        ssh)
            SYNC_REV=$(ssh_sync "$1" "$(pget "$1" source_url)") || return ;;
        registry)
            SYNC_REV=$(oci_sync "$1" "$(pget "$1" source_url)") || return
            sset "$1" remote_revision "$(cat "$(project_dir "$1")/revisions/$SYNC_REV/.pocket-revision")" ;;
    esac
    sset "$1" synced_revision "$SYNC_REV"
}

svc_sync() {
    _src=; _name=; _rt=; _ref=; _type=; _watch=0; _reauth=0; _force=0; _target=
    while [ $# -gt 0 ]; do
        case "$1" in
            --name)   need_arg "$1" "${2:-}"; _name=$2; shift ;;
            --branch) need_arg "$1" "${2:-}"; _rt=branch; _ref=$2; shift ;;
            --tag)    need_arg "$1" "${2:-}"; _rt=tag; _ref=$2; shift ;;
            --commit) need_arg "$1" "${2:-}"; _rt=commit; _ref=$2; shift ;;
            --source) need_arg "$1" "${2:-}"; _type=$2; shift ;;
            --target) need_arg "$1" "${2:-}"; _target=$2; shift ;;
            --watch)  _watch=1 ;;
            --reauth) _reauth=1 ;;
            --force)  _force=1 ;;
            -)        _src=- ;;
            -*)       ps_die "$E_USAGE" "unknown option: $1" ;;
            *)        [ -z "$_src" ] || ps_die "$E_USAGE" "one source at a time"; _src=$1 ;;
        esac
        shift
    done
    [ -n "$_src" ] || ps_die "$E_USAGE" "usage: service sync SOURCE|NAME [options]   (see: pocket-server service -h)"
    case "$_ref" in -*|*..*|*[!a-zA-Z0-9._/-]*) ps_die "$E_USAGE" "invalid ref: $_ref" ;; esac
    [ "$_rt" != commit ] || printf '%s' "$_ref" | grep -Eq '^[0-9a-f]{7,40}$' || ps_die "$E_USAGE" "--commit needs a commit id"

    if [ -n "$_target" ]; then
        _n=${_name:-$(name_from_source "$(CDPATH= cd -- "$_src" 2>/dev/null && pwd)")}
        set --
        [ "$_watch" = 0 ] || set -- "$@" --watch
        [ "$_force" = 0 ] || set -- "$@" --force
        push_sync "$_src" "$_target" "$_n" "$@"
        return
    fi

    # an existing project name: fetch its latest revision
    if [ -z "$_type" ] && [ -z "$_name" ] && [ -z "$_rt" ] && project_exists "$_src" && [ ! -d "$_src" ]; then
        _p=$_src
        project_owner_check "$_p" "$_force"
        st_lock "project-$_p" || exit "$E_CONFLICT"
        [ "$_watch" = 0 ] || pset "$_p" watch yes
        sset "$_p" operation syncing
        sync_fetch "$_p" "$_reauth"; _r=$?
        sset "$_p" operation idle
        [ "$_r" = 0 ] || { hist_add "$_p" sync failed "exit $_r"; exit "$_r"; }
        _la=$(sget "$_p" last_auth)
        hist_add "$_p" sync ok "$SYNC_REV${_la:+ via $_la}"
        log "$_p: revision $SYNC_REV ready (active: $(sget "$_p" active_revision))"
        return 0
    fi

    _type=${_type:-$(detect_source "$_src")}
    case "$_type" in
        git|local|ssh|registry|stdin) ;;
        '') ps_die "$E_USAGE" "cannot tell what '$_src' is; add --source git|local|ssh|registry" ;;
        *)  ps_die "$E_USAGE" "unknown source type: $_type" ;;
    esac
    _url=$_src
    case "$_type" in
        local) _url=$(CDPATH= cd -- "$_src" && pwd -P) || ps_die "$E_USAGE" "not a directory: $_src" ;;
        stdin) [ -n "$_name" ] || ps_die "$E_USAGE" "a pushed source needs --name"; _url="pushed" ;;
    esac
    if [ "$_type" = git ]; then _rt=${_rt:-default}; else _rt=none; _ref=; fi
    _p=${_name:-$(name_from_source "$_url")}
    [ -n "$_p" ] || ps_die "$E_USAGE" "cannot derive a project name from '$_src'; use --name"

    st_lock "project-$_p" || exit "$E_CONFLICT"
    if project_exists "$_p"; then
        project_owner_check "$_p" "$_force"
        [ "$_type" != stdin ] || [ "$(pget "$_p" source_type)" = stdin ] \
            || ps_die "$E_CONFLICT" "a project named $_p already exists with another source; pick another --name"
    fi
    if [ "$_type" = stdin ] && project_exists "$_p"; then :; else project_create "$_p" "$_type" "$_url" "$_rt" "$_ref"; fi
    [ "$_watch" = 0 ] || pset "$_p" watch yes
    sset "$_p" operation syncing
    if [ "$_type" = stdin ]; then sync_fetch "$_p" "$_reauth" 1; else sync_fetch "$_p" "$_reauth"; fi
    _r=$?
    sset "$_p" operation idle
    [ "$_r" = 0 ] || { hist_add "$_p" sync failed "exit $_r"; exit "$_r"; }
    _la=$(sget "$_p" last_auth)
    hist_add "$_p" sync ok "$SYNC_REV${_la:+ via $_la}"
    log "$_p: revision $SYNC_REV ready"
    [ "$_watch" = 0 ] || log "updates will be watched after the first successful deploy"
    [ -n "${SVC_IN_UP:-}" ] || log "next: pocket-server service deploy $_p"
}

# svc_project_auth NAME list|add REF|remove REF - credentials a project may use, in order
svc_project_auth() {
    _p=${1:-}; project_require "$_p"
    case "${2:-list}" in
        list)
            for _c in $(pget "$_p" auth); do
                printf '%-32s %s\n' "$_c" "$( [ "$_c" = "$(sget "$_p" last_auth)" ] && printf '(last used)')"
            done ;;
        add)
            [ -n "${3:-}" ] || ps_die "$E_USAGE" "usage: service auth NAME add <owner/name>"
            cred_exists "$3" || ps_die "$E_USAGE" "no such credential: $3 (see: pocket-server auth status)"
            cred_visible "$3" || ps_die "$E_CONFLICT" "$3 is not yours to use"
            st_lock "project-$_p" || exit "$E_CONFLICT"
            project_auth_add "$_p" "$3"
            hist_add "$_p" auth-add ok "$3"
            log "$_p may now use $3 (tried in order: $(pget "$_p" auth))" ;;
        remove)
            [ -n "${3:-}" ] || ps_die "$E_USAGE" "usage: service auth NAME remove <owner/name>"
            st_lock "project-$_p" || exit "$E_CONFLICT"
            _n=
            for _c in $(pget "$_p" auth); do [ "$_c" = "$3" ] || _n="${_n:+$_n }$_c"; done
            pset "$_p" auth "$_n"
            hist_add "$_p" auth-remove ok "$3"
            log "$_p no longer uses $3" ;;
        *) ps_die "$E_USAGE" "usage: service auth NAME list|add REF|remove REF" ;;
    esac
}
