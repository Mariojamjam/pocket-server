#!/bin/sh
# tests/compose.sh - deployment logic without running containers: the security
# policy over a resolved Compose configuration, the managed override, the generated
# base file, secrets, routes (Traefik files, loopback ports, ownership), the update
# scheduler (backoff, blocked revisions) and boot recovery. Needs jq; the policy
# checks also need `docker compose` (only `config`, no daemon).
#   sh tests/compose.sh
. "$(dirname -- "$0")/helpers.sh"
. "$ROOT/lib/common.sh"
. "$ROOT/lib/service/load.sh"
command -v jq >/dev/null 2>&1 || { echo "skipped: jq is not installed"; exit 0; }

mkdir -p "$SVC_PROJECTS"; export T

# --- policy over `docker compose config` ---
if docker compose version >/dev/null 2>&1; then
    A=$T/app; mkdir -p "$A/data"
    cat > "$A/compose.yaml" <<'EOF'
services:
  web:
    image: nginx:1.27
    networks: [outside]
    privileged: true
    ports: ["8080:80"]
    cap_add: [NET_ADMIN, CHOWN]
    volumes:
      - ./data:/data
      - /var/run/docker.sock:/var/run/docker.sock
      - /etc:/host-etc
    labels:
      traefik.enable: "true"
  side:
    image: busybox
    network_mode: host
networks:
  outside:
    external: true
EOF
    docker compose -p t --project-directory "$A" -f "$A/compose.yaml" config --format json > "$T/bad.json" 2>/dev/null
    _v=$(policy_check "$T/bad.json" "$A" no); _rc=$?
    check "policy: violations exit 6" is "$_rc" 6
    for _want in "web: privileged mode" "web: publishes ports" "web: cap_add NET_ADMIN" \
                 "web: mounts the Docker socket" "web: bind mount outside the project: /etc" \
                 "web: label traefik.enable" "side: network_mode: host" "network outside: external"; do
        check "policy: reports '$_want'" has "$_v" "$_want"
    done
    refuse "policy: harmless capability and a bind inside the project pass" sh -c "printf '%s' \"\$1\" | grep -q 'CHOWN\|/data'" _ "$_v"
    cat > "$A/compose.yaml" <<'EOF'
services:
  web:
    image: nginx:1.27
    ports: ["8080:80"]
    volumes: ["./data:/data"]
EOF
    docker compose -p t --project-directory "$A" -f "$A/compose.yaml" config --format json > "$T/ok.json" 2>/dev/null
    check  "policy: ports pass only with --allow-ports" is "$(policy_check "$T/ok.json" "$A" yes >/dev/null; echo $?)$(policy_check "$T/ok.json" "$A" no >/dev/null; echo $?)" "06"
else
    echo "skipped: policy checks (docker compose not available)"
fi

# --- a project and its release override ---
svc project_create shop local "$T/app" none "" >/dev/null 2>&1
check "project: registered" project_exists shop
cat > "$T/cfg.json" <<'EOF'
{"services": {"web": {"build": {"context": "/x"}}, "worker": {"image": "ghcr.io/example/worker:1"}, "db": {"image": "postgres:17"}}}
EOF
printf 'web pocket/shop/web:abc-1 sha256:1\n' > "$T/images"
_o=$(override_render shop "$T/cfg.json" "$T/images")
check "override: built services run the release image" has "$_o" "  web:
    image: pocket/shop/web:abc-1"
check "override: Watchtower is off unless delegated" sh -c "! printf '%s' \"\$1\" | grep -q 'enable: \"true\"'" _ "$_o"
pset shop watch yes; pset shop watch_provider watchtower; pset shop watchtower_services worker
_o=$(override_render shop "$T/cfg.json" "$T/images")
check "override: only the delegated service is enabled" is "$(printf '%s\n' "$_o" | grep -c 'enable: "true"')" 1
check "override: scoped to the project" has "$_o" 'com.centurylinklabs.watchtower.scope: "pocket-shop"'
pset shop watch no; pset shop watch_provider managed; pset shop watchtower_services ""

