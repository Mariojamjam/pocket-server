# Service dashboard

`pocket-server service tui` is a full-screen view of the apps on the device. It shows what is
running, lets you open an app's releases, history, logs and routes, and runs the everyday
operations (start, stop, restart, update, check, watch, roll back, remove) without retyping the
`service` commands. It does not deploy: deploy stays with [`service deploy`](apps.md) or
`service up`.

The dashboard only calls the same `pocket-server service` commands you would type. Locks,
ownership, history and exit codes are handled there, so an operation from the dashboard is
recorded exactly like one from the shell.

## Requirements

- A terminal: the dashboard refuses to run in a pipe or without a TTY.
- A terminal at least 80 columns wide and 16 rows high.
- `jq`, which `service` already uses for health checks.
- Docker with Compose, set up by [`service setup`](apps.md#check-the-device-and-install-the-runtime).
- Root, or membership in `pocket-deployers`. When started by another account, the command
  re-runs under `sudo` or `doas` before the screen opens, so you may be asked for a password once.

```sh
pocket-server service tui
```

Quit with `q` in the list. The terminal returns to its previous state even after an interrupt.

## What it shows

The list view has one row per project:

| Column | Meaning |
| --- | --- |
| `STATE` | The observed runtime: `healthy`, `unverified`, `failed`, `stopped`, `not_deployed`. While an operation runs from the dashboard it shows `working`. |
| `DESIRED` | What you asked for: `running` or `stopped`. `stopped` survives reboots and updates. |
| `UPDATES` | `every <interval>` when the project is watched, otherwise `manual`. |
| `CPU` and `MEM` | Summed over the project's containers, from `docker stats`, refreshed every 10 seconds. `-` when nothing runs. |
| `RELEASE` | The active release. |
| `ROUTES` | How many hostnames point at the project. |

The title line shows Docker's state, free space in the service directory, the battery percentage
when the kernel reports one, and how many gateway containers are up.

The list reads the device state every 5 seconds, and the screen redraws every 2 seconds.

## Views

Press `Enter` on a project to open it. The tabs are:

1. **Overview**: owner, source, compose project, desired and observed state, updates, the remote,
   synced and active revisions, and the active and previous releases.
2. **Releases**: newest first, with the cursor marked by `>`, the revision, the creation time and
   the status. The active release is marked `active`.
3. **History**: the last 200 operations, newest first, with who did what and the result.
4. **Logs**: the last lines of the project's logs. This is a snapshot taken every 5 seconds, not a
   live stream.
5. **Routes**: a table of the project's links with access (private or public), service, port and address (hostname and path). A long address continues on the next line.

## Keys

In the list:

| Key | Action |
| --- | --- |
| `j` / `k` or arrows | Move the cursor. |
| `Enter` | Open the project. |
| `l` / `h` | Open its logs / history. |
| `s` | Start the project if it is stopped, otherwise stop it. |
| `r` | Restart. |
| `u` | Update now: sync and deploy the newest revision. Asks first. |
| `c` | Check for a newer revision. |
| `w` | Turn watching on or off. |
| `x` | Remove the project and keep its data. Asks first. |
| `P` | Remove the project and delete its data volumes. You must type the project's name. |
| `?` | Help. |
| `q` | Quit. |

In a project:

| Key | Action |
| --- | --- |
| `left` / `right` | Previous / next tab. On Overview, left goes back to the list. |
| `up` / `down` | In Releases, move the cursor between releases. |
| `R` | In Releases, roll back to the release at the cursor. Asks first. |
| `q` | Back to the list. |

The action keys work in the project view too.

## Operations

- Only one operation runs at a time. A second request reports that another one is still running.
- An operation runs as its own `pocket-server service` process, so it takes the same project lock
  as the shell. If a scheduled update holds the lock, the dashboard reports it as busy and you can
  try again.
- Quitting while an operation runs does not stop it. The dashboard prints that it is still running
  in the background. Check it with `pocket-server service history your-app`.
- The footer shows the last result: `done`, or the reason the command failed, with the last line
  of its output.

## Limits

- Deploying, syncing and linking a new hostname are not in the dashboard yet. Use
  [`service deploy`](apps.md#sync-then-deploy), [`service up`](apps.md#in-one-command) or
  [`service link`](apps.md#link-a-hostname).
- Logs are a snapshot of the last 200 lines, not a live stream. Use
  `pocket-server service logs your-app` to follow them in the shell.
- The gateway and registry containers appear only in the title line as a count. They cannot be
  started, stopped or restarted from the dashboard, because doing so would cut every route through
  the gateway.
- CPU and memory are matched to a project by its Compose project label. Containers started outside
  Compose are not counted.
- Battery information appears only where the kernel exposes a battery under `power_supply`.

## When something goes wrong

| Message | Cause | What to do |
| --- | --- | --- |
| `tui needs a terminal` | Output or input is not a TTY. | Run it in an interactive terminal. |
| `tui needs jq` | `jq` is not installed. | Install it, as [`service setup`](apps.md#check-the-device-and-install-the-runtime) does. |
| `terminal too small: need 80x16` | The window is smaller than the minimum. | Enlarge the window. |
| `could not read the device state` | `service overview` failed, for example because Docker is down. | Check `pocket-server service doctor`; the last good list stays on screen. |
| `busy: another operation holds it` | Another command holds the project's lock, often a scheduled check. | Wait, then press the key again. |
| `name did not match: nothing removed` | The name typed for `P` differs from the project's name. | Type the name exactly, or press `Esc`. |

The command that a key runs is shown in the footer while it works. The same command, run in the
shell, gives the full message and exit code; see [exit codes](apps.md#exit-codes).

## Related

- [Running apps](apps.md): the commands the dashboard runs, and how projects are deployed.
- [Updates and the image registry](updates-and-registry.md): what watching does and how the
  scheduler checks for revisions.
- [Commands](../../commands.md): the full `service` subcommand list.
