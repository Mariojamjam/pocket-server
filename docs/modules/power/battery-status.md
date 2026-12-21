# Battery status

On the device, `pocket-server battery` prints a read-only snapshot of battery and charging values:

```sh
pocket-server battery
```

It reads these fields from sysfs and formats them for display:

| Output | Source or conversion |
| --- | --- |
| Charge | `capacity`, displayed with a 10-segment bar. |
| Status | `status`, with an `on USB` or `on battery` label when the USB `online` value is available. |
| Health | `health`. |
| Temperature | `temp`, converted from tenths of a degree Celsius. |
| Voltage | `voltage_now`, converted from microvolts to volts. |
| Current | `current_now`, converted from microamps to milliamps; the status value supplies the direction label. |
| Power | Calculated from the absolute current and voltage readings. |

If a field cannot be read, the command prints `n/a` for that value. The command does not write to
the device or change charging behavior.

## Device interface requirement

This command currently reads fixed sysfs paths:

- `/sys/class/power_supply/qcom-battmgr-bat/` for battery values.
- `/sys/class/power_supply/qcom-battmgr-usb/online` for the USB power-source indicator.

It does not search for another battery device or let you configure these paths. A phone whose
kernel exposes different power-supply names may show `n/a` values even if Linux can read its
battery through other paths. That is a limitation of this command; it does not mean the phone has
no battery interface. The optional [battery-limit module](battery-limit.md) uses its own sysfs
discovery logic and may support a different interface.

## Limiter summary

When the standalone `battery-limit` command is installed, `battery` adds a short limiter line. It
checks for a lock file, scans for a `charge_behaviour` value of `inhibit-charge`, and otherwise
checks whether the systemd service is active. This summary is not a complete view of every
backend: in particular, it does not inspect the hardware thresholds backend and does not check an
OpenRC service. A notify-only backend also cannot control charging even while its service is
running.

For the selected backend, thresholds, lock reason, and charging state, use
`pocket-server battery-limit status`. See the [battery-limit guide](battery-limit.md) for
installation, configuration, safety behavior, and the [pocket-chglim guide](pocket-chglim.md) for
the optional Qualcomm kernel interface.
