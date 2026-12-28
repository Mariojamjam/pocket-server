#!/bin/sh
# tui.sh - `service tui`: a full-screen dashboard over the projects on this device.
# It reads `service overview` (read-only), shows the projects with their logs, history,
# releases and routes, and runs operations as `pocket-server service VERB` child
# processes, so locks, ownership, history and exit codes stay where they already are.
# One operation runs at a time. Needs a terminal and jq. POSIX sh.
#
# Layout (80x16 minimum): list = title, rule, table header, rows, footer (4 lines);
# detail = title, rule, tabs, rule, body, footer. See docs/modules/services/dashboard.md.

TUI_ESC=$(printf '\033')
TUI_JQ_LIST='
  def d: if . == null or . == "" then "-" else . end;
  (.host | ["H", .docker, (.freeMb // ""), (.battery // "")] | join("|")),
  (.infrastructure[] | ["I", .name, .state] | join("|")),
  (.projects[] | ["P", .name, (.desired|d), (.runtime|d), (.operation|d), (.update|d),
     (.release|d), (.watch|d), (.interval|d), .compose, (.routes | length | tostring)] | join("|"))'
TUI_JQ_DETAIL='
  def d: if . == null or . == "" then "-" else . end;
  .projects[] | select(.name == $n) | [
    ["project", (.name|d)], ["owner", (.owner|d)], ["source", (.source|d)],
    ["compose project", (.compose|d)], ["desired", (.desired|d)], ["runtime", (.runtime|d)],
    ["operation", (.operation|d)],
    ["updates", (if .watch == "yes" then "every " + (.interval|d) else "manual" end)],
    ["remote revision", (.revisions.remote|d)], ["synced revision", (.revisions.synced|d)],
    ["active revision", (.revisions.active|d)], ["active release", (.release|d)],
    ["previous release", (.previousRelease|d)]
  ] | .[] | join("|")'

# --- state: the cursor, the open view and the last operation -----------------
TUI_MODE=list; TUI_BACK=list; TUI_SEL=0; TUI_TOP=0; TUI_TAB=1; TUI_REL=0; TUI_N=0
TUI_MSG=ready; TUI_JOB=; TUI_JOB_PROJECT=; TUI_PEND=; TUI_TYPED=; TUI_LAST=0; TUI_LOGS_AT=0
TUI_QUIT=0; TUI_STATS_NL=; TUI_STYLED_W=0

# --- terminal -----------------------------------------------------------------

tui_size() {
    # shellcheck disable=SC2046
    set -- $(stty size 2>/dev/null)
    TUI_H=${1:-24}; TUI_W=${2:-80}
}

tui_start() {
    mkdir -p "$SVC_RUN" || exit 1
    TUI_DIR=$(mktemp -d "$SVC_RUN/tui.XXXXXX") || exit 1
    TUI_STTY=$(stty -g 2>/dev/null)
    stty -icanon -echo min 0 time 20 2>/dev/null          # a read returns after 2 s
    printf '\033[?1049h\033[?25l\033[?7l\033[2J'
    TUI_ACTIVE=1
    trap 'tui_stop' EXIT
    trap 'tui_stop; exit 130' INT TERM HUP
    tui_stats_start
}

# tui_stop - give the terminal back (once; the EXIT trap and the normal end both call it)
tui_stop() {
    [ "${TUI_ACTIVE:-0}" = 1 ] || return 0
    TUI_ACTIVE=0
    trap - EXIT INT TERM HUP
    [ -z "${TUI_STATS_PID:-}" ] || kill "$TUI_STATS_PID" 2>/dev/null
    printf '\033[?7h\033[?25h\033[?1049l'
    [ -z "${TUI_STTY:-}" ] || stty "$TUI_STTY" 2>/dev/null
    st_unlock_all 2>/dev/null
    if [ -n "$TUI_JOB" ]; then
        printf 'pocket-server: %s is still running in the background\n' "$(cat "$TUI_DIR/job.label" 2>/dev/null)"
    elif [ -n "${TUI_DIR:-}" ]; then
        rm -rf "$TUI_DIR"
    fi
}

# tui_key - wait up to 2 s for input; sets KEY (up down left right enter esc tab bs
# none tick eof, or the typed character). No input in 2 s is a tick, not an error.
tui_key() {
    [ -t 0 ] || { KEY=eof; return; }
    _kb=$(dd bs=8 count=1 2>/dev/null | od -An -tu1)
    if [ -z "$_kb" ]; then KEY=tick; return; fi
    tui_key_from_bytes "$_kb"
}

# tui_key_from_bytes "BYTES..." - the key named by the first decimal byte values
tui_key_from_bytes() {
    set -- $1
    case "$1" in
        27) case "${2:-}" in
                91|79) case "${3:-}" in
                           65) KEY=up ;; 66) KEY=down ;; 67) KEY=right ;; 68) KEY=left ;;
                           *) KEY=none ;;
                       esac ;;
                *) KEY=esc ;;
            esac ;;
        10|13) KEY=enter ;;
        9) KEY=tab ;;
        8|127) KEY=bs ;;
        *) KEY=$(printf "\\$(printf '%03o' "$1")") ;;
    esac
}

