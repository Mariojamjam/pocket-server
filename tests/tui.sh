#!/bin/sh
# tests/tui.sh - the dashboard's data, keys, actions and frames, without a terminal.
# The overview runs against a fake docker that always fails. Frames are checked as
# bytes: the locale is C (ASCII glyphs, one byte per column) and the size is the default
# 24x80, which stty reports when there is no terminal.
#   sh tests/tui.sh
set -u
. "$(dirname -- "$0")/helpers.sh"
. "$ROOT/lib/common.sh"
. "$ROOT/lib/service/load.sh"
LC_ALL=C; export LC_ALL
TUI_ESC=$(printf '\033')
TUI_DIR=$T/tui; mkdir -p "$TUI_DIR"; export TUI_DIR

# tuirun CODE - run CODE in a shell with every service library loaded (the TUI's own
# functions and the overview), so each check sees the same code the command runs
tuirun() { sh -c '. "$PS_ROOT/lib/common.sh"; . "$PS_ROOT/lib/service/load.sh"; eval "$1"' sh "$1"; }

# docker never answers: the overview must still be valid JSON with the host marked down
fake docker 'exit 1'
mkdir -p "$T/app"
svc project_create shop local "$T/app" none "" >/dev/null 2>&1
svc project_create blog local "$T/app" none "" >/dev/null 2>&1
printf '%s\n' "box.example.ts.net / shop web 80 public keep 20000 443" > "$ROUTES"

# overview: valid JSON, the project and its route, no state written
before=$(find "$SVC_PROJECTS" -type f -exec cksum {} + | sort)
ov=$(svc svc_overview)
check "overview: valid JSON" sh -c "printf '%s' \"\$1\" | jq -e . >/dev/null" _ "$ov"
check "overview: the project and its route" sh -c "printf '%s' \"\$1\" | jq -e '.projects[] | select(.name == \"shop\") | .routes[0].port == 80' >/dev/null" _ "$ov"
check "overview: docker reported down" sh -c "printf '%s' \"\$1\" | jq -e '.host.docker == \"down\"' >/dev/null" _ "$ov"
check "overview: writes no state" is "$before" "$(find "$SVC_PROJECTS" -type f -exec cksum {} + | sort)"

# keys: arrows, escape, enter and typed characters
key() { tuirun "tui_key_from_bytes '$1'; printf '%s' \"\$KEY\""; }
check "keys: up arrow" is "$(key '27 91 65')" up
check "keys: left arrow"  is "$(key '27 91 68')" left
check "keys: right arrow" is "$(key '27 91 67')" right
check "keys: escape"   is "$(key '27')" esc
# project view: right and left change tab; left on Overview goes back to the list
dnav() { tuirun "TUI_MODE=detail; TUI_TAB=$1; TUI_SEL=0; TUI_N=2; KEY=$2; tui_detail_key; printf %s \"\$TUI_MODE:\$TUI_TAB\""; }
check "project view: right goes to the next tab" is "$(dnav 1 right)" "detail:2"
check "project view: right stops at Routes" is "$(dnav 5 right)" "detail:5"
check "project view: left goes to the previous tab" is "$(dnav 3 left)" "detail:2"
check "project view: left on Overview goes back to the list" is "$(dnav 1 left)" "list:1"
check "keys: enter"    is "$(key '13')" enter
check "keys: typed k"  is "$(key '107')" k

# the state the list is drawn from: a running project and a stopped one
cat > "$TUI_DIR/list" <<'EOF_LIST'
H|ok|4096|81
I|pocket-infrastructure-traefik-1|running
P|shop|running|healthy|idle|idle|release-002|yes|5m|pocket-shop|1
P|blog|stopped|stopped|idle|idle|release-001|no|5m|pocket-blog|0
EOF_LIST

