#!/bin/sh
# project.sh - the project registry: one directory per project under
# $SVC_LIB/projects/<name>, with project.conf (what the operator asked for) and
# state (what was observed and done). POSIX sh.
#
# project.conf keys: name compose_project owner created source_type source_url
#   ref_type ref auth watch watch_provider interval allow_ports compose_file
# state keys: desired runtime operation update synced_revision remote_revision
#   active_release previous_release active_revision failures backoff_until
#   blocked_revisions

RESERVED_NAMES="infrastructure pocket registry traefik watchtower"

project_dir()  { printf '%s/%s\n' "$SVC_PROJECTS" "$1"; }
project_conf() { printf '%s/%s/project.conf\n' "$SVC_PROJECTS" "$1"; }
project_exists() { [ -f "$(project_conf "$1")" ]; }

pget() { kv_get "$(project_conf "$1")" "$2"; }
pset() { kv_set "$(project_conf "$1")" "$2" "$3"; }
sget() { kv_get "$SVC_PROJECTS/$1/state" "$2"; }
sset() { kv_set "$SVC_PROJECTS/$1/state" "$2" "$3"; }

# project_name_ok NAME - valid and not reserved
project_name_ok() {
    name_ok "$1" || return 1
    case " $RESERVED_NAMES " in *" $1 "*) return 1 ;; esac
    case "$1" in pocket-*) return 1 ;; esac
}

# project_require NAME - exit 2 when the project is unknown
project_require() {
    [ -n "${1:-}" ] || ps_die "$E_USAGE" "missing project name"
    project_exists "$1" || ps_die "$E_USAGE" "no such project: $1 (see: pocket-server service list)"
}

# project_owner_check NAME FORCE - only the owner (or root, or with --force) changes a project
project_owner_check() {
    _ow=$(pget "$1" owner); _ac=$(ps_actor)
    [ -z "$_ow" ] || [ "$_ow" = "$_ac" ] || [ "$_ac" = root ] && return 0
    [ "${2:-0}" = 1 ] || ps_die "$E_CONFLICT" "$1 belongs to $_ow; re-run with --force to change it anyway (it is recorded)"
    warn "$1 belongs to $_ow; changing it with --force as $_ac"
    hist_add "$1" force ok "by $_ac on a project of $_ow"
}

# url_normalize URL - drop credentials and a trailing slash; lowercase the host
url_normalize() {
    printf '%s\n' "$1" | sed -E 's#^([a-z+]+://)[^/@]*@#\1#; s#/+$##' \
        | awk -F/ 'BEGIN {OFS = "/"} /^[a-z+]+:\/\// {$3 = tolower($3)} {print}'
}

# same_source A B - the two URLs point at the same repository
same_source() {
    _sa=$(url_normalize "$1" | sed 's#\.git$##'); _sb=$(url_normalize "$2" | sed 's#\.git$##')
    [ "$_sa" = "$_sb" ]
}

# name_from_source SOURCE - a project name suggestion
name_from_source() {
    _ns=${1%/}; _ns=${_ns##*/}; _ns=${_ns##*:}; _ns=${_ns%.git}; _ns=${_ns%%[:@]*}
    printf '%s\n' "$_ns" | tr 'A-Z_.' 'a-z--' | sed 's/[^a-z0-9-]//g; s/^-*//; s/-*$//' | cut -c1-40
}

# project_create NAME TYPE URL REF_TYPE REF - register (or confirm) a project
project_create() {
    _pn=$1
    if project_exists "$_pn"; then
        same_source "$(pget "$_pn" source_url)" "$3" && [ "$(pget "$_pn" source_type)" = "$2" ] \
            || ps_die "$E_CONFLICT" "a project named $_pn already exists with another source ($(pget "$_pn" source_url)); pick another --name"
        return 0
    fi
    project_name_ok "$_pn" || ps_die "$E_USAGE" "invalid project name '$_pn' (lowercase letters, digits, dashes; not reserved); use --name"
    _pd=$(project_dir "$_pn")
    mkdir -p "$_pd/revisions" "$_pd/managed" "$_pd/releases" || exit 1
    ( umask 077; mkdir -p "$_pd/secrets" )
    _pc=$(project_conf "$_pn")
    {
        printf 'name=%s\ncompose_project=pocket-%s\nowner=%s\ncreated=%s\n' "$_pn" "$_pn" "$(ps_actor)" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf 'source_type=%s\nsource_url=%s\nref_type=%s\nref=%s\n' "$2" "$(url_normalize "$3")" "$4" "$5"
        printf 'auth=\nwatch=no\nwatch_provider=managed\ninterval=\nallow_ports=no\n'
    } | write_atomic "$_pc" || exit 1
    sset "$_pn" desired registered
    sset "$_pn" runtime not_deployed
    sset "$_pn" operation idle
    sset "$_pn" update disabled
    hist_add "$_pn" register ok "$2 $(url_normalize "$3")"
    log "project registered: $_pn"
}

project_list() {
    for _pc in "$SVC_PROJECTS"/*/project.conf; do
        [ -f "$_pc" ] || continue
        basename "$(dirname "$_pc")"
    done
}
