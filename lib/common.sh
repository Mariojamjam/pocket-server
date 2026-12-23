#!/bin/sh
# common.sh - shared helpers for pocket-server. POSIX sh only.
# Sourced by bootstrap.sh; expects PS_ROOT to be set to the repo root.

# --- logging ---
log()  { printf '\033[1;32m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; }

has_cmd() { command -v "$1" >/dev/null 2>&1; }

# run a command as root (directly, sudo or doas)
as_root() {
    if [ "$(id -u)" = 0 ]; then "$@"
    elif has_cmd sudo; then sudo "$@"
    elif has_cmd doas; then doas "$@"
    else err "need root: no sudo or doas found"; return 1
    fi
}

has_systemd() { has_cmd systemctl && [ -d /run/systemd/system ]; }

# symlinks under /etc/systemd/system, one path per line (empty without systemd).
# This is what "enabled" really is: `systemctl enable` and distro triggers (e.g.
# postmarketOS linking static units into sysinit.target.wants/) both create them.
systemd_links() {
    has_systemd || return 0
    find /etc/systemd/system -type l 2>/dev/null | sort
}

# Installing must not change what runs: distro presets/triggers (e.g. postmarketOS
# links nftables.service, whose default ruleset blocks SSH, into sysinit.target.wants/)
# may enable units on install. Remove every systemd link created by the install.
undo_new_links() {
    _bf=$(mktemp "${TMPDIR:-/tmp}/ps.units.XXXXXX") || return 1
    printf '%s\n' "$1" > "$_bf"
    _new=$(systemd_links | awk 'NR == FNR {s[$0] = 1; next} !($0 in s)' "$_bf" -)
    rm -f "$_bf"
    [ -n "$_new" ] || return 0
    # word-splitting on $_new is intentional (unit paths have no spaces)
    # shellcheck disable=SC2086
    as_root rm -f $_new && as_root systemctl daemon-reload
    for _l in $_new; do
        warn "installed but left disabled (the distro enabled it): $(basename "$_l") ($(basename "$(dirname "$_l")"))"
    done
}

# pkg_install_quiet PKG... - install, but leave every service disabled (see above)
pkg_install_quiet() {
    _before=$(systemd_links)
    pkg_install "$@"
    _rc=$?
    undo_new_links "$_before"
    return "$_rc"
}

# need_pkgs PKG... - install the packages that are missing, leaving their services disabled
need_pkgs() {
    _missing=
    for _pk in "$@"; do os_pkg_installed "$_pk" || _missing="$_missing $_pk"; done
    [ -z "$_missing" ] && return 0
    log "installing:$_missing"
    # shellcheck disable=SC2086
    pkg_install_quiet $_missing
}

# --- OS detection: sets PS_OS to alpine | debian | termux | unknown ---
detect_os() {
    if [ -n "${TERMUX_VERSION:-}" ]; then
        PS_OS=termux
        return
    fi
    if [ -r /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        case " ${ID:-} ${ID_LIKE:-} " in
            *" alpine "*|*" postmarketos "*) PS_OS=alpine; return ;;
            *" debian "*|*" ubuntu "*)       PS_OS=debian; return ;;
        esac
    fi
    PS_OS=unknown
}

# --- package install: delegates to os_pkg_install from os/$PS_OS.sh ---
pkg_install() {
    if command -v os_pkg_install >/dev/null 2>&1; then
        os_pkg_install "$@"
    else
        err "no package backend for OS: ${PS_OS:-unknown}"
        return 1
    fi
}

# --- rc file used by a given shell for login/interactive SSH sessions ---
rc_for_shell() {
    case "$1" in
        zsh) printf '%s\n' "$HOME/.zshrc" ;;
        *)   printf '%s\n' "$HOME/.profile" ;;  # ash, bash, sh
    esac
}

# --- inject_block FILE MARKER CONTENT ---
# Idempotently keep CONTENT between "# >>> MARKER >>>" and "# <<< MARKER <<<".
# Any existing block with the same marker is replaced; otherwise appended.
inject_block() {
    _file=$1; _marker=$2; _content=$3
    _begin="# >>> $_marker >>>"
    _end="# <<< $_marker <<<"
    _tmp="${_file}.ps_tmp.$$"
    [ -f "$_file" ] || : > "$_file"
    awk -v b="$_begin" -v e="$_end" '
        $0==b {skip=1}
        skip && $0==e {skip=0; next}
        !skip {print}
    ' "$_file" > "$_tmp"
    {
        cat "$_tmp"
        printf '%s\n%s\n%s\n' "$_begin" "$_content" "$_end"
    } > "$_file"
    rm -f "$_tmp"
}

# --- wire a shell's rc to source pocket-server env + aliases ---
wire_shell_env() {
    _rc=$1
    mkdir -p "$(dirname "$_rc")"
    inject_block "$_rc" "pocket-server" "# load pocket-server environment
. \"$PS_ROOT/shell/env.sh\"
. \"$PS_ROOT/shell/aliases.sh\""
}