# actions: the CLI words, chosen from the state of the row
argv() { tuirun "tui_argv '$1' '$2' '${3:-}'"; }
check "actions: stop a running project"     is "$(argv s shop)" "service stop shop"
check "actions: start a stopped project"    is "$(argv s blog)" "service start blog"
check "actions: unwatch a watched one"      is "$(argv w shop)" "service unwatch shop"
check "actions: watch an unwatched one"     is "$(argv w blog)" "service watch blog"
check "actions: purge with the typed flags" is "$(argv P blog)" "service remove blog --purge-data --yes"
check "actions: rollback names the release" is "$(argv R shop release-001)" "service rollback shop --release release-001"

# operations: one at a time; a finished child's exit code becomes a message
out=$(tuirun "TUI_JOB=1; tui_act r shop; printf '%s' \"\$TUI_MSG\"")
check "operations: a second one is refused while one runs" has "$out" "busy"
printf '%s\n' "service restart shop" > "$TUI_DIR/job.label"
printf 'pocket-server: restart shop\n' > "$TUI_DIR/job.out"
printf '5\n' > "$TUI_DIR/job.rc"
out=$(tuirun "TUI_JOB=999999; tui_job_poll; printf '%s' \"\$TUI_MSG\"")
check "operations: exit 5 reads as busy" has "$out" "busy: another operation holds it"

# a real child: the stand-in pocket-server records its words and exits 5; the TUI reads 5
mkdir -p "$T/fakeroot"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "%s/argv"\nexit 5\n' "$T" > "$T/fakeroot/pocket-server"
chmod +x "$T/fakeroot/pocket-server"
tuirun "PS_ROOT='$T/fakeroot'; tui_act r shop; i=0; while [ ! -f '$TUI_DIR/job.rc' ] && [ \$i -lt 50 ]; do sleep 0.1; i=\$((i + 1)); done; tui_job_poll; printf '%s' \"\$TUI_MSG\"" > "$T/child.out"
check "operations: the child gets the verb and the name" is "$(cat "$T/argv")" "service restart shop"
check "operations: the child's exit code reaches the message" has "$(cat "$T/child.out")" "busy: another operation holds it"

# confirmations: anything but y cancels; a typed name must match exactly
out=$(tuirun "TUI_MODE=confirm; TUI_PEND='u|shop|'; TUI_BACK=list; KEY=n; tui_confirm_key; printf '%s|%s' \"\$TUI_MODE\" \"\$TUI_MSG\"")
check "confirm: n cancels and returns to the list" is "$out" "list|cancelled"
out=$(tuirun "TUI_MODE=typed; TUI_PEND='X|shop|'; TUI_BACK=list; TUI_TYPED=sho; KEY=enter; tui_typed_key; printf '%s|%s|%s' \"\$TUI_MODE\" \"\$TUI_MSG\" \"\$TUI_JOB\"")
check "confirm: a short name removes nothing" has "$out" "name did not match"

# stats: CPU and memory of every container of a compose project are summed (GiB and MiB)
cat > "$TUI_DIR/ps.t" <<'EOF_PS'
pocket-shop-web-1|pocket-shop
pocket-shop-db-1|pocket-shop
pocket-blog-web-1|pocket-blog
EOF_PS
cat > "$TUI_DIR/raw.t" <<'EOF_RAW'
pocket-shop-web-1|3.10%|212.5MiB / 1GiB
pocket-shop-db-1|0.50%|1.2GiB / 2GiB
EOF_RAW
tuirun "tui_stats_once"
check "stats: shop is 3.6% and 1441 MiB, blog has none" is "$(cat "$TUI_DIR/stats")" "pocket-shop|3.6|1441"

