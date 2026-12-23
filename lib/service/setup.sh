#!/bin/sh
# setup.sh - `service setup` and `service config`: install the container runtime and
# the shared infrastructure once, idempotently. POSIX sh.
#
# /etc/pocket-server/service.conf (key=value) keeps the choices; re-running setup
# without options keeps them.

# conf KEY [DEFAULT]
conf() { _cv=$(kv_get "$SVC_CONF" "$1"); printf '%s\n' "${_cv:-${2:-}}"; }

SVC_CONF_KEYS="version profile ingress registry interval public_port private_port local_port private_sources local_sources registry_host registry_port direct_domain acme_email funnel_port funnel_host"

_setup_packages() {
    if command -v os_service_packages >/dev/null 2>&1; then
        # shellcheck disable=SC2046
        need_pkgs $(os_service_packages) || return 1
        if [ "$(conf registry none)" = local ]; then
            # shellcheck disable=SC2046
            need_pkgs $(os_registry_packages) || return 1
        fi
        return 0
    fi
    _miss=
    for _c in docker git jq openssl curl; do has_cmd "$_c" || _miss="$_miss $_c"; done
    dk compose version >/dev/null 2>&1 || _miss="$_miss docker-compose-plugin"
    [ -z "$_miss" ] || { err "no package backend for ${PS_OS:-this OS}; install:$_miss"; return "$E_CAP"; }
}

_setup_group() {
    grep -q "^$SVC_GROUP:" /etc/group 2>/dev/null || {
        if command -v os_group_create >/dev/null 2>&1; then os_group_create "$SVC_GROUP"
        else groupadd -r "$SVC_GROUP"
        fi || { err "could not create the $SVC_GROUP group"; return 1; }
        log "created group $SVC_GROUP (members may run the service commands)"
    }
    _a=$(ps_actor)
    [ "$_a" = root ] && return 0
    id -nG "$_a" 2>/dev/null | tr ' ' '\n' | grep -qx "$SVC_GROUP" && return 0
    if command -v os_group_add >/dev/null 2>&1; then os_group_add "$_a" "$SVC_GROUP"
    else usermod -aG "$SVC_GROUP" "$_a"
    fi && log "added $_a to $SVC_GROUP"
}

# the SSH rule of `pocket-server firewall` is still loaded (or there is no firewall)
_setup_ssh_rule_ok() {
    has_cmd nft || return 0
    nft list table inet filter >/dev/null 2>&1 || return 0
    nft list table inet filter 2>/dev/null | grep -q 'pocket-server: ssh'
}

_setup_docker() {
    if dk info >/dev/null 2>&1; then return 0; fi
    _fw=0; nft list table inet filter >/dev/null 2>&1 && _fw=1
    [ "$_fw" = 0 ] || warn "the firewall is loaded; Docker adds its own rules next to it (SSH is checked after start)"
    log "enabling and starting the Docker daemon"
    host_svc enable docker && host_svc start docker || { err "could not start the Docker daemon"; return 1; }
    _w=30
    until dk info >/dev/null 2>&1; do
        _w=$((_w - 1)); [ "$_w" -gt 0 ] || { err "the Docker daemon did not come up; see its logs"; return 1; }
        sleep 1
    done
    if [ "$_fw" = 1 ]; then
        if _setup_ssh_rule_ok; then log "firewall: the SSH rule is still loaded"
        else err "firewall: the SSH rule is gone after starting Docker; run: pocket-server firewall enable"; return 1
        fi
    fi
    return 0
}

# _lan_sources - the IPv4 networks this device is directly on, plus IPv6 ULA and link-local
_lan_sources() {
    _n=$(ip -4 route show scope link 2>/dev/null \
        | awk '$1 ~ /^[0-9.]+\/[0-9]+$/ && $0 !~ /(docker|br-|veth|tailscale)/ {printf "%s%s", s, $1; s = ","}')
    printf '%s\n' "${_n:+$_n,}fd00::/8,fe80::/10"
}

