#!/bin/sh
# watchtower.sh - delegated image updates (`service watch NAME --provider watchtower`).
# Watchtower never runs on its own schedule: at each due check, Pocket starts it once
# (--run-once), under the project's lock, limited to the project's scope and to the
# containers of the delegated services. Only services that run a tagged image from a
# registry may be delegated; built services and databases/caches never are. POSIX sh.

WT_STATEFUL='postgres|mysql|mariadb|mongo|redis|valkey|memcached|elasticsearch|opensearch|clickhouse|influxdb|rabbitmq|kafka|zookeeper|etcd|minio'

# watchtower_validate PROJECT SERVICES - refuse what Watchtower must not touch
watchtower_validate() {
    [ -n "$2" ] || { err "name the services Watchtower may update: --services web,worker"; return "$E_USAGE"; }
    _wa=$(sget "$1" active_release)
    [ -n "$_wa" ] || { err "deploy $1 first: Watchtower updates running containers"; return "$E_USAGE"; }
    _wj=$(mktemp) || return 1
    compose_json "$1" "$(rget "$1" "$_wa" revision)" - > "$_wj" 2>/dev/null || { rm -f "$_wj"; err "cannot read the configuration of $1"; return 1; }
    _wr=0
    for _ws in $2; do
        if ! compose_services "$_wj" | grep -qx "$_ws"; then
            err "$1 has no service $_ws"; _wr=$E_USAGE; continue
        fi
        if compose_built "$_wj" | grep -qx "$_ws"; then
            err "$_ws is built from source: its updates come from the source (managed provider)"; _wr=$E_INVALID; continue
        fi
        _wi=$(compose_image "$_wj" "$_ws")
        case "$_wi" in
            *@sha256:*) err "$_ws pins its image by digest ($_wi): there is nothing for Watchtower to follow"; _wr=$E_INVALID; continue ;;
        esac
        if printf '%s\n' "${_wi##*/}" | grep -Eiq "^($WT_STATEFUL)([:-]|\$)"; then
            err "$_ws runs $_wi, which keeps data: databases and caches are never updated automatically"; _wr=$E_INVALID
        fi
    done
    rm -f "$_wj"
    return "$_wr"
}

# watchtower_relabel PROJECT - re-render the active release's override (labels) and apply it
watchtower_relabel() {
    _wa=$(sget "$1" active_release); _wrd=$(release_dir "$1" "$_wa")
    _wj=$(mktemp) || return 1
    compose_json "$1" "$(rget "$1" "$_wa" revision)" - > "$_wj" 2>/dev/null \
        && override_render "$1" "$_wj" "$_wrd/images" | write_atomic "$_wrd/compose.pocket.yaml"; _wr=$?
    rm -f "$_wj"
    [ "$_wr" = 0 ] || return 1
    [ "$(sget "$1" desired)" = stopped ] || release_up "$1" "$_wa"
}

# _wt_containers PROJECT - "name image-id" of the delegated services' containers
_wt_containers() {
    _wa=$(sget "$1" active_release)
    for _ws in $(pget "$1" watchtower_services); do
        for _wc in $(release_compose "$1" "$_wa" ps -q "$_ws" 2>/dev/null); do
            dk inspect --format '{{.Name}} {{.Image}}' "$_wc" 2>/dev/null | sed 's#^/##'
        done
    done
}

# watchtower_run PROJECT - one Watchtower pass over the delegated containers
watchtower_run() {
    _before=$(_wt_containers "$1")
    [ -n "$_before" ] || { warn "$1: no running container to update"; return 0; }
    set -- "$1" --rm --name "pocket-watchtower-$1" --network "$NET_CONTROL" \
        -v /var/run/docker.sock:/var/run/docker.sock
    # the local registry: its credentials and its CA (added to the system roots)
    if [ -f "$REG_DOCKER_CONFIG/config.json" ]; then
        set -- "$@" -v "$REG_DOCKER_CONFIG/config.json:/pocket-docker/config.json:ro" -e DOCKER_CONFIG=/pocket-docker
    fi
    if [ -f "$PKI_DIR/ca.crt" ]; then
        set -- "$@" -v "$PKI_DIR/ca.crt:/pocket-ca/ca.crt:ro" -e SSL_CERT_DIR=/pocket-ca:/etc/ssl/certs
    fi
    _wp=$1; shift
    _wlog=$(mktemp) || return 1
    dk run "$@" "$(image_of watchtower)" --run-once --label-enable --scope "pocket-$_wp" \
        $(printf '%s\n' "$_before" | awk '{print $1}') > "$_wlog" 2>&1; _wr=$?
    if [ "$_wr" != 0 ]; then
        sed 's/^/   watchtower: /' "$_wlog" >&2
        _wr=1; ! grep -qi 'unauthorized\|authentication required\|denied' "$_wlog" || _wr=$E_AUTH
        rm -f "$_wlog"
        return "$_wr"
    fi
    printf '%s\n' "$_before" > "$_wlog"
    _changed=$(_wt_containers "$_wp" | awk 'NR == FNR {b[$1] = $2; next} b[$1] != $2 {print $1}' "$_wlog" -)
    rm -f "$_wlog"
    [ -n "$_changed" ] || return 0
    _wh=$(release_health "$_wp" "$(sget "$_wp" active_release)")
    sset "$_wp" runtime "$_wh"
    hist_add "$_wp" update "$( [ "$_wh" = failed ] && printf failed || printf ok)" "watchtower: $(printf '%s' "$_changed" | tr '\n' ' ')"
    log "$_wp: Watchtower updated $(printf '%s' "$_changed" | tr '\n' ' ')($_wh)"
    [ "$_wh" != failed ]
}
