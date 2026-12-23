#!/bin/sh
# tests/reach.sh - checks for the pure parts of lib/reach (validation, services
# lists, rendered configs, address picking), in a throwaway directory.
#   sh tests/reach.sh
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
T=$(mktemp -d "${TMPDIR:-/tmp}/ps.reachtest.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT

PS_ROOT=$ROOT; PS_REACH_DIR=$T
PS_SERVICE_ETC=$T/etc; PS_SERVICE_LIB=$T/lib; PS_SERVICE_RUN=$T/run; PS_SERVICE_CACHE=$T/cache
. "$ROOT/lib/common.sh"
. "$ROOT/lib/reach.sh"
. "$ROOT/lib/reach/funnel.sh"
. "$ROOT/lib/reach/cloudflare.sh"
. "$ROOT/lib/reach/frp.sh"
. "$ROOT/lib/service/load.sh"
. "$ROOT/lib/reach/direct.sh"

fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { _d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$_d"; else fail "$_d"; fi; }
is()    { [ "$1" = "$2" ]; }
has()   { printf '%s\n' "$1" | grep -qF -- "$2"; }

check "service names: letters, digits, inner dashes" reach_name_ok my-app2
check "service names: no slash, dot, capital or edge dash" \
    sh -c ". '$ROOT/lib/reach.sh'; for n in a/b a.b App -a a- ''; do reach_name_ok \"\$n\" && exit 1; done; exit 0"
check "ports: 1-65535 only" sh -c ". '$ROOT/lib/reach.sh'; reach_port_ok 8080 && ! reach_port_ok 0 && ! reach_port_ok 70000 && ! reach_port_ok 80a"

# SSH must never be published, whatever the provider
sshd() { printf 'port 22\nport 2222\n'; }
if reach_local_port 2222 >/dev/null 2>&1; then fail "the sshd port is refused"; else ok "the sshd port is refused"; fi
check "another port is accepted" reach_local_port 3000

svc_set "$T/s" app 3000; svc_set "$T/s" wiki 4000 strip; svc_set "$T/s" app 3001
check "services: set replaces by name" is "$(cat "$T/s")" "wiki 4000 strip
app 3001 -"
svc_del "$T/s" wiki
check "services: del removes only that name" is "$(cat "$T/s")" "app 3001 -"
check "services: del of an unknown name fails" sh -c ". '$ROOT/lib/common.sh'; . '$ROOT/lib/reach.sh'; ! svc_del '$T/s' nope"

check "funnel: the app keeps its prefix by default" is "$(funnel_target app 3000 0)" "http://127.0.0.1:3000/app"
check "funnel: --strip and the root mount proxy to /" is "$(funnel_target app 3000 1)$(funnel_target / 3000 0)" "http://127.0.0.1:3000http://127.0.0.1:3000"
_funnel_args app 3000 --port 8443 --strip
check "funnel: options parsed, public port from --port" is "$_f_name $_f_local $_f_strip $_f_pub" "app 3000 1 8443"
check "funnel: only 443, 8443 and 10000 are offered" sh -c ". '$ROOT/lib/common.sh'; . '$ROOT/lib/reach.sh'; . '$ROOT/lib/reach/funnel.sh'; ! _funnel_args app 3000 --port 8080"

printf 'domain=example.com\ntunnel=1234-abcd\n' > "$CF_CONF"
svc_set "$CF_SVC" app 3000
check "cloudflare: one hostname per service, catch-all last" is "$(cloudflare_render)" "tunnel: 1234-abcd
credentials-file: $T/cloudflare-tunnel.json
ingress:
  - hostname: app.example.com
    service: http://127.0.0.1:3000
  - service: http_status:404"

printf 'server=vps.example.net\nport=7000\ndomain=example.com\n' > "$FRP_CONF"
printf 'secret\n' > "$FRP_TOKEN"
svc_set "$FRP_SVC" app 3000; svc_set "$FRP_SVC" game 25565 6000
_o=$(frp_render)
check "frp: http service on its subdomain"  has "$_o" 'customDomains = ["app.example.com"]'
check "frp: tcp service on a remote port"   has "$_o" 'remotePort = 6000'
check "frp: token and server rendered"      has "$_o" 'auth.token = "secret"'

printf 'provider=desec\nhostname=box.dedyn.io\nipv4=no\n' > "$DIRECT_CONF"
svc_set "$DIRECT_SVC" app 3000 keep; svc_set "$DIRECT_SVC" wiki 4000 strip; svc_set "$DIRECT_SVC" / 5000 keep
_o=$(direct_render)
check "direct: prefix kept, matched exactly or with a slash (not /appx)" has "$_o" 'rule: "Host(`box.dedyn.io`) && (Path(`/app`) || PathPrefix(`/app/`))"'
check "direct: the bare path redirects to the slash form" has "$_o" 'regex: "^(https?://[^/]+/app)$"'
check "direct: --strip removes the prefix"   has "$_o" "      stripPrefix:
        prefixes: [\"/wiki\"]"
check "direct: the root service is the lowest-priority fallback" has "$_o" '      rule: "Host(`box.dedyn.io`)"
      entryPoints: [websecure]
      service: reach-direct--root
      priority: 1'
check "direct: HTTPS with ACME, HTTP redirects" sh -c "printf '%s' \"\$1\" | grep -q 'certResolver: pocket' && printf '%s' \"\$1\" | grep -q 'middlewares: \[reach-direct-https\]'" _ "$_o"
check "direct: services on the device's loopback" has "$_o" 'url: "http://127.0.0.1:5000"'

# full hostnames published by `service link` (owner in the extra field)
svc_set "$CF_SVC" app.example.com 8080 service:shop
check "cloudflare: a full hostname is kept as is" has "$(cloudflare_render)" "  - hostname: app.example.com
    service: http://127.0.0.1:8080"
check "cloudflare: short names still get the domain" has "$(cloudflare_render)" "  - hostname: app.example.com
    service: http://127.0.0.1:3000"
check "cloudflare: another owner cannot remove a hostname" sh -c ". '$ROOT/lib/common.sh'; PS_REACH_DIR='$T'; . '$ROOT/lib/reach.sh'; . '$ROOT/lib/reach/cloudflare.sh'; cloudflare_host_remove app.example.com service:other; grep -q '^app.example.com 8080 service:shop' '$CF_SVC'"
svc_set "$FRP_SVC" shop.example.org 8080 service:shop
check "frp: a full hostname is served as its own custom domain" has "$(frp_render)" 'customDomains = ["shop.example.org"]'

check "ddns desec: no IPv4 clears A, missing IPv6 is preserved" is "$(ddns_query desec h.dedyn.io '' '')" "hostname=h.dedyn.io
myipv4=
myipv6=preserve"
check "ddns dynv6: no IPv4 removes it, IPv6 sent" is "$(ddns_query dynv6 h.dynv6.net '' 2001:db8::1)" "zone=h.dynv6.net
ipv4=-
ipv6=2001:db8::1"

_ip='    inet6 2804:db8:1:2:aaaa:bbbb:cccc:dddd/64 scope global temporary dynamic
    inet6 fd7a:115c:a1e0::1/128 scope global
    inet6 2804:db8:1:2:0:fbff:fea4:1101/64 scope global dynamic mngtmpaddr proto kernel_ra'
check "ipv6: picks the stable public address, not temporary or ULA" is "$(printf '%s\n' "$_ip" | reach_pick_v6)" "2804:db8:1:2:0:fbff:fea4:1101"

[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
