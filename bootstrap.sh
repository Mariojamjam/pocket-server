#!/bin/sh
# pocket-server bootstrap - run ON the target phone to configure it. POSIX sh.
#
#   ./bootstrap.sh      full setup (asks before each step that needs sudo)
#   ./bootstrap.sh -h   show this help
#
# Steps 1-2 (link commands, shell env) need no sudo and always run.
# Steps 3-4 (login shell, package picker) use sudo; answer n at the prompt to skip.
# Re-running is safe (idempotent).
set -u

PS_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
export PS_ROOT

. "$PS_ROOT/lib/common.sh"

usage() { sed -n '3,9p' "$0" | sed 's/^# \{0,1\}//'; }

# ask a yes/no question, default yes. No TTY -> no (can't prompt or sudo).
ask_yn() {
    [ -t 0 ] || return 1
    printf '%s [Y/n] ' "$1"
    read -r _ans || _ans=
    case "${_ans:-y}" in
        n|N|no|NO|nao|Nao|não|Não) return 1 ;;
        *) return 0 ;;
    esac
}

for _a in "$@"; do
    case "$_a" in
        -h|--help) usage; exit 0 ;;
        *) warn "unknown argument: $_a (only -h/--help; steps are skipped by answering n)" ;;
    esac
done

detect_os
log "pocket-server: configuring $(hostname) [$PS_OS]"

if [ -r "$PS_ROOT/os/$PS_OS.sh" ]; then
    . "$PS_ROOT/os/$PS_OS.sh"
else
    warn "no OS profile for '$PS_OS'; shell/package steps unavailable"
fi

# --- step 1: link bin/ commands into ~/.local/bin (no sudo) ---
mkdir -p "$HOME/.local/bin"
for _f in "$PS_ROOT"/bin/*; do
    [ -f "$_f" ] || continue
    ln -sf "$_f" "$HOME/.local/bin/$(basename "$_f")"
    log "linked $(basename "$_f")"
done

# --- step 2: load env + aliases from the current shell's rc (no sudo) ---
_rc=$(rc_for_shell "$(basename "${SHELL:-sh}")")
wire_shell_env "$_rc"
log "shell integration written to $_rc"

# --- step 3: choose login shell (sudo; ask, skippable) ---
if command -v os_set_login_shell >/dev/null 2>&1; then
    if ask_yn "Configure the login shell now? (sudo)"; then
        . "$PS_ROOT/shell/setup-shell.sh"
        setup_shell
    else
        log "skipped shell setup"
    fi
else
    warn "shell setup not supported on this OS; skipping"
fi

# --- step 4: package picker (sudo; ask, skippable) ---
if command -v os_pkg_install >/dev/null 2>&1; then
    if ask_yn "Install packages now? (sudo, needs internet)"; then
        . "$PS_ROOT/lib/packages.sh"
        run_package_picker
    else
        log "skipped package install"
    fi
else
    warn "package install not supported on this OS; skipping"
fi

log "done. start a new shell, or run:  . $_rc"
