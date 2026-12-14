#!/bin/sh
# tui.sh - tiny POSIX arrow-key menus for pocket-server. Sourced, not run.
# Needs a terminal. Input is read a whole burst at a time (one dd) and movement
# is coalesced, so holding/mashing a key jumps once instead of queueing up.
# Each frame is built as one string and printed once (no per-row forks).
# Drawing goes to stderr so a menu's chosen value can be captured on stdout.

E=$(printf '\033')          # ESC
NL='
'                           # literal newline
_TUI_SAVED=""
TUI_DX=0                    # set by tui_poll: net vertical movement in the burst
TUI_ACT=""                  # set by tui_poll: ENTER|SPACE|EOF|<char>, or empty

tui_supported() { [ -t 0 ] && [ -t 1 ]; }

_tui_begin() {
    _TUI_SAVED=$(stty -g 2>/dev/null) || _TUI_SAVED=""
    stty -icanon -echo min 1 time 0 2>/dev/null
    printf '%s[?25l%s[2J%s[H' "$E" "$E" "$E" >&2   # hide cursor, clear once
    trap '_tui_end; exit 130' INT TERM
}
_tui_end() {
    printf '%s[?25h' "$E" >&2
    [ -n "$_TUI_SAVED" ] && stty "$_TUI_SAVED" 2>/dev/null
    _TUI_SAVED=""
    trap - INT TERM
}

# read one burst of input; set TUI_DX (net up/down) and TUI_ACT (first action).
# Blocks for at least one byte, then consumes everything already buffered.
tui_poll() {
    TUI_DX=0; TUI_ACT=""
    _nums=$(dd bs=64 count=1 2>/dev/null | od -An -tu1)
    [ -n "$_nums" ] || { TUI_ACT=EOF; return; }
    _st=0
    for _n in $_nums; do
        case $_st in
            0) case $_n in
                   27) _st=1 ;;
                   10|13) [ -z "$TUI_ACT" ] && TUI_ACT=ENTER ;;
                   32)    [ -z "$TUI_ACT" ] && TUI_ACT=SPACE ;;
                   *)     [ -z "$TUI_ACT" ] && TUI_ACT=$(printf "\\$(printf '%03o' "$_n")") ;;
               esac ;;
            1) [ "$_n" = 91 ] && _st=2 || _st=0 ;;
            2) case $_n in 65) TUI_DX=$((TUI_DX - 1)) ;; 66) TUI_DX=$((TUI_DX + 1)) ;; esac
               _st=0 ;;
        esac
    done
}

_tui_rows() {
    _s=$(stty size 2>/dev/null); _r=${_s%% *}
    case "$_r" in ''|*[!0-9]*) _r=20 ;; esac
    printf '%s' "$_r"
}

# tui_menu TITLE DEFAULTINDEX LABEL...  -> echoes chosen 0-based index; ret 1 if cancelled
tui_menu() {
    _title=$1; shift; _sel=$1; shift
    _n=$#
    [ "$_n" -gt 0 ] || return 1
    tui_supported || return 1
    _tui_begin
    while :; do
        [ "$_sel" -lt 0 ] && _sel=$((_n - 1))
        [ "$_sel" -ge "$_n" ] && _sel=0
        _out="${E}[H${E}[K${NL}  ${_title}${E}[K${NL}${E}[K${NL}"
        _i=0
        for _lbl in "$@"; do
            if [ "$_i" = "$_sel" ]; then
                _out="${_out}  ${E}[7m> ${_lbl} ${E}[0m${E}[K${NL}"
            else
                _out="${_out}    ${_lbl}${E}[K${NL}"
            fi
            _i=$((_i + 1))
        done
        _out="${_out}${E}[K${NL}  up/down move   Enter select   q cancel${E}[K${E}[J"
        printf '%s' "$_out" >&2
        tui_poll
        _sel=$((_sel + TUI_DX))
        case "$TUI_ACT" in
            ENTER)       _tui_end; printf '%s\n' "$_sel"; return 0 ;;
            j|J)         _sel=$((_sel + 1)) ;;
            k|K)         _sel=$((_sel - 1)) ;;
            q|Q|EOF)     _tui_end; return 1 ;;
            *)           : ;;
        esac
    done
}

