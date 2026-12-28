# Command reference

The root `pocket-server` script dispatches to executable files under `cmd/`. Run
`pocket-server --help` to list the commands in the deployed checkout. This page summarizes their
syntax and operating context; follow the linked module guides for prerequisites, state changes,
and recovery details.

Examples use fictitious placeholders such as `your-phone`, `your-user`, `your-service`, and
`your-domain.example`. Replace them with values configured for your own systems.

## Dispatcher built-ins

| Invocation | Runs on | Effect |
| --- | --- | --- |
| `pocket-server` or `pocket-server help` (`-h`, `--help`) | PC or phone | List executable commands and built-ins. |
| `pocket-server self-install` | PC or phone | Create or update the current user's `~/.local/bin/pocket-server` symlink, and the short names `pocket` and `pk` next to it. A short name that already belongs to another file is left alone, with a warning. It does not install separate links for each command. |
| `pocket-server root` | PC or phone | Print the resolved repository root used by the dispatcher. |

`pocket` and `pk` run exactly the same commands as `pocket-server`: `pk service status` is
`pocket-server service status`. Command and module names are not abbreviated. This reference
uses the full name.

Unknown command names and paths containing `/` or beginning with `.` are rejected. Individual
commands accept their own help option where implemented.

## PC commands

| Command and syntax | Access and dependencies | Effect and guide |
| --- | --- | --- |
| `pocket-server deploy <ssh-target> [dest-dir]` | Normal PC account; existing SSH login to the phone. Uses `rsync` when available at both ends, otherwise `tar` and `ssh`. | Copy the checkout into a path under the phone account's home. Default destination is `pocket-server`. Continue with [setup](setup.md). |
| `pocket-server enroll [ssh-options] <ssh-target>` | Normal PC account; interactive terminal and a login that already works. | Select or create a client key, register its public half on the phone, and optionally add a local SSH alias. See [SSH access](modules/ssh/access.md). |
| `pocket-server share-internet <up\|status\|down> [ssh-target]` | Normal PC account plus `sudo`; Linux `ip`, `iptables`, `ssh`, an internet default route, and an existing addressed USB link. `PS_TARGET` can supply the target. | Temporarily enable host IPv4 NAT and ask the phone's `usb-net` command to change its route and DNS. See [USB internet sharing](modules/networking/usb-internet.md). |

## Phone commands