svc_setup() {
    _prof=; _reg=; _ing=; _int=
    while [ $# -gt 0 ]; do
        case "$1" in
            --profile)  need_arg "$1" "${2:-}"; _prof=$2; shift ;;
            --registry) need_arg "$1" "${2:-}"; _reg=$2; shift ;;
            --ingress)  need_arg "$1" "${2:-}"; _ing=$2; shift ;;
            --interval) need_arg "$1" "${2:-}"; _int=$2; shift ;;
            *) ps_die "$E_USAGE" "usage: service setup [--profile minimal|standard] [--registry none|local|external] [--ingress traefik|none] [--interval 5m]" ;;
        esac
        shift
    done
    _prof=${_prof:-$(conf profile standard)}
    # the recorded ingress and registry are kept only while the profile stays the same
    _was=$(conf profile)
    case "$_prof" in
        minimal)  _ing=${_ing:-none};                    _reg=${_reg:-none} ;;
        standard)
            if [ "$_was" = standard ]; then _ing=${_ing:-$(conf ingress traefik)}; _reg=${_reg:-$(conf registry local)}
            else _ing=${_ing:-traefik}; _reg=${_reg:-local}
            fi ;;
        *) ps_die "$E_USAGE" "unknown profile: $_prof (minimal | standard)" ;;
    esac
    case "$_ing" in traefik|none) ;; *) ps_die "$E_USAGE" "unknown ingress: $_ing" ;; esac
    case "$_reg" in none|local|external) ;; *) ps_die "$E_USAGE" "unknown registry: $_reg" ;; esac
    _int=${_int:-$(conf interval 5m)}
    host_minutes "$_int" >/dev/null || ps_die "$E_USAGE" "invalid interval: $_int"

    st_lock infrastructure 30 || exit "$E_CONFLICT"
    mkdir -p "$SVC_ETC" "$SVC_PROJECTS" "$SVC_CACHE" || exit 1
    ( umask 077; mkdir -p "$SVC_ETC/credentials" )
    kv_set "$SVC_CONF" version 1
    kv_set "$SVC_CONF" profile "$_prof"
    kv_set "$SVC_CONF" ingress "$_ing"
    kv_set "$SVC_CONF" registry "$_reg"
    kv_set "$SVC_CONF" interval "$_int"
    [ -n "$(conf public_port)" ]  || kv_set "$SVC_CONF" public_port 8080
    [ -n "$(conf private_port)" ] || kv_set "$SVC_CONF" private_port 8081
    [ -n "$(conf local_port)" ]   || kv_set "$SVC_CONF" local_port 8082
    [ -n "$(conf private_sources)" ] || kv_set "$SVC_CONF" private_sources "100.64.0.0/10,fd7a:115c:a1e0::/48"
    [ -n "$(conf local_sources)" ]   || kv_set "$SVC_CONF" local_sources "$(_lan_sources)"

    _setup_packages || exit $?
    _setup_group || exit 1
    _setup_docker || exit 1
    fw_containers_allow
    infra_apply || exit 1

    if [ "$(host_init)" != none ]; then
        host_schedule reconcile "$_int" "$PS_ROOT/pocket-server service reconcile --due" \
            && host_oneshot_boot reconcile-boot "$PS_ROOT/pocket-server service reconcile --boot" \
            || warn "could not install the update scheduler; automatic updates will not run"
    else
        warn "no init system: automatic updates and boot recovery are not installed"
    fi
    st_unlock infrastructure
    log "setup done: profile $_prof, ingress $_ing, registry $_reg, update check every $_int"
    log "next: pocket-server service sync <git-url|dir|image>"
}

svc_config() {
    case "${1:-show}" in
        show)
            [ -f "$SVC_CONF" ] || ps_die "$E_CAP" "not set up yet: pocket-server service setup"
            cat "$SVC_CONF" ;;
        validate) config_validate ;;
        *) ps_die "$E_USAGE" "usage: service config show|validate" ;;
    esac
}

# config_validate - every key known and every value well-formed; 6 otherwise
config_validate() {
    [ -f "$SVC_CONF" ] || ps_die "$E_CAP" "not set up yet: pocket-server service setup"
    _bad=0
    while IFS= read -r _l; do
        case "$_l" in ''|'#'*) continue ;; esac
        _k=${_l%%=*}; _v=${_l#*=}
        case " $SVC_CONF_KEYS " in *" $_k "*) ;; *) err "unknown key: $_k"; _bad=1; continue ;; esac
        case "$_k" in
            profile)  case "$_v" in minimal|standard) ;; *) err "profile: $_v"; _bad=1 ;; esac ;;
            ingress)  case "$_v" in traefik|none) ;; *) err "ingress: $_v"; _bad=1 ;; esac ;;
            registry) case "$_v" in none|local|external) ;; *) err "registry: $_v"; _bad=1 ;; esac ;;
            interval) host_minutes "$_v" >/dev/null || { err "interval: $_v"; _bad=1; } ;;
            *_port)   case "$_v" in ''|*[!0-9]*) err "$_k: $_v"; _bad=1 ;; esac ;;
        esac
    done < "$SVC_CONF"
    [ "$_bad" = 0 ] || return "$E_INVALID"
    log "configuration is valid"
}
