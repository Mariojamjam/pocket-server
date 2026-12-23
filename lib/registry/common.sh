#!/bin/sh
# common.sh - the local registry (CNCF Distribution) with TLS from a device-local CA,
# htpasswd authentication, and push/pull credentials kept apart from Git ones.
# Also external registries. POSIX sh.
#
# Name resolution: the daemon on the host reaches registry.pocket.internal through
# /etc/hosts (127.0.0.1, published port); containers on pocket-control reach the
# same name through a network alias. Same name, same port, same certificate.

PKI_DIR=$SVC_ETC/pki
REG_CRED=$SVC_ETC/credentials/registry
REG_DOCKER_CONFIG=$REG_CRED/docker          # DOCKER_CONFIG for push/pull
DOCKER_CERTS_D=${PS_DOCKER_CERTS_D:-/etc/docker/certs.d}
HOSTS_FILE=${PS_HOSTS_FILE:-/etc/hosts}

registry_host()     { conf registry_host registry.pocket.internal; }
registry_endpoint() { printf '%s:%s\n' "$(registry_host)" "$(conf registry_port 5000)"; }

# pki_ensure - CA (10 years) and the registry certificate (2 years, renewed 30 days early)
pki_ensure() {
    ( umask 077; mkdir -p "$PKI_DIR" ) || return 1
    if [ ! -s "$PKI_DIR/ca.crt" ]; then
        openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 3650 \
            -subj "/CN=pocket-server local CA $(hostname 2>/dev/null)" \
            -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" \
            -keyout "$PKI_DIR/ca.key" -out "$PKI_DIR/ca.crt" >/dev/null 2>&1 \
            || { err "could not create the local CA"; return 1; }
        chmod 600 "$PKI_DIR/ca.key"; chmod 644 "$PKI_DIR/ca.crt"
        log "created the local CA ($PKI_DIR/ca.crt)"
    fi
    _rc=$SVC_INFRA/registry/certs
    mkdir -p "$_rc" || return 1
    if [ -s "$_rc/registry.crt" ] && openssl x509 -checkend 2592000 -noout -in "$_rc/registry.crt" >/dev/null 2>&1 \
        && openssl x509 -noout -ext subjectAltName -in "$_rc/registry.crt" 2>/dev/null | grep -q "DNS:$(registry_host)"; then
        return 0
    fi
    _ext=$(mktemp) || return 1
    printf 'subjectAltName=DNS:%s,DNS:localhost,IP:127.0.0.1\nextendedKeyUsage=serverAuth\nkeyUsage=critical,digitalSignature,keyEncipherment\n' \
        "$(registry_host)" > "$_ext"
    ( umask 077
      openssl req -newkey rsa:2048 -sha256 -nodes -subj "/CN=$(registry_host)" \
          -keyout "$_rc/registry.key" -out "$_rc/registry.csr" >/dev/null 2>&1 \
      && openssl x509 -req -sha256 -days 730 -in "$_rc/registry.csr" -CA "$PKI_DIR/ca.crt" \
          -CAkey "$PKI_DIR/ca.key" -CAcreateserial -extfile "$_ext" -out "$_rc/registry.crt" >/dev/null 2>&1 )
    _r=$?; rm -f "$_ext" "$_rc/registry.csr"
    [ "$_r" = 0 ] || { err "could not issue the registry certificate"; return 1; }
    chmod 644 "$_rc/registry.crt"
    log "issued the registry certificate for $(registry_host)"
}

# registry_trust - the daemon trusts the CA for this endpoint only; the name resolves locally
registry_trust() {
    _cd=$DOCKER_CERTS_D/$(registry_endpoint)
    mkdir -p "$_cd" && cp "$PKI_DIR/ca.crt" "$_cd/ca.crt" || return 1
    grep -q "[[:space:]]$(registry_host)\$" "$HOSTS_FILE" 2>/dev/null \
        || inject_block "$HOSTS_FILE" "pocket-server registry" "127.0.0.1 $(registry_host)"
}

