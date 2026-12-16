# pocket-server

Bootstrap and configuration for turning a phone running Linux into a headless
server. Written in portable POSIX `sh`; Alpine / postmarketOS is the first
target, with room for others (Termux, Debian).

The repo runs *on the phone*: copy it over, run `bootstrap.sh`, and the device
configures itself — commands, shell environment, login shell, packages.
Everything is idempotent, so re-running only fills in what is missing.

## Use (on the phone)

    cd pocket-server
    ./bootstrap.sh             # full setup; asks before each step that needs sudo
    ./bootstrap.sh -h          # help

Steps 1-2 (install the `pocket-server` command, wire shell env) need no sudo and
always run.
Steps 3-5 (login shell, package picker, sshd policy) use sudo and are interactive:
answer `n` at the prompt to skip any of them. Re-running is safe (idempotent).

## The `pocket-server` command

Everything runs as `pocket-server <command>`; `pocket-server` alone lists the
commands. Bootstrap links it into `~/.local/bin` on the device. On a dev machine,
link it once with `./pocket-server self-install`; without installing, run
`./pocket-server <command>` from the repo.

    pocket-server battery | wifi | usb-net | ssh | battery-limit | usb-gadget   # on the device
    pocket-server deploy | enroll | share-internet                              # on the dev machine

Each command is a file in `cmd/`; adding one there adds a command.

## Deploy from a dev machine

    pocket-server deploy <ssh-target> [dest-dir]   # dest-dir defaults to pocket-server

## SSH access

Needs, on the device: an OpenSSH server you can reach, an account you can already
log in to (password or key), and `sudo`/`doas` for the sshd policy only.

Order: `pocket-server deploy <target>`, `./bootstrap.sh` on the device, then from
the dev machine:

    pocket-server enroll [ssh options] <target>   # <target>: a login that already works

It asks which key to use (an existing one or a new one), its name and options on
the device, and whether to add a `Host` alias for it to `~/.ssh/config`. The key
works as soon as it ends. Nothing personal is stored in this repo: your keys stay
in `~/.ssh`, and each account's authorized keys live on the device.

On the device:

    pocket-server ssh list                          # keys managed for this account
    pocket-server ssh add key.pub [name] [options]  # authorize a key (default: restrict,pty)
    pocket-server ssh remove name                   # revoke it
    pocket-server ssh --user account add ...        # admin: same, for another account
    pocket-server ssh policy apply|status|rollback  # sshd policy (sudo/doas)
    pocket-server ssh host                          # host key fingerprints

Keys are kept in a marked block of `~/.ssh/authorized_keys`, one account at a
time; lines you added by hand outside the block are never touched. Give each
person their own account: people sharing one account can always edit each
other's keys.

The sshd policy (`ssh/sshd/10-pocket-server.conf`) allows key and password login,
denies root login and limits auth attempts. `policy apply` installs it as a
drop-in, checks it with `sshd -t`, reloads sshd (open sessions survive) and
reports any value that another config line overrides. To close password login,
set `PasswordAuthentication no` there and apply again, with a working key
installed first.

Works with systemd, OpenRC or a plain sshd pidfile, and with `sudo`, `doas` or no
root at all (Termux, where sshd's config belongs to the user). Tested on
postmarketOS with systemd only.

## Design

- **Scripts portable, shell comfortable.** All scripts are POSIX `sh` so they
  run on a bare system before anything is installed. Your interactive login
  shell can still be `zsh` or `bash`; shared config lives in `shell/env.sh` and
  `shell/aliases.sh`, which every shell sources.
- **No sudo for user setup.** Linking commands and wiring the shell need no
  root. Only installing a shell or packages uses `sudo`, as explicit steps.

## Layout

    pocket-server         the command: runs cmd/<command>, installs itself on PATH
    cmd/                  one file per command (bootstrap, deploy, enroll, ssh, wifi, ...)
    bootstrap.sh          first run on a fresh device (same as pocket-server bootstrap)
    lib/common.sh         helpers: OS detection, package wrapper, file blocks
    lib/packages.sh       interactive package picker
    lib/ssh.sh            authorized_keys block + sshd policy management
    os/alpine.sh          apk + login-shell handling
    lib/battery/          battery-limit backends
    ssh/sshd/             sshd policy drop-in
    contrib/              optional installs: battery-limit, pocket-chglim (see contrib/battery-limit/README.md)
    tests/                logic tests (sh tests/battery-limit.sh, tests/ssh.sh, tests/cli.sh)
    shell/env.sh          PATH, sourced by every shell
    shell/aliases.sh      aliases, sourced by every shell
    shell/setup-shell.sh  login-shell chooser
    packages/manifest     declarative package list (edit freely)
    config/               dotfiles and service configs
