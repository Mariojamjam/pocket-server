# Updates and the image registry

A deployed project can be updated by hand or watched. Watched projects are updated by the
phone's own scheduler. Release images can be kept in a local registry on the phone or pushed to
an external one. This page assumes a project deployed as described in [running apps](apps.md).

Placeholders: `your-app`, `your-user`, `registry.example`.

## Check and update by hand

```sh
pocket-server service check your-app      # compares the source with the active revision; changes nothing
pocket-server service update your-app     # sync and deploy the newest revision now
```

`check` asks the source for its newest revision without downloading it: `git ls-remote` for Git
sources, the tag's digest for image sources. It reports `up to date`, `available`, or `blocked`
(that revision failed or was rolled back). Directories and pushes have nothing to check: send a
new revision with `service sync`.

`update` is a `sync` followed by a `deploy` under the project's lock. A failing release is
replaced by the active one exactly as in `deploy`. Blocked revisions are skipped; deploy one
deliberately with `service deploy your-app --revision REV`.

## Watch a project

```sh
pocket-server service watch your-app                 # every 5 minutes (the setup default)
pocket-server service watch your-app --interval 1h
pocket-server service unwatch your-app
```

`service setup` installs one scheduler (a systemd timer, or a cron entry on OpenRC systems) that
runs `pocket-server service reconcile --due` at the configured interval. For each watched project
whose check is due, it fetches and deploys the newest revision. Watching starts after the first
successful deploy. `service sync ... --watch` records the wish ahead of time.

`service link your-app ... --watch 15` and `service up ... --watch 15` turn watching on in the
same command (a bare number is minutes), and `--no-watch` turns it off; the link form has the
same choice. An interval shorter than the scheduler's own period is refused, because checks
cannot run more often than the scheduler does: shorten it first with
`pocket-server service setup --interval 1m`.

A watched project is skipped when:

- it is stopped (`service stop`): stopped projects are never started by an update;
- its updates are paused: `service rollback` pauses them, and `service watch your-app` resumes;
- another operation holds its lock (a deploy, a rollback). The scheduler does not wait and
  tries again at the next run;
- its newest revision is blocked.

When a check fails, the next one waits twice as long each time (up to 64 times the interval). A
success resets that. If no credential can read the source, the project shows `auth_required` and
keeps running its active release. Fix it on a terminal with `service sync your-app --reauth`. The
scheduler never prompts.

`service status your-app` shows the update state: `watching`, `paused`, `failing`,
`auth_required` or `disabled`.

## Delegate image updates to Watchtower

Some Compose projects run prebuilt images by tag (`image: registry.example/your-user/web:stable`)
instead of building from the source. For those services, the phone can let Watchtower (the
maintained `nickfedor/watchtower` image) follow the tag:

```sh
pocket-server service watch your-app --provider watchtower --services web,worker
```

Watchtower never runs on its own schedule. At each due check, the scheduler starts it once
(`--run-once`) under the project's lock. It is limited to the project's scope and to the
containers of the named services. Only those services get Watchtower's enable label. Refused:

- services built from the source (use the default provider);
- images pinned by digest (`@sha256:`), since there is nothing to follow;
- databases and caches (PostgreSQL, MySQL/MariaDB, MongoDB, Redis/Valkey and similar), which
  keep data and are never updated automatically.

Watchtower recreates a container in place, so there is no release to fall back to. When an
updated service is unhealthy, the project's state shows it and the history records the update as
failed. `service unwatch your-app` removes the labels and returns the project to the default
provider. The Watchtower image is pinned in `config/service/versions`.

## Where release images go

| `--registry` at setup | Built images |
| --- | --- |
| `none` | stay in the phone's Docker image store |
| `local` (standard profile) | are also pushed to a registry on the phone |
| `external` | are also pushed to a registry you choose with `registry use` |

The local registry runs in the `pocket-infrastructure` project. It listens only on
`127.0.0.1:5000` and on the internal `pocket-control` network as `registry.pocket.internal`, with
TLS from a certificate authority generated on the phone (`/etc/pocket-server/pki/`) and a
generated password. The phone's Docker is set up to trust that authority for that address only.

```sh
pocket-server registry status
pocket-server registry list                 # local registry: repositories and tags
pocket-server registry login                # local: store the generated credentials for Docker
pocket-server registry use registry.example/your-user
pocket-server registry login your-user      # external: password or token from a prompt or stdin
pocket-server registry gc [--dry-run]       # delete images that no kept release uses
```

Registry credentials are kept apart from Git credentials, under
`/etc/pocket-server/credentials/registry/`. `registry gc` deletes tags that no kept release refers
to, then runs the registry's garbage collector while the registry is briefly stopped.
