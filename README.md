# Pocket-server

Turn a Linux phone into a small, reachable server.

Pocket-server is a toolkit for people who want to repurpose a phone, often one originally built
for Android and now running Linux, to host networked services. Such installations usually start
with little server configuration. Pocket-server takes the phone from a minimal Linux system to a
usable server environment through a short sequence of commands, and keeps the tools needed to
operate it day to day under a single `pocket-server` command.

## What it does

- **Deploy and bootstrap from your PC.** Copy the repository to the phone over SSH and set up a
  consistent command and shell environment, with optional package selection.
- **Manage SSH access.** Enroll your PC's key on the phone and apply a managed SSH server policy.
- **Connect the phone.** Handle Wi-Fi, an nftables firewall, and internet sharing from a PC over
  USB.
- **Run apps.** Sync an app from Git, a folder or an image, deploy it as a Docker Compose project
  with health checks and rollback, and keep it updated from its source.
- **Make services reachable.** Link a hostname to an app through the phone's gateway, or publish a
  port privately through a tailnet, publicly through a tunnel, or on your own domain.
- **Keep the phone running as a server.** Device utilities for power and USB, such as battery
  reporting, optional charge limits, and USB link recovery.

## Requirements

- A Linux system installed on the phone, with an account you can log in to.
- A working SSH login from your PC to that account. Pocket-server does not install the operating
  system or create the first SSH connection.
- On the PC: the repository checkout, `ssh`, and either `rsync` or `tar`.

The current OS profile for packages and login-shell setup is Alpine, which also covers
postmarketOS. Core commands are POSIX shell, but networking, power, and USB features depend on what
the phone's kernel, hardware, and service manager expose. The
[support boundaries](docs/overview.md#support-boundaries) describe what each area requires.

## Quick start

The examples use `your-phone` as a placeholder for an SSH target you have already configured;
replace it with your own.

From the repository on your PC, copy it to the phone:

```sh
./pocket-server deploy your-phone
```

On the phone, run bootstrap. It installs the `pocket-server` command and shell integration, then
offers optional steps you can skip:

```sh
ssh your-phone
cd pocket-server
./bootstrap.sh
```

Back on the PC, enroll an SSH key for future logins:

```sh
./pocket-server enroll your-phone
```

Open a new shell on the phone and list the available commands:

```sh
pocket-server
```

`pocket` and `pk` are short names for the same command: `pk service status` is
`pocket-server service status`.

The [setup guide](docs/setup.md) walks through each step, its options, and what bootstrap does not
do.

## Run an app

On the phone, install the container runtime and the gateway once, then sync and deploy a project
that has a Compose file (or a Dockerfile):

```sh
pocket-server service doctor
pocket-server service setup --profile standard
pocket-server service sync https://git.example/your-user/your-app.git
pocket-server service deploy your-app
pocket-server service link your-app your-app.your-domain.example --port 3000 --public
pocket-server service watch your-app
```

`service up` runs sync, deploy and link as one command, and `service link your-app` alone opens
a form that asks for the rest:

```sh
pk service up https://git.example/your-user/your-app.git your-app.your-domain.example --public
```

`your-app`, `your-user`, `git.example` and `your-domain.example` are placeholders. A public link
also needs a public provider from the next section; without one, the app is reachable from your
LAN (`--local`) or tailnet (`--private`). Follow [your first deploy](docs/modules/services/first-deploy.md)
for a step-by-step walkthrough with an example app and how the app must be prepared. The
[running apps guide](docs/modules/services/apps.md) is the reference for every step, private
repositories, secrets, updates and rollbacks.

## Make a service reachable

A public `service link` is carried to the internet by one of the paths below. They can also
publish any application already listening on a local port of the phone. Start on the phone with a
snapshot of what the current network allows:

```sh
pocket-server reach doctor
```

Then pick the path that fits your goal:

| Goal | Path |
| --- | --- |
| SSH into the phone from anywhere | Private access through a Tailscale tailnet |
| A public URL without owning a domain | Tailscale Funnel (also for `service link`), or a temporary Cloudflare Quick Tunnel |
| A service on your own domain | A named Cloudflare tunnel, your own FRP server, or a direct path with dynamic DNS when the router accepts inbound traffic |

SSH is never published by the public paths. The [remote access guide](docs/modules/networking/remote-access.md)
covers each provider's setup, prerequisites, and commands.

## How it works

The PC holds the repository and uses your existing SSH login to deploy it. Everything else runs on
the phone through one entry point, `pocket-server <command>`, which dispatches to the scripts in
`cmd/`. Beyond bootstrap, every module is opt-in, and privileged or connectivity-changing steps are
explicit and have a matching command to undo them.

```mermaid
flowchart LR
    PC["PC with repository"] -->|deploy| Phone["Linux phone"]
    Phone -->|bootstrap| Env["pocket-server environment"]
    PC -->|enroll key| Env
    Env --> Modules["Optional modules"]
    Modules --> Services["Reachable services"]
```

The [project overview](docs/overview.md) explains the code layout, module relationships, and where
each module keeps its state.

## Documentation

- **Getting started:** [setup](docs/setup.md), [bootstrap and shell](docs/modules/bootstrap-and-shell.md),
  and [package selection](docs/modules/packages.md).
- **Reference:** [project overview](docs/overview.md) and [command reference](docs/commands.md).
- **Access and networking:** [SSH access](docs/modules/ssh/access.md),
  [Wi-Fi](docs/modules/networking/wifi.md),
  [IPv6 and firewall](docs/modules/networking/ipv6-and-firewall.md),
  [USB internet sharing](docs/modules/networking/usb-internet.md), and
  [remote access](docs/modules/networking/remote-access.md).
- **Applications:** [your first deploy](docs/modules/services/first-deploy.md),
  [running apps](docs/modules/services/apps.md),
  [sources and credentials](docs/modules/services/sources-and-credentials.md),
  [GitHub App](docs/modules/services/github-app.md), and
  [updates and the image registry](docs/modules/services/updates-and-registry.md).
- **Device utilities:** [battery status](docs/modules/power/battery-status.md),
  [battery limit](docs/modules/power/battery-limit.md), and
  [USB gadget recovery](docs/modules/usb/gadget-recovery.md).

## Status and direction

Today, Pocket-server prepares a phone, connects it, runs Docker Compose applications behind a
Traefik gateway with updates from their source, and publishes them. The longer-term direction
includes observability and resource controls such as per-service storage limits, and room for
runners, virtual machines, and local models. These are goals, not current features.

## Development

Runtime code is POSIX `sh`, so bootstrap works before a richer shell or toolchain is installed.
Shared behavior lives in `lib/`; operating-system differences sit behind hooks in `os/`, and
commands detect device capabilities instead of assuming one phone's layout.

The checks in `tests/` run in throwaway sandboxes and do not touch the real system:

```sh
sh tests/cli.sh
```

Run the other scripts in `tests/` the same way. They exercise shell logic only and do not prove
support for a particular phone, kernel, or network.
