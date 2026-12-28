# Project overview

Pocket-server is a set of shell commands for preparing and operating a Linux phone as a small
server. The repository provides the deployment and bootstrap path, then optional modules for
access, networking, power, and USB recovery. It assumes Linux and a first working login already
exist; the [setup guide](setup.md) describes that initial path.

The commands prepare the phone, run applications as Docker Compose projects
([running apps](modules/services/apps.md)), and publish them or other application ports to the
network.

## End-to-end shape

The normal setup crosses between a PC and the phone:

1. From the PC, `pocket-server deploy` copies the repository over an existing SSH login.
2. On the phone, `./bootstrap.sh` installs the command link, shell environment, and offers the
   supported optional setup steps.
3. Back on the PC, `pocket-server enroll` adds a selected client key to the phone account after
   confirming the existing login.
4. The user then operates phone-side modules through `pocket-server`; some network flows also
   coordinate with a PC or an external provider.

The first SSH login and the phone's Linux installation are outside this repository. See
[setup](setup.md), [bootstrap and shell](modules/bootstrap-and-shell.md), and
[SSH access](modules/ssh/access.md) for the respective stages.

## Where commands run

| Runs on | Main commands | Role |
| --- | --- | --- |
| PC | `deploy`, `enroll` | Copy the checkout and enroll a client key using the existing SSH path. |
| PC, with a phone-side action | `share-internet` | Configure temporary PC-side IPv4 forwarding/NAT and invoke `usb-net` on the phone over SSH. |
| Phone | `bootstrap`, `motd`, `ssh`, `wifi`, `battery`, `battery-limit`, `firewall`, `ipv6-ra`, `reach`, `usb-net`, `usb-gadget` | Configure or inspect the phone and its optional services. |
| Phone | `service`, `auth`, `registry` | Run applications: sync, deploy, link, update, and their credentials and images. |
| PC, with a phone-side action | `service sync DIR --target` | Push a local directory to the phone as a project revision over SSH. |

`pocket-server` is the dispatcher at the repository root. It runs an executable with the matching
name under `cmd/`; `pocket-server self-install` creates a symlink in the current account's
`~/.local/bin`. `bootstrap` connects that command path to the selected shell startup file. The
[command reference](commands.md) lists dispatcher built-ins and command forms. The
[packages guide](modules/packages.md) describes the separate optional package picker.

## Code layout

| Path | Responsibility |
| --- | --- |
| `pocket-server`, `cmd/` | POSIX shell dispatcher and user-facing commands. |
| `lib/` | Shared shell helpers, provider logic, Wi-Fi backend, and battery-limit policy/backends. |
| `lib/service/`, `lib/source/`, `lib/auth/`, `lib/runtime/`, `lib/builder/`, `lib/registry/`, `lib/ingress/`, `lib/updates/`, `lib/host/` | The `service` command: project state, sources and credentials, Compose policy and overrides, builds, releases, the Traefik gateway, updates, and the init/scheduler seam (systemd or OpenRC). |
| `libexec/` | Helpers run by other programs, such as the Git credential helper used during syncs. |
| `os/` | OS-specific hooks for package installation and login-shell changes. |
| `shell/` | PATH and alias setup for interactive shells. |
| `packages/` | Optional package manifest consumed by bootstrap's picker. |
| `ssh/` | OpenSSH server policy drop-in shipped by the repository. |
| `net/` | Network repair service for iwd-managed Wi-Fi IPv6 autoconfiguration. |
| `recovery/` | Optional USB gadget recovery watcher and service installers. |
| `contrib/` | Optional battery-limit installer and Qualcomm kernel module source/build scripts. |
| `config/reach/` | Example server-side FRP configuration; the phone-side client is managed by `reach`. |
| `config/motd` | The login banner written by `motd`. |
| `config/service/` | Container images used by the device itself (probe, gateway, registry, Watchtower, optional databases), pinned by digest. |
| `tests/` | Shell checks for selected command, SSH, battery-limit, reach, and service logic. |

Most runtime code is POSIX `sh`. The optional `pocket-chglim` component also contains C source for
a kernel module and needs a matching kernel build environment; it is separate from bootstrap. See
the [battery-limit guide](modules/power/battery-limit.md) and
[kernel-module guide](modules/power/pocket-chglim.md).

## Module relationships

### Access and networking

- [SSH access](modules/ssh/access.md) covers first key enrollment, managed account keys, and the
  optional sshd policy. [Remote access](modules/networking/remote-access.md) uses that same SSH
  server for private Tailscale access; public providers publish application ports separately.
- [Wi-Fi](modules/networking/wifi.md) uses the checked-in iwd backend. The
  [IPv6 and firewall guide](modules/networking/ipv6-and-firewall.md) explains the conditional iwd
  Router Advertisement repair and the separate nftables firewall.
- [USB internet sharing](modules/networking/usb-internet.md) configures a temporary IPv4 route
  over an already available USB network link. [USB gadget recovery](modules/usb/gadget-recovery.md)
  addresses a different problem: restoring USB gadget enumeration after a disconnect.
