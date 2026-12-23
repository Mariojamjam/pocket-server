#!/bin/sh
# ui.sh - the one-screen form of `service link`: one field per line, read key by key
# through stty and drawn with plain ANSI codes, so it needs no extra package and no
# terminal definition. The form ends in the arguments the one-line command takes.
# POSIX sh.

# _shq WORD - WORD quoted for a shell command line when it needs it
_shq() { case "$1" in *[!A-Za-z0-9._/:@=+-]*|'') printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" ;; *) printf '%s' "$1" ;; esac; }

# _key - read one key from stdin: up down left right tab enter esc backspace space, or
# "char C" for anything typed. The end of the input reads as esc.
_key() {
    _kc=$(dd bs=1 count=1 2>/dev/null; echo x); _kc=${_kc%x}
    case "$_kc" in
        '') echo esc ;;
        '
'|"$(printf '\r')") echo enter ;;
        "$(printf '\033')")
            stty min 0 time 1 2>/dev/null
            _k2=$(dd bs=1 count=1 2>/dev/null); _k3=
            case "$_k2" in '['|O) _k3=$(dd bs=1 count=1 2>/dev/null) ;; esac
            case "$_k3" in [0-9]) dd bs=1 count=1 >/dev/null 2>&1 ;; esac    # e.g. Delete: ESC [ 3 ~
            stty min 1 time 0 2>/dev/null
            case "$_k2$_k3" in
                '[A'|OA) echo up ;; '[B'|OB) echo down ;; '[C'|OC) echo right ;; '[D'|OD) echo left ;;
                '[Z') echo up ;; '') echo esc ;; *) echo none ;;
            esac ;;
        "$(printf '\t')") echo tab ;;
        "$(printf '\177')"|"$(printf '\b')") echo backspace ;;
        ' ') echo space ;;
        *) printf 'char %s\n' "$_kc" ;;
    esac
}

# _lf_cycle LIST CURRENT STEP - the item STEP places away from CURRENT in LIST, wrapping
_lf_cycle() {
    _cc=$2; _cd=$3; set -- $1; _cn=$#; _ci=1; _cf=1
    for _cx; do [ "$_cx" != "$_cc" ] || _cf=$_ci; _ci=$((_ci + 1)); done
    _cf=$(( (_cf - 1 + _cd + _cn) % _cn + 1 ))
    eval "printf '%s' \"\${$_cf}\""
}

# _lf_load PROJECT - its services and declared ports, and the defaults they suggest
_lf_load() {
    _lfj=$_lfdir/$1.json
    [ -s "$_lfj" ] || release_compose "$1" "$(sget "$1" active_release)" config --format json > "$_lfj" 2>/dev/null \
        || { rm -f "$_lfj"; _lf_err="cannot read the configuration of $1"; _lf_services=; return 1; }
    _lf_services=$(compose_services "$_lfj" | tr '\n' ' ')
    _lf_service=$(jq -r '[.services // {} | to_entries[] | select((.value.expose // []) | length > 0) | .key][0] // ""' "$_lfj")
    _lf_service=${_lf_service:-${_lf_services%% *}}
    _lf_sdef=$_lf_service
    _lf_port_default
    _lf_watch_load "$1"
    # its links, as "HOST PATH VIS FPORT SERVICE PORT STRIP"; the form starts on the first
    _lf_links=$(awk -v p="$1" '$3 == p {print $1, $2, $6, ($9 == "" ? 443 : $9), $4, $5, $7}' "$ROUTES" 2>/dev/null)
    _lf_nl=$(printf '%s' "$_lf_links" | grep -c .)
    if [ "$_lf_nl" -gt 0 ]; then _lf_li=1; else _lf_li=0; fi
    _lf_pick
}

