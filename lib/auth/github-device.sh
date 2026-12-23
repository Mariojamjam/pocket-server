#!/bin/sh
# github-device.sh - GitHub Device Flow with the server administrator's own GitHub
# App: a code is shown here, authorized in a browser on any computer, and the
# device gets a user token (8 h) plus a refresh token (6 months) that it renews on
# its own. Only the App's public Client ID is stored; no client secret. POSIX sh.
#
# Responses are form-encoded (GitHub's default), so no JSON parser is needed.

GITHUB_URL=${PS_GITHUB_URL:-https://github.com}
AUTH_CONF=$SVC_ETC/auth.conf

github_client_id() { kv_get "$AUTH_CONF" github_client_id; }

github_setup() {
    case "$1" in ''|*[!A-Za-z0-9._-]*) ps_die "$E_USAGE" "invalid client id: $1" ;; esac
    kv_set "$AUTH_CONF" github_client_id "$1"
    log "GitHub App client id saved; private GitHub repositories can now be authorized in a browser"
}

github_status() {
    _ci=$(github_client_id)
    if [ -n "$_ci" ]; then printf 'github app:  client id %s\n' "$_ci"
    else printf 'github app:  not configured (pocket-server auth github setup <client-id>)\n'
    fi
}

# form_get BODY KEY - a url-decoded value from a form-encoded body
form_get() {
    printf '%s' "$1" | tr '&' '\n' | sed -n "s/^$2=//p" | head -n 1 | awk '
        BEGIN { for (i = 0; i < 256; i++) hex[sprintf("%02X", i)] = sprintf("%c", i) }
        { gsub(/\+/, " "); out = ""
          while (match($0, /%[0-9A-Fa-f][0-9A-Fa-f]/)) {
              out = out substr($0, 1, RSTART - 1) hex[toupper(substr($0, RSTART + 1, 2))]
              $0 = substr($0, RSTART + 3) }
          printf "%s", out $0 }' 
}

_gh_post() { _pp=$1; shift; curl -fsS -m 30 -X POST "$GITHUB_URL$_pp" "$@" 2>/dev/null; }

# _gh_store REF BODY - keep a token response, atomically and only when complete
_gh_store() {
    _at=$(form_get "$2" access_token)
    [ -n "$_at" ] || return 1
    _now=$(date +%s)
    _ei=$(form_get "$2" expires_in); _rt=$(form_get "$2" refresh_token); _re=$(form_get "$2" refresh_token_expires_in)
    {
        printf 'access_token=%s\n' "$_at"
        [ -z "$_ei" ] || printf 'expires_at=%s\n' "$((_now + _ei))"
        [ -z "$_rt" ] || printf 'refresh_token=%s\n' "$_rt"
        [ -z "$_re" ] || printf 'refresh_expires_at=%s\n' "$((_now + _re))"
    } | write_atomic "$CRED_GIT/$1/tokens" 600 || return 1
    [ -z "$_re" ] || cred_set "$1" expires "$(date -u -d "@$((_now + _re))" +%Y-%m-%d 2>/dev/null || printf '%s' "$((_now + _re))")"
    cred_set "$1" failed ""
}

