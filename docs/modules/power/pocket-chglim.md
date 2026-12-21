# pocket-chglim kernel module

`pocket-chglim` adds a standard Linux power-supply `charge_behaviour` control on compatible
Qualcomm `pmic_glink` systems. It exists for devices whose existing kernel driver does not expose a
charge-inhibit control that `battery-limit` can use.

The module is built and installed separately from `battery-limit`. It does not rebuild, replace, or
patch the running kernel. It loads an additional module into that kernel.

## What the module does

The module registers a power-supply device named `pocket-chglim` and exposes `auto` and
`inhibit-charge` through the standard `charge_behaviour` property. It joins the Qualcomm BATTMGR
service over `pmic_glink`, reads the firmware's charge-current properties, writes a zero charge
current to inhibit charging, and restores the current it recorded when charging is allowed again.

`battery-limit` can then select this interface through its `behaviour` backend. The module does not
decide when to stop or resume charging; the [battery-limit service](battery-limit.md) applies the
configured levels and provides the user commands, thresholds, self-test, and drain guard.

## Requirements

The target device must meet all of these conditions:

- It is `aarch64`; the build script currently supports no other architecture.
- It exposes the Qualcomm `qcom-battmgr-bat` power supply and the `pmic_glink` interfaces the
  module uses.
- The firmware answers the BATTMGR charge-current and maximum-current property requests.
- The target kernel allows unsigned modules to load. Module loading must not be disabled, enforced
  module signatures must be off, and kernel lockdown must not block unsigned modules.
- The PC can reach the device over SSH and has `ssh`, `clang`, `ld.lld`, `bc`, `make`, `flex`,
  `bison`, `curl`, `tar`, `xz`, and `sha256sum` installed.

Having a Qualcomm processor alone is not sufficient. The required kernel interfaces and firmware
properties must also be present.

## Build for the target kernel

The examples use `your-phone` as a fictitious SSH target. Replace it with the target already
configured for SSH on your PC.

From the repository root on the PC, build the module:

```sh
./contrib/pocket-chglim/build.sh your-phone
```

The script connects to the target and reads its `uname -r`, architecture, `/proc/config.gz`, and
the `vermagic` from an installed kernel module. It downloads the matching upstream kernel source
archive from kernel.org and checks its SHA-256 against the checksum file downloaded for that
release. It prepares the source tree with the target kernel configuration and builds only
`pocket_chglim.ko` using the kernel's external-module build path.

The output is written under
`contrib/pocket-chglim/out/<kernel-release>/pocket_chglim.ko`. The build stops if the generated
module's `vermagic` differs from the target module's value. It does not compile or install a new
kernel.

## Why a matching vermagic is not a full compatibility guarantee

`vermagic` checks the kernel release and build attributes encoded in a module. It does not prove
that an out-of-tree module built against upstream source has the same symbols or behavior as a
vendor-modified kernel. The build prepares upstream kernel source using the target's config, but
does not have the target kernel's full `Module.symvers`; the external-module build allows modpost
warnings and leaves symbol resolution to the phone when the module is loaded.

The installer checks `vermagic` again and rejects kernels that enforce signatures, have lockdown
active, or have module loading disabled. The kernel can still reject a module because required
symbols are missing or incompatible. A successful build is therefore not proof that installation
or charging control will work.

## Try without writing charge control

Deploy the repository and built artifact, then run the dry-run on the phone:

```sh
./pocket-server deploy your-phone
ssh your-phone
cd pocket-server
sh contrib/pocket-chglim/install.sh try
```

`try` loads the module with `dry_run=1`, reads the firmware properties, checks whether the new
power-supply control appears, and unloads the module. The dry-run path does not write charge-current
values to the firmware. If an earlier copy of the module is already loaded, the script unloads it
first; normal module unload allows charging if that copy was holding it.

The test command needs root and invokes `sudo` when necessary. A successful load and visible
`charge_behaviour` control show that the basic interface registered; this is not a full charge
cycle test. If the module fails to load, inspect the kernel log as the installer suggests.

## Install and remove

After `try` succeeds, install the module on the phone:

```sh
sh contrib/pocket-chglim/install.sh
```

The installer checks the module against the currently running kernel, copies it to
`/lib/modules/<kernel-release>/extra/`, and runs `depmod`. It configures module loading at boot
through `modules-load.d` on systemd or `/etc/modules` where that mechanism is available. If it
cannot identify a boot-time mechanism, it warns that you must load the module yourself. It then
loads the module immediately. If `/etc/modprobe.d/pocket-chglim.conf` does not exist, the installer
creates it with `hold_timeout_s=300`. It verifies that
`/sys/class/power_supply/pocket-chglim/charge_behaviour` exists.

The dead-man timer releases charging if `battery-limit` stops refreshing the inhibit request for
300 seconds. The timer can be configured with the module option; setting it to `0` disables the
timeout. Keep the default unless there is a specific reason to change this safety behavior.

Then check the selected backend and run the battery-limit self-test:

```sh
pocket-server battery-limit status
sudo "$(command -v pocket-server)" battery-limit test
```

If `battery-limit` was already running before the module was installed, restart that service so it
detects the new backend. Follow the [battery-limit guide](battery-limit.md) for its thresholds,
self-test outcomes, and limits.

To remove the module:

```sh
sh contrib/pocket-chglim/install.sh uninstall
```

If charging is held, unloading allows it before removing the module. Uninstall removes the module
file, boot-load entry, and module options file. It does not uninstall `battery-limit` or change its
configuration.

## Compatibility evidence and limits

The module has been verified on one Qualcomm `pmic_glink` phone running postmarketOS. That result
does not establish compatibility across Qualcomm devices, firmware versions, or downstream kernel
builds. Test on each target before relying on charge limiting. Holding charge below 100% and
behavior across reboot while charging is held have not been verified.
