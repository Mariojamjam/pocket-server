#!/bin/sh
# tests/source.sh - service sync with real Git fixtures (file://), local
# directories, credentials in order with fallback, the credential helper, the
# GitHub Device Flow against a fake GitHub, and OCI digests with a fake docker.
#   sh tests/source.sh
set -u
. "$(dirname -- "$0")/helpers.sh"
. "$ROOT/lib/common.sh"
. "$ROOT/lib/service/load.sh"
REAL_GIT=$(command -v git)
fake docker
fake sleep
is_tty() { return 1; }
G="$REAL_GIT -c user.name=t -c user.email=t@t -c init.defaultBranch=main -c protocol.file.allow=always"
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always

R=$T/repo; mkdir -p "$R"; $G -C "$R" init -q
printf 'services: {}\n' > "$R/compose.yaml"; $G -C "$R" add . && $G -C "$R" commit -qm one
C1=$($G -C "$R" rev-parse HEAD)
sync_() { svc svc_sync "$@" >/dev/null 2>&1; }

# --- public git ---
check "git: anonymous sync of a public repository" sync_ "file://$R" --source git --name app
check "git: the commit is materialized as an immutable revision" is "$(cat "$SVC_PROJECTS/app/revisions/$(printf %.12s "$C1")/.pocket-revision")" "$C1"
check "git: synced revision recorded" is "$(sget app synced_revision)" "$(printf %.12s "$C1")"
check "git: sync never runs docker" sh -c "! grep -q '^docker' '$T/calls'"
printf 'x\n' > "$R/new"; $G -C "$R" add . && $G -C "$R" commit -qm two; C2=$($G -C "$R" rev-parse HEAD)
check "git: re-sync by name fetches the new commit" sync_ app
check "git: the old revision is untouched" sh -c "[ -d '$SVC_PROJECTS/app/revisions/$(printf %.12s "$C1")' ] && [ ! -e '$SVC_PROJECTS/app/revisions/$(printf %.12s "$C1")/new' ] && [ -e '$SVC_PROJECTS/app/revisions/$(printf %.12s "$C2")/new' ]"
printf 'remote: Counting objects: 100%% (9/9), done.\rReceiving objects:  45%% (401/891), 30.10 MiB | 2.10 MiB/s\r' > "$T/progress"
check "git: progress bar from git's progress output" has "$(progress_frame "$T/progress" 0)" "[##########--------------] 45% Receiving objects  30.10 MiB | 2.10 MiB/s"
progress_strip "$T/progress"
check "git: progress lines are not mistaken for an auth failure (401/891)" is "$(auth_failure_kind "$T/progress")" other
printf 'y\n' > "$R/tty"; $G -C "$R" add . && $G -C "$R" commit -qm tty
_o=$(sh -c '. "$PS_ROOT/lib/common.sh"; . "$PS_ROOT/lib/service/load.sh"
    is_tty() { return 0; }; trap st_unlock_all EXIT; svc_sync app' 2>&1)
check "git: on a terminal, the fetch is announced and still syncs" sh -c "printf '%s' \"\$1\" | grep -q 'fetching file://.* (large repositories take a while)' && [ -e '$SVC_PROJECTS/app/revisions/$($G -C "$R" rev-parse --short=12 HEAD)/tty' ]" _ "$_o"
printf 'z\n' > "$R/lock"; $G -C "$R" add . && $G -C "$R" commit -qm lock
: > "$SVC_PROJECTS/app/source/repo.git/shallow.lock"
_o=$(svc svc_sync app 2>&1)
check "git: a lock left by an interrupted fetch is removed, with a warning, and the sync works" sh -c "printf '%s' \"\$1\" | grep -q 'removed a stale git lock' && [ ! -e '$SVC_PROJECTS/app/source/repo.git/shallow.lock' ] && [ -e '$SVC_PROJECTS/app/revisions/$($G -C "$R" rev-parse --short=12 HEAD)/lock' ]" _ "$_o"
$G -C "$R" branch dev "$C1"
sync_ "file://$R" --source git --branch dev --name app-dev
check "git: --branch tracks that branch" sh -c "grep -qx 'ref=dev' '$SVC_PROJECTS/app-dev/project.conf' && grep -qx 'synced_revision=$(printf %.12s "$C1")' '$SVC_PROJECTS/app-dev/state'"
check "git: same name, other source -> 5" rc_is 5 svc svc_sync "file://$T/other" --source git --name app

S=$T/sub; mkdir -p "$S"; $G -C "$S" init -q; printf '[submodule "x"]\n' > "$S/.gitmodules"; $G -C "$S" add . && $G -C "$S" commit -qm s
check "git: submodules are refused with exit 3" rc_is 3 svc svc_sync "file://$S" --source git --name sub
E=$T/esc; mkdir -p "$E"; $G -C "$E" init -q; ln -s ../../../etc/passwd "$E/leak"; $G -C "$E" add . && $G -C "$E" commit -qm e
check "git: a symlink leaving the tree is refused with exit 6" rc_is 6 svc svc_sync "file://$E" --source git --name esc
check "git: the refused revision is not kept" sh -c "! ls '$SVC_PROJECTS/esc/revisions/' | grep -q ."

# --- owners ---
check "owner: another operator is refused with 5" rc_is 5 svc_as mallory svc_sync app
svc_as mallory svc_sync app --force >/dev/null 2>&1
check "owner: --force works and is recorded" sh -c "grep -q 'mallory	force	ok' '$SVC_PROJECTS/app/history'"

# --- local directories ---
L=$T/site; mkdir -p "$L/sub"; printf 'a\n' > "$L/sub/a"
sync_ "$L" --name site; _r1=$(sget site synced_revision)
check "local: revision named by content" sh -c "printf '%s' '$_r1' | grep -Eq '^l[0-9a-f]{12}\$'"
sync_ site
check "local: same content, same revision" is "$(sget site synced_revision)" "$_r1"
printf 'b\n' > "$L/sub/a"; sync_ site
check "local: changed content, new revision" sh -c "[ '$(sget site synced_revision)' != '$_r1' ]"

check "urls: credentials are dropped, host lowercased" is "$(url_normalize 'https://user:secret@GitHub.com/u/r.git/')" "https://github.com/u/r.git"
check "urls: scp form to https" is "$(https_url git@github.com:u/r.git)" "https://github.com/u/r.git"
check "urls: https form to ssh for deploy keys" is "$(ssh_url https://github.com/u/r.git)" "git@github.com:u/r.git"
check "names: derived from the source" is "$(name_from_source https://github.com/u/My_App.git)" "my-app"
check "deploy key page for GitHub" is "$(deploy_key_page git@github.com:u/r.git)" "https://github.com/u/r/settings/keys/new"

# --- credentials ---
_ref=$(printf 'tok-123\n' | auth_token_login github.com --name gh-read 2>/dev/null | tail -n 1)
check "token: stored as tester/gh-read" is "$_ref" "tester/gh-read"
check "token: secret file is private" is "$(stat -c %a "$CRED_GIT/tester/gh-read/token")" 600
_h=$(printf 'protocol=https\nhost=github.com\n\n' | "$ROOT/libexec/git-credential-pocket" "$CRED_GIT/tester/gh-read" get)
check "helper: answers its own host" is "$_h" "username=x-access-token
password=tok-123"
check "helper: silent for another host" is "$(printf 'protocol=https\nhost=evil.example\n\n' | "$ROOT/libexec/git-credential-pocket" "$CRED_GIT/tester/gh-read" get)" ""
check "visibility: others do not see a personal credential" sh -c "PS_ACTOR=bob; export PS_ACTOR; . '$ROOT/lib/common.sh'; . '$ROOT/lib/service/load.sh'; ! cred_list | grep -q gh-read"

# credentials in order: a refused one, then a working one (fake git refuses "bad")
mkdir -p "$T/realbin"; ln -s "$REAL_GIT" "$T/realbin/git"
printf '#!/bin/sh\ncase "$*" in *tester/bad*ls-remote*) echo "fatal: Authentication failed" >&2; exit 128 ;; esac\nexec %s "$@"\n' "$REAL_GIT" > "$FAKEBIN/git"; chmod +x "$FAKEBIN/git"
printf 'bad\n' | auth_token_login github.com --name bad >/dev/null 2>&1
pset app auth "tester/bad tester/gh-read"
sync_ app
check "fallback: the refused credential is skipped and marked" sh -c "grep -q '^failed=.*refused' '$CRED_GIT/tester/bad/meta'"
check "fallback: the next credential is used and recorded" is "$(sget app last_auth)" "tester/gh-read"
pset app auth "tester/bad"
check "no credential works, no terminal -> 4" rc_is 4 svc svc_sync app
check "... and the project says auth_required" is "$(sget app update)" "auth_required"
check "logout: refused while a project uses it" rc_is 5 svc cred_remove tester/bad
svc svc_project_auth app remove tester/bad >/dev/null 2>&1; svc cred_remove tester/bad >/dev/null 2>&1
check "service auth: remove from the project, then logout works" sh -c "[ ! -d '$CRED_GIT/tester/bad' ]"
rm -f "$FAKEBIN/git"

# --- GitHub Device Flow against a fake GitHub ---
github_setup Iv1.test >/dev/null 2>&1
printf '0\n' > "$T/n"
fake curl 'n=$(cat '"$T"'/n); echo $((n + 1)) > '"$T"'/n
case "$*" in
  *device/code*) echo "device_code=dc1&user_code=ABCD-1234&verification_uri=https%3A%2F%2Fgithub.com%2Flogin%2Fdevice&expires_in=900&interval=5" ;;
  *refresh_token=ghr_1*) echo "access_token=ghu_2&expires_in=28800&refresh_token=ghr_2&refresh_token_expires_in=15897600" ;;
  *device_code=dc1*) case $n in 1) echo "error=authorization_pending" ;; 2) echo "error=slow_down&interval=10" ;; *) echo "access_token=ghu_1&expires_in=28800&refresh_token=ghr_1&refresh_token_expires_in=15897600" ;; esac ;;