# _lf_pick - fill the fields from the chosen link (_lf_li), or with defaults for a new one
_lf_pick() {
    _lf_err=
    if [ "$_lf_li" = 0 ]; then
        _lf_o= _lf_vis=private _lf_host= _lf_fport= _lf_path=/ _lf_strip=yes _lf_service=$_lf_sdef
        _lf_port_default
        return 0
    fi
    _lf_o=$(printf '%s\n' "$_lf_links" | sed -n "${_lf_li}p")
    set -f; set -- $_lf_o; set +f
    _lf_host=$1; [ "$1" != '*' ] || _lf_host=
    _lf_path=$2 _lf_vis=$3 _lf_fport=$4 _lf_service=$5
    [ "$3" = public ] || _lf_fport=
    _lf_port_default; _lf_port=$6
    if [ "$7" = strip ]; then _lf_strip=yes; else _lf_strip=no; fi
}
# _lf_label HOST PATH VIS FPORT - a link as the form shows it
_lf_label() {
    _lb=$1; [ "$_lb" != '*' ] || _lb=; [ "$4" = 443 ] || _lb="$_lb:$4"
    printf '%s %s%s' "$3" "$_lb" "$2"
}
# _lf_ident - the link the fields describe, as "HOST PATH VIS FPORT"
_lf_ident() {
    _lih='*'; _lif=443
    if [ "$_lf_vis" = public ]; then
        _lih=${_lf_host:-*}
        case " $(_lf_fields) " in *" fport "*) _lif=${_lf_fport:-443} ;; esac
    elif [ -n "$_lf_o" ]; then
        # a private or local link keeps the hostname it had (the form only asks it for public)
        set -f; set -- $_lf_o; set +f
        [ "$3" != "$_lf_vis" ] || _lih=$1
    fi
    printf '%s %s %s %s\n' "$_lih" "$_lf_path" "$_lf_vis" "$_lif"
}
# _lf_watch_load PROJECT - its update state: watched or not, every how many minutes
_lf_watch_load() {
    _lf_wsrc=$(pget "$1" source_type)
    _lf_wsch=$(host_minutes "$(conf interval 5m)") || _lf_wsch=5
    _lf_wnow=$(pget "$1" watch); [ "$_lf_wnow" = yes ] || _lf_wnow=no
    [ "$(pget "$1" watch_provider)" != watchtower ] || _lf_wnow=watchtower
    _lf_wiv=$(host_minutes "$(pget "$1" interval)" 2>/dev/null) || _lf_wiv=$_lf_wsch
    if [ "$_lf_wnow" = no ]; then _lf_watch=off; else _lf_watch=on; fi
    _lf_every=$_lf_wiv
}
_lf_watchable() { case "$_lf_wsrc" in git|registry) [ "$_lf_wnow" != watchtower ] ;; *) return 1 ;; esac; }

_lf_port_default() {
    _lf_exp=$(jq -r --arg s "$_lf_service" '[.services[$s].expose // [] | .[] | tostring | split("/")[0]] | join(" ")' "$_lfj")
    _lf_port=$(printf '%s' "$_lf_exp" | awk 'NF == 1')
}

# _lf_fields - the fields that apply to what is chosen so far
_lf_fields() {
    printf 'project'
    [ "${_lf_nl:-0}" = 0 ] || printf ' link'
    printf ' service port vis'
    if [ "$_lf_vis" = public ]; then
        printf ' host'
        case "$_lf_host" in *.ts.net) printf ' fport' ;; esac
    fi
    printf ' path'
    [ "$_lf_path" = / ] || printf ' strip'
    if _lf_watchable; then
        printf ' watch'
        [ "$_lf_watch" != on ] || printf ' every'
    fi
}

