#!/bin/sh
# ssh.sh - SSH access management. POSIX sh only. Sourced by cmd/ssh,
# cmd/bootstrap and cmd/enroll after lib/common.sh.
#
# Keys (per account, no root): the managed block of ~/.ssh/authorized_keys is the
# only state. One key per line, always four fields:
#     <options> <type> <base64> <name>
# Lines outside the block are never touched.
#
# Policy (admin): $PS_ROOT/ssh/sshd/10-pocket-server.conf is installed as an sshd
# drop-in. Works with systemd, OpenRC or a bare pidfile; sudo, doas or no root at
# all (Termux); needs the OpenSSH server.
#
# Overrides (tests): PS_SSH_DIR (default ~/.ssh), PS_SSHD_CONFIG.

SSH_MARKER="pocket-server ssh"
SSH_BEGIN="# >>> $SSH_MARKER >>>"
SSH_END="# <<< $SSH_MARKER <<<"
SSH_DEFAULT_OPTS="restrict,pty"     # restrict alone would also drop the pty
SSH_DROPIN_NAME="10-pocket-server.conf"

ssh_dir()         { printf '%s\n' "${PS_SSH_DIR:-$HOME/.ssh}"; }
ssh_auth_file()   { printf '%s\n' "$(ssh_dir)/authorized_keys"; }
ssh_config_file() { printf '%s\n' "$(ssh_dir)/config"; }

# ---------------------------------------------------------------- keys ----

# first non-comment line of a key file: "type base64 [comment]"
_ssh_keyline() { awk '!/^[[:space:]]*(#|$)/ {print; exit}' "$1"; }

# ssh_key_check FILE - 0 if FILE holds exactly one public key (no private key, no options)
ssh_key_check() {
    [ -r "$1" ] || { err "$1: not readable"; return 1; }
    if grep -q 'PRIVATE KEY' "$1"; then
        err "$1: contains a private key - refusing"; return 1
    fi
    _s_n=$(grep -cvE '^[[:space:]]*(#|$)' "$1")
    [ "$_s_n" = 1 ] || { err "$1: expected exactly one key line, found $_s_n"; return 1; }
    _ssh_keyline "$1" | awk '{exit !($1 ~ /^(ssh-|ecdsa-|sk-)/ && $2 ~ /^[A-Za-z0-9+\/=]+$/)}' \
        || { err "$1: not a plain public key line"; return 1; }
    if has_cmd ssh-keygen; then
        ssh-keygen -l -f "$1" >/dev/null 2>&1 || { err "$1: not a valid public key"; return 1; }
    fi
}

# key lines inside / outside the managed block
_ssh_block() {
    [ -r "$(ssh_auth_file)" ] || return 0
    awk -v b="$SSH_BEGIN" -v e="$SSH_END" \
        '$0==b {s=1; next} $0==e {s=0} s && NF && !/^[[:space:]]*#/' "$(ssh_auth_file)"
}
_ssh_manual() {
    [ -r "$(ssh_auth_file)" ] || return 0
    awk -v b="$SSH_BEGIN" -v e="$SSH_END" \
        '$0==b {s=1} !s && NF && !/^[[:space:]]*#/ {print} s && $0==e {s=0}' "$(ssh_auth_file)"
}

# one writer at a time; a half-written authorized_keys would lock people out
_ssh_lock() {
    mkdir -p "$(ssh_dir)" && chmod 700 "$(ssh_dir)" || return 1
    _s_i=0
    until mkdir "$(ssh_dir)/.pocket-server.lock" 2>/dev/null; do
        _s_i=$((_s_i + 1))
        if [ "$_s_i" -gt 10 ]; then
            err "authorized_keys is locked by another pocket-server ssh; if none is running, remove $(ssh_dir)/.pocket-server.lock"
            return 1
        fi
        sleep 1
    done
}
_ssh_unlock() { rmdir "$(ssh_dir)/.pocket-server.lock" 2>/dev/null; }

