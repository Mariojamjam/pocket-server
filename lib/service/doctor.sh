#!/bin/sh
# doctor.sh - can this device run containers? Read-only (except --probe, which
# runs one throwaway container). POSIX sh.
#
# Host files are read under $PS_HOST_ROOT (empty on a real device) so the checks
# can run against fixtures.

SVC_VERSIONS=$PS_ROOT/config/service/versions
_HR=${PS_HOST_ROOT:-}

# image KEY - pinned image from config/service/versions
image_of() { kv_get "$SVC_VERSIONS" "$1"; }

_DOC_ROWS=          # "level|check|value|hint" lines
_DOC_FAILS=0
_doc() {
    _DOC_ROWS="$_DOC_ROWS$1|$2|$3|${4:-}
"
    [ "$1" != fail ] || _DOC_FAILS=$((_DOC_FAILS + 1))
}

# free megabytes on the filesystem holding PATH (or its nearest existing parent)
_doc_free_mb() {
    _dp=$1
    while [ ! -e "$_dp" ] && [ "$_dp" != / ]; do _dp=$(dirname "$_dp"); done
    df -Pk "$_dp" 2>/dev/null | awk 'NR == 2 {print int($4 / 1024)}'
}

doctor_host() {
    _a=$(uname -m)
    case "$_a" in
        aarch64|arm64|x86_64) _doc ok arch "$_a" ;;
        armv7l|armv6l)        _doc warn arch "$_a" "32-bit ARM: few images publish it; prefer a 64-bit OS" ;;
        *)                    _doc warn arch "$_a" "untested architecture" ;;
    esac

    case "${PS_OS:-unknown}" in
        alpine) _doc ok os alpine ;;
        *)      _doc warn os "${PS_OS:-unknown}" "no package backend: install docker and docker compose yourself" ;;
    esac

    _i=$(host_init)
    case "$_i" in
        systemd|openrc) _doc ok init "$_i" ;;
        *) _doc warn init none "no systemd or OpenRC: services and the update scheduler cannot be installed" ;;
    esac

    if [ "$(id -u)" = 0 ] || has_cmd sudo || has_cmd doas; then _doc ok privileges "$(id -un)"
    else _doc fail privileges "$(id -un)" "needs root, sudo or doas"
    fi

    _f=$(_doc_free_mb "$_HR$SVC_LIB")
    if [ -z "$_f" ]; then _doc warn disk unknown
    elif [ "$_f" -lt 512 ]; then _doc fail disk "${_f} MB free" "images and builds need space; free at least 2 GB"
    elif [ "$_f" -lt 2048 ]; then _doc warn disk "${_f} MB free" "little space for images and builds"
    else _doc ok disk "${_f} MB free"
    fi

    _m=$(awk '/^MemTotal:/ {print int($2 / 1024)}' "$_HR/proc/meminfo" 2>/dev/null)
    if [ -z "$_m" ]; then _doc warn memory unknown
    elif [ "$_m" -lt 1024 ]; then _doc warn memory "${_m} MB" "local builds may fail; prefer ready-made images"
    else _doc ok memory "${_m} MB"
    fi

    if [ -r "$_HR/sys/fs/cgroup/cgroup.controllers" ]; then
        _c=$(cat "$_HR/sys/fs/cgroup/cgroup.controllers")
        case " $_c " in *" memory "*) _cm=1 ;; *) _cm=0 ;; esac
        case " $_c " in *" pids "*) _cp=1 ;; *) _cp=0 ;; esac
        if [ "$_cm$_cp" = 11 ]; then _doc ok cgroups "v2: $_c"
        else _doc warn cgroups "v2: $_c" "memory or pids controller missing: no container limits"
        fi
    elif awk '$1 == "memory" && $4 == 1 {f = 1} END {exit !f}' "$_HR/proc/cgroups" 2>/dev/null; then
        _doc ok cgroups v1
    else
        _doc fail cgroups none "the kernel has no usable cgroups; containers cannot run"
    fi

    _miss=
    for _n in mnt pid net ipc uts; do [ -e "$_HR/proc/self/ns/$_n" ] || _miss="$_miss $_n"; done
    if [ -z "$_miss" ]; then _doc ok namespaces "mnt pid net ipc uts"
    else _doc fail namespaces "missing:$_miss" "the kernel lacks namespaces containers need"
    fi

    if [ -r "$_HR/proc/config.gz" ]; then
        _kc=$(gzip -dc "$_HR/proc/config.gz" 2>/dev/null)
        _miss=
        for _o in CONFIG_VETH CONFIG_BRIDGE CONFIG_OVERLAY_FS CONFIG_NF_NAT CONFIG_NETFILTER_XT_MATCH_ADDRTYPE; do
            printf '%s\n' "$_kc" | grep -Eq "^$_o=(y|m)" || _miss="$_miss $_o"
        done
        if [ -z "$_miss" ]; then _doc ok kernel "container options present"
        else _doc warn kernel "missing:$_miss" "container networking or storage may not work"
        fi
    else
        _doc info kernel "no /proc/config.gz" "kernel options not checked"
    fi
}

doctor_docker() {
    if ! has_cmd docker; then
        _doc fail docker "not installed" "pocket-server service setup"
        return
    fi
    _v=$(dk version --format '{{.Server.Version}}' 2>/dev/null)
    if [ -n "$_v" ]; then _doc ok docker "daemon $_v"
    else _doc fail docker "daemon not reachable" "start it: pocket-server service setup"
    fi
    _cv=$(dk compose version --short 2>/dev/null)
    if [ -n "$_cv" ]; then _doc ok compose "$_cv"
    else _doc fail compose "not installed" "pocket-server service setup"
    fi
    _bv=$(dk buildx version 2>/dev/null | awk '{print $2}')
    if [ -n "$_bv" ]; then _doc ok buildx "$_bv"
    else _doc warn buildx "not installed" "local builds use the classic builder; image checks are limited"
    fi
}

doctor_probe() {
    _img=$(image_of probe)
    if dk run --rm --network none "$_img" true >/dev/null 2>&1; then
        _doc ok probe "a container ran"
    else
        _doc fail probe "a container could not run" "see: docker run --rm $_img true"
    fi
}

doctor_print() {
    printf '%s' "$_DOC_ROWS" | while IFS='|' read -r _l _c _v _h; do
        [ -n "$_l" ] || continue
        printf '%-5s %-11s %s\n' "$_l" "$_c" "$_v"
        [ -z "$_h" ] || printf '      %-11s -> %s\n' '' "$_h"
    done
}

doctor_json() {
    printf '{"checks":['
    printf '%s' "$_DOC_ROWS" | awk 'NF' | {
        _sep=
        while IFS='|' read -r _l _c _v _h; do
            printf '%s{"check":%s,"level":%s,"value":%s,"hint":%s}' "$_sep" \
                "$(json_str "$_c")" "$(json_str "$_l")" "$(json_str "$_v")" "$(json_str "$_h")"
            _sep=,
        done
    }
    printf '],"failures":%s}\n' "$_DOC_FAILS"
}

svc_doctor() {
    _json=0; _probe=0
    for _arg in "$@"; do
        case "$_arg" in
            --json)  _json=1 ;;
            --probe) _probe=1 ;;
            *) ps_die "$E_USAGE" "usage: service doctor [--json] [--probe]" ;;
        esac
    done
    doctor_host
    doctor_docker
    [ "$_probe" = 0 ] || doctor_probe
    if [ "$_json" = 1 ]; then doctor_json; else doctor_print; fi
    [ "$_DOC_FAILS" = 0 ] || return "$E_CAP"
}
