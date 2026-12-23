# Running apps

`pocket-server service` runs applications on the phone as Docker Compose projects. A project is
synced from a source, deployed as an immutable release, and optionally linked to a hostname
through the device's gateway. The commands keep the app's own files untouched: everything the
device adds (images, labels, published loopback ports) lives in generated files next to it.

Examples use placeholders: `your-app` is a project name, `your-domain.example` a domain you control,
`your-user` an account on the phone. Replace them with your own values.

Related guides:

- [Sources and credentials](sources-and-credentials.md): where code comes from and how private
  repositories are read.
- [Updates and the image registry](updates-and-registry.md): `check`, `update`, `watch`,
  Watchtower and the local registry.
- [Remote access](../networking/remote-access.md): the providers that carry a public hostname to
  the gateway.
- [IPv6 and firewall](../networking/ipv6-and-firewall.md): the nftables rules that `service setup`
  extends for containers.

## Check the device and install the runtime

```sh
pocket-server service doctor            # architecture, init, cgroups, kernel, Docker, Compose, buildx
pocket-server service doctor --probe    # also runs a tiny pinned container without network
pocket-server service setup --profile standard
```

`doctor` is read-only and exits with code 3 when something required is missing. It prints a
JSON report with `--json`.

`setup` is idempotent and runs as root (it re-runs itself through `sudo` or `doas`). It:

1. installs the container runtime packages through the OS profile (Alpine/postmarketOS today:
   `docker`, `docker-cli-compose`, `docker-cli-buildx`, `git`, `jq`, `yq-go`, `openssl`, `curl`,
   plus `apache2-utils` for the local registry);