- [Remote access](modules/networking/remote-access.md) includes private SSH, public tunnels, and a
  direct dynamic-DNS path served by the service gateway. Its direct path can add web allowances
  to the firewall described in the [IPv6 and firewall guide](modules/networking/ipv6-and-firewall.md).

### Applications

- [Your first deploy](modules/services/first-deploy.md) walks through one app from repository to
  URL. [Running apps](modules/services/apps.md) covers `service setup`, deploys, links and
  operation in full.
  A public link is carried to the internet by a [remote access](modules/networking/remote-access.md)
  provider (Cloudflare tunnel, FRP or the direct path). `setup` also extends the
  [firewall](modules/networking/ipv6-and-firewall.md) for containers and the gateway.
- [Sources and credentials](modules/services/sources-and-credentials.md) explains where revisions
  come from and how private repositories are read per person; deployers reach the phone through
  [SSH access](modules/ssh/access.md). The [GitHub App guide](modules/services/github-app.md) is
  for the administrator who registers the server's own App.
- [Updates and the image registry](modules/services/updates-and-registry.md) covers manual and
  scheduled updates, Watchtower delegation, and where release images are stored.

### Power and device-specific support

- [Battery status](modules/power/battery-status.md) reports available kernel power-supply fields.
  [Battery limit](modules/power/battery-limit.md) uses detected charging backends to manage a
  threshold policy; not every device exposes a controllable backend.
- [pocket-chglim](modules/power/pocket-chglim.md) is an optional Qualcomm kernel module used by a
  compatible charging path. It is not a generic battery backend and is installed separately.
- [USB gadget recovery](modules/usb/gadget-recovery.md) depends on Linux gadget/configfs and UDC
  behavior. It is opt-in and cannot repair every controller or vendor-managed gadget.

## Support boundaries

| Area | What the checkout provides | Boundary to keep in mind |
| --- | --- | --- |
| OS integration | Core shell commands and an OS-hook seam. | Only `os/alpine.sh` is present. Detection of Debian, Ubuntu, or Termux does not provide their package or login-shell hooks. |
| Wi-Fi | Interactive and status commands with an iwd/`iwctl` backend. | No NetworkManager backend is present. |
| IPv6 repair | `ipv6-ra` for iwd-managed Wi-Fi. | It needs the matching iwd setting and systemd; it does not create upstream IPv6 service. |
| Firewall | nftables rules with an automatic undo until a new SSH session confirms. | It expects systemd and the configured nftables ruleset layout. |
| Battery | A status command and an optional policy service with backend detection. | Readable sysfs values and charging control depend on the phone's kernel and hardware. The status command uses a device-specific power-supply path. |
| Charging kernel module | Optional Qualcomm `pmic_glink` module build/install tooling. | Kernel headers/build artifacts and module-loading policy must match the running kernel. |
| USB networking | PC-to-phone temporary IPv4 internet sharing. | The USB network gadget, interfaces, and addresses must already be configured. |
| USB gadget recovery | Optional watcher with systemd or OpenRC service installers. | Recovery controls vary by UDC, kernel, and gadget configuration. |
| Remote access | Tailscale, Cloudflare, FRP, and direct-provider command flows. | Persistent named providers require systemd; router reachability, provider accounts, DNS, and public network behavior remain external prerequisites. The direct path requires the service gateway. |
| Applications | Docker Compose projects with a Traefik gateway, a local registry, and scheduled updates, for systemd or OpenRC. | Needs a kernel with the namespaces and cgroups Docker uses (`service doctor` checks them) and enough disk and memory for the images. Package installation exists only for Alpine/postmarketOS. Git submodules and LFS are not supported as sources. |

The test scripts exercise selected shell logic in isolated or fake environments. They do not
establish support for a particular phone, kernel, network, service manager, provider account, or
public route. Module guides distinguish code behavior from hardware and live-network limits.

## Persistent state

The repository checkout is not the only state involved. Commands can create or update:

- `~/.local/bin/pocket-server` and a marked block in the user's shell startup file during
  bootstrap.
- A managed block in the device account's `~/.ssh/authorized_keys`, an optional PC-side SSH
  config alias, and an sshd policy drop-in when those flows are chosen.
- `/etc/motd` and the copies saved next to it, when the login banner is installed.
- Battery-limit configuration and lock state, plus optional service files under system service
  directories.
- The file that remembers the USB gadget recovery mechanism that succeeded.
- Reach-provider configuration and credentials under `/etc/pocket-server/reach`, rendered proxy
  configuration, and service units. The direct provider also writes a route file for the gateway.
- Application state: settings, credentials and the registry CA under `/etc/pocket-server`;
  projects, releases, routes and the gateway under `/var/lib/pocket-server`; the update scheduler
  and boot job as systemd units or cron/`local.d` entries. See
  [running apps](modules/services/apps.md#where-state-lives).
- A backup of the resolver file while USB internet sharing is active. PC-side sharing stores its
  temporary state under the runtime directory or `/tmp` so it can remove the routes and restore
  the prior forwarding value.

These locations are listed here to show where module state lives, not as a request to edit them
directly. Use each module's commands and guide for supported setup and cleanup behavior.
