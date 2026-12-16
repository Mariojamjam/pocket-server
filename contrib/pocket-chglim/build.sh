#!/bin/sh
# build.sh - build pocket_chglim.ko for the kernel a phone is running. Runs on the DEV PC.
#
#   ./build.sh <ssh-target>
#
# Reads the phone's kernel release, config and module vermagic over ssh, fetches the
# matching vanilla source from kernel.org (sha256-checked, cached), builds only this
# module with clang/LLVM, and refuses to finish unless the module's vermagic equals
# the phone's. The kernel itself is not built or changed.
#
# Needs on the PC: ssh clang ld.lld bc make flex bison curl tar xz sha256sum
# Output: contrib/pocket-chglim/out/<release>/pocket_chglim.ko
set -eu

if [ $# -lt 1 ]; then
    printf 'usage: ./build.sh <ssh-target>\n' >&2
    exit 2
fi
TARGET=$1
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
CACHE=${PS_KBUILD_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/pocket-server/kbuild}

log() { printf '\033[1;32m::\033[0m %s\n' "$*"; }
err() { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; exit 1; }

for c in ssh clang ld.lld bc make flex bison curl tar xz sha256sum; do
    command -v "$c" >/dev/null 2>&1 || err "missing on this PC: $c"
done

SSH="ssh -o BatchMode=yes -o ConnectTimeout=10"
REL=$($SSH "$TARGET" 'uname -r') || err "cannot reach $TARGET"
MACH=$($SSH "$TARGET" 'uname -m')
case "$MACH" in
    aarch64) ARCH=arm64 ;;
    *) err "unsupported architecture: $MACH (only aarch64)" ;;
esac
log "target $TARGET: kernel $REL ($MACH)"

# vermagic the kernel will demand: taken from a module that is already installed there
PHONE_VM=$($SSH "$TARGET" "modinfo -F vermagic \$(find /lib/modules/$REL -name '*.ko*' | head -1)") \
    || err "cannot read vermagic from the phone"
[ -n "$PHONE_VM" ] || err "empty vermagic from the phone"
log "phone vermagic: $PHONE_VM"

# kernel.org tarball name: 7.2.9 -> linux-7.2.9 ; 7.2.0 -> linux-7.2
VER=${REL%%-*}
case "$VER" in
    [0-9]*.[0-9]*.[0-9]*) ;;
    *) err "cannot derive a kernel.org version from '$REL'" ;;
esac
NAME=linux-$VER
case "$VER" in *.0) NAME=linux-${VER%.0} ;; esac
MAJOR=${VER%%.*}

KDIR=$CACHE/$REL/src
mkdir -p "$CACHE/$REL"
if [ ! -f "$KDIR/.pocket-prepared" ]; then
    TARBALL=$CACHE/$REL/$NAME.tar.xz
    if [ ! -f "$TARBALL" ]; then
        log "downloading $NAME.tar.xz"
        curl -fL --progress-bar -o "$TARBALL" "https://cdn.kernel.org/pub/linux/kernel/v$MAJOR.x/$NAME.tar.xz"
    fi
    curl -fsL -o "$CACHE/$REL/sha256sums.asc" "https://cdn.kernel.org/pub/linux/kernel/v$MAJOR.x/sha256sums.asc"
    WANT=$(awk -v f="$NAME.tar.xz" '$2==f {print $1; exit}' "$CACHE/$REL/sha256sums.asc")
    [ -n "$WANT" ] || err "no checksum for $NAME.tar.xz on kernel.org"
    [ "$(sha256sum "$TARBALL" | cut -d' ' -f1)" = "$WANT" ] || { rm -f "$TARBALL"; err "checksum mismatch for $NAME.tar.xz (removed)"; }
    log "checksum ok; extracting"
    rm -rf "$KDIR"; mkdir -p "$KDIR"
    tar -xf "$TARBALL" -C "$KDIR" --strip-components=1
    $SSH "$TARGET" 'zcat /proc/config.gz' > "$KDIR/.config" || err "cannot read /proc/config.gz on the phone"
    # no signing key here: the phone does not enforce signatures (install.sh checks that)
    sed -i 's/^CONFIG_MODULE_SIG_ALL=y/# CONFIG_MODULE_SIG_ALL is not set/' "$KDIR/.config"
    log "preparing the source tree (headers only, the kernel is not built)"
    make -C "$KDIR" ARCH="$ARCH" LLVM=1 olddefconfig >/dev/null
    make -C "$KDIR" ARCH="$ARCH" LLVM=1 -j"$(nproc)" modules_prepare >/dev/null
    : > "$KDIR/.pocket-prepared"
fi

OUT=$HERE/out/$REL
WORK=$CACHE/$REL/module
rm -rf "$WORK"; mkdir -p "$WORK" "$OUT"
cp "$HERE/pocket_chglim.c" "$HERE/Kbuild" "$WORK/"
log "building pocket_chglim.ko"
# modpost lacks Module.symvers (no full kernel build); symbols are resolved by the phone at load time
KBUILD_MODPOST_WARN=1 make -C "$KDIR" M="$WORK" ARCH="$ARCH" LLVM=1 modules >/dev/null 2>"$WORK/build.log" \
    || { cat "$WORK/build.log" >&2; err "module build failed"; }
[ -f "$WORK/pocket_chglim.ko" ] || err "no module produced"

MOD_VM=$(modinfo -F vermagic "$WORK/pocket_chglim.ko")
[ "$MOD_VM" = "$PHONE_VM" ] || err "vermagic mismatch: module '$MOD_VM' vs phone '$PHONE_VM'"
cp "$WORK/pocket_chglim.ko" "$OUT/"
log "ok: $OUT/pocket_chglim.ko  (vermagic: $MOD_VM)"
sha256sum "$OUT/pocket_chglim.ko"
printf 'next: pocket-server deploy <ssh-target>, then on the phone:  sh pocket-server/contrib/pocket-chglim/install.sh\n'
