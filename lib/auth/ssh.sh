#!/bin/sh
# ssh.sh - SSH keys for Git: a personal key, or a deploy key that belongs to one
# repository (read-only, never expires). Host keys are pinned per credential. POSIX sh.

# ssh_keygen_cred REF COMMENT - a fresh ed25519 key in the credential directory
ssh_keygen_cred() {
    ssh-keygen -q -t ed25519 -N '' -C "$2" -f "$CRED_GIT/$1/id_ed25519" || return 1
    chmod 600 "$CRED_GIT/$1/id_ed25519"
}

# ssh_trust_host REF HOST - pin HOST's keys for REF after the operator confirms them
ssh_trust_host() {
    _kh=$CRED_GIT/$1/known_hosts
    [ -s "$_kh" ] && return 0
    _ks=$(ssh-keyscan -T 10 "$2" 2>/dev/null)
    [ -n "$_ks" ] || { err "could not read the SSH host key of $2"; return 1; }
    printf '%s\n' "$_ks" > "$_kh.new"
    printf 'host keys of %s:\n' "$2" >&2
    ssh-keygen -l -f "$_kh.new" >&2
    printf 'compare them with the fingerprints your Git host publishes before accepting\n' >&2
    if ! ask_yes "trust these keys for $2?"; then
        rm -f "$_kh.new"; err "host keys not trusted (on a terminal, accept them after checking)"; return "$E_AUTH"
    fi
    mv "$_kh.new" "$_kh" && chmod 600 "$_kh"
}

auth_ssh_login() {
    _login_args github.com "$@"
    _ref=$(cred_new "$(ps_actor)" "${_la_name:-$_la_host-ssh}" ssh "$_la_host") || exit $?
    ssh_keygen_cred "$_ref" "pocket-server $(ps_actor)@$(hostname 2>/dev/null)" || exit 1
    ssh_trust_host "$_ref" "$_la_host" || { rm -rf "${CRED_GIT:?}/$_ref"; exit "$E_AUTH"; }
    printf '\nadd this public key to your account on %s' "$_la_host" >&2
    [ "$_la_host" != github.com ] || printf ' (https://github.com/settings/ssh/new)' >&2
    printf ':\n\n%s\n\n' "$(cat "$CRED_GIT/$_ref/id_ed25519.pub")" >&2
    log "saved $_ref; a project uses it with: pocket-server service auth <project> add $_ref"
    printf '%s\n' "$_ref"
}

# deploy_key_page URL - where the repository's deploy keys are added, when known
deploy_key_page() {
    _dh=$(url_host "$1") || return 1
    _dp=$(printf '%s\n' "$1" | sed -E 's#^[a-z+]+://[^/]+/##; s#^[^@]*@[^:]+:##; s#\.git$##; s#/+$##')
    case "$_dh" in
        github.com) printf 'https://github.com/%s/settings/keys/new\n' "$_dp" ;;
        gitlab.com) printf 'https://gitlab.com/%s/-/settings/repository (Deploy keys)\n' "$_dp" ;;
        *) return 1 ;;
    esac
}

# auth_deploy_key PROJECT URL - guided deploy key for one repository; prints its reference
auth_deploy_key() {
    _dh=$(url_host "$2") || { err "not an SSH or HTTPS Git URL: $2"; return "$E_USAGE"; }
    _ref=$(cred_new "project-$1" deploy-key ssh "$_dh") || return $?
    ssh_keygen_cred "$_ref" "pocket-server deploy key for $1" || return 1
    ssh_trust_host "$_ref" "$_dh" || { rm -rf "${CRED_GIT:?}/$_ref"; return "$E_AUTH"; }
    {
        printf '\nadd this key as a read-only deploy key of the repository'
        if _pg=$(deploy_key_page "$2"); then printf ':\n  %s\n' "$_pg"; else printf ' (repository settings, deploy keys):\n'; fi
        printf '\n%s\n\nleave "Allow write access" unchecked.\n' "$(cat "$CRED_GIT/$_ref/id_ed25519.pub")"
    } >&2
    ask_line "press Enter once the key is added..." || true
    printf '%s\n' "$_ref"
}

# ssh_url URL - the SSH form of an https Git URL (deploy keys only work over SSH)
ssh_url() {
    case "$1" in
        https://*|http://*) printf '%s\n' "$1" | sed -E 's#^https?://([^/@]*@)?([^/:]+)/(.*)$#git@\2:\3#' ;;
        *) printf '%s\n' "$1" ;;
    esac
}