# --- data ---------------------------------------------------------------------

# tui_refresh - read the device state; keeps the last good list when the read fails
tui_refresh() {
    TUI_LAST=$(date +%s)
    if ( svc_overview ) > "$TUI_DIR/overview.json" 2>/dev/null \
        && jq -r "$TUI_JQ_LIST" "$TUI_DIR/overview.json" > "$TUI_DIR/list.t" 2>/dev/null; then
        mv "$TUI_DIR/list.t" "$TUI_DIR/list"
    else
        TUI_MSG="could not read the device state (showing the last one)"
    fi
    tui_summary
}

# tui_summary - host and gateway figures, project count, cursor kept in range
tui_summary() {
    TUI_HOST_DOCKER=down; TUI_HOST_FREE=; TUI_HOST_BATTERY=; TUI_INFRA_UP=0; TUI_INFRA_TOTAL=0; TUI_N=0
    [ -f "$TUI_DIR/list" ] || return 0
    while IFS='|' read -r _k _a _b _c; do
        case "$_k" in
            H) TUI_HOST_DOCKER=$_a; TUI_HOST_FREE=$_b; TUI_HOST_BATTERY=$_c ;;
            I) TUI_INFRA_TOTAL=$((TUI_INFRA_TOTAL + 1))
               [ "$_b" = running ] && TUI_INFRA_UP=$((TUI_INFRA_UP + 1)) ;;
            P) TUI_N=$((TUI_N + 1)) ;;
        esac
    done < "$TUI_DIR/list"
    [ "$TUI_SEL" -lt "$TUI_N" ] || TUI_SEL=$((TUI_N - 1))
    [ "$TUI_SEL" -ge 0 ] || TUI_SEL=0
}

# tui_name_at INDEX - the project name in row INDEX of the list
tui_name_at() {
    awk -F'|' -v i="$1" 'BEGIN { n = 0 } $1 == "P" { if (n == i) { print $2; exit } n++ }' "$TUI_DIR/list" 2>/dev/null
}

# tui_field NAME COLUMN - one column of a project's row (3 desired, 4 runtime, 8 watch)
tui_field() {
    awk -F'|' -v p="$1" -v f="$2" '$1 == "P" && $2 == p { print $f; exit }' "$TUI_DIR/list" 2>/dev/null
}

# tui_stats_once - sums CPU and memory per compose project from the two captures in
# $TUI_DIR (ps.t: name|compose project, raw.t: name|cpu%|"used / limit") into stats
tui_stats_once() {
    awk -F'|' -v ps="$TUI_DIR/ps.t" '
        function mib(s,   u, n) {
            u = s; sub(/^[0-9.]+/, "", u); n = s + 0
            if (u == "GiB" || u == "GB") return n * 1024
            if (u == "MiB" || u == "MB") return n
            if (u == "KiB" || u == "kB" || u == "KB") return n / 1024
            return n / 1048576
        }
        FILENAME == ps { proj[$1] = $2; next }
        ($1 in proj) { c = $2; sub(/%/, "", c); split($3, m, " / ")
            cpu[proj[$1]] += c; mem[proj[$1]] += mib(m[1]) }
        END { for (p in cpu) printf "%s|%.1f|%.0f\n", p, cpu[p], mem[p] }' \
        "$TUI_DIR/ps.t" "$TUI_DIR/raw.t" > "$TUI_DIR/stats.t" 2>/dev/null
    mv "$TUI_DIR/stats.t" "$TUI_DIR/stats" 2>/dev/null
}

