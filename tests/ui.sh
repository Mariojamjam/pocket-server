#!/bin/sh
# tests/ui.sh - the link form (keys typed on stdin) and `service up` (with sync, deploy
# and link stubbed, to check what reaches each step).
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

# --- service up: what each step receives ---
up() { sh -c '. "$PS_ROOT/lib/common.sh"; . "$PS_ROOT/lib/service/load.sh"; is_tty() { return 1; }
    svc_sync()   { echo "sync $*";   _p=$(name_from_source "$1"); }
    svc_deploy() { echo "deploy $*"; }
    svc_link()   { echo "link $*"; }
    svc_up "$@"' up "$@" 2>&1 | sed 's/\x1b\[[0-9;]*m//g'; }
check "up: options reach the step they belong to" is "$(up https://example.org/your-app.git box.tail1234.ts.net --branch main --with redis --path /x --strip-prefix --public)" "sync https://example.org/your-app.git --branch main
deploy your-app --with redis
link your-app box.tail1234.ts.net --path /x --strip-prefix --public"
check "up: --force goes to every step" is "$(up shop --force --private | cut -d' ' -f1,3- | tr '\n' ';')" "sync --force;deploy --force;link --private --force;"
check "up: without link options, existing links are kept" is "$(up blog | tail -n 1)" ":: blog keeps its links: box.tail1234.ts.net/ "
check "up: without link options or a terminal, the next step is printed" is "$(up shop | tail -n 1)" ":: next: pocket-server service link shop"
check "up: a bad Funnel port is refused before anything runs" is "$(up shop --funnel-port 9000 --public | grep -c '^sync')" 0
check "up: a step that fails stops the rest" is "$(sh -c '. "$PS_ROOT/lib/common.sh"; . "$PS_ROOT/lib/service/load.sh"
    svc_sync() { exit 4; }; svc_deploy() { echo deployed; }; svc_up shop' 2>&1; echo "rc=$?")" "rc=4"

done_tests
