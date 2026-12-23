# IPv6 autoconfiguration and firewall

This page covers two device-side network controls that bootstrap can offer or that an operator can
run directly: restoring kernel IPv6 Router Advertisement handling for Wi-Fi managed by iwd, and
loading the nftables firewall with a timed automatic undo. They solve different problems. The
[Wi-Fi guide](wifi.md) covers connecting to a network, while
[USB internet sharing](usb-internet.md) configures a separate IPv4 route through a PC.

## Restore IPv6 autoconfiguration for iwd Wi-Fi

When iwd is configured to manage network configuration, it can set the kernel's `accept_ra` value
to `0` as it takes a Wi-Fi interface. If iwd does not complete its own Router Advertisement
handling, the interface may be left with only a link-local IPv6 address. `ipv6-ra` sets
`accept_ra=2` after iwd resets the interface so the kernel can process Router Advertisements and
configure a global address and default route.

Bootstrap offers this repair only when `/etc/iwd/main.conf` enables
`EnableNetworkConfiguration=true`. The installed service requires systemd and runs after each iwd
start. It waits up to 90 seconds by default for iwd to reset a Wi-Fi interface, then applies the
setting. This repair is specific to iwd-managed Wi-Fi; it does not configure IPv6 on USB, Ethernet,
or other network managers.

Run on the device:

```sh
pocket-server ipv6-ra status
pocket-server ipv6-ra install
```

`status` reports each detected wireless interface's `accept_ra` value and global IPv6 addresses.
`install` is optional and uses root access to install and enable the systemd unit. The installer
also applies the setting immediately. To remove it:

```sh
pocket-server ipv6-ra uninstall
```

After removal, iwd may set `accept_ra=0` again when it next starts. For a one-time manual apply,
`pocket-server ipv6-ra apply` waits for iwd's reset; `pocket-server ipv6-ra apply --now` applies
immediately. Both require root access. See [bootstrap and shell setup](../bootstrap-and-shell.md)
for where the optional repair fits in the initial setup flow.

## Apply the nftables firewall safely

`pocket-server firewall` manages an nftables ruleset on the device. It requires `nft`, systemd, and
the system ruleset file at `/etc/nftables.nft`. The package picker can install nftables; see
[package selection](../packages.md). The command adds a pocket-server snippet that permits the
effective SSH server ports and DHCP traffic on interfaces whose names start with `usb`, then
validates and loads the ruleset.

Enabling starts an automatic undo timer (120 seconds by default). Until confirmation, the firewall
is not enabled at boot. Use an existing SSH session to load it, then open a **new** SSH session and
confirm from that new connection:

```sh
pocket-server firewall enable
# From a separate, new SSH session:
pocket-server firewall confirm
```

If the new connection cannot be established or confirmation does not happen before the timer
expires, the timer removes the loaded `inet filter` table. This gives the operator a recovery path
if the new rules prevent SSH access. The confirmation timeout can be changed with
`FW_CONFIRM_SECS` when running `enable`.

Check the current and boot state, or remove the firewall:

```sh
pocket-server firewall status
pocket-server firewall disable
```

`status` reports whether the table is loaded, enabled at boot, or waiting for automatic undo.
`disable` stops the timer, removes the boot enablement, and unloads the active `inet filter` table.
It does not configure public service ports or establish provider-specific reachability. USB
sharing itself is described in [USB internet sharing](usb-internet.md). Public service paths and
provider setup are covered in [remote access](remote-access.md).

### Containers and the service gateway

When the device runs applications ([running apps](../services/apps.md)), `pocket-server service
setup` adds a second snippet, `/etc/nftables.d/30-pocket-server-services.nft`, if the firewall is
active, and reloads the ruleset after validating it. `firewall enable` also writes it once
`service setup` has run. The snippet:

- lets traffic from Docker's bridges (`docker0`, `br-*`) through the forward chain, and replies
  and port-forwarded connections back to them, so containers can reach the network (a drop policy
  in the system ruleset's forward chain would otherwise block them);
- opens the gateway's private entry point (8081 by default) only on the `tailscale0` interface;
- opens the gateway's local entry point (8082 by default) only on Wi-Fi, Ethernet and USB
  interfaces (`wlan*`, `eth*`, `en*`, `usb*`).

The gateway's public entry point listens on loopback only and is reached through a tunnel or FRP
client running on the device. With the direct path, the web allowance above opens 80 and 443.
The gateway also checks the client address of private and local routes, so a route stays
restricted when the firewall is off.

## Scope

The IPv6 repair is limited to the iwd configuration detected by the command and the systemd unit
provided here. Firewall management assumes a compatible nftables ruleset layout and systemd. These
commands do not establish that a router advertises IPv6, that an upstream network routes it, or
that an externally hosted service is reachable.