# _lf_args - the arguments of `service link`, one per line
# _lf_args - the link arguments, one per line; nothing when an existing link is left as it was
_lf_args() {
    _lfsk=keep; [ "$_lf_path" = / ] || [ "$_lf_strip" != yes ] || _lfsk=strip
    _lfw=$(_lf_wargs)
    set -f; set -- $(_lf_ident) $_lf_o; set +f
    # $1-$4: the link described; $5-$11: the link it was (HOST PATH VIS FPORT SERVICE PORT STRIP)
    if [ -n "$_lf_o" ] && [ -z "$_lfw" ] \
        && [ "$1 $2 $3 $4 $_lf_service $_lf_port $_lfsk" = "$5 $6 $7 $8 $9 ${10} ${11}" ]; then
        return 0
    fi
    printf '%s\n' "$_lf_project"
    [ "$1" = '*' ] || printf '%s\n' "$1"
    printf -- '--service\n%s\n' "$_lf_service"
    [ -z "$_lf_port" ] || printf -- '--port\n%s\n' "$_lf_port"
    [ "$_lf_path" = / ] || printf -- '--path\n%s\n' "$_lf_path"
    [ "$_lfsk" != strip ] || echo --strip-prefix
    [ "$4" = 443 ] || printf -- '--funnel-port\n%s\n' "$4"
    echo "--$_lf_vis"
    # another hostname, path, visibility or Funnel port moves the link
    if [ -n "$_lf_o" ] && [ "$1 $2 $3 $4" != "$5 $6 $7 $8" ]; then
        _lfrh=$5; [ "$8" = 443 ] || _lfrh="$5:$8"
        printf -- '--replace\n%s%s@%s\n' "$_lfrh" "$6" "$7"
    fi
    [ -z "$_lfw" ] || printf '%s\n' "$_lfw"
}
# _lf_wargs - the update arguments: only what changes
_lf_wargs() {
    if _lf_watchable; then
        if [ "$_lf_watch" = on ] && { [ "$_lf_wnow" = no ] || [ "$_lf_every" != "$_lf_wiv" ]; }; then
            printf -- '--watch\n%s\n' "$_lf_every"
        elif [ "$_lf_watch" = off ] && [ "$_lf_wnow" = yes ]; then
            echo --no-watch
        fi
    fi
}
_lf_cmd() {
    _lfa=$(_lf_args)
    [ -n "$_lfa" ] || { printf 'nothing changed'; return 0; }
    printf 'pocket-server service link'
    printf '%s\n' "$_lfa" | while IFS= read -r _x; do printf ' %s' "$(_shq "$_x")"; done
}

