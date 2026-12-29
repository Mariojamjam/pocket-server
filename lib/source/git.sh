#!/bin/sh
# git.sh - Git sources: resolve the tracked ref, fetch it into a bare cache and
# materialize the exact commit as an immutable directory. Nothing from the
# repository is executed. POSIX sh.

# git_ref_spec REF_TYPE REF - the remote ref to ask for
git_ref_spec() {
    case "$1" in
        branch)  printf 'refs/heads/%s\n' "$2" ;;
        tag)     printf 'refs/tags/%s\n' "$2" ;;
        default) printf 'HEAD\n' ;;
        commit)  printf '%s\n' "$2" ;;
    esac
}

# git_remote_rev CRED URL REF_TYPE REF - full commit id of the tracked ref (stderr kept)
git_remote_rev() {
    if [ "$3" = commit ]; then printf '%s\n' "$4"; return 0; fi
    _spec=$(git_ref_spec "$3" "$4")
    _out=$(git_with "$1" ls-remote "$2" "$_spec" "$_spec^{}") || return 1
    # a peeled annotated tag (^{}) wins over the tag object
    _sha=$(printf '%s\n' "$_out" | awk -v s="$_spec" '$2 == s "^{}" {p = $1} $2 == s {r = $1} END {print (p != "" ? p : r)}')
    [ -n "$_sha" ] || { printf 'ref not found: %s\n' "$_spec" >&2; return 1; }
    printf '%s\n' "$_sha"
}

# git_fetch CRED PROJECT URL REF_TYPE REF - fetch into source/repo.git; prints the commit.
# With GIT_FETCH_PROGRESS set, git reports progress on stderr instead of staying quiet.
git_fetch() {
    _repo=$(project_dir "$2")/source/repo.git
    [ -d "$_repo" ] || git init -q --bare "$_repo" || return 1
    if [ "$4" = commit ]; then _spec=$5; else _spec=$(git_ref_spec "$4" "$5"); fi
    if [ -n "${GIT_FETCH_PROGRESS:-}" ]; then _gq=--progress; else _gq=-q; fi
    git_with "$1" --git-dir="$_repo" fetch "$_gq" --no-tags --depth 1 "$3" "$_spec" || return 1
    git --git-dir="$_repo" rev-parse 'FETCH_HEAD^{commit}'
}

# git_unlock PROJECT - remove the locks a git killed mid-fetch (power loss, reboot) left in
# the project's cache. Callers hold the project's lock, so no other operation is using the
# cache and any lock found is stale.
git_unlock() {
    _gl=$(find "$(project_dir "$1")/source/repo.git" -name '*.lock' -type f 2>/dev/null)
    [ -n "$_gl" ] || return 0
    printf '%s\n' "$_gl" | while IFS= read -r _l; do rm -f "$_l"; done
    warn "removed a stale git lock from the cache of $1 (an interrupted fetch)"
}

# git_unsupported PROJECT COMMIT - submodules and LFS need explicit support we lack
git_unsupported() {
    _repo=$(project_dir "$1")/source/repo.git
    if git --git-dir="$_repo" cat-file -e "$2:.gitmodules" 2>/dev/null; then
        err "the repository uses submodules, which sync does not fetch; vendor them or publish an image"
        return "$E_CAP"
    fi
    if git --git-dir="$_repo" show "$2:.gitattributes" 2>/dev/null | grep -q 'filter=lfs'; then
        err "the repository uses Git LFS, which sync does not fetch; publish an image instead"
        return "$E_CAP"
    fi
}

# git_materialize PROJECT COMMIT - revisions/<id> from the commit (kept when present)
git_materialize() {
    _rid=$(printf '%s' "$2" | cut -c1-12)
    _rd=$(project_dir "$1")/revisions/$_rid
    if [ -d "$_rd" ]; then printf '%s\n' "$_rid"; return 0; fi
    rm -rf "$_rd.new"; mkdir -p "$_rd.new" || return 1
    git --git-dir="$(project_dir "$1")/source/repo.git" archive --format=tar "$2" \
        | tar -x -o -C "$_rd.new" || { rm -rf "$_rd.new"; return 1; }
    tree_check "$_rd.new" || { rm -rf "$_rd.new"; return "$E_INVALID"; }
    printf '%s\n' "$2" > "$_rd.new/.pocket-revision"
    mv "$_rd.new" "$_rd" && printf '%s\n' "$_rid"
}

# tree_check DIR - no device files, fifos or symlinks that leave DIR
tree_check() {
    _bad=$(find "$1" \( -type b -o -type c -o -type p -o -type s \) -print 2>/dev/null | head -n 1)
    [ -z "$_bad" ] || { err "special file not allowed: ${_bad#"$1"/}"; return 1; }
    _base=$(CDPATH= cd -- "$1" && pwd -P)
    find "$1" -type l 2>/dev/null | while IFS= read -r _l; do
        _t=$(readlink "$_l")
        case "$_t" in /*) err "symlink to an absolute path: ${_l#"$1"/} -> $_t"; exit 1 ;; esac
        # resolve lexically: count how far ".." climbs from the link's directory
        _rel=${_l#"$1"/}; _depth=$(printf '%s' "$_rel" | awk -F/ '{print NF - 1}')
        _up=$(printf '%s' "$_t" | awk -F/ -v d="$_depth" '{for (i = 1; i <= NF; i++) { if ($i == "..") d--; else if ($i != "." && $i != "") d++; if (d < 0) {print "out"; exit} }}')
        [ "$_up" != out ] || { err "symlink leaves the source tree: $_rel -> $_t"; exit 1; }
    done || return 1
    [ -n "$_base" ]
}