# tui_stats_start - a background loop that refreshes the stats every 10 s
tui_stats_start() {
    (
        trap 'exit 0' TERM INT HUP
        while :; do
            docker ps --no-trunc --format '{{.Names}}|{{.Label "com.docker.compose.project"}}' \
                2>/dev/null > "$TUI_DIR/ps.t"
            docker stats --no-stream --format '{{.Name}}|{{.CPUPerc}}|{{.MemUsage}}' \
                2>/dev/null > "$TUI_DIR/raw.t"
            tui_stats_once
            sleep 10
        done
    ) </dev/null >/dev/null 2>&1 &
    TUI_STATS_PID=$!
}

# tui_logs_refresh - the last lines of the selected project's logs (a snapshot)
tui_logs_refresh() {
    TUI_LOGS_AT=$(date +%s)
    _ln=$(tui_name_at "$TUI_SEL")
    [ -n "$_ln" ] || return 0
    ( svc_logs "$_ln" ) </dev/null 2>&1 | tr -d "$TUI_ESC" > "$TUI_DIR/logs.t"
    mv "$TUI_DIR/logs.t" "$TUI_DIR/logs"
}

# tui_releases PROJECT - one line per release, newest first, the cursor marked with >
tui_releases() {
    _cur=$(sget "$1" active_release)
    _ri=0
    for _rid in $(ls -1 "$(project_dir "$1")/releases" 2>/dev/null | sort -r); do
        _rm=$(release_dir "$1" "$_rid")/manifest
        _pre=' '; [ "$_ri" -ne "$TUI_REL" ] || _pre='>'
        _mk=; [ "$_rid" != "$_cur" ] || _mk=active
        printf '%s %-12.12s %-12.12s %-20.20s %-12.12s %s\n' "$_pre" "$_rid" \
            "$(kv_get "$_rm" revision | cut -c1-12)" "$(kv_get "$_rm" created)" \
            "$(kv_get "$_rm" status)" "$_mk"
        _ri=$((_ri + 1))
    done
}

tui_release_count() { ls -1 "$(project_dir "$1")/releases" 2>/dev/null | wc -l | tr -d ' '; }

# tui_release_at PROJECT INDEX - the release id at the cursor
tui_release_at() {
    ls -1 "$(project_dir "$1")/releases" 2>/dev/null | sort -r | sed -n "$(( $2 + 1 ))p"
}

# tui_history PROJECT - newest first, the last 200 operations
tui_history() {
    _hf=$(project_dir "$1")/history
    [ -f "$_hf" ] || return 0
    tail -n 200 "$_hf" | awk -F'\t' '{ a[++n] = $0 } END {
        for (i = n; i > 0; i--) { split(a[i], f, "\t")
            printf "%-20.20s %-8.8s %-12.12s %-6.6s %.26s\n", f[1], f[2], f[3], f[4], f[5] } }'
}

# tui_body_for_tab PROJECT - the text of the open tab, every line within 76 columns
# tui_routes_table - "host|path|service|port|visibility" lines as a table. The address is
# the last column and continues on the next line when it is long, so it is never cut.
tui_routes_table() {
    awk -F'|' '
        NR == 1 { printf "%-8s %-12s %5s  %s\n", "ACCESS", "SERVICE", "PORT", "ADDRESS" }
        {
            addr = ($1 == "*") ? $2 "  (any host)" : $1 $2
            printf "%-8.8s %-12.12s %5s  %s\n", $5, $3, $4, substr(addr, 1, 47)
            for (i = 48; i <= length(addr); i += 47) printf "%29s%s\n", "", substr(addr, i, 47)
        }'
}

tui_body_for_tab() {
    case "$TUI_TAB" in
        1) jq -r --arg n "$1" "$TUI_JQ_DETAIL" "$TUI_DIR/overview.json" 2>/dev/null |
               awk -F'|' '{ printf "%-16.16s %.59s\n", $1, $2 }' ;;
        2) tui_releases "$1" ;;
        3) tui_history "$1" ;;
        4) tail -n "$TUI_BH" "$TUI_DIR/logs" 2>/dev/null | cut -c1-76 ;;
        5) jq -r --arg n "$1" '.projects[] | select(.name == $n) | .routes[] |
               [.host, .path, .service, (.port | tostring), .visibility] | join("|")' \
               "$TUI_DIR/overview.json" 2>/dev/null | tui_routes_table ;;
    esac
}

# --- actions --------------------------------------------------------------------