# _ssh_write_block CONTENT - replace the managed block; atomic (temp file + rename)
_ssh_write_block() {
    _s_f=$(ssh_auth_file); _s_t="$_s_f.ps_tmp.$$"
    (
        umask 077
        {
            [ -f "$_s_f" ] && awk -v b="$SSH_BEGIN" -v e="$SSH_END" \
                '$0==b {s=1} s && $0==e {s=0; next} !s {print}' "$_s_f"
            printf '%s\n' "$SSH_BEGIN"
            [ -n "$1" ] && printf '%s\n' "$1"
            printf '%s\n' "$SSH_END"
        } > "$_s_t"
    ) && mv -f "$_s_t" "$_s_f"
}

_ssh_name_ok() {
    case "$1" in ''|.*|-*|*[!A-Za-z0-9._@+-]*) return 1 ;; esac
}

# _ssh_add_parse FILE|- [NAME] [OPTIONS] - validate; sets _s_key ("type base64"), _s_name, _s_opts
# With - on a terminal it asks for the key to be pasted (one line) and, without NAME, for a name.
_ssh_add_parse() {
    _s_paste=0
    [ "$1" = - ] && [ -t 0 ] && _s_paste=1
    _s_tmp=$(mktemp "${TMPDIR:-/tmp}/ps.ssh.XXXXXX") || return 1
    if [ "$_s_paste" = 1 ]; then
        printf 'Paste the public key (one line) and press Enter:\n' >&2
        read -r _s_line || _s_line=
        printf '%s\n' "$_s_line" > "$_s_tmp"
    elif [ "$1" = - ]; then cat > "$_s_tmp"
    else cat "$1" > "$_s_tmp" || { rm -f "$_s_tmp"; return 1; }
    fi
    ssh_key_check "$_s_tmp" || { rm -f "$_s_tmp"; return 1; }
    _s_key=$(_ssh_keyline "$_s_tmp" | awk '{print $1, $2}')
    _s_name=${2:-$(_ssh_keyline "$_s_tmp" | awk '{print $3}')}
    _s_opts=${3:-$SSH_DEFAULT_OPTS}
    rm -f "$_s_tmp"
    if [ "$_s_paste" = 1 ] && [ -z "${2:-}" ]; then
        _s_def=$_s_name
        _ssh_name_ok "$_s_def" || _s_def=
        while :; do
            printf 'Name on this device%s: ' "${_s_def:+ [$_s_def]}" >&2
            read -r _s_name || return 1
            _s_name=${_s_name:-$_s_def}
            _ssh_name_ok "$_s_name" && break
            warn "use letters, digits and . _ @ + - (not starting with . or -)"
        done
    fi
    _ssh_name_ok "$_s_name" || {
        err "need a name of [A-Za-z0-9._@+-] (the key comment is unusable): pocket-server ssh add FILE NAME"
        return 1
    }
    case "$_s_opts" in
        *[[:space:]]*|*\'*) err "options cannot contain spaces or single quotes: $_s_opts"; return 1 ;;
    esac
}

# _ssh_add_entry OPTIONS KEY NAME - append one validated entry to the block
_ssh_add_entry() {
    _ssh_lock || return 1
    _s_cur=$(_ssh_block)
    _s_dup=$(printf '%s\n' "$_s_cur" | awk -v n="$3" -v k="${2#* }" '$4==n || $3==k {print $4; exit}')
    if [ -n "$_s_dup" ]; then
        _ssh_unlock
        err "already managed as '$_s_dup' (same name or same key); remove it first"
        return 1
    fi
    _s_new="$1 $2 $3"
    [ -n "$_s_cur" ] && _s_new="$_s_cur
$_s_new"
    _ssh_write_block "$_s_new"; _s_rc=$?
    chmod 600 "$(ssh_auth_file)" 2>/dev/null
    _ssh_unlock
    [ "$_s_rc" = 0 ] || { err "could not write $(ssh_auth_file)"; return 1; }
    log "added $3 for $(id -un) (active now)"
    if _ssh_manual | grep -qF " ${2#* }"; then
        warn "the same key also exists as a manual line outside the managed block (left untouched)"
    fi
}

# ssh_add FILE|- [NAME] [OPTIONS] - authorize a public key for this account
ssh_add() {
    _ssh_add_parse "$@" && _ssh_add_entry "$_s_opts" "$_s_key" "$_s_name"
}

