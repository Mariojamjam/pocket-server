#!/bin/sh
# packages.sh - interactive package picker (arrow-key checklist, grouped by
# category). Reads packages/manifest ("name|default|category|description") and
# installs the selected set in one pkg_install call. Sourced by bootstrap.sh.
. "$PS_ROOT/lib/tui.sh"

# display order of categories, and their section titles
_PKG_CATS="base utils net server backup dev"
_cat_label() {
    case "$1" in
        base)   printf 'Base - essentials' ;;
        utils)  printf 'CLI utilities' ;;
        net)    printf 'Network' ;;
        server) printf 'Server' ;;
        backup) printf 'Backup' ;;
        dev)    printf 'Dev - runtimes & toolchain' ;;
        *)      printf '%s' "$1" ;;
    esac
}

run_package_picker() {
    _manifest="$PS_ROOT/packages/manifest"
    [ -r "$_manifest" ] || { err "manifest not found: $_manifest"; return 1; }
    tui_supported || { warn "package picker needs a terminal; skipping"; return 0; }

    _sf=$(mktemp "${TMPDIR:-/tmp}/ps.pkg.XXXXXX") || return 1
    _names=$(mktemp "${TMPDIR:-/tmp}/ps.nm.XXXXXX") || { rm -f "$_sf"; return 1; }

    # build the grouped state file: a "--|Title" header per non-empty category,
    # then its items. $_names has one line per state-file line (blank for headers)
    # so a selected item maps back to its package name by line number.
    _first=1
    for _cat in $_PKG_CATS; do
        _any=$(awk -F'|' -v c="$_cat" '/^[a-z]/ && $3==c {print "y"; exit}' "$_manifest")
        [ -n "$_any" ] || continue
        if [ "$_first" = 0 ]; then       # blank spacer row between categories
            printf '~~|\n' >> "$_sf"; printf '\n' >> "$_names"
        fi
        _first=0
        printf -- '--|%s\n' "$(_cat_label "$_cat")" >> "$_sf"
        printf '\n' >> "$_names"
        while IFS='|' read -r _name _def _c _desc; do
            case "$_name" in ''|\#*) continue ;; esac
            [ "$_c" = "$_cat" ] || continue
            _fl=off; [ "$_def" = on ] && _fl=on
            printf '%s|%-16s %s\n' "$_fl" "$_name" "$_desc" >> "$_sf"
            printf '%s\n' "$_name" >> "$_names"
        done < "$_manifest"
    done

    if ! tui_checklist "$_sf" "Select packages to install (i = install)"; then
        rm -f "$_sf" "$_names"; log "package install cancelled"; return 0
    fi

    _sel=""; _i=1
    while IFS='|' read -r _fl _disp; do
        [ "$_fl" = on ] && _sel="$_sel $(sed -n "${_i}p" "$_names")"
        _i=$((_i + 1))
    done < "$_sf"
    rm -f "$_sf" "$_names"

    # word-splitting on $_sel is intentional
    # shellcheck disable=SC2086
    set -- $_sel
    [ "$#" -gt 0 ] || { log "nothing selected"; return 0; }
    log "installing: $*"
    pkg_install_quiet "$@"
}
