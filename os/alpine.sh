#!/bin/sh
# alpine.sh - Alpine / postmarketOS specifics (apk, login shell). Sourced by bootstrap.sh.

os_pkg_update()  { as_root apk update; }
os_pkg_install() { as_root apk add "$@"; }
os_pkg_installed() { apk info -e "$1" >/dev/null 2>&1; }

# os_set_login_shell USER SHELLPATH
os_set_login_shell() {
    _u=$1; _s=$2
    [ -x "$_s" ] || { err "shell not executable: $_s"; return 1; }
    grep -qx "$_s" /etc/shells 2>/dev/null \
        || printf '%s\n' "$_s" | as_root tee -a /etc/shells >/dev/null
    if has_cmd chsh; then
        as_root chsh -s "$_s" "$_u"
    else
        # busybox has no chsh; edit the passwd shell field directly
        as_root sed -i "s|^\($_u:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:\)[^:]*|\1$_s|" /etc/passwd
    fi
}

# os_group_add_hint USER - command that adds USER to the pocket-deployers group
os_group_add_hint() { printf 'addgroup %s pocket-deployers\n' "$1"; }
os_group_create() { as_root addgroup -S "$1"; }
os_group_add() { as_root addgroup "$1" "$2"; }

# packages `pocket-server service setup` needs (container runtime and the tools it drives)
os_service_packages() {
    printf '%s\n' docker docker-cli-compose docker-cli-buildx git jq yq-go openssl curl
}
os_registry_packages() { printf '%s\n' apache2-utils; }