# ssh_remove NAME - revoke a managed key
ssh_remove() {
    _ssh_lock || return 1
    _s_cur=$(_ssh_block)
    if ! printf '%s\n' "$_s_cur" | awk -v n="$1" '$4==n {f=1} END {exit !f}'; then
        _ssh_unlock; err "no managed key named '$1'"; return 1
    fi
    _ssh_write_block "$(printf '%s\n' "$_s_cur" | awk -v n="$1" '$4!=n')"; _s_rc=$?
    _ssh_unlock
    [ "$_s_rc" = 0 ] || { err "could not write $(ssh_auth_file)"; return 1; }
    log "removed $1 for $(id -un) (revoked now; open sessions stay up)"
}

ssh_list() {
    printf '%-30s %-52s %s\n' NAME FINGERPRINT OPTIONS
    _ssh_block | while read -r _s_o _s_t _s_k _s_n _s_x; do
        if [ -z "$_s_n" ] || [ -n "$_s_x" ]; then
            warn "malformed line in the managed block (want: options type key name): $_s_o $_s_t ..."
            continue
        fi
        _s_fp=
        has_cmd ssh-keygen && _s_fp=$(printf '%s %s\n' "$_s_t" "$_s_k" | ssh-keygen -l -f - 2>/dev/null | awk '{print $2}')
        printf '%-30s %-52s %s\n' "$_s_n" "${_s_fp:--}" "$_s_o"
    done
    _s_m=$(_ssh_manual | grep -c .)
    [ "$_s_m" = 0 ] || printf '(+ %s manual line(s) outside the managed block, not managed here)\n' "$_s_m"
}

# ssh_as ACCOUNT CODE - run lib code as another account (root, sudo or doas).
# The code travels on stdin, so the other account needs no access to this repo.
ssh_as() {
    id "$1" >/dev/null 2>&1 || { err "no such account: $1"; return 1; }
    { cat "$PS_ROOT/lib/common.sh" "$PS_ROOT/lib/ssh.sh"; printf 'cd /\n%s\n' "$2"; } |
    if [ "$1" = "$(id -un)" ]; then sh -s
    elif [ "$(id -u)" = 0 ]; then su -s /bin/sh "$1" -c 'sh -s'
    elif has_cmd sudo; then sudo -H -u "$1" sh -s
    elif has_cmd doas; then doas -u "$1" sh -s
    else err "need root, sudo or doas to act for another account"; return 1
    fi
}

# ssh_host - fingerprints of this machine's host keys, to verify a first connection
ssh_host() {
    for _s_f in "$(dirname "$(ssh_sshd_config)")"/ssh_host_*_key.pub; do
        [ -r "$_s_f" ] && ssh-keygen -l -f "$_s_f"
    done
}

# -------------------------------------------------------------- policy ----

ssh_sshd_config() {
    if [ -n "${PS_SSHD_CONFIG:-}" ]; then printf '%s\n' "$PS_SSHD_CONFIG"
    elif [ -n "${PREFIX:-}" ] && [ -f "$PREFIX/etc/ssh/sshd_config" ]; then printf '%s\n' "$PREFIX/etc/ssh/sshd_config"
    else printf '%s\n' /etc/ssh/sshd_config
    fi
}
ssh_dropin_dst() { printf '%s/sshd_config.d/%s\n' "$(dirname "$(ssh_sshd_config)")" "$SSH_DROPIN_NAME"; }

# the OpenSSH server binary (Alpine's PAM build is sshd.pam; often outside a user's PATH)
ssh_sshd_bin() {
    for _s_b in sshd sshd.pam; do
        command -v "$_s_b" 2>/dev/null && return 0
        for _s_p in /usr/sbin /usr/bin /usr/local/sbin "${PREFIX:-/nonexistent}/bin"; do
            [ -e "$_s_p/$_s_b" ] && { printf '%s\n' "$_s_p/$_s_b"; return 0; }
        done
    done
    return 1
}