# _lf_draw - the whole form, from the top of the screen
_lf_draw() {
    {
        printf '\033[H\033[J\033[1mpocket-server service link\033[0m\n'
        printf '\033[2mup/down: field   left/right: choose   type: edit   Enter: link   Esc: cancel\033[0m\n\n'
        for _f in $(_lf_fields); do
            _v= _h=
            case "$_f" in
                project) _l=project;     _v="< $_lf_project >" ;;
                link)    _l=link
                         if [ "$_lf_li" = 0 ]; then _v="< new >"; _h="or one of its $_lf_nl links"
                         else
                             set -f; set -- $(printf '%s\n' "$_lf_links" | sed -n "${_lf_li}p"); set +f
                             _v="< $(_lf_label "$1" "$2" "$3" "$4") >"; _h="$_lf_li of $_lf_nl, or new"
                         fi ;;
                service) _l=service;     _v="< $_lf_service >"
                         _h=$(jq -r --arg s "$_lf_service" '.services[$s].image // "built from source"' "$_lfj" 2>/dev/null) ;;
                port)    _l=port;        _v=$_lf_port; _h="inside the container${_lf_exp:+; declared: $_lf_exp}" ;;
                vis)     _l=visibility;  _v="< $_lf_vis >"
                         case "$_lf_vis" in
                             public)  _h="anyone on the internet" ;;
                             private) _h="your tailnet, port $(conf private_port 8081)" ;;
                             local)   _h="this LAN, port $(conf local_port 8082)" ;;
                         esac ;;
                host)    _l=hostname;    _v=$_lf_host
                         [ -z "$_lf_ts" ] || [ "$_lf_host" != "$_lf_ts" ] || _h="this device on Tailscale Funnel" ;;
                fport)   _l="funnel port"; _v="< $_lf_fport >"
                         _o=$(_route_conflict "$_lf_host" / public "$_lf_project" "$_lf_fport")
                         _h=$( [ -n "$_o" ] && printf '/ taken by %s' "$_o" || printf '/ free') ;;
                path)    _l=path;        _v=$_lf_path; [ "$_lf_path" != / ] || _h="the whole root" ;;
                strip)   _l="strip prefix"; _v=$( [ "$_lf_strip" = yes ] && echo '[x]' || echo '[ ]')
                         _h="the app sees / instead of $_lf_path" ;;
                watch)   _l=updates;     _v="< $_lf_watch >"
                         if [ "$_lf_watch" = on ]; then
                             case "$_lf_wsrc" in git) _h="deploys new commits by itself" ;; *) _h="deploys new images by itself" ;; esac
                         else _h="update with: service update $_lf_project"
                         fi ;;
                every)   _l=every;       _v=$_lf_every; _h="minutes (at least $_lf_wsch)" ;;
            esac
            if [ "$_f" = "$_lf_cur" ]; then
                case "$_f" in port|host|path|every) _v="${_v}_" ;; esac
                printf '\033[1m> %-13s %s\033[0m' "$_l" "$_v"
            else
                printf '  %-13s %s' "$_l" "$_v"
            fi
            if [ -z "$_h" ]; then printf '\n'; else printf '   \033[2m%s\033[0m\n' "$_h"; fi
        done
        if ! _lf_watchable; then
            case "$_lf_wnow" in
                watchtower) printf '  %-13s %s   \033[2m%s\033[0m\n' updates watchtower "change it with service watch / unwatch" ;;
                *) printf '  %-13s %s   \033[2m%s source: push new revisions with sync\033[0m\n' updates - "$_lf_wsrc" ;;
            esac
        fi
        printf '\n\033[2m%s\033[0m\n' "$(_lf_cmd)"
        [ -z "$_lf_err" ] || printf '\033[31m%s\033[0m\n' "$_lf_err"
    } >&2
}