# --- generated base and secrets ---
_rv=$(project_dir shop)/revisions/r1; mkdir -p "$_rv/api" "$_rv/front"
: > "$_rv/api/Dockerfile"; : > "$_rv/front/Dockerfile"
generate_base shop r1 postgres >/dev/null 2>&1
_g=$(cat "$(project_dir shop)/managed/compose.base.yaml")
check "generate: one service per Dockerfile directory" sh -c "printf '%s' \"\$1\" | grep -q '^  api:' && printf '%s' \"\$1\" | grep -q 'build: ./front'" _ "$_g"
check "generate: postgres pinned by digest, with a healthcheck" sh -c "printf '%s' \"\$1\" | grep -q 'image: postgres:17.12-alpine@sha256:' && printf '%s' \"\$1\" | grep -q pg_isready" _ "$_g"
check "generate: the password is a secret, not in the file" sh -c "printf '%s' \"\$1\" | grep -q 'POSTGRES_PASSWORD: \${POCKET_POSTGRES_PASSWORD:?}'" _ "$_g"
check "secrets: generated with mode 600" is "$(stat -c %a "$(project_dir shop)/secrets/POCKET_POSTGRES_PASSWORD")" 600
_pw=$(cat "$(project_dir shop)/secrets/POCKET_POSTGRES_PASSWORD")
generate_base shop r1 postgres >/dev/null 2>&1
check "secrets: generation keeps an existing value" is "$(cat "$(project_dir shop)/secrets/POCKET_POSTGRES_PASSWORD")" "$_pw"
check "secrets: keys are environment names" sh -c ". '$ROOT/lib/common.sh'; . '$ROOT/lib/service/load.sh'; secret_key_ok API_KEY && ! secret_key_ok 'a b' && ! secret_key_ok 1X"
refuse "secrets: multi-line values are refused" secret_put shop X "a
b"
check "compose env: secrets reach the environment of compose" is "$(compose_env shop; printf '%s' "$POCKET_POSTGRES_PASSWORD")" "$_pw"

# --- routes ---
kv_set "$SVC_CONF" ingress traefik
mkdir -p "$TRAEFIK_DYNAMIC"
printf '%s\n' "shop.example.org / shop web 3000 public keep 20000" \
              "shop.example.org /api shop api 8000 public strip 20001" \
              "* /admin shop web 3000 private keep 20000" > "$ROUTES"
check "routes: ports per service, once" is "$(routes_ports shop web)" "3000 20000"
_r=$(traefik_project_render shop)
check "traefik: a path matches itself or below it, not /apix" has "$_r" 'rule: "Host(`shop.example.org`) && (Path(`/api`) || PathPrefix(`/api/`))"'
check "traefik: longer paths win" sh -c "printf '%s' \"\$1\" | grep -q 'priority: 104' && printf '%s' \"\$1\" | grep -q 'priority: 1\$'" _ "$_r"
check "traefik: strip-prefix middleware" has "$_r" 'prefixes: ["/api"]'
check "traefik: private route on the private entry point with its allow list" sh -c "printf '%s' \"\$1\" | grep -A4 'shop-r3:' | grep -q 'entryPoints: \[private\]' && printf '%s' \"\$1\" | grep -A6 'shop-r3:' | grep -q pocket-private-only" _ "$_r"
check "traefik: services reached on the loopback port" has "$_r" 'url: "http://127.0.0.1:20001"'
refuse "traefik: no TLS routers without reach direct" has "$_r" "certResolver"
kv_set "$SVC_CONF" direct_domain box.example.org
check "traefik: with reach direct, public routes also get HTTPS" has "$(traefik_project_render shop)" "certResolver: pocket"
kv_del "$SVC_CONF" direct_domain
routes_compose_render shop
check "routes: loopback ports are a separate compose layer" has "$(cat "$(project_dir shop)/managed/compose.routes.yaml")" '      - "127.0.0.1:20001:8000"'
check "routes: a new service port gets the next free loopback port" is "$(_hostport shop worker 9000)" 20002
check "routes: a known service port keeps its loopback port" is "$(_hostport shop api 8000)" 20001
check "routes: a hostname taken by another project is a conflict" is "$(_route_conflict shop.example.org /api public other)" shop
# Tailscale Funnel: this device's ts.net name, its own entry point, a shared mount
kv_set "$SVC_CONF" funnel_host box.tail1234.ts.net
printf '%s\n' "box.tail1234.ts.net /grafana shop web 3000 public strip 20000" > "$ROUTES"
_r=$(traefik_project_render shop)
check "funnel: path-only router on the funnel entry point" has "$_r" '    shop-r1-funnel:
      rule: "(Path(`/grafana`) || PathPrefix(`/grafana/`))"
      entryPoints: [funnel]'
