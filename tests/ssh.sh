#!/bin/sh
# tests/ssh.sh - behavior checks for lib/ssh.sh in a throwaway sandbox (no root, no
# real ~/.ssh, no real sshd config).
#   sh tests/ssh.sh
set -u

PS_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
export PS_ROOT
. "$PS_ROOT/lib/common.sh"
. "$PS_ROOT/lib/ssh.sh"

T=$(mktemp -d "${TMPDIR:-/tmp}/ps.sshtest.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT
PS_SSH_DIR=$T/home/.ssh; PS_SSHD_CONFIG=$T/etc/sshd_config
export PS_SSH_DIR PS_SSHD_CONFIG
mkdir -p "$PS_SSH_DIR" "$T/etc"
ssh_reload() { :; }         # never touch a real sshd

AK=$PS_SSH_DIR/authorized_keys
fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check()  { _d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$_d"; else fail "$_d"; fi; }
refuse() { _d=$1; shift; if "$@" >/dev/null 2>&1; then fail "$_d"; else ok "$_d"; fi; }

ssh-keygen -q -t ed25519 -N '' -C a@test -f "$T/a" && ssh-keygen -q -t ed25519 -N '' -C b@test -f "$T/b"
printf 'ssh-ed25519 AAAAFOREIGN manual-key\n' > "$AK"

# --- keys ---
check  "add authorizes a key"            ssh_add "$T/a.pub"
check  "default options are restrict,pty" grep -q '^restrict,pty ssh-ed25519 [^ ]* a@test$' "$AK"
check  "manual line outside block kept"  grep -q '^ssh-ed25519 AAAAFOREIGN manual-key$' "$AK"
check  "file is 0600"                    [ "$(stat -c %a "$AK" 2>/dev/null || stat -f %Lp "$AK")" = 600 ]
refuse "same name is refused"            ssh_add "$T/b.pub" a@test
refuse "same key is refused"             ssh_add "$T/a.pub" other
check  "custom name and options"         ssh_add "$T/b.pub" b-net 'restrict,pty,from="10.0.0.0/8"'
check  "options are written as given"    grep -q '^restrict,pty,from="10.0.0.0/8" ssh-ed25519 [^ ]* b-net$' "$AK"
cp "$T/a" "$T/priv.pub"
refuse "private key is refused"          ssh_add "$T/priv.pub" x
refuse "options with spaces are refused" ssh_add "$T/b.pub" c 'command="a b"'
refuse "bad name is refused"             ssh_add "$T/b.pub" 'bad name'
before=$(cat "$AK")
refuse "removing an unknown name fails"  ssh_remove nope
check  "failed operations change nothing" [ "$before" = "$(cat "$AK")" ]
check  "remove revokes only that key"    sh -c ". '$PS_ROOT/lib/common.sh'; . '$PS_ROOT/lib/ssh.sh'; ssh_remove a@test && ! grep -q 'a@test' '$AK' && grep -q 'b-net' '$AK' && grep -q AAAAFOREIGN '$AK'"
check  "no lock or temp file left"       sh -c "[ ! -e '$PS_SSH_DIR/.pocket-server.lock' ] && ! ls '$PS_SSH_DIR' | grep -q ps_tmp"
check  "list shows name and manual count" sh -c ". '$PS_ROOT/lib/common.sh'; . '$PS_ROOT/lib/ssh.sh'; ssh_list | grep -q '^b-net ' && ssh_list | grep -q '1 manual line'"
check  "ssh_as runs lib code for an account" sh -c ". '$PS_ROOT/lib/common.sh'; . '$PS_ROOT/lib/ssh.sh'; ssh_as \"\$(id -un)\" ssh_list | grep -q '^b-net '"
ssh-keygen -q -t ed25519 -N '' -C c@test -f "$T/c" && ssh-keygen -q -t ed25519 -N '' -C 'has space' -f "$T/d"
check  "add - reads a redirected key"    sh -c ". '$PS_ROOT/lib/common.sh'; . '$PS_ROOT/lib/ssh.sh'; ssh_add - < '$T/c.pub' && grep -q ' c@test\$' '$AK'"

# --- pasting on a terminal (needs util-linux script for a pty) ---
if script --version 2>/dev/null | grep -q util-linux; then
    paste_add() { printf '%s\n' "$@" | script -qec "sh -c \". '$PS_ROOT/lib/common.sh'; . '$PS_ROOT/lib/ssh.sh'; ssh_add -\"" /dev/null; }
    paste_add "$(cat "$T/d.pub")" 'bad name' d-pasted >/dev/null 2>&1
    check  "pasted key is added under the name typed" grep -q '^restrict,pty ssh-ed25519 [^ ]* d-pasted$' "$AK"
else
    printf 'skip paste check (no util-linux script)\n'
fi

# --- client alias ---
printf 'Host mine\n    HostName 1.2.3.4\n' > "$PS_SSH_DIR/config"
ssh_config_alias phone 10.0.0.2 alice "$T/a" >/dev/null 2>&1; ssh_config_alias phone 10.0.0.3 alice "$T/a" 2222 >/dev/null 2>&1
check  "alias block replaced, not duplicated" sh -c "[ \$(grep -c '^Host phone\$' '$PS_SSH_DIR/config') = 1 ] && grep -q 10.0.0.3 '$PS_SSH_DIR/config' && grep -q 'Port 2222' '$PS_SSH_DIR/config' && grep -q '^Host mine' '$PS_SSH_DIR/config'"
refuse "alias defined elsewhere is refused" ssh_config_alias mine 10.0.0.9 alice "$T/a"

# --- policy (needs a local OpenSSH sshd binary; it is never started) ---
if ssh_sshd_bin >/dev/null 2>&1; then
    ssh-keygen -q -t ed25519 -N '' -f "$T/etc/hostkey"
    printf 'HostKey %s\n' "$T/etc/hostkey" > "$PS_SSHD_CONFIG"
    refuse "missing Include is refused without a terminal" ssh_policy_apply </dev/null
    printf 'Include %s/etc/sshd_config.d/*.conf\nHostKey %s\n' "$T" "$T/etc/hostkey" > "$PS_SSHD_CONFIG"
    check  "policy installs, passes sshd -t and is effective" ssh_policy_apply </dev/null
    check  "installed drop-in equals the repo policy" cmp -s "$PS_ROOT/ssh/sshd/$SSH_DROPIN_NAME" "$(ssh_dropin_dst)"
    printf 'MaxAuthTries 9\nInclude %s/etc/sshd_config.d/*.conf\nHostKey %s\n' "$T" "$T/etc/hostkey" > "$PS_SSHD_CONFIG"
    refuse "a config line that overrides the policy is reported" ssh_policy_effective
    check  "rollback removes the drop-in"   sh -c ". '$PS_ROOT/lib/common.sh'; . '$PS_ROOT/lib/ssh.sh'; ssh_reload() { :; }; ssh_policy_rollback && [ ! -e '$(ssh_dropin_dst)' ]"
else
    printf 'skip policy checks (no OpenSSH sshd here)\n'
fi

[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
