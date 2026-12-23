#!/bin/sh
# common.sh - Git credentials for private sources. POSIX sh.
#
# A credential lives in $SVC_ETC/credentials/git/<owner>/<name>/ (0700, files 0600):
#   meta   key=value: type (token | ssh | gh | github-app), host, user, created_by,
#          created, expires, failed
#   token | id_ed25519 + known_hosts | gh/ | tokens   (the secret, by type)
# <owner> is the Linux account that added it (a personal credential) or
# project-<name> (a deploy key that belongs to one repository).
# Its reference is "<owner>/<name>". Git gets it through libexec/git-credential-pocket
# (HTTPS) or GIT_SSH_COMMAND (SSH); never through a URL or an argument.

CRED_GIT=$SVC_ETC/credentials/git

cred_dir() { printf '%s/%s\n' "$CRED_GIT" "$1"; }
cred_exists() { [ -f "$CRED_GIT/$1/meta" ]; }
cred_get() { kv_get "$CRED_GIT/$1/meta" "$2"; }
cred_set() { kv_set "$CRED_GIT/$1/meta" "$2" "$3" && chmod 600 "$CRED_GIT/$1/meta"; }

# cred_ref_ok REF - "<owner>/<name>" made of safe characters
cred_ref_ok() {
    case "$1" in */*/*|/*|*/|*[!a-zA-Z0-9._/-]*|*..*) return 1 ;; */*) return 0 ;; *) return 1 ;; esac
}

# cred_new OWNER NAME TYPE HOST - create the directory and meta; prints the reference
cred_new() {
    _cr="$1/$2"
    cred_ref_ok "$_cr" || { err "invalid credential name: $_cr"; return "$E_USAGE"; }
    cred_exists "$_cr" && { err "credential $_cr already exists (remove it first: pocket-server auth logout $_cr)"; return "$E_CONFLICT"; }
    ( umask 077; mkdir -p "$CRED_GIT/$_cr" ) || return 1
    printf 'type=%s\nhost=%s\ncreated_by=%s\ncreated=%s\n' "$3" "$4" "$(ps_actor)" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        | write_atomic "$CRED_GIT/$_cr/meta" 600 || return 1
    printf '%s\n' "$_cr"
}

# cred_visible REF - the operator may see and use REF
cred_visible() {
    _co=${1%%/*}; _ac=$(ps_actor)
    [ "$_ac" = root ] || [ "$_co" = "$_ac" ] && return 0
    case "$_co" in
        project-*) project_exists "${_co#project-}" && [ "$(pget "${_co#project-}" owner)" = "$_ac" ] ;;
        *) return 1 ;;
    esac
}

# cred_users REF - projects whose credential list contains REF
cred_users() {
    for _p in $(project_list); do
        case " $(pget "$_p" auth) " in *" $1 "*) printf '%s\n' "$_p" ;; esac
    done
}

cred_list() {
    for _m in "$CRED_GIT"/*/*/meta; do
        [ -f "$_m" ] || continue
        _r=${_m#"$CRED_GIT/"}; _r=${_r%/meta}
        cred_visible "$_r" || continue
        _ex=$(cred_get "$_r" expires); _fl=$(cred_get "$_r" failed)
        printf '%-32s %-10s %-20s%s%s\n' "$_r" "$(cred_get "$_r" type)" "$(cred_get "$_r" host)" \
            "${_ex:+ expires $_ex}" "${_fl:+ FAILED $_fl}"
    done
}

cred_remove() {
    cred_ref_ok "$1" && cred_exists "$1" || ps_die "$E_USAGE" "no such credential: $1"
    cred_visible "$1" || ps_die "$E_CONFLICT" "$1 is not yours"
    _u=$(cred_users "$1")
    [ -z "$_u" ] || ps_die "$E_CONFLICT" "$1 is used by: $(printf '%s' "$_u" | tr '\n' ' ')(remove it there first: pocket-server service auth <project> remove $1)"
    rm -rf "${CRED_GIT:?}/$1"
    rmdir "$CRED_GIT/${1%%/*}" 2>/dev/null
    log "removed $1 from this device (revoke it at the provider too if it should stop working everywhere)"
}