| Command and syntax | Access and dependencies | Effect and guide |
| --- | --- | --- |
| `pocket-server bootstrap` (`-h`) | Phone account; interactive terminal for optional prompts. OS hooks apply only where a profile exists. | Install the command link and shell integration, then offer supported package, shell, sshd, IPv6, Tailscale, and login-message steps. Re-runnable. See [bootstrap and shell](modules/bootstrap-and-shell.md). |
| `pocket-server motd [show\|install\|uninstall\|status]` | Phone; `sudo` or `doas` for `install` and `uninstall`. | Put the pocket-server banner in `/etc/motd`, or restore the earlier message. See [login message](modules/bootstrap-and-shell.md#login-message). |
| `pocket-server ssh list`<br>`ssh add [FILE\|-] [NAME] [OPTIONS]`<br>`ssh remove NAME`<br>`ssh --user ACCOUNT list\|add\|remove ...`<br>`ssh policy apply\|rollback\|status`<br>`ssh host` | Phone account for its own keys; administrator access for another account or server policy. Policy changes need root access and an available sshd reload method. | Manage account keys, sshd policy, or host fingerprints. See [SSH access](modules/ssh/access.md). |
| `pocket-server wifi [status]` | Phone account; iwd with `iwctl` and a wireless station. Interactive picker needs a terminal. | Connect, disconnect, forget a saved network, or print a snapshot. Does not install iwd or configure firewall rules. See [Wi-Fi](modules/networking/wifi.md). |
| `pocket-server battery` | Phone account; readable power-supply sysfs fields used by this command. | Read-only battery status display. Its hardware path is device-specific. See [battery status](modules/power/battery-status.md). |
| `pocket-server battery-limit <status\|run [--once]\|test\|allow\|set STOP START\|reset\|install\|uninstall>` | Phone account for `status`; root for control, config, test, and install operations. Hardware backend and systemd/OpenRC support vary. | Inspect and control the opt-in charge policy or install/remove its service. See [battery limit](modules/power/battery-limit.md). |
| `pocket-server firewall <enable\|confirm\|disable\|status>` | Phone; `sudo`/root, nftables, systemd, and the expected ruleset file. | Load rules with timed undo, confirm from a new SSH session, inspect, or disable. See [IPv6 and firewall](modules/networking/ipv6-and-firewall.md). |
| `pocket-server ipv6-ra <needed\|apply [--now]\|status\|install\|uninstall>` | Phone; only relevant to iwd-managed Wi-Fi. Install/service support requires systemd; apply needs root. | Inspect or apply the conditional IPv6 Router Advertisement repair. See [IPv6 and firewall](modules/networking/ipv6-and-firewall.md). |
| `pocket-server reach ...` | Phone. `public funnel`, `public cloudflare`, `public frp`, and `direct` commands use root via `sudo` or `doas`; Tailscale `up`/`off` elevate privileged operations. `doctor`, Tailscale `status`, and Quick Tunnel run as the current account. Named persistent services require systemd. `direct` also requires the service gateway. | Tailscale private SSH; Tailscale Funnel; temporary Cloudflare Quick Tunnel; named Cloudflare tunnel; FRP client; direct deSEC/dynv6 served by the Traefik gateway. See [remote access](modules/networking/remote-access.md) for full subcommand syntax. |
| `pocket-server service ...` | Phone. `doctor`, `status`, `list`, `logs`, and `history` run as any account; the other subcommands re-run as root through `sudo` or `doas` and are allowed for members of `pocket-deployers`. Needs Docker with Compose and buildx (`service setup` installs them on Alpine/postmarketOS). | Sync an app from Git, a directory, a PC push, SSH, or an image; deploy it as a Compose project with health checks and rollback; link hostnames through the Traefik gateway; watch for updates; a full-screen dashboard (`service tui`) shows the state, logs and history and runs the operations. See [running apps](modules/services/apps.md) and the [service dashboard](modules/services/dashboard.md). |
| `pocket-server auth <status\|login\|logout\|github>` | Phone; root through `sudo` or `doas`, for members of `pocket-deployers`. | Per-person Git credentials for private sources: access tokens, SSH keys, the server's GitHub App, or the GitHub CLI. See [sources and credentials](modules/services/sources-and-credentials.md) and [GitHub App](modules/services/github-app.md). |
| `pocket-server registry <status\|list\|login\|use\|gc>` | Phone; root through `sudo` or `doas`, for members of `pocket-deployers`. | Inspect and clean the local image registry, or push release images to an external one. See [updates and the image registry](modules/services/updates-and-registry.md). |
| `pocket-server usb-net <up\|status\|down>` | Phone; `sudo` for route and resolver changes. Requires a USB network interface and address already configured. | Temporarily route IPv4 through the connected PC and set DNS, inspect, or undo. See [USB internet sharing](modules/networking/usb-internet.md). |
| `pocket-server usb-gadget <install\|uninstall\|status\|rebind\|reset\|watch>` | Phone; root for install, uninstall, rebind, reset, and watch. Requires a Linux gadget/configfs and UDC for recovery; service installers support systemd and OpenRC. | Install the optional recovery service, inspect gadget state, or run a recovery action. See [USB gadget recovery](modules/usb/gadget-recovery.md). |

For `reach`, the supported subcommands are:

```text
reach doctor
reach private tailscale up|status|off
reach public funnel add <name|/> <port> [--strip] [--port 443|8443|10000]
reach public funnel remove <name|/> [--port N] | list
reach public quick <port>
reach public cloudflare setup <domain> | add <name> <port> | remove <name> | list | off
reach public frp setup <server> [--port N] [--domain D]
reach public frp add <name> <port> [--remote-port N] | remove <name> | list | off
reach direct setup desec|dynv6 <hostname> [--ipv4]
reach direct add <name|/> <port> [--strip] | remove <name|/> | list | status | off
```

`reach` maps application names to local ports; it does not install or start the applications.
Providers reject the device's sshd port. Follow the linked guide for how each provider maps paths,
domains, credentials, and external network requirements.

For `service`, the subcommands are:

```text
service doctor [--json] [--probe]
service setup [--profile minimal|standard] [--registry none|local|external] [--ingress traefik|none] [--interval 5m]
service config show|validate
service sync SOURCE [--name NAME] [--branch REF|--tag REF|--commit SHA] [--source git|local|ssh|registry]
             [--watch] [--target SSH-TARGET] [--reauth]
service sync NAME
service auth NAME list|add OWNER/NAME|remove OWNER/NAME
service deploy NAME [--revision REV] [--dry-run] [--with postgres|redis]... [--allow-ports] [--compose-file FILE]
service build NAME
service up SOURCE|NAME [HOST] [sync, deploy and link options] [--watch MINUTES|--no-watch]
service link [NAME] [-i]
service link NAME [HOST] [--service SVC] [--path PATH] [--port PORT] [--strip-prefix] [--funnel-port 443|8443|10000] [--public|--private|--local] [--watch MINUTES|--no-watch] [--replace HOST[:FPORT]/PATH[@VISIBILITY]]
service unlink NAME [HOST] [--path PATH]
service watch NAME [--interval 5m] | watch NAME --provider watchtower --services SVC[,SVC]
service unwatch NAME | check NAME [--json] | update NAME
service history NAME | rollback NAME [--release RELEASE]
service list | status [NAME] [--json] | logs NAME [SERVICE]
service start|stop|restart NAME
service remove NAME [--purge-data] [--yes]
service secret set|list|remove NAME [KEY]
service reconcile [--boot|--due]
service overview
service tui
```

Commands that act on another person's project accept `--force`, which is recorded in the
project's history. Exit codes: 0 done, 1 failed, 2 usage, 3 missing capability, 4 authentication
required, 5 conflict or busy, 6 rejected by validation.

## Command ownership

Most command implementations are in `cmd/`, with shared logic in `lib/`. The optional
`battery-limit` service and USB gadget recovery are installed from their module directories; the
Qualcomm charging kernel module is built and installed separately as described in
[pocket-chglim](modules/power/pocket-chglim.md). Package selection and first-run sequencing are
covered by [setup](setup.md) and [package selection](modules/packages.md).
