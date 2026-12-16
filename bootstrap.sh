#!/bin/sh
# bootstrap.sh - first command on a fresh device. Same as:  pocket-server bootstrap
exec "$(dirname -- "$0")/pocket-server" bootstrap "$@"
