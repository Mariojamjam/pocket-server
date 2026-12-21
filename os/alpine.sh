#!/bin/sh
# alpine.sh - Alpine / postmarketOS specifics (apk, login shell). Sourced by bootstrap.sh.

os_pkg_update()  { sudo apk update; }
os_pkg_install() { sudo apk add "$@"; }
os_pkg_installed() { apk info -e "$1" >/dev/null 2>&1; }

# os_set_login_shell USER SHELLPATH
os_set_login_shell() {
    _u=$1; _s=$2
    [ -x "$_s" ] || { err "shell not executable: $_s"; return 1; }
    grep -qx "$_s" /etc/shells 2>/dev/null \
        || printf '%s\n' "$_s" | sudo tee -a /etc/shells >/dev/null
    if has_cmd chsh; then
        sudo chsh -s "$_s" "$_u"
    else
        # busybox has no chsh; edit the passwd shell field directly
        sudo sed -i "s|^\($_u:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:\)[^:]*|\1$_s|" /etc/passwd
    fi
}
