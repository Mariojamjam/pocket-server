#!/bin/sh
# tui_view.sh - drawing for `service tui`. A frame is built as one string and printed
# once. Rows use fixed widths (printf precision), so no line is wider than the terminal.
# Colours are TUI_C_* (empty under NO_COLOR or TERM=dumb): only the eight basic terminal
# colours, with red and cyan as the two accents (red = title, failures and the cursor
# accent; cyan = healthy), plus bold, faint and reverse video. Glyphs fall back to ASCII
# when the locale is not UTF-8. Reads the globals set by lib/service/tui.sh. POSIX sh.

TUI_EK=$(printf '\033[K')
TUI_NL='
'
TUI_MIN_W=80
TUI_MIN_H=16

# tui_style - colours, glyphs and the rule for the current size
tui_style() {
    if [ -n "${NO_COLOR:-}" ] || [ "${TERM:-dumb}" = dumb ]; then
        TUI_C_ACC= TUI_C_OK= TUI_C_WARN= TUI_C_BAD= TUI_C_DIM= TUI_C_HI= TUI_C_BOLD= TUI_C_RST=
    else
        TUI_C_ACC=$(printf '\033[31m')                 # dark red: title and accents
        TUI_C_BAD=$(printf '\033[31m')                 # dark red: failed, Docker down
        TUI_C_OK=$(printf '\033[36m')                  # cyan: healthy
        TUI_C_WARN=$(printf '\033[1m')                 # bold: unverified, working
        TUI_C_DIM=$(printf '\033[2m')                  # faint: stopped, not deployed, rules
        TUI_C_HI=$(printf '\033[7m')                   # reverse: cursor row, active tab
        TUI_C_BOLD=$(printf '\033[1m')
        TUI_C_RST=$(printf '\033[0m')
    fi
    case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
        *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) TUI_DOT='●'; TUI_LINE='─' ;;
        *) TUI_DOT='*'; TUI_LINE='-' ;;
    esac
    TUI_RULE=; _rn=0
    while [ "$_rn" -lt "$TUI_W" ]; do TUI_RULE="$TUI_RULE$TUI_LINE"; _rn=$((_rn + 1)); done
}

# _tf LINE - append a line (the screen line is cleared first, then written)
_tf() { TUI_FRAME="$TUI_FRAME$TUI_EK$1$TUI_NL"; }
# _tz LINE - append the last line (no newline, so the screen never scrolls)
_tz() { TUI_FRAME="$TUI_FRAME$TUI_EK$1"; }

# tui_colour_of RUNTIME - sets _col
tui_colour_of() {
    case "$1" in
        healthy) _col=$TUI_C_OK ;;
        unverified|unknown|working) _col=$TUI_C_WARN ;;
        failed) _col=$TUI_C_BAD ;;
        *) _col=$TUI_C_DIM ;;
    esac
}

