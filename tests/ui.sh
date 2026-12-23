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

# --- editing an existing link ---
check "form: a project with links opens on its first" sh -c "printf '\\n' | sh -c '. \"\$PS_ROOT/lib/common.sh\"; . \"\$PS_ROOT/lib/service/load.sh\"
    release_compose() { cat \"\$T/shop.json\"; }; link_form blog' 2>&1 | grep -q '> link *< public box.tail1234.ts.net/ >'"
check "form: Enter on a link left as it was changes nothing" is "$(form "
" blog)" " "
check "form: another port replaces the same link" is "$(form "${DOWN}${DOWN}${BS}${BS}9090
" blog)" "blog box.tail1234.ts.net --service web --port 9090 --public "
check "form: another path moves the link" is "$(form "${DOWN}${DOWN}${DOWN}${DOWN}${DOWN}${DOWN}app
" blog)" "blog box.tail1234.ts.net --service web --port 80 --path /app --public --replace box.tail1234.ts.net/@public "
check "form: new starts from the defaults" is "$(form "${RIGHT}
" blog)" "blog --service web --port 8080 --private "

# --- updates, in the form and on the command line ---
svc project_create gitapp git https://example.org/your-user/gitapp.git default "" >/dev/null 2>&1
sset gitapp active_release release-001
check "form: updates start off and add nothing" is "$(form "
" gitapp)" "gitapp --service web --port 8080 --private "
check "form: updates on, every 15 minutes" is "$(form "${DOWN}${DOWN}${RIGHT}${DOWN}${BS}15
" gitapp)" "gitapp --service web --port 8080 --private --watch 15 "
check "form: fewer minutes than the scheduler allows do not link" rc_is 1 form "${DOWN}${DOWN}${RIGHT}${DOWN}${BS}2
" gitapp
pset gitapp watch yes; pset gitapp interval 10m
check "form: a watched project keeps its updates as they are" is "$(form "
" gitapp)" "gitapp --service web --port 8080 --private "
check "form: turning updates off" is "$(form "${DOWN}${DOWN}${LEFT}
" gitapp)" "gitapp --service web --port 8080 --private --no-watch "
pset gitapp watch no
check "form: a local source shows why it has no updates" sh -c "printf '\n' | sh -c '. \"\$PS_ROOT/lib/common.sh\"; . \"\$PS_ROOT/lib/service/load.sh\"
    release_compose() { cat \"\$T/shop.json\"; }; link_form shop' 2>&1 | grep -q 'local source: push new revisions with sync'"
check "link: --watch 2 exits 2" rc_is 2 svc svc_link gitapp --watch 2 --private
check "link: --watch on a local source exits 3" rc_is 3 svc svc_link shop --watch 10 --private
check "link: --watch and --no-watch together exit 2" rc_is 2 svc svc_link gitapp --watch 10 --no-watch --private
cp "$ROUTES" "$T/routes.before"; svc svc_link gitapp --watch 2 --private >/dev/null 2>&1; svc svc_link shop --watch 10 --private >/dev/null 2>&1
check "link: a refused watch leaves the routes untouched" cmp -s "$ROUTES" "$T/routes.before"

# --- service up: what each step receives ---
up() { sh -c '. "$PS_ROOT/lib/common.sh"; . "$PS_ROOT/lib/service/load.sh"; is_tty() { return 1; }
    svc_sync()   { echo "sync $*";   _p=$(name_from_source "$1"); }
    svc_deploy() { echo "deploy $*"; }
    svc_link()   { echo "link $*"; }
    svc_watch()  { echo "watch $*"; }; svc_unwatch() { echo "unwatch $*"; }
    svc_up "$@"' up "$@" 2>&1 | sed 's/\x1b\[[0-9;]*m//g'; }
check "up: options reach the step they belong to" is "$(up https://example.org/your-app.git box.tail1234.ts.net --branch main --with redis --path /x --strip-prefix --public)" "sync https://example.org/your-app.git --branch main
deploy your-app --with redis
link your-app box.tail1234.ts.net --path /x --strip-prefix --public"
check "up: --force goes to every step" is "$(up shop --force --private | cut -d' ' -f1,3- | tr '\n' ';')" "sync --force;deploy --force;link --private --force;"
check "up: without link options, existing links are kept" is "$(up blog | tail -n 1)" ":: blog keeps its links: box.tail1234.ts.net/ "
check "up: without link options or a terminal, the next step is printed" is "$(up shop | tail -n 1)" ":: next: pocket-server service link shop"
check "up: a bad Funnel port is refused before anything runs" is "$(up shop --funnel-port 9000 --public | grep -c '^sync')" 0
check "up: --watch is the last step, in minutes" is "$(up https://example.org/your-user/gitapp.git --private --watch 15 | tail -n 1)" "watch gitapp --interval 15m"
check "up: --watch below the scheduler's period stops before sync" is "$(up gitapp --watch 2 | grep -c '^sync')" 0
check "up: --watch on a local directory stops before sync" is "$(up "$T/app" --watch 15 | grep -c '^sync')" 0
pset gitapp watch yes
check "up: --no-watch turns a watched project off" is "$(up gitapp --no-watch | tail -n 1)" "unwatch gitapp"
pset gitapp watch no
check "up: a step that fails stops the rest" is "$(sh -c '. "$PS_ROOT/lib/common.sh"; . "$PS_ROOT/lib/service/load.sh"
    svc_sync() { exit 4; }; svc_deploy() { echo deployed; }; svc_up shop' 2>&1; echo "rc=$?")" "rc=4"


# --- link --replace (gateway and provider stubbed) ---
kv_set "$SVC_CONF" ingress traefik
lk() { sh -c '. "$PS_ROOT/lib/common.sh"; . "$PS_ROOT/lib/service/load.sh"; is_tty() { return 1; }
    release_compose() { cat "$T/shop.json"; }; routes_apply() { [ -z "${LK_FAIL:-}" ]; }; route_probe() { :; }
    exposure_prepare() { :; }; exposure_publish() { echo "publish $2 $3" >> "$T/expo"; }
    exposure_unpublish() { echo "unpublish $2 $3" >> "$T/expo"; }
    trap st_unlock_all EXIT; svc_link "$@"' lk "$@" >/dev/null 2>&1; }
cat > "$ROUTES" <<'EOR'
box.tail1234.ts.net / blog web 80 public keep 20000 443
* / shop web 8080 private keep 20001 443
* / shop web 8080 local keep 20001 443
pub.example.org /x shop web 8080 public keep 20001 443
EOR
cp "$ROUTES" "$T/r0"
check "replace: a link named in several visibilities exits 2" rc_is 2 lk shop --path /app --private --replace '*/'
check "replace: a link that does not exist exits 2" rc_is 2 lk shop --local --replace '*/nope@local'
check "replace: refused links leave the routes untouched" cmp -s "$ROUTES" "$T/r0"
lk shop --service web --path /app --private --replace '*/@private'
check "replace: the new link takes the old one's place, nothing else changes" is "$(sed -n 2p "$ROUTES"; wc -l < "$ROUTES" | tr -d ' ')" "* /app shop web 8080 private keep 20001 443
4"
: > "$T/expo"; lk shop pub2.example.org --service web --path /x --public --replace pub.example.org/x
check "replace: a public name with no route left leaves the provider" is "$(grep -c '^pub' "$ROUTES"; cat "$T/expo")" "1
publish pub2.example.org 443
unpublish pub.example.org 443"
cp "$ROUTES" "$T/r1"; LK_FAIL=1 lk shop --service web --path /b --local --replace '*/@local'
check "replace: when the gateway fails, both changes are undone" cmp -s "$ROUTES" "$T/r1"

done_tests
