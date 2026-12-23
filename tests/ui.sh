#!/bin/sh
# tests/ui.sh - the link form, with keys typed on stdin.
#   sh tests/ui.sh
set -u
. "$(dirname -- "$0")/helpers.sh"
. "$ROOT/lib/common.sh"
. "$ROOT/lib/service/load.sh"

mkdir -p "$T/app"
svc project_create shop local "$T/app" none "" >/dev/null 2>&1
svc project_create blog local "$T/app" none "" >/dev/null 2>&1
svc project_create idle local "$T/app" none "" >/dev/null 2>&1
sset shop active_release release-001; sset blog active_release release-001
cat > "$T/shop.json" <<'EOF2'
{"services": {"redis": {"image": "redis:7"}, "web": {"expose": ["8080"]}}}
EOF2
export T
kv_set "$SVC_CONF" funnel_host box.tail1234.ts.net
printf '%s\n' "box.tail1234.ts.net / blog web 80 public keep 20000 443" > "$ROUTES"
# form KEYS [PROJECT] - type KEYS into the form; prints the link arguments on one line
UP=$(printf '\033[A') DOWN=$(printf '\033[B') RIGHT=$(printf '\033[C') LEFT=$(printf '\033[D') BS=$(printf '\177')
form() { _keys=$1; shift
    printf '%s' "$_keys" | sh -c '. "$PS_ROOT/lib/common.sh"; . "$PS_ROOT/lib/service/load.sh"
        release_compose() { cat "$T/shop.json"; }
        link_form "$@" 2>/dev/null >/dev/null && printf "%s " $LINK_ARGS' form "$@"; }

check "form: Enter takes the defaults (service with a port, its port, tailnet)" is "$(form "
" shop)" "shop --service web --port 8080 --private "
check "form: public on the Funnel name starts at the first free root" is "$(form "$LEFT
" shop)" "shop box.tail1234.ts.net --service web --port 8080 --funnel-port 8443 --public "
check "form: a path brings the strip option, on by default" is "$(form "${DOWN}app
" shop)" "shop --service web --port 8080 --path /app --strip-prefix --private "
check "form: typed and erased text" is "$(form "${UP}${BS}${BS}${BS}${BS}3000
" shop)" "shop --service web --port 3000 --private "
check "form: another service clears the port it does not declare" is "$(form "${UP}${UP}${RIGHT}${DOWN}6379${DOWN}${RIGHT}
" shop)" "shop --service redis --port 6379 --local "
check "form: Enter does not link while a field is invalid" rc_is 1 form "${UP}${BS}${BS}${BS}${BS}
" shop
check "form: Esc cancels" rc_is 1 form "$(printf '\033')" shop
check "form: a project that was never deployed is refused" rc_is 2 form "
" idle

done_tests