# registry_password - the push/pull password (generated once)
registry_password() {
    if [ ! -s "$REG_CRED/local/password" ]; then
        ( umask 077; mkdir -p "$REG_CRED/local" \
          && openssl rand -hex 24 > "$REG_CRED/local/password" ) || return 1
    fi
    cat "$REG_CRED/local/password"
}

registry_prepare() {
    pki_ensure && registry_trust || return 1
    _ad=$SVC_INFRA/registry/auth
    mkdir -p "$_ad" || return 1
    if [ ! -s "$_ad/htpasswd" ]; then
        has_cmd htpasswd || { err "htpasswd is missing (package apache2-utils)"; return "$E_CAP"; }
        registry_password | htpasswd -niB pocket > "$_ad/htpasswd.new" 2>/dev/null \
            && mv "$_ad/htpasswd.new" "$_ad/htpasswd" || { err "could not write the registry password file"; return 1; }
        chmod 644 "$_ad/htpasswd"
    fi
    return 0
}

# registry_docker ARGS... - docker with the registry-only client config
registry_docker() { DOCKER_CONFIG=$REG_DOCKER_CONFIG dk "$@"; }

# registry_login_local - store the local registry login in the registry-only client config
registry_login_local() {
    ( umask 077; mkdir -p "$REG_DOCKER_CONFIG" ) || return 1
    registry_password | registry_docker login --username pocket --password-stdin "$(registry_endpoint)" >/dev/null 2>&1 \
        || { err "login to the local registry failed"; return 1; }
}

# registry_ref PROJECT SERVICE TAG - where a release image is pushed (empty without a registry)
registry_ref() {
    case "$(conf registry none)" in
        local)    printf '%s/%s/%s:%s\n' "$(registry_endpoint)" "$1" "$2" "$3" ;;
        external) printf '%s/%s/%s:%s\n' "$(conf registry_host)" "$1" "$2" "$3" ;;
        *)        return 1 ;;
    esac
}

# registry_push IMAGE REF - tag and push; prints the pushed digest
registry_push() {
    dk tag "$1" "$2" || return 1
    registry_docker push "$2" >/dev/null || { err "push failed: $2"; return 1; }
    registry_docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$2" \
        | grep -F "${2%:*}@" | head -n 1 | sed 's/.*@//'
}

# _reg_api PATH [CURL ARGS] - call the local registry API with its CA and login
_reg_api() {
    _p=$1; shift
    printf 'user = "pocket:%s"\n' "$(registry_password)" \
        | curl -fsS -m 20 --cacert "$PKI_DIR/ca.crt" -K - "$@" "https://$(registry_endpoint)$_p"
}

