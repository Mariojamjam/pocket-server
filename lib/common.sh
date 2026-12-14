#!/bin/sh
# common.sh - shared helpers for pocket-server. POSIX sh only.
# Sourced by bootstrap.sh; expects PS_ROOT to be set to the repo root.

# --- logging ---
log()  { printf '\033[1;32m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; }

has_cmd() { command -v "$1" >/dev/null 2>&1; }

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
