#!/bin/sh
# registry.sh - OCI image sources: the tracked tag's digest, read without pulling
# layers. Private registries use the registry-only client config. POSIX sh.

# oci_digest IMAGE - index (or manifest) digest of IMAGE
oci_digest() {
    DOCKER_CONFIG=$REG_DOCKER_CONFIG dk buildx imagetools inspect "$1" 2>/dev/null \
        | awk '$1 == "Digest:" {print $2; exit}'
}

# oci_ref_ok IMAGE - a plausible image reference
oci_ref_ok() { case "$1" in ''|*[!a-zA-Z0-9./:@_-]*|-*) return 1 ;; esac; }

# oci_sync PROJECT IMAGE - record the digest as revision o<hex12> (a directory with no files)
oci_sync() {
    oci_ref_ok "$2" || { err "invalid image reference: $2"; return "$E_USAGE"; }
    _dg=$(oci_digest "$2")
    [ -n "$_dg" ] || { err "could not read $2 (missing, private without login, or no network)"; return 1; }
    _rid=o$(printf '%s' "${_dg#sha256:}" | cut -c1-12)
    _rd=$(project_dir "$1")/revisions/$_rid
    if [ ! -d "$_rd" ]; then
        mkdir -p "$_rd" && printf '%s@%s\n' "${2%@*}" "$_dg" > "$_rd/.pocket-image" \
            && printf '%s\n' "$_dg" > "$_rd/.pocket-revision" || return 1
    fi
    printf '%s\n' "$_rid"
}
