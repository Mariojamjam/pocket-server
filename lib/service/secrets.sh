#!/bin/sh
# secrets.sh - per-project values the app's Compose file reads as ${KEY}: one file
# per key (0600) under the project's secrets/ directory, outside every build
# context and revision. Values reach Compose through the environment of the
# deploy, never through arguments, files in the revision or release snapshots. POSIX sh.
#
# Note: values interpolated into `environment:` are visible to anyone who can
# inspect the container (docker inspect); prefer files where the app supports them.

secret_key_ok() {
    case "$1" in ''|[!A-Z_]*|*[!A-Z0-9_]*) return 1 ;; esac
    [ "${#1}" -le 64 ]
}

# secret_put PROJECT KEY VALUE
secret_put() {
    case "$3" in *'
'*) err "values must be a single line"; return "$E_USAGE" ;; esac
    printf '%s' "$3" | write_atomic "$(project_dir "$1")/secrets/$2" 600
}

secret_has() { [ -f "$(project_dir "$1")/secrets/$2" ]; }

# secret_generate PROJECT KEY - a random value, created once and then kept
secret_generate() {
    secret_has "$1" "$2" && return 0
    secret_put "$1" "$2" "$(openssl rand -hex 24)"
}

svc_secret() {
    _sv=${1:-}; _p=${2:-}; _k=${3:-}
    case "$_sv" in set|list|remove) ;; *) ps_die "$E_USAGE" "usage: service secret set|list|remove NAME [KEY]" ;; esac
    project_require "$_p"
    case "$_sv" in
        list)
            for _f in "$(project_dir "$_p")"/secrets/*; do
                [ -f "$_f" ] || continue
                printf '%-32s set %s\n' "${_f##*/}" "$(date -u -r "$_f" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)"
            done
            return 0 ;;
    esac
    secret_key_ok "$_k" || ps_die "$E_USAGE" "invalid key '$_k' (uppercase letters, digits, underscores)"
    project_owner_check "$_p" "$(case " $* " in *" --force "*) echo 1 ;; *) echo 0 ;; esac)"
    st_lock "project-$_p" || exit "$E_CONFLICT"
    case "$_sv" in
        set)
            read_secret "value for $_k" || ps_die "$E_USAGE" "no value given (type it, or pipe it on stdin)"
            secret_put "$_p" "$_k" "$SECRET_VALUE" || exit $?
            SECRET_VALUE=
            hist_add "$_p" secret-set ok "$_k"
            if [ -n "$(sget "$_p" active_release)" ]; then
                log "$_k saved; running containers keep the old value until: pocket-server service deploy $_p"
            else
                log "$_k saved"
            fi ;;
        remove)
            secret_has "$_p" "$_k" || ps_die "$E_USAGE" "$_p has no secret $_k"
            rm -f "$(project_dir "$_p")/secrets/$_k"
            hist_add "$_p" secret-remove ok "$_k"
            log "$_k removed (running containers keep it until the next deploy)" ;;
    esac
}
