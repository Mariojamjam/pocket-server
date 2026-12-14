#!/bin/sh
# setup-shell.sh - choose and install the login shell (arrow-key menu).
# Sourced by bootstrap.sh. Needs: common.sh helpers and os_set_login_shell.
. "$PS_ROOT/lib/tui.sh"

setup_shell() {
    _cur=$(basename "${SHELL:-sh}")
    if ! _idx=$(tui_menu "Choose your login shell" 0 \
                 "zsh   (recommended)" "bash" "keep current ($_cur)"); then
        log "keeping current shell"; return 0
    fi
    case "$_idx" in
        0) _sh=zsh ;;
        1) _sh=bash ;;
        *) log "keeping current shell"; return 0 ;;
    esac

    if ! has_cmd "$_sh"; then
        log "installing $_sh"
        pkg_install "$_sh" || { err "failed to install $_sh"; return 1; }
    fi

    _path=$(command -v "$_sh") || { err "$_sh not found after install"; return 1; }
    os_set_login_shell "$(id -un)" "$_path" || { err "could not set login shell"; return 1; }

    # make the new shell load pocket-server on startup
    wire_shell_env "$(rc_for_shell "$_sh")"
    log "login shell set to $_path (takes effect on next login)"
}
