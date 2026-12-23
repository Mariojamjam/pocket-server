#!/bin/sh
# tests/cli.sh - checks for the pocket-server dispatcher, in a throwaway sandbox.
#   sh tests/cli.sh
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
T=$(mktemp -d "${TMPDIR:-/tmp}/ps.clitest.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT

# a minimal fake install: the real dispatcher, two fake commands
mkdir -p "$T/ps/cmd" "$T/home/.local/bin"
cp "$ROOT/pocket-server" "$T/ps/"
printf '#!/bin/sh\n# hello - say hello\necho "hello $* from $PS_ROOT"\n' > "$T/ps/cmd/hello"
printf '#!/bin/sh\n# data - not executable\n' > "$T/ps/cmd/data"
chmod +x "$T/ps/cmd/hello"
PS="$T/ps/pocket-server"

fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { _d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$_d"; else fail "$_d"; fi; }
rc_is() { _want=$1; shift; "$@" >/dev/null 2>&1; [ $? = "$_want" ]; }

check "runs a command with its arguments and PS_ROOT" sh -c "[ \"\$('$PS' hello a b)\" = 'hello a b from $T/ps' ]"
check "no arguments lists commands with descriptions" sh -c "'$PS' | grep -q '^  hello  *say hello\$'"
check "non-executable files are not commands"        sh -c "! '$PS' | grep -q '^  data '"
check "unknown command exits 2"                      rc_is 2 "$PS" nope
check "non-executable command exits 2"               rc_is 2 "$PS" data
check "path traversal is refused"                    rc_is 2 "$PS" ../ps/pocket-server
check "a command's exit status is passed through"    sh -c "printf '#!/bin/sh\nexit 7\n' > '$T/ps/cmd/seven'; chmod +x '$T/ps/cmd/seven'; '$PS' seven; [ \$? = 7 ]"

ln -s "$T/ps/bin/gone" "$T/home/.local/bin/old-command"     # link from an older version
ln -s /bin/sh "$T/home/.local/bin/keep-me"                  # someone else's link
HOME="$T/home" "$PS" self-install >/dev/null 2>&1
check "self-install links the command"               [ "$(readlink "$T/home/.local/bin/pocket-server")" = "$T/ps/pocket-server" ]
check "works through the installed symlink"          sh -c "[ \"\$('$T/home/.local/bin/pocket-server' root)\" = '$T/ps' ]"
check "old per-command links are removed"            [ ! -L "$T/home/.local/bin/old-command" ]
check "links that are not ours are kept"             [ -L "$T/home/.local/bin/keep-me" ]
check "short names pocket and pk run the same command" sh -c "[ \"\$('$T/home/.local/bin/pk' root)\" = '$T/ps' ] && [ \"\$('$T/home/.local/bin/pocket' root)\" = '$T/ps' ]"
rm -f "$T/home/.local/bin/pk"; printf '#!/bin/sh\necho mine\n' > "$T/home/.local/bin/pk"; chmod +x "$T/home/.local/bin/pk"
HOME="$T/home" "$PS" self-install >/dev/null 2>&1
check "a pk that is not ours is left alone"           [ "$("$T/home/.local/bin/pk")" = mine ]

[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