2. creates the `pocket-deployers` group and adds the account that ran it;
3. enables and starts Docker, then checks that the SSH firewall rule is still loaded;
4. when the [firewall](../networking/ipv6-and-firewall.md) is active, adds rules that let container
   traffic through and open the gateway's private and local entry points (see
   [Visibility](#link-a-hostname));
5. starts the `pocket-infrastructure` Compose project: the Traefik gateway (standard profile) and
   the local image registry (`--registry local`, the standard default);
6. installs a scheduler (systemd timer or cron) that runs `service reconcile --due`, and a boot
   job that runs `service reconcile --boot`.

| Option | Values | Default |
| --- | --- | --- |
| `--profile` | `minimal` (runtime only) or `standard` (gateway and registry) | `minimal` |
| `--ingress` | `traefik` or `none` | from the profile |
| `--registry` | `none`, `local` or `external` | from the profile |
| `--interval` | how often watched projects are checked, such as `5m` or `2h` | `5m` |

`pocket-server service config show` prints the settings in `/etc/pocket-server/service.conf`;
`config validate` rejects unknown keys.

## Who may deploy

Mutating commands (`sync`, `deploy`, `link`, `secret`, `watch`, `stop`, `remove` and the others
that change state) run as root through `sudo` or `doas`. They are allowed for root and for members
of `pocket-deployers`. `status`, `list`, `logs` and `history` need no root.

Each project records its owner (the account that registered it). Other deployers can act on it
only with `--force`, which is written to the project's history. This protects against mistakes,
not against a hostile teammate: a deployer can run any container the [policy](#what-a-project-may-not-do)
allows, and with root through `sudo` is effectively an administrator of the device. Give the group
only to people you would trust with root. A person gets SSH access to the phone with
[`pocket-server ssh add`](../ssh/access.md) and joins the group through the OS (on Alpine:
`addgroup your-user pocket-deployers`).

## Sync, then deploy

```sh
pocket-server service sync https://git.example/your-user/your-app.git --branch main
pocket-server service deploy your-app
```

`sync` registers the project on first use (the name comes from the source, or `--name`) and
stores an immutable copy of the revision. It never starts anything. See
[sources and credentials](sources-and-credentials.md) for local directories, pushes from a PC,
SSH sources, images, and private repositories.

`deploy` takes the latest synced revision (or `--revision REV`) and:

1. finds the Compose file: the one named in `pocket.yaml` (`runtime.composeFile`), else one of
   `compose.yaml`, `compose.yml`, `docker-compose.yaml`, `docker-compose.yml`. More than one is an
   error; choose with `--compose-file FILE`. Without any, a base file is generated (see below);
2. stops with exit code 6 when a required `${VARIABLE}` has no value, and prints the
   `service secret set` command for each;
3. checks the resolved configuration against the [policy](#what-a-project-may-not-do);
4. builds images for services with a `build:` section (tagged `pocket/<project>/<service>:<tag>`)
   and pulls the others, after checking free disk space and that each image matches the device's
   CPU architecture;
5. starts the release with `docker compose up --wait` and keeps it only when every container is
   running and every healthcheck passes. Otherwise it brings back the previous release and blocks
   the failed revision from automatic updates.

`--dry-run` stops before starting anything and prints the images the release would run.
`service build your-app` prepares a release without activating it.

Services without a healthcheck are reported as `unverified`: running, but not proven to work. Add
a `healthcheck:` to each service you expose, or declare a probe in `pocket.yaml` at the root of
the repository:

```yaml
health:
  web: http://:3000/healthz
  db: tcp://:5432
```

Each probe runs from inside the service container's own network namespace, so the port does not
have to be published. It is retried for about 30 seconds after the containers start. A failing
probe fails the deploy, and the previous release is brought back.

### Projects without a Compose file

When the revision has no Compose file, `deploy` writes `managed/compose.base.yaml` once from:

- the synced image (registry sources);
- a `Dockerfile` at the root (one service, `app`);
- otherwise one service per top-level directory that has a `Dockerfile`.

`--with postgres` and `--with redis` add pinned PostgreSQL and Redis services with persistent
volumes and healthchecks. PostgreSQL gets a generated password, and the app receives
`DATABASE_URL`. Redis gives the app `REDIS_URL`. The generated file is kept across revisions;
edit it in place under `/var/lib/pocket-server/projects/your-app/managed/`.

To change an app's Compose settings on this device only, create
`managed/compose.override.yaml` in the same directory. It is applied after the app's file.

## Secrets

```sh
pocket-server service secret set your-app API_KEY        # prompts without echo, or reads stdin
pocket-server service secret list your-app
pocket-server service secret remove your-app API_KEY
```

Values are stored one per file with mode `600` and passed to `docker compose` as environment
variables, never on a command line. Reference them in the Compose file as `${API_KEY}` (or
`${API_KEY:?}` to make them required). Running containers keep the old value until the next
deploy.

## What a project may not do

A deploy is refused (exit code 6) when the resolved configuration asks for:

- `privileged: true`, host `network_mode`, `pid`, `ipc`, `uts`, `userns_mode` or `cgroup`;
- dangerous capabilities (`SYS_ADMIN`, `NET_ADMIN`, `ALL` and similar), `devices`, unconfined
  `security_opt`, or `cgroup_parent`;
- bind mounts, build contexts, secret or config files outside the project, or the Docker socket;
- external networks or volumes, or volume `driver_opts.device` outside the project;
- `traefik.*` or `com.centurylinklabs.watchtower.*` labels (the device sets those itself);
- published `ports`, unless the project was deployed once with `--allow-ports`. Prefer
  `service link`: published ports bypass the gateway and its allow lists.

## Link a hostname

```sh
pocket-server service link your-app your-app.your-domain.example --port 3000 --public
pocket-server service link your-app your-domain.example --service api --path /api --port 8000 --strip-prefix --public
pocket-server service link your-app --service admin --port 9000 --private
pocket-server service unlink your-app your-app.your-domain.example
```

A link routes a hostname (and optionally a path) to one service port. It needs the standard
profile. The service is published on a loopback port chosen by the device (from 20000 up), and
the Traefik gateway, which runs on the host network, forwards to it. Apps share no network with
the gateway or with each other.

| Visibility | Entry point | Who can reach it |
| --- | --- | --- |
| `--public` | `127.0.0.1:8080`, fed by a public provider | the internet, through the provider |
| `--private` | port 8081 | Tailscale addresses only (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`) |
| `--local` | port 8082 | the device's LAN subnets, detected at setup |

The firewall rules from `setup` open 8081 only on the Tailscale interface and 8082 only on LAN
interfaces, and the gateway also checks the client address. Without a hostname, a route matches
any host on the private or local entry point. A public route always needs a hostname and your
explicit `--public` (or a yes at the prompt).

A path matches itself and everything below it (`/api` matches `/api` and `/api/x`, not
`/apix`). Longer paths win. The app sees the full path unless `--strip-prefix` is given.
`--service` is required when the project has more than one service. `--port` is required unless
the service declares exactly one `expose:` port.

For a public link, the device asks the configured [remote access](../networking/remote-access.md)
provider to carry the hostname to the gateway:

- a named Cloudflare tunnel, when the hostname is in its zone (the DNS record is created);
- an FRP client set up with `--domain` (point the hostname's DNS at your FRP server);
- the direct path, when `reach direct` is set up (point the DNS at the device; Traefik obtains
  the certificate on the first request).

Without a provider, the route works through the gateway on the device, and `link` says that it is
not reachable from the internet yet. One project owns a hostname and path: linking the same pair
from another project fails with exit code 5.

## Operate

```sh
pocket-server service list
pocket-server service status your-app          # --json for scripts
pocket-server service logs your-app [SERVICE]
pocket-server service history your-app         # who did what, when
pocket-server service stop your-app            # remembered: reboots and updates keep it stopped
pocket-server service start your-app
pocket-server service restart your-app
pocket-server service rollback your-app        # previous release, or --release release-NNN
pocket-server service remove your-app          # keeps data volumes; --purge-data deletes them
```

`rollback` restores images and configuration, not data in volumes. It also blocks the
rolled-back revision and pauses automatic updates until `service watch your-app` resumes them.
The device keeps the three newest releases plus the active and previous ones (setting
`retain_releases`); older releases are deleted with their images and unused revisions.

At boot, `service reconcile --boot` starts the gateway, closes operations a restart interrupted
(an unfinished candidate release is abandoned, never half-applied), starts each project's active
release, and keeps stopped projects stopped.

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | done |
| 1 | failed |
| 2 | usage error |
| 3 | a capability is missing (Docker, init system, gateway, source type) |
| 4 | authentication required |
| 5 | conflict or busy (another operation holds the project, or another owner) |
| 6 | rejected by validation (policy, missing values, architecture) |

## Where state lives

| Path | Contents |
| --- | --- |
| `/etc/pocket-server/service.conf` | device settings (`service config show`) |
| `/etc/pocket-server/credentials/` | Git and registry credentials, mode `700` |
| `/etc/pocket-server/pki/` | the local CA for the registry |
| `/var/lib/pocket-server/projects/<name>/` | `project.conf`, `state`, `history`, `revisions/`, `releases/`, `managed/`, `secrets/` |
| `/var/lib/pocket-server/routes` | links, one per line |
| `/var/lib/pocket-server/infrastructure/` | the gateway and registry Compose project and Traefik's route files |

Use the commands rather than editing these files. The exceptions are
`managed/compose.override.yaml` and a generated `managed/compose.base.yaml`.
