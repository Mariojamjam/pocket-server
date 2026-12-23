#!/bin/sh
# traefik.sh - Traefik routes as file-provider documents, one per project. POSIX sh.
#
# Entry points (static config in lib/service/infra.sh):
#   public   127.0.0.1:<public_port>  fed only by tunnels (Cloudflare, FRP, Funnel)
#   private  :<private_port>          tailnet sources only (ipAllowList)
#   local    :<local_port>            LAN sources only (ipAllowList)
#   web/websecure  :80/:443           only with `reach direct` (public, ACME)
# A router is attached only to the entry points of its visibility, so a forged Host
# header on another entry point never reaches it.

# _yaml_list CSV - "a,b" -> ["a", "b"]
_yaml_list() { printf '%s' "$1" | awk -F, '{printf "["; for (i = 1; i <= NF; i++) printf "%s\"%s\"", (i > 1 ? ", " : ""), $i; printf "]"}'; }

# traefik_base_render - shared middlewares
traefik_base_render() {
    cat <<EOF
# managed by pocket-server; edits are overwritten
http:
  middlewares:
    pocket-private-only:
      ipAllowList:
        sourceRange: $(_yaml_list "$(conf private_sources)")
    pocket-local-only:
      ipAllowList:
        sourceRange: $(_yaml_list "$(conf local_sources)")
EOF
}
