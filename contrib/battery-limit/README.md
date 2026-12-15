# battery-limit - keep a plugged-in phone between two charge levels

Optional. A phone used as an always-on server sits at 100% and warm, which ages a
Li-ion cell fastest. `battery-limit` stops charging at a high level (default 60%) and
allows it again at a lower one (default 50%), so the device runs from the charger while
the battery rests in between.

    battery-limit status          limit, backend, battery, charging state
    battery-limit test            check on THIS device that holding works (root)
    battery-limit set 70 60       change the levels (root; restart the service)
    battery-limit allow           make sure charging is allowed (root)
    battery-limit reset           clear the lock set by the drain guard (root)

Install (on the device, needs root; the module step is only for devices that need it):

    sh contrib/pocket-chglim/install.sh     # Qualcomm pmic_glink phones, see below
    sh contrib/battery-limit/install.sh     # self-test, then service (systemd or OpenRC)
    sh contrib/battery-limit/install.sh uninstall

Settings live in `/etc/battery-limit.conf` (template: `battery-limit.conf.example`).

## Behaviour

- Above the stop level it holds, below the resume level it allows, in between it keeps the
  previous state.
- It never holds at or below `MIN_FORCE` (20%), without external power, or when the
  battery is feeding the system.
- It pauses charging above `TEMP_MAX` (40 C) until `TEMP_RESUME` (38 C).
- **Drain guard:** if the battery discharges while holding on external power for
  `DRAIN_GRACE` seconds, it allows charging and locks itself until `battery-limit reset`.
- Charging is allowed again whenever the service stops.
- It only prevents charging. It does not discharge: if the battery is above the stop level,
  use the device unplugged once to reach the range.

## Backends (`lib/battery/`, picked in this order)

1. `behaviour` - the standard `charge_behaviour` attribute with `inhibit-charge`.
2. `thresholds` - `charge_control_start/end_threshold`; the hardware does the hysteresis.
3. `notify` - cannot stop charging; logs when to unplug or plug in.

## pocket-chglim (kernel module)

The stock kernel of the tested phone exposes no charge control. `contrib/pocket-chglim`
is an out-of-tree module that talks to the battery firmware over pmic_glink and provides
`charge_behaviour` (`auto` / `inhibit-charge`). It writes charge current 0 as an on/off
switch, the way the downstream Android driver does. A dead-man timer (`hold_timeout_s`,
default 300) releases charging if nothing renews the request, and removing the module
restores charging. No kernel is replaced.

    contrib/pocket-chglim/build.sh [ssh-target]   # on the PC: builds for the phone's exact kernel
    ./deploy.sh                                   # ship it
    sh contrib/pocket-chglim/install.sh try       # load read-only (dry_run), then unload

`install.sh` refuses when the kernel enforces module signatures or lockdown, or when
the module version does not match `uname -r`.

## Verified scope

Tested only on a Motorola Edge 30 (`dubai`, SM7325, postmarketOS, kernel 7.2.9).
On it, with the battery at 100%, holding raised no drain and charging was restored.
Holding while charging below 100%, and behaviour across a reboot with charging held, are
not verified; `battery-limit test` reports PARTIAL when the battery is full. Other
devices need `battery-limit test` to pass before being trusted.

## Tests

    sh tests/battery-limit.sh      # decision logic against a fake sysfs, no hardware
