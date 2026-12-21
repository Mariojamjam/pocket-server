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
Steps 3-7 (login shell, package picker, sshd policy, WiFi IPv6, Tailscale) use
sudo and are interactive: answer `n` at the prompt to skip any of them. Re-running
is safe (idempotent).

Installing a package never turns a service on: units the distro enables on install
are disabled again and listed (on postmarketOS, `nftables` would otherwise start
with a ruleset that blocks SSH).

## The `pocket-server` command

Everything runs as `pocket-server <command>`; `pocket-server` alone lists the
commands. Bootstrap links it into `~/.local/bin` on the device. On a dev machine,
link it once with `./pocket-server self-install`; without installing, run
`./pocket-server <command>` from the repo.

    pocket-server battery | wifi | usb-net | ssh | battery-limit | usb-gadget   # on the device
    pocket-server reach | firewall | ipv6-ra                                    # on the device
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

## Remote access

`pocket-server reach` makes the device reachable from outside the house. Nothing
here needs a public IP or an open router port, except the direct path.

    pocket-server reach doctor     # what this network allows, and what to use

It asks icanhazip.com for the public address and ifconfig.co whether a port is
reachable from the internet.

**SSH from anywhere** goes through a [Tailscale](https://tailscale.com) tailnet,
and still lands on this device's own sshd, with the keys from `pocket-server ssh`:

    pocket-server reach private tailscale up       # asks for a one-time auth key (hidden)
    pocket-server reach private tailscale status   # name, address, ssh command

Create the key in the Tailscale admin console with a tag, so the device never has
to log in again, and not ephemeral. SSH is never published by the commands below.

**Public web** maps a name to a local port. Which provider depends on what you have:

    # no domain: https://<device>.<tailnet>.ts.net/<name>/  (Tailscale Funnel)
    pocket-server reach public funnel add <name> <port> [--strip] [--port 443|8443|10000]
    pocket-server reach public funnel remove <name> | list
    pocket-server reach public quick <port>        # temporary URL, no account (foreground)

    # own domain, zone on Cloudflare: https://<name>.<domain>/
    pocket-server reach public cloudflare setup <domain>
    pocket-server reach public cloudflare add <name> <port> | remove <name> | list | off

    # own server running frps (config/reach/frps.toml.example)
    pocket-server reach public frp setup <server> [--port N] [--domain D]
    pocket-server reach public frp add <name> <port> [--remote-port N] | remove <name> | list | off

    # direct path: router lets TCP 80/443 in; dynamic DNS (deSEC, dynv6) + Caddy
    pocket-server reach direct setup desec|dynv6 <hostname> [--ipv4]
    pocket-server reach direct add <name> <port> [--strip] | remove <name> | list | status | off

With a path per service (funnel, direct) the app receives the full path
`/<name>/...`, so give it `/<name>` as its base path. `--strip` hands it `/`
instead, which only suits apps that use relative links. The name `/` mounts one
app at the root; on Funnel each of the three ports has its own root. Funnel needs
HTTPS certificates and the `funnel` node attribute enabled for the tailnet, and
everything mounted on a port is public.

State and tokens live in `/etc/pocket-server/reach/` on the device, never in the
repo. Tested on postmarketOS with systemd: `private tailscale` only. The `public`
and `direct` providers are covered by `tests/reach.sh` for what they render, and
not yet run against the real services.

## Firewall and IPv6

    pocket-server firewall enable     # nftables with SSH and the USB link's DHCP allowed
    pocket-server firewall confirm    # from a NEW ssh session, within 2 minutes; else it undoes itself
    pocket-server firewall disable | status

    pocket-server ipv6-ra install | uninstall | status

`ipv6-ra` (bootstrap step 6) is for WiFi managed by iwd: iwd turns the kernel's
IPv6 autoconfiguration off, and where its own fails the device is left without a
global IPv6 address. The fix sets `accept_ra=2` after every iwd start.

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
    lib/reach.sh          remote access: shared helpers; lib/reach/ one file per provider
    lib/firewall.sh       nftables with SSH kept open and automatic undo
    net/ipv6-ra/          IPv6 autoconfiguration fix for iwd (script, unit, installer)
    os/alpine.sh          apk + login-shell handling
    lib/battery/          battery-limit backends
    ssh/sshd/             sshd policy drop-in
    contrib/              optional installs: battery-limit, pocket-chglim (see contrib/battery-limit/README.md)
    tests/                logic tests (sh tests/battery-limit.sh, ssh.sh, cli.sh, reach.sh)
    shell/env.sh          PATH, sourced by every shell
    shell/aliases.sh      aliases, sourced by every shell
    shell/setup-shell.sh  login-shell chooser
    packages/manifest     declarative package list (edit freely)
    config/               dotfiles and service configs (config/reach/frps.toml.example)
