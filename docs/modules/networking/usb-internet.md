# USB internet sharing

This flow temporarily routes the phone's IPv4 internet traffic through a Linux PC connected over
USB. It has two cooperating commands:

- `share-internet` runs on the PC. It enables forwarding and NAT, then invokes the phone-side
  command over SSH.
- `usb-net` runs on the phone. It points the phone's default route at the PC and writes DNS
  configuration.

This requires a USB network link that already exists and has addresses on both ends. These commands
do not configure the phone's USB gadget or make the USB network interface appear. For gadget
re-enumeration failures, see [USB gadget recovery](../usb/gadget-recovery.md). For Wi-Fi as a
separate network path, see the [Wi-Fi guide](wifi.md).

## Prerequisites

- A Linux PC with an internet-facing default route, `iptables`, `ip`, `ssh`, and working `sudo`.
- A connected USB network interface whose address matches the USB subnet configured for this flow.
- A working SSH target from the PC to the phone over the USB link. The phone must have pocket-server
  deployed and bootstrap must have installed `~/.local/bin/pocket-server`.
- The phone must have the USB network interface and its own USB address configured already.

The PC helper must run as the normal PC account so it can use that account's SSH configuration and
keys. It asks `sudo` to change host forwarding and firewall rules, then requests the phone-side
route and DNS changes over SSH. The phone-side commands use `sudo` for their privileged operations.

## Start sharing from the PC

The example uses `your-phone` as a fictitious SSH target. Replace it with a target already
configured on the PC:

```sh
./pocket-server share-internet up your-phone
```

You can set `PS_TARGET` instead of passing the target as an argument. The command needs the phone
target for `up`, `status`, and `down`.

The PC helper finds the interface used by the default route and the USB interface on the configured
subnet. It enables IPv4 forwarding, adds an `iptables` masquerade rule and forwarding rules, records
the previous forwarding value and interface names in a runtime state file, and then invokes
`pocket-server usb-net up` on the phone over SSH.

The phone command finds the interface holding its configured `USB_SELF` address. It replaces the
default route through `USB_GW`, saves the existing `/etc/resolv.conf` if no backup is present, and
writes the configured `USB_DNS` resolver. The phone-side command does not add the USB interface's
address or start the gadget.

The phone and PC settings must agree. The PC uses `USB_SUBNET`; the phone uses `USB_SELF`,
`USB_GW`, and `USB_DNS`. Check `pocket-server share-internet --help` and
`pocket-server usb-net --help` for the current command defaults. The PC helper detects its USB
interface by the first three octets of `USB_SUBNET`, so custom network layouts must fit that
discovery rule. The PC helper does not forward phone-side environment overrides through SSH.

## Check and stop sharing

From the PC:

```sh
./pocket-server share-internet status your-phone
./pocket-server share-internet down your-phone
```

`status` shows the PC's WAN and USB interfaces, IPv4 forwarding, NAT rule, runtime state file, and
whether the phone can reach the internet. Checking the NAT rule requires non-interactive `sudo`;
without it, status reports that the check needs `sudo`.

`down` first asks the phone to remove the route and restore the saved resolver file, then removes
the PC's NAT and forwarding rules and restores the forwarding value recorded by `up`. If the phone
cannot be reached, it warns and still cleans up the PC side. If `up` could not configure the phone,
the PC-side NAT may still be active; run `down` to remove it after diagnosing the phone link.

The phone-side commands can also be run directly:

```sh
pocket-server usb-net status
pocket-server usb-net up
pocket-server usb-net down
```

`usb-net up` replaces the phone's default route, so prefer an SSH session over USB while applying
it; a session that depends on another route may be interrupted. `usb-net down` removes the route
through the configured USB gateway and restores the resolver backup if one exists.

## Scope

This is a transient IPv4 route and NAT setup for a Linux PC and a phone with an existing USB
network interface. It is intended for bootstrap or recovery when the phone needs the PC's internet
connection. It does not provide IPv6 forwarding, persistent host firewall configuration, or
public service exposure. For the separate device firewall and iwd Wi-Fi IPv6 repair, see
[IPv6 autoconfiguration and firewall](ipv6-and-firewall.md).
