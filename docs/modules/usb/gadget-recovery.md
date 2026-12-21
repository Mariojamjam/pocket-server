# USB gadget recovery

`usb-gadget` is an optional recovery service for a Linux device whose USB network gadget does not
come back after the cable is unplugged and reconnected. It watches the USB Device Controller
(UDC) state and tries to re-assert the gadget connection while the UDC remains detached.

This feature is different from [`usb-net` and `share-internet`](../networking/usb-internet.md):
those configure an IP route and internet sharing over a USB link that is already present.
`usb-gadget` attempts to bring the USB gadget link back when the host no longer enumerates it. The
[setup guide](../../setup.md) covers
the initial deployment and bootstrap that must happen before installing this optional recovery
service.

## Requirements and limits

The device needs a Linux USB gadget configured through configfs and a UDC exposed under sysfs. The
watcher detects the gadget and UDC at runtime. It also looks for an optional USB role switch,
network interface, and DHCP service to restore after enumeration.

Detection does not guarantee recovery on every controller. Available sysfs controls differ by
kernel and hardware, and the strongest reset requires the controller driver to expose writable
`unbind` and `bind` controls. The service cannot fix devices whose USB gadget is managed only by a
vendor component or is not exposed through the Linux gadget interfaces.

## What the watcher does

The watcher polls the UDC state every second by default. When the state is `configured`, it does
not reset the controller. On a transition back to `configured`, it brings the network interface up,
optionally restores a configured address, and tries to restart a detected DHCP service.

When the UDC is detached, the watcher waits for the default three-second grace period. It then
tries a reset mechanism every two seconds, in this order:

1. **`soft`** toggles the UDC's `soft_connect` control, when available.
2. **`role`** switches the USB role to `none` and back to `device`, when a role switch exists.
3. **`rebind`** unbinds and rebinds the gadget to the UDC.
4. **`driver`** unbinds and rebinds the controller's driver, then rebinds the gadget if needed.
   This is the strongest reset and may temporarily interrupt USB functions on that controller.

When a mechanism results in a `configured` state, the watcher records it in
`/var/lib/pocket-server/usb-gadget.mech` and tries it first on the next run. Set `MECHS` in the
configuration to change the mechanism list or order.

The exact default timing and mechanism list can be overridden in
`/etc/pocket-server/usb-gadget.conf` or through environment variables:

| Setting | Default | Purpose |
| --- | --- | --- |
| `POLL_SECS` | `1` | UDC state polling interval. |
| `GRACE_SECS` | `3` | Delay after detaching before the first reset attempt. |
| `PROBE_SECS` | `2` | Interval between reset attempts. |
| `MECHS` | `soft role rebind driver` | Reset mechanisms and their order. |
| `USB_IFACE` | auto-detected | USB network interface name. |
| `USB_SELF` | unset | Optional address to restore if the interface has none. |
| `DHCP_UNIT` | auto-detected | Optional systemd DHCP service to restart after recovery. |
| `CACHE` | `/var/lib/pocket-server/usb-gadget.mech` | File storing the winning mechanism. |

If interface or service detection is wrong for a device, set `USB_IFACE` or `DHCP_UNIT` in the
configuration file. Keep that file readable only by root because it is sourced as shell input.

## Install and remove

Run these commands on the device after deploying the repository:

```sh
pocket-server usb-gadget install
pocket-server usb-gadget status
```

Installation is opt-in and requests root access. It copies the watcher to
`/usr/local/bin/usb-gadget` and installs an enabled service under systemd or OpenRC. If neither
service manager is detected, it installs the command only and prints a manual background-run
instruction. If configfs is missing, the installer warns but still installs; the watcher then
fails to start because it cannot find a gadget and UDC.

To stop and remove the installed service and command:

```sh
pocket-server usb-gadget uninstall
```

## Manual commands

```sh
pocket-server usb-gadget status
pocket-server usb-gadget rebind
pocket-server usb-gadget reset
pocket-server usb-gadget watch
```

`status` is read-only. `rebind` performs one gadget-to-UDC rebind. `reset` immediately re-probes
the controller driver and can interrupt the USB connection. `watch` runs the recovery loop used by
the service. The last three commands request root access automatically.

## Verification scope

The recovery mechanisms have been observed on one Linux device using a Qualcomm `dwc3` controller:
only the driver re-probe recovered USB enumeration after a cable replug; the lighter mechanisms
did not. This result does not establish which mechanism will work on another controller or device.
Test the service with the actual cable and target before relying on automatic recovery.