check "funnel: the prefix is stripped there too" has "$_r" "      middlewares: [shop-r1-strip]"
check "funnel: still routed by name on the public entry point (local checks)" has "$_r" 'rule: "Host(`box.tail1234.ts.net`) && (Path(`/grafana`) || PathPrefix(`/grafana/`))"'
kv_del "$SVC_CONF" funnel_host
fake tailscale 'case "$1 $2" in "status --json") printf "{\"BackendState\": \"Running\",\n\"Self\": {\n\"DNSName\": \"box.tail1234.ts.net.\"\n}}\n" ;; esac'
mkdir -p "$SVC_INFRA"; printf -- '- --entrypoints.funnel.address=127.0.0.1:8083\n' > "$INFRA_COMPOSE"
check "funnel: only this device's tailnet name is accepted" rc_is 2 svc exposure_prepare other.tail1234.ts.net
svc exposure_prepare box.tail1234.ts.net >/dev/null 2>&1
check "funnel: the device's name is remembered" is "$(kv_get "$SVC_CONF" funnel_host)" box.tail1234.ts.net
reset_calls
check "funnel: publishing mounts the gateway once, on 443" is "$(svc exposure_publish shop box.tail1234.ts.net 2>/dev/null)" "via Tailscale Funnel"
check "funnel: the mount targets the funnel entry point" grep -qx 'tailscale funnel --bg --https=443 --set-path=/ http://127.0.0.1:8083' "$T/calls"
reset_calls; svc exposure_unpublish shop box.tail1234.ts.net >/dev/null 2>&1
check "funnel: the last route takes the mount down" grep -qx 'tailscale funnel --https=443 --set-path=/ off' "$T/calls"
check "funnel: other names do not go to Funnel" is "$(svc exposure_provider app.example.org)" none
# one root per Funnel port: 443, 8443 and 10000 each mount their own entry point
printf -- '- --entrypoints.funnel8443.address=127.0.0.1:8084\n' >> "$INFRA_COMPOSE"
printf '%s\n' "box.tail1234.ts.net / shop web 3000 public keep 20000" "box.tail1234.ts.net / wiki web 80 public keep 20001 8443" > "$ROUTES"
check "funnel ports: a route without a Funnel port takes / on 443" is "$(_route_conflict box.tail1234.ts.net / public blog 443)" shop
check "funnel ports: / on 8443 is another root" is "$(_route_conflict box.tail1234.ts.net / public wiki 8443)$(_route_conflict box.tail1234.ts.net / public blog 10000)" ""
check "funnel ports: each port is matched on its own entry point" has "$(traefik_project_render wiki)" "      entryPoints: [funnel8443]"
check "funnel ports: the port is not part of the service address" has "$(traefik_project_render wiki)" '          - url: "http://127.0.0.1:20001"'
check "funnel ports: the URL carries the port" is "$(route_url box.tail1234.ts.net / public 8443)" "https://box.tail1234.ts.net:8443/"
reset_calls; svc exposure_publish wiki box.tail1234.ts.net 8443 >/dev/null 2>&1
check "funnel ports: 8443 mounts the gateway's 8443 entry point" grep -qx 'tailscale funnel --bg --https=8443 --set-path=/ http://127.0.0.1:8084' "$T/calls"
reset_calls; svc exposure_unpublish wiki box.tail1234.ts.net 8443 >/dev/null 2>&1
check "funnel ports: unpublishing 8443 leaves 443 alone" is "$(grep 'funnel' "$T/calls")" "tailscale funnel --https=8443 --set-path=/ off"
_left=$(_public_left box.tail1234.ts.net 8443 && echo 8443; _public_left box.tail1234.ts.net 10000 && echo 10000)
check "funnel ports: only a port still in use keeps its mount" is "$_left" 8443
# a page under a path that asks for absolute paths is flagged
printf '<link href="/_site/site.css"><script src="/_site/app.js"></script><a href="/grafana/d/1">ok</a><img src="thumb.webp"><a href="https://x.example/y">x</a>\n' > "$T/page.html"
_w=$(svc route_absolute_paths "$T/page.html" /grafana box.tail1234.ts.net 2>&1)
check "absolute paths: named in the warning" has "$_w" "(/_site/site.css /_site/app.js)"
check "absolute paths: the Funnel name suggests another port" has "$_w" "--funnel-port 8443"
check "absolute paths: paths inside the route, relative and external links pass" is "$(printf '<a href="/grafana/x"><img src="a.png">\n' > "$T/page.html"; svc route_absolute_paths "$T/page.html" /grafana box.tail1234.ts.net 2>&1)" ""
kv_del "$SVC_CONF" funnel_host; rm -f "$FAKEBIN/tailscale" "$INFRA_COMPOSE"; : > "$ROUTES"
check "routes: hostname and path validation" sh -c ". '$ROOT/lib/common.sh'; . '$ROOT/lib/service/load.sh'; host_ok a.example.org && ! host_ok 'a b' && ! host_ok -x.org/ && path_ok /api && path_ok / && ! path_ok /api/ && ! path_ok /a/../b && ! path_ok api"
: > "$ROUTES"