# run as root: directly when already root or when the sshd config dir is ours (Termux)
_ssh_root() {
    if [ "$(id -u)" = 0 ] || [ -w "$(dirname "$(ssh_sshd_config)")" ]; then "$@"
    elif has_cmd sudo; then sudo "$@"
    elif has_cmd doas; then doas "$@"
    else err "need root: no sudo or doas found"; return 1
    fi
}

# reload sshd so it rereads its config; open sessions survive
ssh_reload() {
    if has_cmd systemctl && [ -d /run/systemd/system ]; then
        for _s_u in sshd ssh; do
            systemctl cat "$_s_u.service" >/dev/null 2>&1 || continue
            _ssh_root systemctl try-reload-or-restart "$_s_u.service"; return
        done
    elif has_cmd rc-service; then
        _ssh_root rc-service sshd reload; return
    fi
    for _s_p in /run/sshd.pid /var/run/sshd.pid "${PREFIX:-/nonexistent}/var/run/sshd.pid"; do
        [ -r "$_s_p" ] || continue
        _ssh_root kill -HUP "$(cat "$_s_p")"; return
    done
    warn "could not find how to reload sshd; restart it by hand"
    return 1
}

# the drop-in only works if sshd_config includes sshd_config.d; offer to add the line
_ssh_include_ensure() {
    _s_cfg=$(ssh_sshd_config)
    _ssh_root grep -qiE '^[[:space:]]*Include[[:space:]]+.*sshd_config\.d/' "$_s_cfg" && return 0
    _s_line="Include $(dirname "$_s_cfg")/sshd_config.d/*.conf"
    if [ ! -t 0 ]; then
        err "$_s_cfg does not include sshd_config.d; add this as its FIRST line:  $_s_line"
        return 1
    fi
    printf '%s does not include sshd_config.d. Add "%s" as its first line? [y/N] ' "$_s_cfg" "$_s_line"
    read -r _s_a || _s_a=
    case "$_s_a" in y|Y|yes|s|S|sim) ;; *) err "policy not applied"; return 1 ;; esac
    _s_tmp=$(mktemp "${TMPDIR:-/tmp}/ps.ssh.XXXXXX") || return 1
    { printf '%s\n' "$_s_line"; _ssh_root cat "$_s_cfg"; } > "$_s_tmp"
    _ssh_root cp -p "$_s_cfg" "$_s_cfg.pocket-server.bak" && _ssh_root cp "$_s_tmp" "$_s_cfg"; _s_rc=$?
    rm -f "$_s_tmp"
    [ "$_s_rc" = 0 ] && log "Include added (original saved as $_s_cfg.pocket-server.bak)"
    return "$_s_rc"
}

# put the previous drop-in back (or remove ours if there was none)
_ssh_restore_dropin() {
    _s_dst=$(ssh_dropin_dst)
    if _ssh_root test -f "$_s_dst.bak"; then
        _ssh_root mv -f "$_s_dst.bak" "$_s_dst"
    else
        _ssh_root rm -f "$_s_dst"
    fi
}

# warn about every policy keyword that sshd does not actually use (another line wins)
ssh_policy_effective() {
    _s_bin=$(ssh_sshd_bin) || { err "OpenSSH sshd not found"; return 1; }
    _s_eff=$(_ssh_root "$_s_bin" -T -f "$(ssh_sshd_config)" 2>/dev/null) \
        || { warn "could not read sshd's effective config"; return 1; }
    _s_bad=0
    while read -r _s_k _s_v; do
        _s_got=$(printf '%s\n' "$_s_eff" | awk -v k="$_s_k" 'tolower($1)==k {print $2; exit}')
        [ "$_s_got" = "$_s_v" ] && continue
        warn "sshd uses '$_s_k ${_s_got:-?}' but the policy wants '$_s_v' (another config line wins)"
        _s_bad=1
    done <<EOF
$(awk '!/^[[:space:]]*(#|$)/ {print tolower($1), $2}' "$PS_ROOT/ssh/sshd/$SSH_DROPIN_NAME")
EOF
    [ "$_s_bad" = 0 ] && log "sshd is using every policy value"
    return "$_s_bad"
}

