#!/bin/sh
# tests/helpers.sh - shared sandbox and assertions for the service tests. Sourced.
# Sets ROOT (repo), T (throwaway dir, removed on exit), FAKEBIN (on PATH first) and
# moves every pocket-server state root into $T.

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
PS_ROOT=$ROOT; export PS_ROOT
T=$(mktemp -d "${TMPDIR:-/tmp}/ps.test.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT
FAKEBIN=$T/bin; mkdir -p "$FAKEBIN"
PATH=$FAKEBIN:$PATH
PS_SERVICE_ETC=$T/etc; PS_SERVICE_LIB=$T/lib; PS_SERVICE_RUN=$T/run; PS_SERVICE_CACHE=$T/cache
PS_ACTOR=tester; PS_REACH_DIR=$T/reach
export PS_SERVICE_ETC PS_SERVICE_LIB PS_SERVICE_RUN PS_SERVICE_CACHE PS_ACTOR PS_REACH_DIR PATH

fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check()  { _d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$_d"; else fail "$_d"; fi; }
refuse() { _d=$1; shift; if "$@" >/dev/null 2>&1; then fail "$_d"; else ok "$_d"; fi; }
rc_is()  { _want=$1; shift; "$@" >/dev/null 2>&1; [ $? = "$_want" ]; }
is()     { [ "$1" = "$2" ]; }
has()    { printf '%s\n' "$1" | grep -qF -- "$2"; }

# fake NAME [BODY] - a command on PATH that logs "NAME args" to $T/calls, then runs BODY
fake() {
    printf '#!/bin/sh\nprintf "%%s\\n" "%s $*" >> "%s/calls"\n%s\n' "$1" "$T" "${2:-}" > "$FAKEBIN/$1"
    chmod +x "$FAKEBIN/$1"
}
calls() { cat "$T/calls" 2>/dev/null; }
reset_calls() { : > "$T/calls"; }

# svc FUNCTION ARGS... - run a library function in its own process, as cmd/service
# would (locks released on exit, no terminal)
svc() {
    sh -c '. "$PS_ROOT/lib/common.sh"; . "$PS_ROOT/lib/service/load.sh"
           is_tty() { return 1; }; trap st_unlock_all EXIT; "$@"' svc "$@"
}

# svc_as ACCOUNT FUNCTION ARGS... - same, as another operator
svc_as() { _sa=$1; shift; ( PS_ACTOR=$_sa; export PS_ACTOR; svc "$@" ); }

done_tests() { [ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }; }
