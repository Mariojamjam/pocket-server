# Package selection

The optional package step in bootstrap provides an interactive checklist backed by the
[`packages/manifest`](../../packages/manifest) file. It installs selected packages through the OS
package backend available in the repository.

The current picker is available for the Alpine profile, which also covers postmarketOS. Although
OS detection recognizes other distributions and Termux, the repository does not currently provide
their package backends; bootstrap skips package selection when no backend is available.

## Use the picker

From the deployed checkout, start bootstrap in a terminal and accept the package prompt:

```sh
./bootstrap.sh
```

There is no standalone package-install command in the current CLI; the picker is a bootstrap step.

The checklist starts with each manifest item's configured default. Navigate with the arrow keys;
press Enter or Space to toggle an item. Press `a` to select all, `n` to clear all, `i` to install
the selected packages, or `q` to cancel. If no packages are selected, bootstrap reports that and
does not call the package manager.

The picker groups entries in this order:

| Category | Contents |
| --- | --- |
| `base` | Core command-line and transfer tools. |
| `utils` | Everyday interactive command-line tools. |
| `net` | Network diagnostics. |
| `server` | Server tools, container packages, and optional network services. |
| `backup` | Backup and cloud-sync tools. |
| `dev` | Language runtimes and build tools. |

The manifest is the source of truth for package names, descriptions, and whether each item starts
selected. Lines beginning with `#` are comments. Each package entry has this format:

```text
package-name|on-or-off|category|description
```

Use one of the six category names above; the picker iterates those categories explicitly. Editing
the `on` or `off` value changes the initial selection for future runs. Clearing an item in the
checklist does not uninstall a package that is already installed; the picker only installs the
selected set.

Login shells such as `zsh` and `bash` are chosen in bootstrap's separate login-shell step, not in
the package manifest. See [bootstrap and shell setup](bootstrap-and-shell.md) for that flow.

## Installation behavior

On the checked-in Alpine profile, the selected package names are passed to `sudo apk add`. The
package step needs internet access and a working `sudo` configuration.

Before package installation, pocket-server records the systemd unit symlinks under
`/etc/systemd/system`. After installation, it removes new symlinks found there and reloads
systemd, to avoid leaving newly enabled units from package install hooks. The picker itself does
not start or stop services, and this cleanup does not manage service state on other init systems.
Package install hooks may still have behavior of their own.

Selecting a package only asks the OS package manager to install it. It does not guarantee that a
kernel feature or service is usable. For example, the manifest notes that Docker needs kernel
cgroup support; verify that support on the target device before relying on containers. Optional
services such as the firewall are configured separately through their pocket-server commands.
