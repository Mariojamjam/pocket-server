#!/bin/sh
# overview.sh - `service overview`: one read-only snapshot of the device, the gateway and
# every project, as JSON for the dashboard (lib/service/tui.sh). It writes no state:
# unlike `service status`, nothing is recorded. POSIX sh.

# _ov_battery - percent of the first battery the kernel reports, or nothing
_ov_battery() {
    for _ob in /sys/class/power_supply/*; do
        [ -r "$_ob/type" ] && [ "$(cat "$_ob/type" 2>/dev/null)" = Battery ] || continue
        [ -r "$_ob/capacity" ] && { cat "$_ob/capacity"; return 0; }
    done
    return 0
}

# _ov_docker - ok | down | missing
_ov_docker() {
    has_cmd docker || { printf 'missing'; return 0; }
    if dk info >/dev/null 2>&1; then printf 'ok'; else printf 'down'; fi
}

# _ov_num VALUE - VALUE as a JSON number, null when it is not one
_ov_num() { case "$1" in ''|*[!0-9]*) printf 'null' ;; *) printf '%s' "$1" ;; esac; }

# _ov_project NAME - one project as a JSON object
_ov_project() {
    _op=$1
    printf '{"name":%s,"owner":%s,"source":%s,"compose":%s,' \
        "$(json_str "$_op")" "$(json_str "$(pget "$_op" owner)")" "$(json_str "$(pget "$_op" source_url)")" \
        "$(json_str "$(pget "$_op" compose_project)")"
    printf '"desired":%s,"runtime":%s,"operation":%s,"update":%s,' \
        "$(json_str "$(sget "$_op" desired)")" "$(json_str "$(_observed "$_op")")" \
        "$(json_str "$(sget "$_op" operation)")" "$(json_str "$(sget "$_op" update)")"
    _oi=$(pget "$_op" interval); [ -n "$_oi" ] || _oi=$(conf interval 5m)
    printf '"watch":%s,"interval":%s,"release":%s,"previousRelease":%s,' \
        "$(json_str "$(pget "$_op" watch)")" "$(json_str "$_oi")" \
        "$(json_str "$(sget "$_op" active_release)")" "$(json_str "$(sget "$_op" previous_release)")"
    printf '"revisions":{"remote":%s,"synced":%s,"active":%s},"routes":[' \
        "$(json_str "$(sget "$_op" remote_revision)")" "$(json_str "$(sget "$_op" synced_revision)")" \
        "$(json_str "$(sget "$_op" active_revision)")"
    routes_list "$_op" | { _rs=; while read -r _h _pa _s _po _vi; do
        printf '%s{"host":%s,"path":%s,"service":%s,"port":%s,"visibility":%s}' "$_rs" \
            "$(json_str "$_h")" "$(json_str "$_pa")" "$(json_str "$_s")" "$(_ov_num "$_po")" "$(json_str "$_vi")"
        _rs=,
    done; }
    printf ']}'
}

# svc_overview - the whole snapshot on stdout
svc_overview() {
    [ $# -eq 0 ] || ps_die "$E_USAGE" "usage: service overview"
    _dock=$(_ov_docker)
    printf '{"generatedAt":%s,"host":{"docker":%s,"freeMb":%s,"battery":%s},"infrastructure":[' \
        "$(json_str "$(date -u +%Y-%m-%dT%H:%M:%SZ)")" "$(json_str "$_dock")" \
        "$(_ov_num "$(_doc_free_mb "$SVC_LIB")")" "$(_ov_num "$(_ov_battery)")"
    if [ "$_dock" = ok ]; then
        dk ps -a --filter "label=com.docker.compose.project=$INFRA_PROJECT" --format '{{.Names}}|{{.State}}' 2>/dev/null |
        { _is=; while IFS='|' read -r _n _s; do
            [ -n "$_n" ] || continue
            printf '%s{"name":%s,"state":%s}' "$_is" "$(json_str "$_n")" "$(json_str "$_s")"
            _is=,
        done; }
    fi
    printf '],"projects":['
    _ps=
    for _pn in $(project_list); do
        printf '%s' "$_ps"; _ov_project "$_pn"; _ps=,
    done
    printf ']}\n'
}
