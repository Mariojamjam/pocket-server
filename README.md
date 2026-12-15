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

Steps 1-2 (link commands, wire shell env) need no sudo and always run.
Steps 3-4 (login shell, package picker) use sudo and are interactive: answer
`n` at the prompt to skip either one. Re-running is safe (idempotent).

## Deploy from a dev machine

    ./deploy.sh [ssh-target] [dest-dir]   # defaults: edge30-usb  pocket-server

## Design

- **Scripts portable, shell comfortable.** All scripts are POSIX `sh` so they
  run on a bare system before anything is installed. Your interactive login
  shell can still be `zsh` or `bash`; shared config lives in `shell/env.sh` and
  `shell/aliases.sh`, which every shell sources.
- **No sudo for user setup.** Linking commands and wiring the shell need no
  root. Only installing a shell or packages uses `sudo`, as explicit steps.

## Layout

    bootstrap.sh          orchestrator
    deploy.sh             push to a phone over ssh (dev machine)
    lib/common.sh         helpers: OS detection, package wrapper, file blocks
    lib/packages.sh       interactive package picker
    os/alpine.sh          apk + login-shell handling
    bin/                  commands linked into ~/.local/bin (battery, battery-limit, ...)
    lib/battery/          battery-limit backends
    contrib/              optional installs: battery-limit, pocket-chglim (see contrib/battery-limit/README.md)
    tests/                logic tests (sh tests/battery-limit.sh)
    shell/env.sh          PATH, sourced by every shell
    shell/aliases.sh      aliases, sourced by every shell
    shell/setup-shell.sh  login-shell chooser
    packages/manifest     declarative package list (edit freely)
    config/               dotfiles and service configs
