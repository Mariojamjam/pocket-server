#!/bin/sh
# load.sh - source every library `pocket-server service` needs, in dependency order.
# POSIX sh; sourced by cmd/service, cmd/auth and cmd/registry after lib/common.sh.

for _m in host/services service/state service/util service/doctor service/setup \
          service/infra service/project source/git source/local source/ssh source/registry \
          auth/common auth/token auth/ssh auth/github-cli auth/github-device service/sync \
          runtime/compose runtime/policy runtime/override runtime/generate service/secrets \
          builder/buildkit registry/common service/release service/deploy \
          service/lifecycle service/reconcile ingress/traefik ingress/exposure service/ui service/link \
          service/up service/overview service/tui_view service/tui firewall \
          updates/common updates/watchtower; do
    # shellcheck disable=SC1090
    [ ! -r "$PS_ROOT/lib/$_m.sh" ] || . "$PS_ROOT/lib/$_m.sh"
done
unset _m

# how to add an account to the deployers group (OS adapters may define their own)
command -v os_group_add_hint >/dev/null 2>&1 \
    || os_group_add_hint() { printf 'usermod -aG %s %s\n' "$SVC_GROUP" "$1"; }