# tui_argv KEY NAME ARG - the CLI words for an action (empty when it has none)
tui_argv() {
    case "$1" in
        s) if [ "$(tui_field "$2" 3)" = stopped ]; then echo "service start $2"; else echo "service stop $2"; fi ;;
        r) echo "service restart $2" ;;
        u) echo "service update $2" ;;
        c) echo "service check $2" ;;
        w) if [ "$(tui_field "$2" 8)" = yes ]; then echo "service unwatch $2"; else echo "service watch $2"; fi ;;
        x) echo "service remove $2" ;;
        P) echo "service remove $2 --purge-data --yes" ;;
        R) echo "service rollback $2 --release $3" ;;
    esac
}

# tui_request KEY NAME [ARG] - run an action, or ask first for the ones that change much
tui_request() {
    _k=$1; _n=$2; _a=${3:-}
    [ -n "$_n" ] || return 0
    case "$_k" in
        u) TUI_MSG="update $_n now? [y/N]"; tui_ask "u|$_n|" ;;
        x) TUI_MSG="remove $_n (data is kept)? [y/N]"; tui_ask "x|$_n|" ;;
        R) [ -n "$_a" ] || { TUI_MSG="no release at the cursor"; return 0; }
           TUI_MSG="roll $_n back to $_a? [y/N]"; tui_ask "R|$_n|$_a" ;;
        P) TUI_MSG="type the name of $_n to remove it and its data"
           TUI_PEND="P|$_n|"; TUI_TYPED=; TUI_BACK=$TUI_MODE; TUI_MODE=typed ;;
        *) tui_act "$_k" "$_n" ;;
    esac
}

# tui_ask PENDING - wait for y; any other key cancels
tui_ask() { TUI_PEND=$1; TUI_BACK=$TUI_MODE; TUI_MODE=confirm; }

# tui_act KEY NAME [ARG] - start the operation as a child process (one at a time)
tui_act() {
    _argv=$(tui_argv "$1" "$2" "${3:-}")
    [ -n "$_argv" ] || return 0
    if [ -n "$TUI_JOB" ]; then
        TUI_MSG="busy: $(cat "$TUI_DIR/job.label" 2>/dev/null) is still running"; return 0
    fi
    rm -f "$TUI_DIR/job.rc" "$TUI_DIR/job.out"
    printf '%s\n' "$_argv" > "$TUI_DIR/job.label"
    ( "$PS_ROOT/pocket-server" $_argv </dev/null > "$TUI_DIR/job.out" 2>&1
      printf '%s\n' "$?" > "$TUI_DIR/job.rc" ) &
    TUI_JOB=$!
    TUI_JOB_PROJECT=$2
    TUI_MSG="running: $_argv"
}

# tui_job_poll - when the child has finished, report its result and refresh
tui_job_poll() {
    [ -n "$TUI_JOB" ] && [ -f "$TUI_DIR/job.rc" ] || return 0
    wait "$TUI_JOB" 2>/dev/null
    _rc=$(cat "$TUI_DIR/job.rc" 2>/dev/null)
    case "$_rc" in
        0) _res=done ;;
        5) _res="busy: another operation holds it" ;;
        4) _res="authentication required" ;;
        6) _res="rejected by validation" ;;
        *) _res="failed (exit $_rc)" ;;
    esac
    _last=$(tail -n 1 "$TUI_DIR/job.out" 2>/dev/null | sed "s/$TUI_ESC\[[0-9;]*m//g; s/^:: //" | cut -c1-40)
    TUI_MSG="$(cat "$TUI_DIR/job.label"): $_res${_last:+ - $_last}"
    TUI_JOB=; TUI_JOB_PROJECT=
    tui_refresh
}

# --- keys -----------------------------------------------------------------------

tui_on_key() {
    case "$TUI_MODE" in
        confirm) tui_confirm_key ;;
        typed)   tui_typed_key ;;
        help)    TUI_MODE=$TUI_BACK ;;
        detail)  tui_detail_key ;;
        *)       tui_list_key ;;
    esac
}

# tui_pend_split - sets _pk _pn _pa from TUI_PEND
tui_pend_split() {
    _pk=${TUI_PEND%%|*}; _rest=${TUI_PEND#*|}
    _pn=${_rest%%|*}; _pa=${_rest#*|}
}

tui_confirm_key() {
    case "$KEY" in
        y|Y) tui_pend_split; TUI_MODE=$TUI_BACK; tui_act "$_pk" "$_pn" "$_pa" ;;
        eof) TUI_QUIT=1 ;;
        *) TUI_MSG=cancelled; TUI_MODE=$TUI_BACK ;;
    esac
}

