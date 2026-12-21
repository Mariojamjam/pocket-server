# Wi-Fi management

`pocket-server wifi` provides an interactive network picker and a read-only status view. The
current backend uses `iwd` through its `iwctl` command; pocket-server does not configure Wi-Fi
through NetworkManager or other backends in this checkout.

For the command to work, `iwctl` must be installed and report a wireless station device. The
command itself does not install iwd. The [bootstrap guide](../bootstrap-and-shell.md) explains
which setup steps depend on an OS profile and how bootstrap connects the command to the phone
account.

## Interactive picker

Run the command on the device in a terminal:

```sh
pocket-server wifi
```

The picker scans for nearby networks and displays the connected network, signal bars, and security
type. Use:

| Key | Action |
| --- | --- |
| Up / Down | Move through visible networks and the hidden-network entry. |
| Enter | Connect to the selected network, or enter the name of a hidden network. |
| `r` | Scan again. |
| `d` | Disconnect from the current network. |
| `f` | Forget the selected visible network after confirming. |
| `q` | Quit. |

For a visible secured network, `iwctl` prompts for the passphrase while the picker temporarily
restores normal terminal input. For a hidden network, the SSID is entered visibly and `iwctl`
prompts for the passphrase. The passphrase is handled by `iwctl`; pocket-server does not put it in
the command arguments or save it in the repository.

Connecting and forgetting a network change iwd's own saved-network state. Disconnecting affects
the current connection. The picker does not modify firewall rules, USB routes, or the optional
IPv6 fix.

## Status view

For a non-interactive snapshot:

```sh
pocket-server wifi status
```

It triggers a scan, waits two seconds, then prints the station device, current connection, visible
networks, security type, a signal-strength bar from 0 to 4, and the number of nearby hidden access
points. The status command needs no picker terminal UI, but still needs a usable backend.

The interactive picker requires both standard input and output to be a terminal. If it is run
without a terminal, it exits with a hint to use `pocket-server wifi status`.

## Backend and support boundary

The command selects the first usable backend under `lib/wifi/`; this checkout contains the `iwd`
backend. Set `WIFI_BACKEND=iwd` to select it explicitly. If `iwctl` is missing or no station device
is reported, the command exits with a no-usable-backend error.

The separate `ipv6-ra` command addresses an IPv6 autoconfiguration issue that can occur when iwd
manages network configuration. That repair is conditional and is offered by bootstrap only when
the relevant iwd setting is detected; it is not part of Wi-Fi connect or disconnect. See
[IPv6 autoconfiguration and firewall](ipv6-and-firewall.md) for its prerequisites, lifecycle, and
the separate nftables firewall flow, and the [bootstrap guide](../bootstrap-and-shell.md) for its
place in setup.
