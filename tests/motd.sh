#!/bin/sh
# tests/motd.sh - `motd` against a throwaway message file (no root, no real /etc).
#   sh tests/motd.sh
set -u
. "$(dirname -- "$0")/helpers.sh"

fake sudo 'exec "$@"'
fake sshd 'exit 1'
PS_MOTD=$T/motd; export PS_MOTD
motd() { "$ROOT/cmd/motd" "$@"; }
banner=$ROOT/config/motd

printf 'distro message\n' > "$PS_MOTD"
check  "install writes the banner"             motd install
check  "the message is the banner"             cmp -s "$PS_MOTD" "$banner"
check  "installing again succeeds"             motd install
check  "uninstall succeeds"                    motd uninstall
check  "the earlier message is back"           is "$(cat "$PS_MOTD")" "distro message"

motd install >/dev/null 2>&1
printf 'my own text\n' > "$PS_MOTD"
refuse "install keeps a later edit"            motd install
refuse "uninstall keeps a later edit"          motd uninstall
check  "the edit is untouched"                 is "$(cat "$PS_MOTD")" "my own text"

rm -f "$PS_MOTD"*
motd install >/dev/null 2>&1; motd uninstall >/dev/null 2>&1
check  "with no earlier message, none is left" [ ! -e "$PS_MOTD" ]

done_tests