tui_typed_key() {
    case "$KEY" in
        enter)
            tui_pend_split
            if [ "$TUI_TYPED" = "$_pn" ]; then TUI_MODE=$TUI_BACK; tui_act "$_pk" "$_pn"
            else TUI_MSG="name did not match: nothing removed"; TUI_MODE=$TUI_BACK
            fi ;;
        esc) TUI_MSG=cancelled; TUI_MODE=$TUI_BACK ;;
        bs) TUI_TYPED=${TUI_TYPED%?} ;;
        eof) TUI_QUIT=1 ;;
        up|down|left|right|tab|none|tick) ;;
        *) TUI_TYPED="$TUI_TYPED$KEY" ;;
    esac
}

tui_list_key() {
    case "$KEY" in
        up|k) [ "$TUI_SEL" -le 0 ] || TUI_SEL=$((TUI_SEL - 1)) ;;
        down|j) [ "$TUI_SEL" -ge $((TUI_N - 1)) ] || TUI_SEL=$((TUI_SEL + 1)) ;;
        left) _pg=$((TUI_SEL / TUI_ROWS))
              [ "$_pg" -le 0 ] || TUI_SEL=$(( (_pg - 1) * TUI_ROWS + TUI_SEL % TUI_ROWS )) ;;
        right) _pg=$((TUI_SEL / TUI_ROWS))
               if [ $((_pg + 1)) -lt "$TUI_PAGES" ]; then
                   _ns=$(( (_pg + 1) * TUI_ROWS + TUI_SEL % TUI_ROWS ))
                   [ "$_ns" -le $((TUI_N - 1)) ] || _ns=$((TUI_N - 1))
                   TUI_SEL=$_ns
               fi ;;
        enter) TUI_MODE=detail; TUI_TAB=1; TUI_REL=0; TUI_LOGS_AT=0 ;;
        l) TUI_MODE=detail; TUI_TAB=4; TUI_REL=0; TUI_LOGS_AT=0 ;;
        h) TUI_MODE=detail; TUI_TAB=3; TUI_REL=0 ;;
        '?') TUI_BACK=list; TUI_MODE=help ;;
        q|eof) TUI_QUIT=1 ;;
        s|r|u|c|w|x|P) tui_request "$KEY" "$(tui_name_at "$TUI_SEL")" ;;
    esac
}

tui_detail_key() {
    _dn=$(tui_name_at "$TUI_SEL")
    case "$KEY" in
        q) TUI_MODE=list ;;
        left) if [ "$TUI_TAB" -le 1 ]; then TUI_MODE=list
              else TUI_TAB=$((TUI_TAB - 1)); [ "$TUI_TAB" != 4 ] || TUI_LOGS_AT=0; fi ;;
        right) if [ "$TUI_TAB" -lt 5 ]; then TUI_TAB=$((TUI_TAB + 1)); [ "$TUI_TAB" != 4 ] || TUI_LOGS_AT=0; fi ;;
        1|2|3|4|5) TUI_TAB=$KEY; [ "$KEY" != 4 ] || TUI_LOGS_AT=0 ;;
        up|k) [ "$TUI_TAB" != 2 ] || [ "$TUI_REL" -le 0 ] || TUI_REL=$((TUI_REL - 1)) ;;
        down|j) [ "$TUI_TAB" != 2 ] || [ "$TUI_REL" -ge $(( $(tui_release_count "$_dn") - 1 )) ] \
                    || TUI_REL=$((TUI_REL + 1)) ;;
        R) [ "$TUI_TAB" = 2 ] && tui_request R "$_dn" "$(tui_release_at "$_dn" "$TUI_REL")" ;;
        '?') TUI_BACK=detail; TUI_MODE=help ;;
        s|r|u|c|w|x|P) tui_request "$KEY" "$_dn" ;;
        eof) TUI_QUIT=1 ;;
    esac
}

# tui_rows_fit - rows of projects that fit: one line is kept for "N more" when they scroll
tui_rows_fit() {
    TUI_ROWS=$TUI_BH
    [ "$TUI_ROWS" -ge 1 ] || TUI_ROWS=1
    TUI_TOP=$(( TUI_SEL / TUI_ROWS * TUI_ROWS ))
    TUI_PAGES=$(( (TUI_N + TUI_ROWS - 1) / TUI_ROWS ))
    [ "$TUI_PAGES" -ge 1 ] || TUI_PAGES=1
}