esac'
reset_calls
_ref=$(auth_github_login 2>/dev/null | tail -n 1)
check "device flow: pending, slow_down, then a token" is "$(kv_get "$CRED_GIT/$_ref/tokens" access_token)" "ghu_1"
check "device flow: slow_down raises the polling interval" sh -c "grep -q '^sleep 10' '$T/calls'"
check "device flow: no client secret is ever sent" sh -c "! grep -q client_secret '$T/calls'"
check "device flow: tokens file is private" is "$(stat -c %a "$CRED_GIT/$_ref/tokens")" 600
kv_set "$CRED_GIT/$_ref/tokens" expires_at 1 && chmod 600 "$CRED_GIT/$_ref/tokens"
check "refresh: an expired token is renewed and rotated" sh -c "[ \"\$( . '$ROOT/lib/common.sh'; . '$ROOT/lib/service/load.sh'; github_access_token '$_ref')\" = ghu_2 ] && grep -qx refresh_token=ghr_2 '$CRED_GIT/$_ref/tokens'"
fake curl 'echo "error=bad_refresh_token"'
kv_set "$CRED_GIT/$_ref/tokens" expires_at 1
refuse "refresh: a refused refresh fails ..." sh -c ". '$ROOT/lib/common.sh'; . '$ROOT/lib/service/load.sh'; github_access_token '$_ref'"
check "... keeps the previous tokens and marks the credential" sh -c "grep -qx refresh_token=ghr_2 '$CRED_GIT/$_ref/tokens' && grep -q '^failed=refresh refused' '$CRED_GIT/$_ref/meta'"
fake curl 'case "$*" in *device/code*) echo "device_code=d&user_code=U&verification_uri=https%3A%2F%2Fevil.example%2Fx&interval=5" ;; esac'
refuse "device flow: a verification address off GitHub is refused" svc auth_github_login --name other

# --- OCI images ---
fake docker 'case "$*" in "buildx imagetools inspect ghcr.io/u/app:dev") printf "Name: x\nMediaType: y\nDigest:    sha256:0123456789abcdef0123\n" ;; esac'
check "oci: digest recorded without pulling" sync_ ghcr.io/u/app:dev --name img
check "oci: revision named by digest" is "$(sget img synced_revision)" "o0123456789ab"
check "oci: no pull happened" sh -c "! grep -q 'docker pull' '$T/calls'"

done_tests