# --- the update scheduler ---
sset shop active_release release-001; sset shop active_revision aaa; sset shop desired running
pset shop watch yes; pset shop interval 10m
sset shop update watching; sset shop next_check 0; sset shop failures 0
_due() { sh -c '. "$PS_ROOT/lib/common.sh"; . "$PS_ROOT/lib/service/load.sh"; is_tty() { return 1; }
                update_run() { echo "update_run $1" >> "$T/calls"; return '"$1"'; }
                watchtower_run() { echo "watchtower_run $1" >> "$T/calls"; return 0; }
                updates_due' 2>/dev/null; }
reset_calls; _t0=$(date +%s); _due 0
check "due: a watched project is checked" is "$(calls)" "update_run shop"
check "due: the next check is one interval later" sh -c "[ $(sget shop next_check) -ge $((_t0 + 600)) ] && [ $(sget shop next_check) -le $((_t0 + 605)) ]"
reset_calls; _due 0
check "due: nothing runs before the next check" is "$(calls)" ""
sset shop next_check 0; _due 1; _due 1
check "due: failures are counted" is "$(sget shop failures)/$(sget shop update)" "1/failing"
check "due: backoff doubles the wait" sh -c "[ $(sget shop next_check) -ge $(( $(date +%s) + 1200 - 5 )) ]"
sset shop next_check 0; _due 4
check "due: an auth failure asks for reauth, nothing else changes" is "$(sget shop update)/$(sget shop active_release)" "auth_required/release-001"
sset shop next_check 0; sset shop desired stopped; reset_calls; _due 0
check "due: a stopped project is never updated" is "$(calls)" ""
sset shop desired running; sset shop update paused; reset_calls; _due 0
check "due: a paused project (after a rollback) is not updated" is "$(calls)" ""
sset shop update watching; mkdir -p "$SVC_RUN/locks/project-shop.lock"; echo $$ > "$SVC_RUN/locks/project-shop.lock/pid"
reset_calls; _due 0
check "due: a busy project is skipped, not waited for" is "$(calls)" ""
rm -rf "$SVC_RUN/locks/project-shop.lock"
pset shop watch_provider watchtower; reset_calls; _due 0
check "due: a delegated project runs Watchtower once" is "$(calls)" "watchtower_run shop"
pset shop watch_provider managed
sset shop rejected_revision bbb; sset shop blocked_revisions " ccc"
check "updates: failed and rolled-back revisions are blocked" sh -c ". '$ROOT/lib/common.sh'; . '$ROOT/lib/service/load.sh'; update_blocked shop bbb && update_blocked shop ccc && ! update_blocked shop ddd"
check "watch: local sources have nothing to watch" rc_is 3 svc svc_watch shop
check "watch: a bare number is minutes" is "$(svc watch_interval 15)" 15m
check "watch: an interval shorter than the scheduler's period is refused" rc_is 2 svc watch_interval 2
check "watch: the refusal says how to shorten the scheduler" sh -c "svc() { :; }; sh -c '. \"\$PS_ROOT/lib/common.sh\"; . \"\$PS_ROOT/lib/service/load.sh\"; watch_interval 2' 2>&1 | grep -q 'service setup --interval 2m'"

# --- boot recovery ---
fake docker 'exit 0'
_rd=$(release_dir shop release-002); mkdir -p "$_rd"; printf 'id=release-002\nstatus=candidate\n' > "$_rd/manifest"
mkdir -p "$(release_dir shop release-001)"; printf 'id=release-001\nrevision=r1\nstatus=active\n' > "$(release_dir shop release-001)/manifest"
: > "$(release_dir shop release-001)/compose.pocket.yaml"
sset shop operation deploying; sset shop desired stopped
reset_calls; svc reconcile_project shop
check "boot: the interrupted candidate is abandoned" is "$(kv_get "$_rd/manifest" status)" interrupted
check "boot: the operation is closed and recorded" sh -c "[ '$(sget shop operation)' = idle ] && grep -q 'deploying	interrupted' '$(project_dir shop)/history'"
check "boot: a stopped project is stopped again" sh -c "grep -q 'compose .* stop' '$T/calls' && ! grep -q 'compose .* up' '$T/calls'"

done_tests