svc_registry() {
    case "${1:-status}" in
        status)
            printf 'mode:      %s\n' "$(conf registry none)"
            case "$(conf registry none)" in
                local)
                    printf 'endpoint:  %s\n' "$(registry_endpoint)"
                    if _reg_api /v2/ >/dev/null 2>&1; then printf 'api:       up (TLS, authenticated)\n'
                    else printf 'api:       down\n'
                    fi
                    printf 'disk:      %s\n' "$(dk system df -v --format '{{range .Volumes}}{{if eq .Name "pocket-infrastructure_registry-data"}}{{.Size}}{{end}}{{end}}' 2>/dev/null)" ;;
                external) printf 'endpoint:  %s\n' "$(conf registry_host)" ;;
            esac ;;
        list)
            [ "$(conf registry none)" = local ] || ps_die "$E_CAP" "list works with the local registry only"
            _reg_api /v2/_catalog | jq -r '.repositories[]?' | while read -r _repo; do
                _reg_api "/v2/$_repo/tags/list" | jq -r --arg r "$_repo" '.tags[]? | "\($r):\(.)"'
            done ;;
        login)
            shift
            case "$(conf registry none)" in
                local) registry_login_local && log "logged in to $(registry_endpoint)" ;;
                external)
                    _h=$(conf registry_host)
                    [ -n "$_h" ] || ps_die "$E_USAGE" "set the external registry first: pocket-server registry use <host>"
                    [ -n "${1:-}" ] || ps_die "$E_USAGE" "usage: registry login <user>   (password or token from stdin / prompt)"
                    read_secret "password or token for $1@$_h" || ps_die "$E_USAGE" "no password given"
                    ( umask 077; mkdir -p "$REG_DOCKER_CONFIG" )
                    printf '%s' "$SECRET_VALUE" | registry_docker login --username "$1" --password-stdin "$_h" >/dev/null \
                        || ps_die "$E_AUTH" "login to $_h failed"
                    SECRET_VALUE=
                    log "logged in to $_h (kept apart from Git credentials)" ;;
                *) ps_die "$E_CAP" "no registry configured (service setup --registry local|external)" ;;
            esac ;;
        use)
            [ -n "${2:-}" ] || ps_die "$E_USAGE" "usage: registry use <host[:port]>   (e.g. ghcr.io/your-user)"
            case "$2" in *[!a-zA-Z0-9.:/_-]*) ps_die "$E_USAGE" "invalid registry: $2" ;; esac
            kv_set "$SVC_CONF" registry external && kv_set "$SVC_CONF" registry_host "$2"
            log "release images will be pushed to $2; log in with: pocket-server registry login <user>" ;;
        gc) shift; registry_gc "$@" ;;
        *) ps_die "$E_USAGE" "usage: registry status | list | login [user] | use <host> | gc [--dry-run]" ;;
    esac
}

# registry_gc [--dry-run] - delete unreferenced blobs with the registry stopped (no concurrent pushes)
registry_gc() {
    [ "$(conf registry none)" = local ] || ps_die "$E_CAP" "gc works with the local registry only"
    _dry=
    [ "${1:-}" != --dry-run ] || _dry=--dry-run
    st_lock registry 60 || return "$E_CONFLICT"
    if [ -z "$_dry" ]; then
        registry_prune_tags || { st_unlock registry; return 1; }
        dk compose -p "$INFRA_PROJECT" -f "$INFRA_COMPOSE" stop registry >/dev/null || { st_unlock registry; return 1; }
    else
        registry_prune_tags --dry-run
    fi
    dk run --rm -v pocket-infrastructure_registry-data:/var/lib/registry \
        --entrypoint registry "$(image_of registry)" garbage-collect $_dry --delete-untagged /etc/distribution/config.yml
    _r=$?
    [ -n "$_dry" ] || dk compose -p "$INFRA_PROJECT" -f "$INFRA_COMPOSE" start registry >/dev/null
    st_unlock registry
    return "$_r"
}

# registry_prune_tags [--dry-run] - delete release tags no project keeps any more
registry_prune_tags() {
    _keep=$(mktemp) || return 1
    for _pd in "$SVC_PROJECTS"/*/; do
        [ -d "$_pd/releases" ] || continue
        cat "$_pd"/releases/*/images 2>/dev/null | awk 'NF >= 4 {print $4}' >> "$_keep"
    done
    _reg_api /v2/_catalog | jq -r '.repositories[]?' | while read -r _repo; do
        _reg_api "/v2/$_repo/tags/list" | jq -r '.tags[]?' | while read -r _tag; do
            grep -qxF "$(registry_endpoint)/$_repo:$_tag" "$_keep" && continue
            if [ "${1:-}" = --dry-run ]; then printf 'would delete %s:%s\n' "$_repo" "$_tag"; continue; fi
            _dg=$(_reg_api "/v2/$_repo/manifests/$_tag" -I \
                -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json, application/vnd.docker.distribution.manifest.list.v2+json' \
                | tr -d '\r' | awk -F': ' 'tolower($1) == "docker-content-digest" {print $2}')
            [ -n "$_dg" ] && _reg_api "/v2/$_repo/manifests/$_dg" -X DELETE >/dev/null && printf 'deleted %s:%s\n' "$_repo" "$_tag"
        done
    done
    rm -f "$_keep"
}
