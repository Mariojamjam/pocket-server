#!/bin/sh
# tests/service.sh - state files, locks, operator checks, the service command and
# doctor, in a sandbox with fake host files and fake docker.
#   sh tests/service.sh
set -u
. "$(dirname -- "$0")/helpers.sh"
. "$ROOT/lib/common.sh"
. "$ROOT/lib/service/load.sh"

# --- key=value state ---
F=$T/kv
kv_set "$F" a 1; kv_set "$F" b 'x y=z'; kv_set "$F" a 2
check "kv: set replaces in place of adding" is "$(cat "$F")" "b=x y=z
a=2"
check "kv: get returns everything after the first =" is "$(kv_get "$F" b)" "x y=z"
check "kv: a key prefix does not match another key" sh -c ". '$ROOT/lib/common.sh'; . '$ROOT/lib/service/state.sh'; kv_set '$F' ab 3; [ \"\$(kv_get '$F' a)\" = 2 ]"
refuse "kv: newlines in values are refused" kv_set "$F" c "1
2"
for i in 1 2 3 4 5 6 7 8; do sh -c ". '$ROOT/lib/common.sh'; . '$ROOT/lib/service/state.sh'; kv_set '$F' k$i $i" & done; wait
check "kv: concurrent writers leave a parseable file" sh -c "! grep -v '^[a-z0-9]*=' '$F'"

# --- locks ---
check "lock: taken"                   st_lock proj
check "lock: re-entrant in one process" st_lock proj
check "lock: busy for another process -> 5" rc_is 5 sh -c ". '$ROOT/lib/common.sh'; . '$ROOT/lib/service/state.sh'; st_lock proj"
st_unlock proj
check "lock: free after unlock" sh -c ". '$ROOT/lib/common.sh'; . '$ROOT/lib/service/state.sh'; st_lock proj"
mkdir -p "$SVC_RUN/locks/dead.lock"; printf '999999\n' > "$SVC_RUN/locks/dead.lock/pid"
check "lock: a dead owner's lock is recovered" sh -c ". '$ROOT/lib/common.sh'; . '$ROOT/lib/service/state.sh'; st_lock dead"

# --- operators ---
printf 'wheel:x:10:alice\n' > "$T/group"
PS_GROUP_FILE=$T/group
check "operators: anyone before the group exists" ps_may_operate alice
printf 'pocket-deployers:x:990:\n' >> "$T/group"
check "operators: root always"        ps_may_operate root
refuse "operators: non-member refused" ps_may_operate nobody
check "actor: SUDO_USER wins over the current account" sh -c ". '$ROOT/lib/common.sh'; . '$ROOT/lib/service/state.sh'; unset PS_ACTOR; SUDO_USER=bob; [ \"\$(ps_actor)\" = bob ]"

hist_add demo deploy ok "release-001"
check "history: actor and operation recorded" sh -c "cut -f2-5 '$SVC_PROJECTS/demo/history' | grep -qx 'tester	deploy	ok	release-001'"

# --- the command ---
S="$ROOT/pocket-server service"
check "service: listed by the dispatcher" sh -c "'$ROOT/pocket-server' | grep -q '^  service '"
check "service: unknown verb exits 2" rc_is 2 $S frobnicate
check "service: -h prints usage" sh -c "$S -h | grep -q 'service sync SOURCE'"

# --- doctor against fixture host files ---
H=$T/host; mkdir -p "$H/proc/self/ns" "$H/sys/fs/cgroup"
printf 'MemTotal:        3900000 kB\n' > "$H/proc/meminfo"
for n in mnt pid net ipc uts; do : > "$H/proc/self/ns/$n"; done
printf 'cpu memory pids\n' > "$H/sys/fs/cgroup/cgroup.controllers"
fake sudo
fake docker 'case "$1 $2" in "version --format") echo 29.0.0 ;; "compose version") echo 2.30.0 ;; "buildx version") echo "github.com/docker/buildx v0.19 x" ;; "run --rm") exit 0 ;; esac'
_o=$(PS_HOST_ROOT=$H $S doctor --probe); _rc=$?
check "doctor: healthy fixture exits 0" is "$_rc" 0
check "doctor: reports memory and cgroups" sh -c "printf '%s\n' \"\$1\" | grep -q '^ok    memory      3808 MB' && printf '%s\n' \"\$1\" | grep -q '^ok    cgroups     v2'" _ "$_o"
check "doctor: the probe runs the pinned image without network" sh -c "grep -q 'docker run --rm --network none busybox:1.37.0@sha256:' '$T/calls'"
rm -f "$H/sys/fs/cgroup/cgroup.controllers" "$H/proc/self/ns/pid"
_o=$(PS_HOST_ROOT=$H $S doctor); _rc=$?
check "doctor: no cgroups or namespaces -> exit 3" is "$_rc" 3
check "doctor: says what is missing and what to do" sh -c "printf '%s\n' \"\$1\" | grep -q 'missing: pid' && printf '%s\n' \"\$1\" | grep -q 'cannot run'" _ "$_o"
fake docker 'exit 1'
check "doctor: no daemon is a failure" rc_is 3 env PS_HOST_ROOT="$ROOT/tests" $S doctor
_j=$(PS_HOST_ROOT=$H $S doctor --json)
check "doctor --json: one object per check and a failure count" sh -c "printf '%s' \"\$1\" | grep -q '^{\"checks\":\[{\"check\":\"arch\"' && printf '%s' \"\$1\" | grep -q '\"failures\":[1-9]'" _ "$_j"

# --- setup: profile defaults (stops before packages are installed) ---
setup_conf() { SETUP_ARGS="$*"; export SETUP_ARGS
               svc eval '_setup_packages() { return 9; }; svc_setup $SETUP_ARGS' >/dev/null 2>&1
               printf '%s %s' "$(kv_get "$SVC_CONF" ingress)" "$(kv_get "$SVC_CONF" registry)"; }
check "setup: minimal records no gateway and no registry" is "$(setup_conf --profile minimal)" "none none"
check "setup: moving to standard turns the gateway and registry on" is "$(setup_conf --profile standard)" "traefik local"
check "setup: standard keeps an ingress chosen earlier" is "$(setup_conf --profile standard --ingress none; setup_conf)" "none localnone local"
rm -f "$SVC_CONF"
check "setup: with no flags, the profile is standard" is "$(setup_conf; kv_get "$SVC_CONF" profile)" "traefik localstandard"
done_tests