# tui_checklist STATEFILE TITLE
#   STATEFILE lines: "on|label" / "off|label" for items, "--|label" for a
#   non-selectable section header, "~~|" for a blank spacer row. Navigation
#   skips headers and spacers; a/n/count ignore them. Toggles the flags in
#   place; ret 0 on confirm (i), 1 on cancel (q).
tui_checklist() {
    _sf=$1; _title=$2
    tui_supported || { printf 'tui: needs a terminal\n' >&2; return 1; }
    # physical (1-based) line numbers of selectable items (only on/off rows)
    _items=""; _i=0
    while IFS='|' read -r _fl _lb; do
        _i=$((_i + 1))
        case "$_fl" in on|off) _items="$_items $_i" ;; esac
    done < "$_sf"
    # positional params hold the item line numbers for the rest of the function
    # shellcheck disable=SC2086
    set -- $_items
    _nitems=$#
    [ "$_nitems" -gt 0 ] || return 1
    _h=$(( $(_tui_rows) - 5 )); [ "$_h" -lt 3 ] && _h=3
    _sel=0; _top=0
    _tui_begin
    while :; do
        [ "$_sel" -lt 0 ] && _sel=$((_nitems - 1))
        [ "$_sel" -ge "$_nitems" ] && _sel=0
        eval "_cp=\${$((_sel + 1))}"; _cp=$((_cp - 1))   # current item: 0-based physical line
        [ "$_cp" -lt "$_top" ] && _top=$_cp
        [ "$_cp" -ge "$((_top + _h))" ] && _top=$((_cp - _h + 1))
        _bot=$((_top + _h))
        _count=0; _body=""; _i=0
        while IFS='|' read -r _fl _lb; do
            [ "$_fl" = on ] && _count=$((_count + 1))
            if [ "$_i" -ge "$_top" ] && [ "$_i" -lt "$_bot" ]; then
                case "$_fl" in
                    "~~") _body="${_body}${E}[K${NL}" ;;
                    "--") _body="${_body}  ${E}[1;4m${_lb}${E}[0m${E}[K${NL}" ;;
                    *)
                        [ "$_fl" = on ] && _box='[x]' || _box='[ ]'
                        if [ "$_i" = "$_cp" ]; then
                            _body="${_body}    ${E}[7m${_box} ${_lb}${E}[0m${E}[K${NL}"
                        else
                            _body="${_body}    ${_box} ${_lb}${E}[K${NL}"
                        fi ;;
                esac
            fi
            _i=$((_i + 1))
        done < "$_sf"
        _out="${E}[H${E}[K${NL}  ${_title}   (${_count} selected)${E}[K${NL}${E}[K${NL}${_body}${E}[K${NL}  up/down move  Enter/Space toggle  a all  n none  i confirm  q cancel${E}[K${E}[J"
        printf '%s' "$_out" >&2
        tui_poll
        _sel=$((_sel + TUI_DX))
        case "$TUI_ACT" in
            ENTER|SPACE)
                [ "$_sel" -lt 0 ] && _sel=$((_nitems - 1))
                [ "$_sel" -ge "$_nitems" ] && _sel=0
                eval "_tl=\${$((_sel + 1))}"   # physical line to toggle
                awk -F'|' -v t="$_tl" 'BEGIN{OFS="|"}{if(NR==t)$1=($1=="on"?"off":"on");print}' \
                    "$_sf" > "$_sf.t" && mv "$_sf.t" "$_sf" ;;
            a|A) sed 's/^off|/on|/' "$_sf" > "$_sf.t" && mv "$_sf.t" "$_sf" ;;
            n|N) sed 's/^on|/off|/' "$_sf" > "$_sf.t" && mv "$_sf.t" "$_sf" ;;
            i|I) _tui_end; return 0 ;;
            q|Q|EOF) _tui_end; return 1 ;;
            *)   : ;;
        esac
    done
}