# frames: no line wider than the terminal, metrics in the row, no colour under NO_COLOR
draw() { tuirun "TUI_MODE=list; TUI_SEL=0; TUI_TOP=0; TUI_MSG=ready; TUI_HOST_DOCKER=ok
    TUI_INFRA_UP=1; TUI_INFRA_TOTAL=1; TUI_STATS_NL=\"\$TUI_NL\$(cat '$TUI_DIR/stats')\"
    TUI_N=2; tui_draw"; }
frame=$(draw)
plain=$(printf '%s' "$frame" | sed "s/$TUI_ESC\[[0-9;?]*[A-Za-z]//g")
check "frame: shows both projects" sh -c "printf '%s' \"\$1\" | grep -q 'shop' && printf '%s' \"\$1\" | grep -q 'blog'" _ "$plain"
check "frame: no line wider than 80 columns" sh -c "printf '%s\n' \"\$1\" | awk 'length > 80 { bad = 1 } END { exit bad }'" _ "$plain"
check "frame: the metrics appear in the row" sh -c "printf '%s' \"\$1\" | grep -q '3.6%'" _ "$plain"
check "frame: is drawn, not empty" sh -c "[ \"\$(printf '%s' \"\$1\" | wc -l)\" -ge 6 ]" _ "$plain"
check "frame: fits the 24-row terminal" sh -c "[ \"\$(printf '%s' \"\$1\" | wc -l)\" -le 23 ]" _ "$plain"
check "frame: NO_COLOR leaves no colour codes" sh -c "! printf '%s' \"\$1\" | grep -q \"$TUI_ESC\[3\"" _ "$(export NO_COLOR=1; draw)"

# detail: the overview tab names the project's fields; history lists the newest first
# tui_job_poll above refreshed the list from the overview: put the fixture back
cat > "$TUI_DIR/list" <<'EOF_LIST'
H|ok|4096|81
I|pocket-infrastructure-traefik-1|running
P|shop|running|healthy|idle|idle|release-002|yes|5m|pocket-shop|1
P|blog|stopped|stopped|idle|idle|release-001|no|5m|pocket-blog|0
EOF_LIST
printf '%s\n' "$ov" > "$TUI_DIR/overview.json"
dframe=$(tuirun "TUI_MODE=detail; TUI_TAB=1; TUI_SEL=0; TUI_MSG=ready; TUI_HOST_DOCKER=ok; TUI_N=2; tui_draw")
dplain=$(printf '%s' "$dframe" | sed "s/$TUI_ESC\[[0-9;?]*[A-Za-z]//g")
check "detail: the overview tab shows the owner and the compose project" sh -c "printf '%s' \"\$1\" | grep -q 'compose project' && printf '%s' \"\$1\" | grep -q 'pocket-shop'" _ "$dplain"
printf '2026-01-01T00:00:00Z\ttester\tregister\tok\tfirst\n2026-01-02T00:00:00Z\ttester\tdeploy\tok\tsecond\n' > "$(project_dir shop)/history"
hist=$(tuirun "tui_history shop | head -1")
check "detail: history is newest first" has "$hist" "deploy"

# many projects: the table scrolls, the last visible row says how many are hidden, and the
# frame still fits 80x24
{ printf 'H|ok|4096|81\n'; i=1; while [ "$i" -le 30 ]; do printf 'P|app%02d|running|healthy|idle|manual|release-001|no|5m|pocket-app%02d|1\n' "$i" "$i"; i=$((i + 1)); done; } > "$TUI_DIR/list"
many=$(tuirun "TUI_MODE=list; TUI_SEL=20; TUI_TOP=0; TUI_MSG=ready; TUI_HOST_DOCKER=ok; TUI_N=30; TUI_STATS_NL=; tui_draw")
manyplain=$(printf '%s' "$many" | sed "s/$TUI_ESC\[[0-9;?]*[A-Za-z]//g")
widest=$(printf '%s\n' "$manyplain" | awk '{ if (length > m) m = length } END { print m + 0 }')
rows=$(printf '%s' "$manyplain" | wc -l | tr -d ' ')   # newlines: the last row has none
check "frame: many projects stay within 80 columns" [ "$widest" -le 80 ]
check "frame: many projects stay within 24 rows" [ "$rows" -le 23 ]
check "frame: the cursor scrolls into view" has "$manyplain" "> app21"
check "frame: the page number is shown" has "$manyplain" "page 2/2"
# arrows: right moves to the next page, left back; the cursor stays on the same row offset
nav() { tuirun "TUI_MODE=list; TUI_SEL=$1; TUI_N=30; TUI_BH=17; tui_rows_fit; KEY=$2; tui_list_key; printf %s \"\$TUI_SEL\""; }
check "paging: right goes to the next page, keeping the row" is "$(nav 3 right)" 20
check "paging: left goes back, keeping the row" is "$(nav 20 left)" 3
check "paging: right on the last page stays" is "$(nav 25 right)" 25


# project view and help: no line wider than 80 columns either
for view in detail help; do
    vt=$(tuirun "TUI_MODE=$view; TUI_TAB=2; TUI_SEL=0; TUI_MSG=ready; TUI_HOST_DOCKER=ok; TUI_N=2; tui_draw" | sed "s/$TUI_ESC\[[0-9;?]*[A-Za-z]//g")
    check "frame: the $view view stays within 80 columns" sh -c "printf '%s\n' \"\$1\" | awk 'length > 80 { bad = 1 } END { exit bad }'" _ "$vt"
done

# colour: the frame uses only the eight basic colours and the attributes it needs
colored=$(TUI_STYLED_W= tuirun "TUI_MODE=list; TUI_SEL=0; TUI_TOP=0; TUI_MSG=ready; TUI_HOST_DOCKER=ok; TUI_N=2; TUI_STATS_NL=; tui_draw")
check "colour: no bright or 256-colour codes" sh -c "! printf '%s' \"\$1\" | grep -q '\[9[0-7]m\|\[38;5'" _ "$colored"
check "colour: the accent is dark red, healthy is cyan" sh -c "printf '%s' \"\$1\" | grep -q '\[31m' && printf '%s' \"\$1\" | grep -q '\[36m'" _ "$colored"

# routes: a table with a header; a long address continues on the next line, never cut
cat > "$TUI_DIR/overview.json" <<'EOF_OV'
{"projects":[{"name":"forge","routes":[
 {"host":"*","path":"/","service":"web","port":8080,"visibility":"private"},
 {"host":"box.example-tailnet.ts.net","path":"/forge-benchmarks/with/a/long/path","service":"web","port":8080,"visibility":"public"}]}]}
EOF_OV
routes=$(tuirun "TUI_TAB=5; tui_body_for_tab forge")
check "routes: the table has a header" has "$routes" "ACCESS   SERVICE       PORT  ADDRESS"
check "routes: a route for any host says so" has "$routes" "private  web           8080  /  (any host)"
check "routes: a long address is complete across two lines" sh -c "printf '%s\n' \"\$1\" | sed 's/^ \{29\}//' | tr -d '\n' | grep -q 'ADDRESS.*box.example-tailnet.ts.net/forge-benchmarks/with/a/long/path'" _ "$routes"
check "routes: no line passes 76 columns" sh -c "printf '%s\n' \"\$1\" | awk 'length > 76 { bad = 1 } END { exit bad }'" _ "$routes"

# 80 columns with large real values: nothing wraps, names and intervals are not cut
printf 'H|down|202914|100\nP|forge-benchmarks|running|healthy|idle|failing|release-005|yes|15m|pocket-forge-benchmarks|2\n' > "$TUI_DIR/list"
wide=$(tuirun "TUI_MODE=list; TUI_SEL=0; TUI_MSG=ready; TUI_HOST_DOCKER=down; TUI_HOST_FREE=202914; TUI_HOST_BATTERY=100; TUI_INFRA_UP=10; TUI_INFRA_TOTAL=10; TUI_N=1; tui_draw" | sed "s/$TUI_ESC\[[0-9;?]*[A-Za-z]//g")
check "frame: large host values stay within 80 columns" sh -c "printf '%s\n' \"\$1\" | awk 'length > 80 { bad = 1 } END { exit bad }'" _ "$wide"
check "frame: a 16-character name is not cut" has "$wide" "forge-benchmarks "
check "frame: a two-digit interval is not cut" has "$wide" "every 15m"

done_tests
