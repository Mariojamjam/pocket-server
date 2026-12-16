# usb-gadget — survive USB cable replugs

Optional recovery tool for Linux phone-servers whose USB network gadget dies on a cable
replug. On some devices (seen on a Qualcomm `dwc3` controller under postmarketOS) the
controller detects **disconnect** but not **reconnect**: after you unplug and replug the
cable, the host never re-enumerates, and only a reboot — or plugging the cable *during*
boot — brings USB networking back.

## How it works

A watcher polls the UDC state:

- `configured` (cable in, link live) → **idle**, so an active connection is never touched.
- `not attached` → after a short **grace window** (so devices that re-enumerate on their
  own are left untouched), it **re-asserts the connection** every couple of seconds,
  trying mechanisms from least to most invasive:
  1. `soft_connect` — toggle the D+ pullup
  2. role switch — bounce the USB role (`none`→`device`)
  3. `rebind` — unbind+rebind the gadget to the UDC
  4. `driver` — **unbind+bind the controller's platform/PCI driver, then re-bind the
     gadget**; this re-reads the cable/VBUS exactly like boot

The mechanism that recovers the link is **cached** (`/var/lib/pocket-server/usb-gadget.mech`)
and tried first next time, so a known device recovers in ~2–4 s. On the tested dwc3-qcom
device only the `driver` re-probe works; the lighter resets do not (measured).

Everything is **auto-detected** — gadget dir, UDC, the UDC's driver (so the re-probe is
controller- and bus-agnostic: dwc3, dwc2, musb, chipidea…), the USB role switch, the
USB-net interface (`usb*`/`rndis*`/`ncm*`) and the DHCP unit. Nothing is hard-coded.

## Install (opt-in, on the device)

```sh
sh recovery/usb-gadget/install.sh            # install + enable + start the service
sh recovery/usb-gadget/install.sh uninstall  # stop + remove
```

Requires a configfs USB gadget. Installs `usb-gadget` to `/usr/local/bin` and a service:
a **systemd** unit (`/etc/systemd/system/usb-gadget-watch.service`) or an **OpenRC** init
script (`/etc/init.d/usb-gadget-watch`), whichever the device uses. With neither, it
installs the binary and tells you how to run it in the background yourself.

## Manual use

```sh
usb-gadget status    # gadget, UDC, driver, state, iface, cached mechanism   (no root)
usb-gadget rebind    # one UDC unbind+rebind now                              (root)
usb-gadget reset     # one controller driver re-probe now                     (root)
usb-gadget watch     # the keep-alive loop (what the service runs)            (root)
```

## Config

Optional `/etc/pocket-server/usb-gadget.conf` (sourced), or env overrides:
`USB_IFACE USB_SELF DHCP_UNIT POLL_SECS PROBE_SECS GRACE_SECS MECHS CACHE`.

## Scope

Targets Linux with a kernel USB **gadget** (postmarketOS, Mobian, Halium-ish, SBCs in
gadget mode). It does **not** apply to stock Android (no root sysfs gadget access),
Termux (userspace, no gadget), or devices whose USB is fully managed by a vendor blob.
Some controllers may need a stronger reset (PHY power-cycle) not covered here; add it via
`MECHS` / the config file.