# --- frames ---------------------------------------------------------------------

tui_help_body() {
    cat <<'EOF_HELP'
enter     open the project               s   start or stop
l         its logs                       r   restart
h         its history                    u   update now (asks first)
j / k     move                           c   check for a new revision
left/right  tabs in a project          w   turn watching on or off
left (on Overview) or q  back          x   remove, keep data (asks first)
q         quit (in the list)             P   purge: remove and delete data
R         roll back to the release at    ?   this help
          the cursor (Releases tab)
EOF_HELP
}

tui_draw() {
    tui_size
    if [ "$TUI_W" -lt "$TUI_MIN_W" ] || [ "$TUI_H" -lt "$TUI_MIN_H" ]; then
        tui_frame_small
        printf '\033[H%s\033[J' "$TUI_FRAME"
        return 0
    fi
    if [ "$TUI_STYLED_W" != "$TUI_W" ]; then tui_style; TUI_STYLED_W=$TUI_W; fi
    TUI_STATS_NL="$TUI_NL$(cat "$TUI_DIR/stats" 2>/dev/null)"
    TUI_FRAME=
    case "$TUI_MODE" in
        help)
            TUI_BH=$((TUI_H - 8)); tui_head
            _tf "$TUI_C_HI help $TUI_C_RST  press any key to go back"
            _hb=$(tui_help_body)
            tui_body "$_hb"
            tui_foot "$TUI_MSG" " ? help   any key goes back" "" ;;
        detail)
            TUI_BH=$((TUI_H - 9))
            _dn=$(tui_name_at "$TUI_SEL")
            _tf "$(printf ' %s%s%s   desired %s   runtime %s   operation %s' "$TUI_C_ACC$TUI_C_BOLD" "${_dn:-none}" \
                "$TUI_C_RST" "$(tui_field "$_dn" 3)" "$(tui_field "$_dn" 4)" "$(tui_field "$_dn" 5)")"
            _tf "$TUI_C_DIM$TUI_RULE$TUI_C_RST"
            tui_tabs
            _tf "$TUI_C_DIM$TUI_RULE$TUI_C_RST"
            _bd=$(tui_body_for_tab "$_dn")
            [ -n "$_bd" ] || _bd="nothing here yet"
            tui_body "$_bd"
            tui_foot "$TUI_MSG" " left/right tabs   s start/stop  r restart  u update  c check  w watch" \
                " x remove  P purge  releases: up/down, R roll back  q back  ? help" ;;
        confirm)
            TUI_BH=$((TUI_H - 8)); tui_rows_fit; tui_head; tui_list
            tui_foot "$TUI_MSG" " y confirm   any other key cancels" "" ;;
        typed)
            TUI_BH=$((TUI_H - 8)); tui_rows_fit; tui_head; tui_list
            tui_foot "$TUI_MSG" " type the name, then enter   esc cancels   typed: $TUI_TYPED" "" ;;
        *)
            TUI_BH=$((TUI_H - 8)); tui_rows_fit
            tui_head; tui_list
            tui_foot "$TUI_MSG" " enter open   s start/stop  r restart  u update  c check  w watch  ? help" \
                " x remove  P purge  l logs  h history  up/down move  left/right page  q quit" ;;
    esac
    printf '\033[H%s\033[J' "$TUI_FRAME"
}

# --- entry ----------------------------------------------------------------------

# svc_tui - the dashboard; needs a terminal, jq and root (cmd/service re-runs it as root)
svc_tui() {
    [ $# -eq 0 ] || ps_die "$E_USAGE" "usage: service tui"
    [ -t 0 ] && [ -t 1 ] || ps_die "$E_USAGE" "tui needs a terminal"
    has_cmd jq || ps_die "$E_CAP" "tui needs jq"
    tui_start
    tui_refresh
    while [ "$TUI_QUIT" = 0 ]; do
        tui_job_poll
        _now=$(date +%s)
        [ $((_now - TUI_LAST)) -lt 5 ] || tui_refresh
        if [ "$TUI_MODE" = detail ] && [ "$TUI_TAB" = 4 ] && [ $((_now - TUI_LOGS_AT)) -ge 5 ]; then
            tui_logs_refresh
        fi
        tui_draw
        tui_key
        [ "$KEY" = tick ] || tui_on_key
    done
    tui_stop
}