# tui_stat_for COMPOSE_PROJECT - sets _cpu and _mem from the stats text ("-" when absent)
tui_stat_for() {
    _cpu=-; _mem=-
    case "$TUI_STATS_NL" in
        *"$TUI_NL$1|"*)
            _sr=${TUI_STATS_NL#*"$TUI_NL$1|"}
            _cpu=${_sr%%|*}%
            _mem=${_sr#*|}; _mem=${_mem%%"$TUI_NL"*}M ;;
    esac
}

# tui_head - the title line and the host summary
tui_head() {
    if [ "$TUI_HOST_DOCKER" = ok ]; then _dc=$TUI_C_OK; else _dc=$TUI_C_BAD; fi
    _tf "$(printf ' %s%spocket-server%s   %s%s%s docker %s   free %s MB   battery %s%%   infra %s/%s up' \
        "$TUI_C_ACC" "$TUI_C_BOLD" "$TUI_C_RST" "$_dc" "$TUI_DOT" "$TUI_C_RST" "$TUI_HOST_DOCKER" \
        "${TUI_HOST_FREE:--}" "${TUI_HOST_BATTERY:--}" "$TUI_INFRA_UP" "$TUI_INFRA_TOTAL")"
    if [ "${TUI_PAGES:-1}" -gt 1 ]; then
        # the rule carries the page: "----- page 2/4 -----", at the right edge
        _pl=" page $(( TUI_SEL / TUI_ROWS + 1 ))/$TUI_PAGES "
        _tf "$TUI_C_DIM$(tui_rule_n $((TUI_W - ${#_pl} - 4)))--$_pl--$TUI_C_RST"
    else
        _tf "$TUI_C_DIM$TUI_RULE$TUI_C_RST"
    fi
}

# tui_rule_n COUNT - COUNT characters of the rule glyph
tui_rule_n() {
    _rr=; _rk=0
    while [ "$_rk" -lt "$1" ]; do _rr="$_rr$TUI_LINE"; _rk=$((_rk + 1)); done
    printf '%s' "$_rr"
}

# tui_list - the project table: TUI_ROWS rows from TUI_TOP (a whole page; see tui_rows_fit)
tui_list() {
    _tf "$(printf '  %-16.16s %-12.12s %-7.7s %-9.9s %5.5s %5.5s %-11.11s %s' \
        PROJECT STATE DESIRED UPDATES CPU MEM RELEASE ROUTES)"
    _i=0
    while IFS='|' read -r _k _n _des _rt _op _upd _rel _wat _iv _cp _rc; do
        [ "$_k" = P ] || continue
        if [ "$_i" -ge "$TUI_TOP" ] && [ "$_i" -lt $((TUI_TOP + TUI_ROWS)) ]; then
            tui_stat_for "$_cp"
            _show=$_rt
            if [ -n "$TUI_JOB" ] && [ "$TUI_JOB_PROJECT" = "$_n" ]; then _show=working; fi
            if [ "$_wat" = yes ]; then _upl="every ${_iv:-?}"; else _upl=manual; fi
            case "$_op" in idle|'') ;; *) _show=$_op ;; esac
            tui_colour_of "$_show"
            if [ "$_i" -eq "$TUI_SEL" ]; then
                _line=$(printf '> %-16.16s %-12.12s %-7.7s %-9.9s %5.5s %5.5s %-11.11s %s' \
                    "$_n" "$_show" "$_des" "$_upl" "$_cpu" "$_mem" "$_rel" "$_rc")
                _tf "$TUI_C_HI$_line$TUI_C_RST"
            else
                _line=$(printf '  %-16.16s %s%-12.12s%s %-7.7s %-9.9s %5.5s %5.5s %-11.11s %s' \
                    "$_n" "$_col" "$_show" "$TUI_C_RST" "$_des" "$_upl" "$_cpu" "$_mem" "$_rel" "$_rc")
                _tf "$_line"
            fi
        fi
        _i=$((_i + 1))
    done < "$TUI_DIR/list"
    [ "$TUI_N" -gt 0 ] || _tf "  no projects yet: pocket-server service sync <source>"
}

# tui_tabs - the tab strip of the detail view
tui_tabs() {
    _tabs=
    _ti=1
    for _tn in Overview Releases History Logs Routes; do
        if [ "$_ti" -eq "$TUI_TAB" ]; then _tabs="$_tabs $TUI_C_HI $_ti $_tn $TUI_C_RST"
        else _tabs="$_tabs  $_ti $_tn "
        fi
        _ti=$((_ti + 1))
    done
    _tf "$_tabs"
}

# tui_body TEXT - the first TUI_BH lines of TEXT, already trimmed to the width
tui_body() {
    _bn=0
    while IFS= read -r _bl; do
        [ "$_bn" -lt "$TUI_BH" ] || break
        _tf "  $_bl"
        _bn=$((_bn + 1))
    done <<EOF_BODY
$1
EOF_BODY
    while [ "$_bn" -lt "$TUI_BH" ]; do _tf ''; _bn=$((_bn + 1)); done
}

# tui_foot MESSAGE KEYS1 KEYS2 - the footer: rule, message, a blank line, two key lines (no newline at the end)
tui_foot() {
    _tf "$TUI_C_DIM$TUI_RULE$TUI_C_RST"
    _tf "$(printf ' %.76s' "$1")"
    _tf ''
    _tf "$2"
    _tz "$3"
}

# tui_frame_small - shown instead of the UI when the terminal is too small
tui_frame_small() {
    TUI_FRAME=$(printf 'terminal too small: need %sx%s, have %sx%s' \
        "$TUI_MIN_W" "$TUI_MIN_H" "$TUI_W" "$TUI_H")
}
