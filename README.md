# Pocket-server

Pocket-server is a modular toolkit for preparing and operating Linux phones as servers. It brings
common setup and phone-specific operating tools into one repository, with the goal of reducing the
manual configuration repeated when bringing each device into service.

The project serves people who want to repurpose a Linux phone to run networked services, including
phones originally designed for Android and now running Linux. A Linux installation and a working
initial way to access the phone are prerequisites for using the repository.

## What this repository can provide

### A common starting environment

The repository can be transferred to a phone and bootstrapped into a usable command and shell
environment. Bootstrap can also offer package selection, login-shell setup where an OS hook exists,
the project's OpenSSH server policy, a conditional IPv6 repair for iwd-managed Wi-Fi, and private
remote SSH through Tailscale. These steps form the shared starting point before choosing additional
modules.

See [setup](docs/setup.md), [bootstrap and shell](docs/modules/bootstrap-and-shell.md), and
[package selection](docs/modules/packages.md).

### SSH access and networking

SSH key enrollment and revocation are managed per phone account. The sshd policy is a separate,
device-wide layer. Tailscale provides a private remote path to that same OpenSSH server, using the
phone account's normal keys.

For network connectivity, the repository includes an iwd Wi-Fi picker, the conditional iwd IPv6
repair, and an nftables firewall flow with a timed undo. USB internet sharing coordinates the PC's
IPv4 forwarding and NAT with a temporary route and DNS change on the phone. USB gadget recovery is
another module: it tries to restore gadget enumeration after a cable disconnect, rather than
configuring the route over that link.

For application reachability, the networking modules can map local service ports through Tailscale
Funnel, temporary or named Cloudflare tunnels, an FRP server, or a direct dynamic-DNS and Caddy
path. These providers have different domain, network, and persistence requirements.

See [SSH access](docs/modules/ssh/access.md), [Wi-Fi](docs/modules/networking/wifi.md),
[USB internet sharing](docs/modules/networking/usb-internet.md),
[IPv6 and firewall](docs/modules/networking/ipv6-and-firewall.md),
[remote access](docs/modules/networking/remote-access.md), and
[USB gadget recovery](docs/modules/usb/gadget-recovery.md).

### Power and device operation

The battery status module displays values available through the phone's power-supply interface.
The optional battery-limit service uses a detected backend to apply a charge-level and temperature
policy. If a compatible Qualcomm charging path needs the repository's kernel component, that
component is built and installed separately.

The battery guides explain how these layers relate: status reports, battery-limit applies a policy
when a usable control backend exists, and the kernel module supports one particular hardware path.
See [battery status](docs/modules/power/battery-status.md),
[battery limit](docs/modules/power/battery-limit.md), and
[pocket-chglim](docs/modules/power/pocket-chglim.md).

## How the project works

The PC holds the repository checkout and uses the existing phone access path to transfer it and
enroll a client SSH key. Bootstrap runs on the phone and installs the common command and shell
environment. The user then chooses optional modules for the phone's network, power, and USB needs.

```mermaid
flowchart LR
    PC["PC with repository"] -->|"existing access and transfer"| Phone["Linux phone"]
    Phone --> Bootstrap["Bootstrap and common environment"]
    PC -->|"SSH key enrollment"| Access["Managed SSH access"]
    Bootstrap --> Modules["Selected modules"]
    Access --> Modules
    Modules --> Operation["Network, power, and USB operation"]
    Operation --> Reach["Service reachability"]
```

## Using it on a fresh phone

This section is a short route through the longer guides:

1. Begin with [setup](docs/setup.md) for the phone and PC preparation and the deployment sequence.
2. Follow [bootstrap and shell](docs/modules/bootstrap-and-shell.md), then review
   [package selection](docs/modules/packages.md) as needed.
3. Set up the normal SSH key and server policy through [SSH access](docs/modules/ssh/access.md).
4. Choose the network, power, and USB modules that fit the phone. When a local application should
   be reachable over a network, continue with [remote access](docs/modules/networking/remote-access.md).

## Architecture and portability

The root dispatcher routes work to executable scripts in `cmd/`. Shared shell behavior is in
`lib/`; the `os/` directory holds operating-system hooks; and `shell/` contains shell integration.
The package picker reads `packages/`. Network and USB device integrations live in `net/` and
`recovery/`; optional components such as the battery policy installer and charging kernel module
live in `contrib/`. Most runtime code is POSIX shell. The optional charging module includes C
source and separate kernel build scripts.

The architecture separates common command behavior from operating-system and device interfaces.
Current support still depends on what is implemented and exposed by the installed system:

| Area | Current implementation and support boundary |
| --- | --- |
| OS setup hooks | The checked-in package and login-shell profile is Alpine and is also used for postmarketOS. Other OS detection does not provide a complete profile. |
| Wi-Fi | The available backend uses iwd and `iwctl`. |
| IPv6 repair and firewall | The Wi-Fi repair applies to a specific iwd configuration and uses systemd. Firewall management requires nftables and systemd. |
| Battery | Status reads a device-specific power-supply path. Charging control depends on a usable kernel backend; the optional kernel module is Qualcomm-specific. |
| USB recovery | The watcher needs Linux gadget/configfs and a UDC. Recovery methods vary with kernel and controller behavior. |
| Persistent remote providers | Named provider services use systemd and depend on provider accounts, DNS, router behavior, and external network reachability. |

The [project overview](docs/overview.md) explains module relationships, persistence locations, and
these support boundaries in more detail.

## Documentation map

- [Setup](docs/setup.md): first use and the PC-to-phone deployment sequence.
- [Project overview](docs/overview.md): architecture, module relationships, and support boundaries.
- [Command reference](docs/commands.md): command syntax, where commands run, access, and dependencies.
- [Bootstrap and shell](docs/modules/bootstrap-and-shell.md): setup sequence and shell integration.
- [Package selection](docs/modules/packages.md): package manifest and installation behavior.
- [SSH access](docs/modules/ssh/access.md): account keys and device-wide SSH policy.
- Networking: [Wi-Fi](docs/modules/networking/wifi.md),
  [USB internet sharing](docs/modules/networking/usb-internet.md),
  [IPv6 and firewall](docs/modules/networking/ipv6-and-firewall.md), and
  [remote access](docs/modules/networking/remote-access.md).
- Power: [battery status](docs/modules/power/battery-status.md),
  [battery limit](docs/modules/power/battery-limit.md), and
  [pocket-chglim](docs/modules/power/pocket-chglim.md), the optional charging kernel module.
- [USB gadget recovery](docs/modules/usb/gadget-recovery.md): recovery behavior and requirements.

## Project direction

The longer-term direction is to make service provisioning and operations easier from the same
phone-server workflow: adding and starting services, configuring frontends and backends, and
setting up reverse proxies. The project also aims toward observability and resource controls such
as per-service storage limits, with room for runners, virtual machines, and local models. These
items describe project direction; the detailed guides above document the modules currently
available.
