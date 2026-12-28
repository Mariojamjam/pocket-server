# Bootstrap and shell setup

Bootstrap connects the `pocket-server` command to the phone account and offers a small set of
optional system setup steps. Run it on the phone after the repository has been deployed and the
first login is working; the [setup guide](../setup.md) shows that first-access flow.

Run bootstrap from the deployed checkout:

```sh
./bootstrap.sh
```

The root `bootstrap.sh` is a wrapper for `pocket-server bootstrap`. You can run the command directly
once it is available on `PATH`:

```sh
pocket-server bootstrap
pocket-server bootstrap --help
```

Run it in a terminal. Bootstrap asks before optional steps that may need elevated access; prompts
default to yes when you press Enter. Without a terminal, those prompts are skipped.

## What bootstrap does

The sequence is:

1. **Install the command for the account.** `pocket-server self-install` creates or updates a
   symlink at `~/.local/bin/pocket-server`, plus the short names `pocket` and `pk`, which run the
   same commands. It warns if that directory is not on the current `PATH`, and skips a short name
   that already belongs to another file.
2. **Connect the current shell to the project.** Bootstrap adds a marked block to the startup file
   for the current shell. For `zsh` this is `~/.zshrc`; for other shells it uses `~/.profile`. The
   block sources `shell/env.sh` and `shell/aliases.sh`. `env.sh` puts `~/.local/bin` on `PATH` if it
   is not already there.
3. **Optionally choose a login shell.** If the selected OS profile supports this, the menu offers
   `zsh`, `bash`, or keeping the current shell. It installs the chosen shell if needed, updates the
   account's login-shell setting, and connects that shell's startup file to pocket-server.
4. **Optionally choose packages.** The interactive package picker reads `packages/manifest` and
   installs the selected set through the OS package backend. See [package selection](packages.md)
   for the manifest format and service behavior.
5. **Optionally apply the SSH server policy.** This changes the OpenSSH server configuration; it
   does not enroll the PC's public key. See [SSH access](ssh/access.md) for both parts of the SSH
   flow.
6. **Optionally repair Wi-Fi IPv6 autoconfiguration.** Bootstrap asks only when iwd is configured
   to manage network configuration. The repair is installed as a systemd service that runs after
   iwd. The [Wi-Fi guide](networking/wifi.md) explains the separate connection picker, and the
   [IPv6 and firewall guide](networking/ipv6-and-firewall.md) documents the repair and firewall
   lifecycle.
7. **Optionally join Tailscale for remote SSH.** This needs a Tailscale auth key and a supported
   systemd setup. It is separate from registering the PC's SSH key with `enroll`. The
   [remote-access guide](networking/remote-access.md) covers this flow and the public publishing
   options.
8. **Optionally set the login message.** Writes the pocket-server banner to `/etc/motd`, after
   saving the message that was there. See [Login message](#login-message).

The login-shell and package steps are available only when an OS profile provides their hooks. The
repository currently contains the Alpine profile, which covers Alpine and postmarketOS. Detection
of Debian, Ubuntu, or Termux does not mean those systems have a complete package or login-shell
profile. Other optional steps have their own system requirements.

## Login message

The banner can also be managed on its own, without running bootstrap again:

```sh
pocket-server motd show
pocket-server motd install
pocket-server motd status
pocket-server motd uninstall
```

`install` and `uninstall` need root through `sudo` or `doas`. `install` saves the current
`/etc/motd` next to it as `/etc/motd.pocket-server.orig`, and `uninstall` restores it. If
`/etc/motd` was edited after `install`, both commands leave it as it is and report it.

The message applies to every account on the device. Whether it appears depends on the system: it is
hidden for an account that has `~/.hushlogin`, a read-only `/etc` cannot be written, and `install`
warns when OpenSSH has `PrintMotd` off and `pam_motd` is not configured for it. Messages that the
distribution generates separately keep appearing.

## Shell startup behavior

`wire_shell_env` maintains a marked block in the selected startup file. Re-running bootstrap
replaces that block instead of appending another copy. Shell setup writes the same block to the
selected login shell's startup file, so the new shell gets the command path on the next login.

Bootstrap does not replace a user's shell configuration. It inserts or updates only the block
between its pocket-server markers. The default aliases are `ll`, `la`, `l`, `..`, `...`, `df`,
`du`, and `free`; project commands themselves remain `pocket-server <command>`.

If the command is not found immediately after bootstrap, start a new login shell or source the
startup file named at the end of bootstrap. The command symlink may exist even when the current
shell has not loaded the updated `PATH` yet.

## Re-running and skipped steps

Bootstrap is designed to be re-run: command installation and the marked shell block are updated in
place, while the optional steps can be accepted or skipped again. A non-interactive run skips
prompts; it does not provide flags to select individual steps. Run the full command in a terminal
when you want to review those choices.

Bootstrap does not install Linux, create the first user or SSH login, set up
[USB internet sharing](networking/usb-internet.md), enable every package service, install the
optional [battery-limit component](power/battery-limit.md) or
[USB gadget recovery](usb/gadget-recovery.md), or publish a service on a domain. The
[pocket-chglim kernel module](power/pocket-chglim.md) is also installed separately when a compatible
device needs it. These flows have separate prerequisites and guides.
