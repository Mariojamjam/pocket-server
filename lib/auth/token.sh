#!/bin/sh
# token.sh - HTTPS access tokens (e.g. a GitHub fine-grained token with read-only
# Contents on selected repositories). The value is read hidden or from stdin. POSIX sh.

# token_user HOST - the HTTPS user name a host expects next to a token
token_user() { case "$1" in *gitlab*) printf 'oauth2\n' ;; *) printf 'x-access-token\n' ;; esac; }

# token_hint HOST - where to create a read-only token
token_hint() {
    case "$1" in
        github.com)
            printf 'create a fine-grained token, read-only, limited to the repositories to deploy:\n'
            printf '  https://github.com/settings/personal-access-tokens/new?contents=read&expires_in=90\n'
            printf '  (pick the repositories, keep Contents: Read-only, generate, then paste it here)\n' ;;
        *) printf 'create a read-only access token for repositories on %s, then paste it here\n' "$1" ;;
    esac
}

auth_token_login() {
    _tu=
    _args=
    while [ $# -gt 0 ]; do
        case "$1" in
            --user) need_arg "$1" "${2:-}"; _tu=$2; shift ;;
            *) _args="$_args $1" ;;
        esac
        shift
    done
    # shellcheck disable=SC2086
    _login_args github.com $_args
    _ref=$(cred_new "$(ps_actor)" "${_la_name:-$_la_host-token}" token "$_la_host") || exit $?
    [ ! -t 0 ] || token_hint "$_la_host" >&2
    read_secret "token for $_la_host" || { rm -rf "${CRED_GIT:?}/$_ref"; ps_die "$E_USAGE" "no token given"; }
    printf '%s\n' "$SECRET_VALUE" | write_atomic "$CRED_GIT/$_ref/token" 600 || exit 1
    SECRET_VALUE=
    cred_set "$_ref" user "${_tu:-$(token_user "$_la_host")}"
    log "saved $_ref; a project uses it with: pocket-server service auth <project> add $_ref"
    printf '%s\n' "$_ref"
}