# git_with REF ARGS... - run git with the credential REF (empty REF: anonymous)
git_with() {
    # LC_ALL=C: failures are classified and progress is parsed from git's English messages
    _gr=$1; shift
    if [ -z "$_gr" ]; then
        LC_ALL=C GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=true git -c credential.helper= "$@"
        return
    fi
    _gd=$CRED_GIT/$_gr
    case "$(cred_get "$_gr" type)" in
        ssh)
            LC_ALL=C GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -i $_gd/id_ed25519 -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=$_gd/known_hosts" \
                git -c credential.helper= "$@" ;;
        *)
            LC_ALL=C GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=true PS_ROOT=$PS_ROOT \
                git -c credential.helper= -c "credential.helper=!'$PS_ROOT/libexec/git-credential-pocket' '$_gd'" "$@" ;;
    esac
}

# auth_failure_kind STDERR_FILE - auth | notfound | network | other
auth_failure_kind() {
    if grep -qiE 'authentication failed|could not read (username|password)|terminal prompts disabled|permission denied \(publickey|403|401|invalid username or password' "$1"; then
        printf 'auth\n'
    elif grep -qiE 'repository .* not found|not found|does not exist' "$1"; then
        printf 'notfound\n'
    elif grep -qiE 'could not resolve|connection (timed out|refused)|network is unreachable|failed to connect' "$1"; then
        printf 'network\n'
    else
        printf 'other\n'
    fi
}

# url_host URL - host of an https://, ssh:// or scp-like git URL
url_host() {
    case "$1" in
        *://*) printf '%s\n' "$1" | sed -E 's#^[a-z+]+://([^/@]*@)?([^/:]+).*#\2#' ;;
        *@*:*) printf '%s\n' "$1" | sed -E 's#^[^@]*@([^:]+):.*#\1#' ;;
        *) return 1 ;;
    esac
}

# url_is_ssh URL - git over SSH (scp-like or ssh://)
url_is_ssh() { case "$1" in ssh://*|git@*:*|*@*:*) case "$1" in *://*) [ "${1%%://*}" = ssh ] ;; *) return 0 ;; esac ;; *) return 1 ;; esac; }

svc_auth() {
    _v=${1:-status}; [ $# -gt 0 ] && shift
    case "$_v" in
        status|list) cred_list ;;
        logout|remove) [ -n "${1:-}" ] || ps_die "$E_USAGE" "usage: auth logout <owner/name>"; cred_remove "$1" ;;
        login)
            _t=${1:-}; [ $# -gt 0 ] && shift
            case "$_t" in
                token)  auth_token_login "$@" ;;
                ssh)    auth_ssh_login "$@" ;;
                gh)     auth_gh_login "$@" ;;
                github) auth_github_login "$@" ;;
                *) ps_die "$E_USAGE" "usage: auth login token|ssh|gh|github [HOST] [--name NAME]" ;;
            esac ;;
        github)
            case "${1:-status}" in
                setup)  [ -n "${2:-}" ] || ps_die "$E_USAGE" "usage: auth github setup <client-id>"; github_setup "$2" ;;
                status) github_status ;;
                *) ps_die "$E_USAGE" "usage: auth github setup <client-id> | status" ;;
            esac ;;
        *) ps_die "$E_USAGE" "usage: auth status | login token|ssh|gh|github | logout REF | github setup|status" ;;
    esac
}

# _login_args DEFAULT_HOST ARGS... - sets _la_host and _la_name from "[HOST] [--name NAME]"
_login_args() {
    _la_host=$1; _la_name=; shift
    while [ $# -gt 0 ]; do
        case "$1" in
            --name) need_arg "$1" "${2:-}"; _la_name=$2; shift ;;
            -*) ps_die "$E_USAGE" "unknown option: $1" ;;
            *)  _la_host=$1 ;;
        esac
        shift
    done
    case "$_la_host" in ''|*[!a-zA-Z0-9.:-]*) ps_die "$E_USAGE" "invalid host: $_la_host" ;; esac
}