# github_device_authorize REF - run the device flow and store the tokens
github_device_authorize() {
    _ci=$(github_client_id)
    [ -n "$_ci" ] || { err "no GitHub App configured: pocket-server auth github setup <client-id>"; return "$E_CAP"; }
    _b=$(_gh_post /login/device/code -d "client_id=$_ci") || { err "could not reach $GITHUB_URL"; return 1; }
    _e=$(form_get "$_b" error)
    [ -z "$_e" ] || { err "GitHub refused the request: $_e"; return "$E_AUTH"; }
    _dc=$(form_get "$_b" device_code); _uc=$(form_get "$_b" user_code)
    _uri=$(form_get "$_b" verification_uri); _iv=$(form_get "$_b" interval); _ttl=$(form_get "$_b" expires_in)
    [ -n "$_dc" ] && [ -n "$_uc" ] || { err "unexpected answer from GitHub"; return 1; }
    case "$_uri" in "$GITHUB_URL"/*) ;; *) err "unexpected verification address: $_uri"; return 1 ;; esac
    _iv=${_iv:-5}; _deadline=$(( $(date +%s) + ${_ttl:-900} ))
    {
        printf '\nOpen %s on your computer\n' "$_uri"
        printf 'Code: %s\n' "$_uc"
        printf 'Check that the app name is the one your administrator registered before authorizing.\n'
        printf 'Waiting for authorization...\n'
    } >&2
    while :; do
        [ "$(date +%s)" -lt "$_deadline" ] || { err "the code expired; run the command again"; return "$E_AUTH"; }
        sleep "$_iv"
        _b=$(_gh_post /login/oauth/access_token -d "client_id=$_ci" -d "device_code=$_dc" \
            -d grant_type=urn:ietf:params:oauth:grant-type:device_code) || continue
        case "$(form_get "$_b" error)" in
            '') _gh_store "$1" "$_b" || { err "incomplete token answer"; return 1; }
                log "authorization successful"; return 0 ;;
            authorization_pending) ;;
            slow_down) _n=$(form_get "$_b" interval); _iv=${_n:-$((_iv + 5))} ;;
            expired_token) err "the code expired; run the command again"; return "$E_AUTH" ;;
            access_denied) err "authorization was denied"; return "$E_AUTH" ;;
            device_flow_disabled) err "Device Flow is not enabled in the GitHub App settings"; return "$E_CAP" ;;
            *) err "GitHub answered: $(form_get "$_b" error)"; return "$E_AUTH" ;;
        esac
    done
}

# github_access_token REF - a valid access token, refreshed under a lock when due
github_access_token() {
    _tf=$CRED_GIT/$1/tokens
    _ea=$(kv_get "$_tf" expires_at)
    if [ -n "$_ea" ] && [ "$(date +%s)" -ge "$((_ea - 300))" ]; then
        github_refresh "$1" || return
    fi
    kv_get "$_tf" access_token
}

# github_refresh REF - trade the refresh token for a new pair (the old pair stops working)
github_refresh() {
    _lk="cred-$(printf '%s' "$1" | tr '/' '_')"
    st_lock "$_lk" 30 || return "$E_CONFLICT"
    _tf=$CRED_GIT/$1/tokens
    _ea=$(kv_get "$_tf" expires_at)
    if [ -n "$_ea" ] && [ "$(date +%s)" -lt "$((_ea - 300))" ]; then st_unlock "$_lk"; return 0; fi   # refreshed meanwhile
    _rt=$(kv_get "$_tf" refresh_token)
    if [ -z "$_rt" ]; then cred_set "$1" failed "token expired, no refresh token"; st_unlock "$_lk"; return "$E_AUTH"; fi
    _b=$(_gh_post /login/oauth/access_token -d "client_id=$(github_client_id)" \
        -d grant_type=refresh_token -d "refresh_token=$_rt")
    _r=$?
    if [ "$_r" != 0 ]; then st_unlock "$_lk"; err "could not reach $GITHUB_URL to refresh $1"; return 1; fi
    if [ -n "$(form_get "$_b" error)" ] || ! _gh_store "$1" "$_b"; then
        cred_set "$1" failed "refresh refused: $(form_get "$_b" error)"
        st_unlock "$_lk"; err "GitHub refused to refresh $1; authorize again"; return "$E_AUTH"
    fi
    st_unlock "$_lk"
    return 0
}

auth_github_login() {
    _login_args github.com "$@"
    _ref=$(cred_new "$(ps_actor)" "${_la_name:-github-app}" github-app "$_la_host") || exit $?
    github_device_authorize "$_ref" || { _r=$?; rm -rf "${CRED_GIT:?}/$_ref"; exit "$_r"; }
    log "saved $_ref; a project uses it with: pocket-server service auth <project> add $_ref"
    printf '%s\n' "$_ref"
}
