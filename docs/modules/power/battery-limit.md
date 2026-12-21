# Battery charge limit

`battery-limit` is an optional service that manages charging between two battery levels. It stops
charging at a configured upper level and allows it again at a lower level, so the phone can keep
running from external power while avoiding continuous charging above the selected range.

For a read-only snapshot of the battery values, see [battery status](battery-status.md). The
`battery-limit status` command reports the selected limiter backend and its current control state.

This feature only prevents charging. It cannot discharge a battery that is already above the stop
level; unplug the phone and use it until it reaches the desired range before enabling the limit.

## Install

After bootstrap has made `pocket-server` available in the phone's shell, run:

```sh
pocket-server battery-limit install
```

The installer asks for root access. By default, it runs a hardware self-test before enabling the
service. With a charge-control backend, the test temporarily inhibits charging, checks the battery
state, and then allows charging again. If the battery is not actively charging below 100% when the
test starts, the result is `PARTIAL`: it can check for battery drain while holding, but cannot prove
that charging stopped. A `FAIL` aborts service activation. A notify-only backend cannot perform the
hardware test. To skip the self-test explicitly, run the installer script directly from the
checkout:

```sh
sh contrib/battery-limit/install.sh --no-test
```

The installer copies the command and backend scripts under `/usr/local`, creates
`/etc/battery-limit.conf` from the example defaults if the file does not exist, and enables the
service under systemd or OpenRC. If neither service manager is available, it installs the command
and prints a manual background-run command.

## Check and change the limit

```sh
pocket-server battery-limit status
sudo "$(command -v pocket-server)" battery-limit test
sudo "$(command -v pocket-server)" battery-limit set 70 60
```

`set STOP START` writes the stop and resume levels to `/etc/battery-limit.conf`. Restart the
service to apply the new values:

```sh
sudo systemctl restart battery-limit.service
```

On an OpenRC system, use `sudo rc-service battery-limit restart` instead. The values must satisfy
`MIN_FORCE < START < STOP <= 100`.

Other available operations:

```sh
sudo "$(command -v pocket-server)" battery-limit allow
sudo "$(command -v pocket-server)" battery-limit reset
pocket-server battery-limit uninstall
```

`status` is read-only. `test`, `set`, `allow`, and `reset` need root access. The `command -v`
substitution passes the installed command's path to `sudo`, since `~/.local/bin` may not be in
root's `PATH`. The installer requests root access automatically. `allow` tells the selected backend
to permit charging. `reset` clears the lock created by the drain
guard; if the service exited after detecting a drain, restart it after clearing the lock.
`uninstall` stops and removes the service and installed command. It keeps
`/etc/battery-limit.conf` and `/var/lib/battery-limit`.

## Default behavior

The defaults are in `/etc/battery-limit.conf`:

| Setting | Default | Effect |
| --- | ---: | --- |
| `STOP` | 60% | Hold charging at or above this level. |
| `START` | 50% | Allow charging at or below this level. |
| `MIN_FORCE` | 20% | Always allow charging at or below this level. |
| `TEMP_MAX` | 40 C | Hold charging at or above this temperature. |
| `TEMP_RESUME` | 38 C | Clear the temperature hold at or below this temperature. |
| `POLL` | 30 seconds | Interval between service checks. |
| `DRAIN_GRACE` | 60 seconds | Time a sustained battery drain is tolerated while holding. |
| `BACKEND` | `auto` | Select the first available backend. |

Between `START` and `STOP`, the service preserves the previous charge decision. Temperature
hysteresis works the same way between `TEMP_RESUME` and `TEMP_MAX`. The service only holds charging
while external power is connected and the battery is above `MIN_FORCE`; it allows charging when
external power is absent or the battery reaches the minimum level.

The drain guard detects sustained battery output above 50 mA while charging is held on external
power. After `DRAIN_GRACE`, it allows charging and records a lock under `/var/lib/battery-limit`.
This prevents repeated attempts to hold a charge state that is draining the battery.

The systemd and OpenRC service definitions allow charging on service stop. The battery-limit
command's test also allows charging before it exits.

## Backends

With `BACKEND=auto`, the command chooses the first available backend in this order:

1. **`behaviour`** writes `inhibit-charge` or `auto` to a standard power-supply
   `charge_behaviour` control.
2. **`thresholds`** writes `charge_control_end_threshold` and
   `charge_control_start_threshold`; the hardware applies the hysteresis.
3. **`notify`** cannot control charging. It logs when the user should unplug or reconnect the
   charger, so the limit is advisory.

`status` reports the selected backend and notes when the device cannot stop charging. Do not treat
the notify backend as automatic charge control.

Some Qualcomm phones expose no charge control through their stock kernel. On compatible
`pmic_glink` systems, the optional [`pocket-chglim` kernel module](pocket-chglim.md) adds the
standard `charge_behaviour` control that this service can use. The module guide explains how it is
built for the target kernel, why matching `vermagic` is not a full compatibility guarantee, and
which kernel restrictions can prevent it from loading.

## Verification and limits

The hardware self-test must be run on the device. Run it with external power connected. A `PASS`
means charging was held without detected battery drain and was restored. A `PARTIAL` result occurs
when the battery was not charging before the test, so the stop itself could not be confirmed. A
`FAIL` means not to rely on that backend.

The feature has been verified on one Qualcomm `pmic_glink` phone running postmarketOS. Holding at
100% caused no observed drain and charging was restored. Behavior below 100% and behavior across a
reboot while charging is held have not been verified. This is limited evidence, not broad device
compatibility; test the selected backend on each device before relying on it.