# _lf_check - what is missing before the link can run
_lf_check() {
    case "$_lf_port" in ''|*[!0-9]*) _lf_err="port: the number the service listens on"; return 1 ;; esac
    [ "$_lf_vis" != public ] || [ -n "$_lf_host" ] || { _lf_err="hostname: a public link needs one"; return 1; }
    case "$_lf_path" in /*) ;; *) _lf_err="path: starts with /"; return 1 ;; esac
    if _lf_watchable && [ "$_lf_watch" = on ]; then
        case "$_lf_every" in ''|*[!0-9]*) _lf_err="every: a number of minutes"; return 1 ;; esac
        [ "$_lf_every" -ge "$_lf_wsch" ] || { _lf_err="every: updates are checked every $_lf_wsch minutes at most"; return 1; }
    fi
    _lf_err=
}

_lf_restore() { stty "$_lf_tty" 2>/dev/null; printf '\033[?25h\033[?1049l' >&2; rm -rf "$_lfdir"; }

# link_form [PROJECT] - ask what `service link` needs; sets LINK_ARGS (one per line)
link_form() {
    _lf_projects=
    for _x in $(project_list); do [ -z "$(sget "$_x" active_release)" ] || _lf_projects="$_lf_projects $_x"; done
    if [ -n "${1:-}" ]; then
        project_require "$1"
        [ -n "$(sget "$1" active_release)" ] || ps_die "$E_USAGE" "deploy $1 first: pocket-server service deploy $1"
    fi
    [ -n "$_lf_projects" ] || ps_die "$E_USAGE" "no deployed projects yet: pocket-server service up SOURCE"
    _lf_project=${1:-$(printf '%s' "$_lf_projects" | awk '{print $1}')}
    _lfdir=$(mktemp -d) || exit 1
    _lf_err= _lf_vis=private _lf_host= _lf_fport= _lf_path=/ _lf_strip=yes _lf_cur=vis
    _lf_load "$_lf_project"
    [ "$_lf_nl" = 0 ] || _lf_cur=link
    _lf_ts=$(conf funnel_host)
    [ -n "$_lf_ts" ] || { _reach_load; has_cmd tailscale && _ts_running && _lf_ts=$(_ts_dnsname); }

    _lf_tty=$(stty -g 2>/dev/null)
    trap '_lf_restore; exit 130' INT TERM
    stty -icanon -echo min 1 time 0 2>/dev/null
    printf '\033[?1049h\033[?25l' >&2
    while :; do
        _lf_draw
        _k=$(_key)
        _lf_fs=$(_lf_fields)
        case "$_k" in
            up)       _lf_cur=$(_lf_cycle "$_lf_fs" "$_lf_cur" -1) ;;
            down|tab) _lf_cur=$(_lf_cycle "$_lf_fs" "$_lf_cur" 1) ;;
            esc)      _lf_restore; trap - INT TERM; ps_die 1 "cancelled" ;;
            enter)    _lf_check && break ;;
            left|right|space|backspace|char*)
                _st=1; [ "$_k" != left ] || _st=-1
                case "$_lf_cur:$_k" in
                    project:left|project:right|project:space)
                        _lf_project=$(_lf_cycle "$_lf_projects" "$_lf_project" "$_st"); _lf_err=
                        _lf_load "$_lf_project" ;;
                    link:left|link:right|link:space)
                        _lf_li=$(_lf_cycle "$(awk -v n="$_lf_nl" 'BEGIN {for (i = 1; i <= n; i++) printf "%d ", i; print 0}')" "$_lf_li" "$_st")
                        _lf_pick ;;
                    service:left|service:right|service:space)
                        [ -z "$_lf_services" ] || { _lf_service=$(_lf_cycle "$_lf_services" "$_lf_service" "$_st"); _lf_port_default; } ;;
                    vis:left|vis:right|vis:space)
                        _lf_vis=$(_lf_cycle "public private local" "$_lf_vis" "$_st")
                        [ "$_lf_vis" != public ] || [ -n "$_lf_host" ] || _lf_host=$_lf_ts ;;
                    fport:left|fport:right|fport:space)
                        _lf_fport=$(_lf_cycle "443 8443 10000" "$_lf_fport" "$_st") ;;
                    strip:left|strip:right|strip:space)
                        if [ "$_lf_strip" = yes ]; then _lf_strip=no; else _lf_strip=yes; fi ;;
                    watch:left|watch:right|watch:space)
                        if [ "$_lf_watch" = on ]; then _lf_watch=off; else _lf_watch=on; fi ;;
                    every:backspace) _lf_every=${_lf_every%?} ;;
                    every:char*) _lf_every="$_lf_every${_k#char }" ;;
                    port:backspace) _lf_port=${_lf_port%?} ;;
                    host:backspace) _lf_host=${_lf_host%?} ;;
                    path:backspace) _lf_path=${_lf_path%?} ;;
                    port:char*) _lf_port="$_lf_port${_k#char }" ;;
                    host:char*) _lf_host=$(printf '%s' "$_lf_host${_k#char }" | tr 'A-Z' 'a-z') ;;
                    path:char*) _lf_path="$_lf_path${_k#char }" ;;
                esac ;;
        esac
        # the first free Funnel root, when the Funnel port first applies
        case " $(_lf_fields) " in
            *" fport "*) [ -n "$_lf_fport" ] || for _lf_fport in 443 8443 10000; do
                    [ -n "$(_route_conflict "$_lf_host" / public "$_lf_project" "$_lf_fport")" ] || break
                done ;;
        esac
        case " $(_lf_fields) " in *" $_lf_cur "*) ;; *) if [ "$_lf_cur" = every ]; then _lf_cur=watch; else _lf_cur=path; fi ;; esac
    done
    LINK_ARGS=$(_lf_args)
    _lf_c=$(_lf_cmd)
    _lf_restore; trap - INT TERM
    if [ -n "$LINK_ARGS" ]; then log "same as: $_lf_c"; else log "nothing changed"; fi
}
