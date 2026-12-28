# Set up a phone with pocket-server

This guide starts after Linux is installed on the phone and you can already log in over SSH. It
covers copying the repository to the device, running bootstrap, and setting up a managed SSH key.
Pocket-server does not install the phone's operating system or create the first SSH connection.

## Before you start

You need:

- A Linux system on the phone with an account you can log in to.
- A working SSH server and a working login to that account from your PC. The login can use a
  password or an existing key.
- The repository on your PC, plus `ssh` and either `rsync` on both ends or `tar` on the PC and
  phone. `deploy` uses `rsync` when both ends have it and otherwise streams a tar archive over SSH.
- Internet access on the phone if you choose packages or Tailscale during bootstrap.

The examples below use `your-phone` as a fictitious SSH target. Replace it with an SSH target you
have already configured; this placeholder is not created by pocket-server.

## Copy the repository to the phone

From the repository directory on your PC, run:

```sh
./pocket-server deploy your-phone
```

By default, the repository is copied to `pocket-server` in the remote account's home directory. You
can choose another destination:

```sh
./pocket-server deploy your-phone pocket-server
```

`deploy` uses the SSH configuration and credentials already available to your PC account. It does
not install SSH on the phone or configure the USB network gadget.

## Run bootstrap on the phone

Connect to the phone using the login that already works, then run bootstrap in the interactive
session:

```sh
ssh your-phone
cd pocket-server
./bootstrap.sh
```

Bootstrap always links `pocket-server` into `~/.local/bin` and adds the project environment and
aliases to the current shell's startup file. It then offers these steps, which can be skipped by
answering `n`:

For details about the step order, shell integration, and OS-specific behavior, see
[bootstrap and shell setup](modules/bootstrap-and-shell.md).

1. Choose a login shell, when the OS profile supports it.
2. Choose packages from the interactive manifest, when the OS profile supports installation.
3. Apply the pocket-server OpenSSH server policy.
4. Install the [Wi-Fi IPv6 autoconfiguration fix](modules/networking/ipv6-and-firewall.md) when iwd
   is found to manage network configuration.
5. Join a Tailscale network for remote SSH access. The
   [remote-access guide](modules/networking/remote-access.md) explains private SSH and the separate
   public service providers.
6. Show the pocket-server banner as the
   [login message](modules/bootstrap-and-shell.md#login-message).

Start a new shell after bootstrap, or source the startup file it reports. Then check that the
command is available:

```sh
pocket-server
```

The first command lists the commands available in the checkout. Individual commands can have
device-specific requirements; for example, battery readings depend on the power-supply interface
exposed by the phone's kernel.

The package picker and login-shell setup currently use the checked-in Alpine profile, which also
covers postmarketOS. Detecting another distribution does not mean it has a complete package or
login-shell backend.

## Manage your PC's SSH key

Bootstrap's SSH policy configures the phone's `sshd`; it does not register your PC's public key.
After bootstrap, return to the PC and run `enroll` using the login that already works:

```sh
./pocket-server enroll your-phone
```

The [SSH access guide](modules/ssh/access.md) explains key management, server policy, rollback, and
the per-account behavior in detail.

The interactive flow lets you select an existing key or generate one, choose its name and
`authorized_keys` options, and optionally add a `Host` alias to the PC's `~/.ssh/config`. It asks
for confirmation before changing anything. The public key is added to the phone and is active
immediately; the private key remains on the PC.

If you deployed to a different directory under the remote account's home, set `PS_DEST` to that
relative path when running `enroll`:

```sh
PS_DEST=your-tools-dir ./pocket-server enroll your-phone
```

Once enrollment succeeds, use the chosen SSH target or alias for future access. On the phone,
`pocket-server ssh list` shows managed keys for the current account.

## What bootstrap does not do

- Install Linux, create a user, enable an SSH server, or establish the first SSH login.
- Configure a phone's USB gadget or guarantee that USB networking is available. The
  [USB internet sharing guide](modules/networking/usb-internet.md) assumes that a USB network link
  already exists; [USB gadget recovery](modules/usb/gadget-recovery.md) covers re-enumeration after
  the link drops.
- Automatically enroll a PC key. The initial SSH login is still needed to run `enroll`.
- Automatically configure device-specific battery reporting or charging control. The
  [battery status command](modules/power/battery-status.md) reads supported sysfs fields;
  [battery-limit](modules/power/battery-limit.md) manages charging and may use the optional
  [Qualcomm kernel module](modules/power/pocket-chglim.md).
- Set up a public domain or publish a service. Tailscale is an optional private-access path; public
  web exposure is a separate, explicit `reach` configuration.
