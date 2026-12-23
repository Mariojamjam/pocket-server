#!/bin/sh
# github-cli.sh - optional: log in with the GitHub CLI (`gh`), kept in its own config
# directory per credential so it never mixes with another account's login. POSIX sh.

auth_gh_login() {
    has_cmd gh || ps_die "$E_CAP" "the GitHub CLI (gh) is not installed"
    _login_args github.com "$@"
    _ref=$(cred_new "$(ps_actor)" "${_la_name:-$_la_host-gh}" gh "$_la_host") || exit $?
    ( umask 077; mkdir -p "$CRED_GIT/$_ref/gh" )
    warn "gh asks GitHub for its own scopes, which can include write access to every repository you can reach"
    GH_CONFIG_DIR=$CRED_GIT/$_ref/gh gh auth login --hostname "$_la_host" --git-protocol https --web \
        || { rm -rf "${CRED_GIT:?}/$_ref"; ps_die "$E_AUTH" "gh login did not complete"; }
    log "saved $_ref; a project uses it with: pocket-server service auth <project> add $_ref"
    printf '%s\n' "$_ref"
}
