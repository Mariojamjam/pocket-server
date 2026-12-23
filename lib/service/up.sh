#!/bin/sh
# up.sh - `service up`: sync, deploy and link in one command, stopping at the first
# step that fails. Each step is the same code as its own command. POSIX sh.

svc_up() {
    _usrc=; _uhost=; _usync=; _udep=; _ulink=; _uforce=
    while [ $# -gt 0 ]; do
        case "$1" in
            --name|--branch|--tag|--commit|--source)
                need_arg "$1" "${2:-}"; _usync="$_usync $1 $(_shq "$2")"; shift ;;
            --watch|--reauth) _usync="$_usync $1" ;;
            --with|--compose-file)
                need_arg "$1" "${2:-}"; _udep="$_udep $1 $(_shq "$2")"; shift ;;
            --allow-ports) _udep="$_udep $1" ;;
            --service|--path|--port|--funnel-port)
                need_arg "$1" "${2:-}"; _ulink="$_ulink $1 $(_shq "$2")"; shift ;;
            --strip-prefix|--public|--private|--local) _ulink="$_ulink $1" ;;
            --force) _uforce=--force ;;
            -*) ps_die "$E_USAGE" "unknown option: $1" ;;
            *)  if [ -z "$_usrc" ]; then _usrc=$1
                elif [ -z "$_uhost" ]; then _uhost=$1
                else ps_die "$E_USAGE" "too many arguments"
                fi ;;
        esac
        shift
    done
    [ -n "$_usrc" ] || ps_die "$E_USAGE" "usage: service up SOURCE|NAME [HOST] [sync, deploy and link options]"
    case " $_ulink " in
        *" --funnel-port "*) case " $_ulink " in *" --funnel-port 443 "*|*" --funnel-port 8443 "*|*" --funnel-port 10000 "*) ;;
            *) ps_die "$E_USAGE" "Tailscale Funnel serves ports 443, 8443 and 10000" ;; esac ;;
    esac
    SVC_IN_UP=1

    eval "svc_sync $(_shq "$_usrc") $_usync $_uforce"
    _up=$_p
    eval "svc_deploy $(_shq "$_up") $_udep $_uforce"
    if [ -n "$_uhost$_ulink" ]; then
        eval "svc_link $(_shq "$_up") ${_uhost:+$(_shq "$_uhost")} $_ulink $_uforce"
    elif [ -n "$(routes_list "$_up")" ]; then
        log "$_up keeps its links: $(routes_list "$_up" | awk '{printf "%s%s ", $1, $2}')"
    elif is_tty && ask_yes "link $_up to an address now?"; then
        svc_link -i "$_up"
    else
        log "next: pocket-server service link $_up"
    fi
}
