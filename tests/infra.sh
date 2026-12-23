#!/bin/sh
# tests/infra.sh - the infrastructure Compose render, Traefik middlewares, config
# validation and the registry PKI, with fake docker and htpasswd.
#   sh tests/infra.sh
set -u
. "$(dirname -- "$0")/helpers.sh"
. "$ROOT/lib/common.sh"
. "$ROOT/lib/service/load.sh"
DOCKER_CERTS_D=$T/certs.d
HOSTS_FILE=$T/hosts; printf '127.0.0.1 localhost\n' > "$HOSTS_FILE"
fake docker 'case "$1 $2" in "network inspect") exit 1 ;; esac; exit 0'
fake htpasswd 'read -r p; echo "pocket:\$2y\$05\$hash"'

kv_set "$SVC_CONF" ingress none; kv_set "$SVC_CONF" registry none
_r=$(infra_render)
check  "minimal: no services rendered"   has "$_r" "services:
  {}"
check  "minimal: the control network is external" has "$_r" "  control:
    name: pocket-control
    external: true"
refuse "minimal: nothing to run"         infra_has_services

reset_calls
infra_apply >/dev/null 2>&1
check "apply: creates the control network, starts nothing" is "$(calls | grep -c 'network create')$(calls | grep -c 'compose.* up')" "10"

kv_set "$SVC_CONF" ingress traefik; kv_set "$SVC_CONF" public_port 8080
kv_set "$SVC_CONF" private_port 8081; kv_set "$SVC_CONF" local_port 8082
_r=$(infra_render)
check  "traefik: image pinned by digest"        has "$_r" "image: traefik:v3.8.3@sha256:"
check  "traefik: public entry point on loopback only" has "$_r" "--entrypoints.public.address=127.0.0.1:8080"
check  "traefik: on the host network, sharing no network with apps" has "$_r" "network_mode: host"
check  "traefik: a loopback entry point for Tailscale Funnel" has "$_r" "--entrypoints.funnel.address=127.0.0.1:8083"
check  "traefik: one loopback entry point per Funnel port" sh -c 'printf "%s" "$1" | grep -q -- "--entrypoints.funnel8443.address=127.0.0.1:8084" && printf "%s" "$1" | grep -q -- "--entrypoints.funnel10000.address=127.0.0.1:8085"' _ "$_r"
check  "traefik: routes from files, no Docker socket" sh -c "printf '%s' \"\$1\" | grep -q 'providers.file.directory=/dynamic' && ! printf '%s' \"\$1\" | grep -q docker.sock" _ "$_r"
refuse "traefik: no 80/443 without reach direct"  has "$_r" "entrypoints.web.address"
kv_set "$SVC_CONF" direct_domain box.example.org
check  "traefik: 80/443 and ACME with reach direct" sh -c "printf '%s' \"\$1\" | grep -q 'entrypoints.websecure.address=:443' && printf '%s' \"\$1\" | grep -q 'acme.httpchallenge.entrypoint=web'" _ "$(infra_render)"
kv_del "$SVC_CONF" direct_domain

kv_set "$SVC_CONF" private_sources "100.64.0.0/10,fd7a:115c:a1e0::/48"
kv_set "$SVC_CONF" local_sources "192.168.1.0/24,fd00::/8"
check "middlewares: private and local allow lists" has "$(traefik_base_render)" '        sourceRange: ["192.168.1.0/24", "fd00::/8"]'

kv_set "$SVC_CONF" registry local
_r=$(infra_render)
check "registry: TLS and htpasswd configured"   sh -c "printf '%s' \"\$1\" | grep -q REGISTRY_HTTP_TLS_CERTIFICATE && printf '%s' \"\$1\" | grep -q 'REGISTRY_AUTH: htpasswd'" _ "$_r"
check "registry: published on loopback only"    has "$_r" '"127.0.0.1:5000:5000"'
check "registry: same name inside pocket-control" has "$_r" "aliases: [registry.pocket.internal]"

registry_prepare >/dev/null 2>&1
check "pki: registry certificate chains to the local CA" \
    openssl verify -CAfile "$SVC_ETC/pki/ca.crt" "$SVC_INFRA/registry/certs/registry.crt"
check "pki: certificate names the registry host" sh -c "openssl x509 -noout -ext subjectAltName -in '$SVC_INFRA/registry/certs/registry.crt' | grep -q 'DNS:registry.pocket.internal'"
check "pki: CA key is private" is "$(stat -c %a "$SVC_ETC/pki/ca.key")" 600
check "trust: CA installed for this endpoint only" cmp "$SVC_ETC/pki/ca.crt" "$T/certs.d/registry.pocket.internal:5000/ca.crt"
check "trust: name resolves locally"  grep -q '^127.0.0.1 registry.pocket.internal$' "$HOSTS_FILE"
_c1=$(cat "$SVC_INFRA/registry/certs/registry.crt"); registry_prepare >/dev/null 2>&1
check "pki: re-running keeps a valid certificate" is "$_c1" "$(cat "$SVC_INFRA/registry/certs/registry.crt")"
check "registry: password kept private" is "$(stat -c %a "$SVC_ETC/credentials/registry/local/password")" 600
check "registry: refs point at the local endpoint" is "$(registry_ref app web r1)" "registry.pocket.internal:5000/app/web:r1"

kv_set "$SVC_CONF" interval 5m
check  "config: valid file passes"    config_validate
printf 'colour=blue\n' >> "$SVC_CONF"
check  "config: unknown key -> exit 6" rc_is 6 config_validate

done_tests