# ssh_policy_apply - install the drop-in, validate with sshd -t, reload, verify
ssh_policy_apply() {
    _s_src="$PS_ROOT/ssh/sshd/$SSH_DROPIN_NAME"; _s_dst=$(ssh_dropin_dst)
    [ -r "$_s_src" ] || { err "missing $_s_src"; return 1; }
    _s_bin=$(ssh_sshd_bin) || { err "OpenSSH sshd not found (another ssh server, e.g. dropbear, is not supported)"; return 1; }
    if [ "$(id -u)" = 0 ] && [ -z "${SUDO_USER:-}${DOAS_USER:-}" ] \
        && grep -qiE '^[[:space:]]*PermitRootLogin[[:space:]]+no' "$_s_src"; then
        err "you are logged in as root and this policy disables root login; run it from a regular account with sudo/doas"
        return 1
    fi
    _ssh_include_ensure || return 1
    if _ssh_root cmp -s "$_s_src" "$_s_dst"; then
        log "sshd policy already installed"
    else
        if _ssh_root test -f "$_s_dst"; then
            _ssh_root cp -p "$_s_dst" "$_s_dst.bak"
        else
            _ssh_root rm -f "$_s_dst.bak"
        fi
        _ssh_root mkdir -p "$(dirname "$_s_dst")" && _ssh_root install -m 0644 "$_s_src" "$_s_dst" \
            || { err "could not install $_s_dst"; _ssh_restore_dropin; return 1; }
        if ! _ssh_root "$_s_bin" -t -f "$(ssh_sshd_config)"; then
            err "sshd rejected the new config; previous policy restored"
            _ssh_restore_dropin; return 1
        fi
        ssh_reload || { err "reload failed (the config is valid; reload sshd by hand)"; return 1; }
        log "sshd policy installed and reloaded (undo: pocket-server ssh policy rollback)"
    fi
    ssh_policy_effective
}

ssh_policy_rollback() {
    _s_bin=$(ssh_sshd_bin) || { err "OpenSSH sshd not found"; return 1; }
    _ssh_restore_dropin
    _ssh_root "$_s_bin" -t -f "$(ssh_sshd_config)" || { err "sshd config invalid after rollback"; return 1; }
    ssh_reload && log "policy rolled back and sshd reloaded"
}

ssh_policy_status() {
    if _ssh_root cmp -s "$PS_ROOT/ssh/sshd/$SSH_DROPIN_NAME" "$(ssh_dropin_dst)"; then
        log "policy installed and current: $(ssh_dropin_dst)"
    else
        warn "policy missing or different from the repo (run: pocket-server ssh policy apply)"
    fi
    ssh_policy_effective
}

# ------------------------------------------------- client ~/.ssh/config ----

# ssh_alias_taken ALIAS - 0 if ~/.ssh/config already defines "Host ALIAS" outside our own block
ssh_alias_taken() {
    [ -r "$(ssh_config_file)" ] || return 1
    awk -v a="$1" -v b="# >>> pocket-server host $1 >>>" -v e="# <<< pocket-server host $1 <<<" '
        $0==b {s=1}
        !s && tolower($1)=="host" {for (i=2; i<=NF; i++) if ($i==a) f=1}
        $0==e {s=0}
        END {exit !f}' "$(ssh_config_file)"
}

# ssh_config_alias ALIAS ADDRESS USER KEYFILE [PORT] - write (or replace) our Host block
ssh_config_alias() {
    if ssh_alias_taken "$1"; then
        err "Host $1 is already defined in $(ssh_config_file) outside pocket-server's block"
        return 1
    fi
    mkdir -p "$(ssh_dir)" && chmod 700 "$(ssh_dir)"
    [ -f "$(ssh_config_file)" ] && cp -p "$(ssh_config_file)" "$(ssh_config_file).pocket-server.bak"
    _s_port=
    [ -n "${5:-}" ] && [ "$5" != 22 ] && _s_port="
    Port $5"
    inject_block "$(ssh_config_file)" "pocket-server host $1" "Host $1
    HostName $2
    User $3$_s_port
    IdentityFile $4
    IdentitiesOnly yes"
    chmod 600 "$(ssh_config_file)"
    log "alias '$1' written to $(ssh_config_file)"
}
