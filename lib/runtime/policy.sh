#!/bin/sh
# policy.sh - what an app's Compose configuration may do on this device. Checked on
# the resolved configuration (`docker compose config --format json`) of the app's
# own layers, before pocket-server adds its integration. POSIX sh.
#
# Refused: privileged containers, host namespaces, dangerous capabilities, devices,
# the Docker socket, bind mounts or build contexts outside the revision, external
# networks/volumes, labels that would publish or update containers, and published
# ports unless the project allows them (`service deploy NAME --allow-ports`).

POLICY_JQ='
def bad($s; $what): "\($s): \($what)";
def inside($p): ($p == $root) or ($p | startswith($root + "/"));
def danger_caps: ["ALL","SYS_ADMIN","NET_ADMIN","SYS_MODULE","SYS_PTRACE","SYS_RAWIO","SYS_BOOT","SYS_TIME","DAC_READ_SEARCH","DAC_OVERRIDE","MAC_ADMIN","MAC_OVERRIDE","BPF","PERFMON","NET_RAW","SYSLOG","MKNOD"];
(.services // {} | to_entries[] | .key as $s | .value as $v |
  (if $v.privileged == true then bad($s; "privileged mode") else empty end),
  (["network_mode","pid","ipc","uts","userns_mode","cgroup"][] as $k
     | select(($v[$k] // "") == "host") | bad($s; "\($k): host")),
  (($v.cap_add // [])[] | ascii_upcase | ltrimstr("CAP_") | select(. as $c | danger_caps | index($c))
     | bad($s; "cap_add \(.)")),
  (if (($v.devices // []) | length) > 0 then bad($s; "devices") else empty end),
  (($v.security_opt // [])[] | select(test("unconfined")) | bad($s; "security_opt \(.)")),
  (if ($v.cgroup_parent // "") != "" then bad($s; "cgroup_parent") else empty end),
  (($v.volumes // [])[] | select(.type == "bind") | .source as $src
     | if ($src | test("docker\\.sock$")) then bad($s; "mounts the Docker socket")
       elif (inside($src) | not) then bad($s; "bind mount outside the project: \($src)")
       else empty end),
  (if ($v.build // null) != null then
     ($v.build.context // "") as $c
     | if ($c | test("^[a-z]+://")) then empty
       elif ($c != "" and (inside($c) | not)) then bad($s; "build context outside the project: \($c)")
       else empty end
   else empty end),
  (($v.build.additional_contexts // {}) | to_entries[] | .value
     | select(test("^[a-z-]+://|^docker-image:") | not) | select(inside(.) | not)
     | bad($s; "additional build context outside the project: \(.)")),
  (if $allow_ports != "yes" and (($v.ports // []) | length) > 0
     then bad($s; "publishes ports on the host (routes go through `service link`; or deploy with --allow-ports)")
     else empty end),
  (($v.labels // {}) | keys[] | select(startswith("traefik.") or startswith("com.centurylinklabs.watchtower."))
     | bad($s; "label \(.) is managed by pocket-server"))
),
(.networks // {} | to_entries[] | select(.value.external == true) | "network \(.key): external networks are not allowed"),
(.volumes // {} | to_entries[] | .key as $k | .value |
  (if .external == true then "volume \($k): external volumes are not allowed" else empty end),
  (if ((.driver_opts.device // "") != "" and (inside(.driver_opts.device) | not))
     then "volume \($k): driver_opts.device outside the project" else empty end)),
((.secrets // {}), (.configs // {}) | to_entries[] | select(.value.file != null) | select(inside(.value.file) | not)
  | "\(.key): file outside the project: \(.value.file)")
'

# policy_check JSON_FILE REVISION_DIR ALLOW_PORTS - violations on stdout; 6 when any
policy_check() {
    _pv=$(jq -r --arg root "$2" --arg allow_ports "$3" "$POLICY_JQ" "$1") || { err "could not read the Compose configuration"; return 1; }
    [ -n "$_pv" ] || return 0
    printf '%s\n' "$_pv"
    return "$E_INVALID"
}

# compose_services JSON_FILE - service names, one per line
compose_services() { jq -r '.services // {} | keys[]' "$1"; }

# compose_built JSON_FILE - services built from source, one per line
compose_built() { jq -r '.services // {} | to_entries[] | select(.value.build != null) | .key' "$1"; }

# compose_image JSON_FILE SERVICE - the image a service runs (or is tagged as when built)
compose_image() { jq -r --arg s "$2" '.services[$s].image // empty' "$1"; }
