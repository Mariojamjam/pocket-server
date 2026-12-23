#!/bin/sh
# buildkit.sh - prepare every image a release needs before anything changes:
# build services from the exact revision (BuildKit through Compose), pull the
# others, check their platform, and push to the registry when one is configured.
# One build at a time on the device. POSIX sh.
#
# images file: one line per service: "service image_ref image_id [registry_ref digest]"

BUILD_MIN_FREE_MB=${PS_BUILD_MIN_FREE_MB:-1024}

host_platform_arch() {
    case "$(uname -m)" in
        x86_64) printf 'amd64\n' ;;
        aarch64|arm64) printf 'arm64\n' ;;
        armv7l|armv6l) printf 'arm\n' ;;
        *) uname -m ;;
    esac
}

# build_space_ok - enough free space where Docker keeps images
build_space_ok() {
    _dr=$(dk info --format '{{.DockerRootDir}}' 2>/dev/null)
    [ -n "$_dr" ] || return 0
    _fm=$(df -Pk "$_dr" 2>/dev/null | awk 'NR == 2 {print int($4 / 1024)}')
    [ -z "$_fm" ] || [ "$_fm" -ge "$BUILD_MIN_FREE_MB" ] || {
        err "only ${_fm} MB free for images (need ${BUILD_MIN_FREE_MB} MB); free space or prune old images"
        return 1
    }
}

# image_check REF - exists locally and matches this device's architecture; prints its id
image_check() {
    _ia=$(dk image inspect --format '{{.Os}}/{{.Architecture}} {{.Id}}' "$1" 2>/dev/null) \
        || { err "image not available: $1"; return 1; }
    _want=linux/$(host_platform_arch)
    case "${_ia%% *}" in
        "$_want") printf '%s\n' "${_ia#* }" ;;
        *) err "image $1 is ${_ia%% *}, this device runs $_want (publish a multi-arch image or build here)"
           return "$E_INVALID" ;;
    esac
}

# build_images PROJECT REV JSON TAG OUT - build/pull everything; write the images file
build_images() {
    _bp=$1; _br=$2; _bj=$3; _bt=$4; _bo=$5
    : > "$_bo" || return 1
    _built=$(compose_built "$_bj")
    if [ -n "$_built" ]; then
        build_space_ok || return 1
        st_lock build 3600 || return "$E_CONFLICT"
        _bov=$(mktemp) || return 1
        { printf 'services:\n'
          for _s in $_built; do printf '  %s:\n    image: pocket/%s/%s:%s\n' "$_s" "$_bp" "$_s" "$_bt"; done
        } > "$_bov"
        log "building:" $_built
        # shellcheck disable=SC2086
        pcompose "$_bp" "$_br" "$_bov" build --pull $_built
        _r=$?
        rm -f "$_bov"; st_unlock build
        [ "$_r" = 0 ] || { err "build failed; nothing changed"; return 1; }
        for _s in $_built; do
            _ref=pocket/$_bp/$_s:$_bt
            _id=$(image_check "$_ref") || return
            printf '%s %s %s\n' "$_s" "$_ref" "$_id" >> "$_bo"
        done
    fi
    _pulled=
    for _s in $(compose_services "$_bj"); do
        printf '%s\n' "$_built" | grep -qx "$_s" || _pulled="$_pulled $_s"
    done
    if [ -n "$_pulled" ]; then
        log "pulling:$_pulled"
        # shellcheck disable=SC2086
        DOCKER_CONFIG=$REG_DOCKER_CONFIG pcompose "$_bp" "$_br" - pull --quiet $_pulled \
            || { err "pull failed; nothing changed"; return 1; }
        for _s in $_pulled; do
            _ref=$(compose_image "$_bj" "$_s")
            _id=$(image_check "$_ref") || return
            printf '%s %s %s\n' "$_s" "$_ref" "$_id" >> "$_bo"
        done
    fi
    # built images go to the registry when one is configured (pulled ones already live in one)
    if [ -n "$_built" ] && [ "$(conf registry none)" != none ]; then
        [ "$(conf registry none)" != local ] || registry_login_local || return 1
        _tmp=$(mktemp) || return 1
        while read -r _s _ref _id; do
            if printf '%s\n' "$_built" | grep -qx "$_s"; then
                _rr=$(registry_ref "$_bp" "$_s" "$_bt") || return 1
                _dg=$(registry_push "$_ref" "$_rr") || { rm -f "$_tmp"; return 1; }
                printf '%s %s %s %s %s\n' "$_s" "$_ref" "$_id" "$_rr" "$_dg"
            else
                printf '%s %s %s\n' "$_s" "$_ref" "$_id"
            fi
        done < "$_bo" > "$_tmp" && mv "$_tmp" "$_bo"
    fi
}
