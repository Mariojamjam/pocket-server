#!/bin/sh
# infra.sh - the `pocket-infrastructure` Compose project: shared networks, the
# Traefik gateway and the local registry, rendered from service.conf. POSIX sh.
#
# Apps never join this project. Traefik runs on the host network and reaches each
# linked service on a loopback port that only that service publishes, so apps share
# no network with each other or with the gateway, the host firewall sees the
# gateway's listeners, and allow lists see real client addresses. The Docker
# socket is mounted nowhere here: Traefik reads routes from files
# (lib/ingress/traefik.sh). Watchtower is not a resident service; the update
# scheduler runs it once per update (lib/updates).

SVC_INFRA=$SVC_LIB/infrastructure
INFRA_COMPOSE=$SVC_INFRA/compose.yaml
INFRA_PROJECT=pocket-infrastructure
NET_CONTROL=pocket-control
TRAEFIK_DYNAMIC=$SVC_INFRA/traefik/dynamic

# Tailscale Funnel serves public HTTPS on 443, 8443 and 10000; each port mounts its
# own loopback entry point of the gateway, from funnel_port (default 8083) upwards.
# funnel_entry FPORT - the Traefik entry point; funnel_local FPORT - its loopback port
funnel_entry() { case "$1" in 443) printf 'funnel' ;; *) printf 'funnel%s' "$1" ;; esac; }
funnel_local() {
    _fb=$(conf funnel_port 8083)
    case "$1" in 443) echo "$_fb" ;; 8443) echo $((_fb + 1)) ;; 10000) echo $((_fb + 2)) ;; esac
}

# infra_render - the infrastructure Compose file on stdout
infra_render() {
    _ing=$(conf ingress none); _reg=$(conf registry none)
    printf '# managed by pocket-server service setup; edits are overwritten\nname: %s\nservices:\n' "$INFRA_PROJECT"
    _any=0
    if [ "$_ing" = traefik ]; then
        _any=1
        _dd=$(conf direct_domain)
        cat <<EOF
  traefik:
    image: $(image_of traefik)
    restart: unless-stopped
    command:
      - --global.checknewversion=false
      - --global.sendanonymoususage=false
      - --providers.file.directory=/dynamic
      - --providers.file.watch=true
      - --entrypoints.public.address=127.0.0.1:$(conf public_port 8080)
      - --entrypoints.private.address=:$(conf private_port 8081)
      - --entrypoints.local.address=:$(conf local_port 8082)
      - --entrypoints.funnel.address=127.0.0.1:$(funnel_local 443)
      - --entrypoints.funnel8443.address=127.0.0.1:$(funnel_local 8443)
      - --entrypoints.funnel10000.address=127.0.0.1:$(funnel_local 10000)
EOF
        if [ -n "$_dd" ]; then
            cat <<EOF
      - --entrypoints.web.address=:80
      - --entrypoints.websecure.address=:443
      - --certificatesresolvers.pocket.acme.httpchallenge.entrypoint=web
      - --certificatesresolvers.pocket.acme.storage=/acme/acme.json
EOF
            [ -z "$(conf acme_email)" ] || printf '      - --certificatesresolvers.pocket.acme.email=%s\n' "$(conf acme_email)"
        fi
        cat <<EOF
    network_mode: host
    volumes:
      - $TRAEFIK_DYNAMIC:/dynamic:ro
      - $SVC_INFRA/traefik/acme:/acme
EOF
    fi
    if [ "$_reg" = local ]; then
        _any=1
        cat <<EOF
  registry:
    image: $(image_of registry)
    restart: unless-stopped
    environment:
      REGISTRY_HTTP_ADDR: 0.0.0.0:$(conf registry_port 5000)
      REGISTRY_HTTP_TLS_CERTIFICATE: /certs/registry.crt
      REGISTRY_HTTP_TLS_KEY: /certs/registry.key
      REGISTRY_AUTH: htpasswd
      REGISTRY_AUTH_HTPASSWD_REALM: pocket-server
      REGISTRY_AUTH_HTPASSWD_PATH: /auth/htpasswd
      REGISTRY_STORAGE_DELETE_ENABLED: "true"
    ports:
      - "127.0.0.1:$(conf registry_port 5000):$(conf registry_port 5000)"
    volumes:
      - registry-data:/var/lib/registry
      - $SVC_INFRA/registry/certs:/certs:ro
      - $SVC_INFRA/registry/auth:/auth:ro
    networks:
      control:
        aliases: [$(conf registry_host registry.pocket.internal)]
EOF
    fi
    [ "$_any" = 1 ] || printf '  {}\n'
    cat <<EOF
networks:
  control:
    name: $NET_CONTROL
    external: true
EOF
    [ "$_reg" != local ] || printf 'volumes:\n  registry-data:\n'
}

# infra_has_services - the rendered project runs at least one container
infra_has_services() { [ "$(conf ingress none)" = traefik ] || [ "$(conf registry none)" = local ]; }

_infra_network() {
    dk network inspect "$1" >/dev/null 2>&1 && return 0
    dk network create --label pocket-server=infrastructure "$1" >/dev/null \
        && log "created network $1"
}

# infra_apply - networks, prepared modules, then the project itself
infra_apply() {
    _infra_network "$NET_CONTROL" || return 1
    mkdir -p "$TRAEFIK_DYNAMIC" "$SVC_INFRA/traefik/acme" || return 1
    chmod 700 "$SVC_INFRA/traefik/acme"
    if [ "$(conf ingress none)" = traefik ]; then traefik_base_render | write_atomic "$TRAEFIK_DYNAMIC/00-pocket.yaml" || return 1; fi
    if [ "$(conf registry none)" = local ]; then registry_prepare || return 1; fi
    infra_render | write_atomic "$INFRA_COMPOSE" || return 1
    if infra_has_services; then
        dk compose -p "$INFRA_PROJECT" -f "$INFRA_COMPOSE" up -d --remove-orphans --wait --wait-timeout 120 \
            || { err "the infrastructure did not start; see: docker compose -p $INFRA_PROJECT logs"; return 1; }
    elif dk compose -p "$INFRA_PROJECT" -f "$INFRA_COMPOSE" ps -q 2>/dev/null | grep -q .; then
        dk compose -p "$INFRA_PROJECT" -f "$INFRA_COMPOSE" down --remove-orphans || return 1
    fi
    log "infrastructure ready ($(conf ingress none) ingress, $(conf registry none) registry)"
}
