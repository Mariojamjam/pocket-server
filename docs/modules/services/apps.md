# Running apps

`pocket-server service` runs applications on the phone as Docker Compose projects. A project is
synced from a source, deployed as an immutable release, and optionally linked to a hostname
through the device's gateway. The commands keep the app's own files untouched: everything the
device adds (images, labels, published loopback ports) lives in generated files next to it.

Examples use placeholders: `your-app` is a project name, `your-domain.example` a domain you control,
`your-user` an account on the phone. Replace them with your own values.

New to this? Start with [your first deploy](first-deploy.md), a step-by-step walkthrough with a
small example app. This page is the reference.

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
| `--profile` | `standard` (gateway and registry) or `minimal` (runtime only) | `standard`, or the profile of the previous `setup` |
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

## In one command

```sh
pocket-server service up https://git.example/your-user/your-app.git your-app.your-domain.example --public
pocket-server service up your-app
```

`up` runs `sync`, `deploy` and `link` in that order and stops at the first step that fails,
with that step's message and exit code. The first argument is a source (registers the project)
or the name of a project already registered. It takes the options of the three commands:
`--name`, `--branch`, `--tag`, `--commit`, `--source` and `--reauth` go to `sync`;
`--with`, `--compose-file` and `--allow-ports` to `deploy`; a hostname and `--service`,
`--path`, `--port`, `--strip-prefix`, `--funnel-port` and the visibility to `link`; `--force`
to all of them. Without link options, a project keeps the links it has; one without links is
offered the link form on a terminal. `--watch MINUTES` (or `--no-watch`) runs last, after the
link, and is refused before anything runs when it cannot work. The sections below describe each step.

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

On a terminal, `pocket-server service link` with no more than a project name (or with `-i`)
opens a one-screen form instead, one field per line:

```text
pocket-server service link
up/down: field   left/right: choose   type: edit   Enter: link   Esc: cancel

  project       < your-app >
  service       < web >   built from source
  port          3000   inside the container; declared: 3000
> visibility    < public >   anyone on the internet
  hostname      your-phone.your-tailnet.ts.net   this device on Tailscale Funnel
  funnel port   < 8443 >   / free
  path          /   the whole root
  updates       < off >   update with: service update your-app

pocket-server service link your-app your-phone.your-tailnet.ts.net --service web --port 3000 --funnel-port 8443 --public
```

Up and down move between fields, left and right change a choice, and typing edits a text
field. The service starts on the one that declares a port, the port comes from `expose:`, a
public link suggests the device's tailnet name, and the Funnel port starts on the first free
root. Fields that do not apply are hidden (the hostname only for public links, the Funnel port
only for a `.ts.net` name, the prefix option only under a path). `updates` turns watching on or
off; when on, an `every` field takes the minutes between checks (see
[Updates and the registry](updates-and-registry.md#watch-a-project)). It starts as the project
is: off for a project that is not watched.

A project that already has links opens on its first one, with every field filled from it, and the
`link` field (left and right) moves between its links or `new`, which starts from the defaults
above. Enter on a link left as it was changes nothing. Another service, port or prefix option
updates that link; another visibility, hostname, path or Funnel port moves it, so the command
gains `--replace` with the link it had:

```text
> link          < public your-phone.your-tailnet.ts.net/app >   1 of 2, or new
...
pocket-server service link your-app your-phone.your-tailnet.ts.net --service web --port 3000 --path /web --public --replace your-phone.your-tailnet.ts.net/app@public
```

The last line is the one-line
command the form builds; Enter runs it and prints it again, Esc cancels. The form needs no
extra package. Scripts and pipes never get a form.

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

`--watch MINUTES` also watches the project for new revisions, checked every MINUTES, and
`--no-watch` stops watching it; without either, watching stays as it is.

`--replace LINK` moves an existing link instead of adding one: LINK is written
`HOST[:FUNNEL-PORT]/PATH`, with `*` for a link without a hostname, and `@public`, `@private` or
`@local` at the end when the same hostname and path exist in more than one visibility. The new
link and the removal of the old one are a single change: when the gateway cannot apply it,
neither happens. A public hostname left without routes also leaves the public provider, as with
`service unlink`.

```sh
pocket-server service link your-app --service web --path /app --private --replace '*/@private'
``` Both are checked before
the route changes and applied after it works. See
[Updates and the registry](updates-and-registry.md#watch-a-project).

A path matches itself and everything below it (`/api` matches `/api` and `/api/x`, not
`/apix`). Longer paths win. The app sees the full path unless `--strip-prefix` is given; with
it, the app sees `/` for `/api` and receives the removed prefix in the `X-Forwarded-Prefix`
header.

A path only works for apps that do not ask the browser for absolute paths. A page served under
`/app` that references `/style.css` or `/assets/app.js` makes the browser request them outside
`/app`, where the route does not answer, and the page loads without them. After a public link
with a path, `link` reads the page and warns when it references such paths. Such an app needs a
root of its own: its own hostname, another Funnel port (below), or a change in the app so that
it uses relative links or builds them from `X-Forwarded-Prefix`.
`--service` is required when the project has more than one service. `--port` is required unless
the service declares exactly one `expose:` port.

For a public link, the device asks the configured [remote access](../networking/remote-access.md)
provider to carry the hostname to the gateway:

- Tailscale Funnel, when the hostname is the device's own tailnet name (see
  [below](#public-links-through-tailscale-funnel));
- a named Cloudflare tunnel, when the hostname is in its zone (the DNS record is created);
- an FRP client set up with `--domain` (point the hostname's DNS at your FRP server);
- the direct path, when `reach direct` is set up (point the DNS at the device; Traefik obtains
  the certificate on the first request).

Without a provider, the route works through the gateway on the device, and `link` says that it is
not reachable from the internet yet. One project owns a hostname and path: linking the same pair
from another project fails with exit code 5.

### Public links through Tailscale Funnel

Without a domain of your own, publish under the device's tailnet name. The device must be in a
tailnet (`pocket-server reach private tailscale up`), and the tailnet policy must allow Funnel
for it (see [Tailscale Funnel](../networking/remote-access.md#public-web-through-tailscale-funnel)).
Funnel offers one name per device and three public HTTPS ports: 443, 8443 and 10000. Each port
is a separate root, so up to three apps can live at `/`, and more apps can share a port by path:

```sh
pocket-server service link your-app your-phone.your-tailnet.ts.net --public                        # https://your-phone.your-tailnet.ts.net/
pocket-server service link other-app your-phone.your-tailnet.ts.net --funnel-port 8443 --public    # https://your-phone.your-tailnet.ts.net:8443/
pocket-server service link grafana your-phone.your-tailnet.ts.net --funnel-port 10000 --path /grafana --strip-prefix --public
```

Replace `your-phone.your-tailnet.ts.net` with the device's name as `tailscale status` shows it;
any other `.ts.net` name is refused. `--funnel-port` defaults to 443 and is accepted only for
this name. The first link on a port mounts the gateway's entry point for that port at `/` on
Funnel (`127.0.0.1:8083` for 443, `8084` for 8443, `8085` for 10000; set the first one with
`funnel_port` in `service.conf`); Tailscale provides the HTTPS certificate. Routes on those
entry points are matched by path only. The last link on a port takes its mount down. The same
path on the same port belongs to one project.

Mounts added with `reach public funnel add` on other paths are separate Funnel mounts; check
them with `reach public funnel list` after linking. A `reach public funnel add /` on a port the
gateway uses replaces the gateway's mount there, and the reverse is also true.

### Private links through Tailscale

`--private` routes are served on port 8081 to tailnet addresses only:

```sh
pocket-server service link your-app --private                    # http://your-phone:8081/
pocket-server service link grafana --private --path /grafana     # several apps by path
```

Use the device's tailnet address or MagicDNS name with the port. Private routes are plain HTTP;
the traffic itself is encrypted by the tailnet.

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

For a full-screen view of the same projects, with their state, logs, history and the operations
above as keys, see the [service dashboard](dashboard.md) (`pocket-server service tui`).

## When something goes wrong

| Message | Cause | What to do |
| --- | --- | --- |
| `your-app asks for things this device does not allow:` followed by `publishes ports on the host` | `ports:` in the Compose file | Replace `ports:` with `expose:` and use `service link`. Only if the app really needs a raw port: `service deploy your-app --allow-ports`. |
| `asks for things this device does not allow:` with another line | A setting from the [policy](#what-a-project-may-not-do) list | Remove that setting, or keep it in a `managed/compose.override.yaml` only if it is safe on this device. |
| `your-app needs values before it can run:` | A `${VARIABLE:?}` without a value | Run the printed `pocket-server service secret set your-app VARIABLE` commands, then deploy again. |
| `image ... is linux/amd64, this device runs linux/arm64` | The image has no build for the phone's CPU | Use a multi-arch image or tag, or build it from a `Dockerfile` in the repository. |
| `only ... MB free for images` | Less than 1 GB free | Free space; `docker image prune` removes images no container uses. |
| `release-NNN did not become healthy` | A container exited or its healthcheck failed | The previous release is running again. Look at `service logs your-app` and the container list printed with the error. A common cause: the app listens on `127.0.0.1` inside the container instead of `0.0.0.0`. |
| `probe failed: ...` | A `pocket.yaml` probe got no answer | Check the port and path in `pocket.yaml` against what the app serves. |
| `several Compose files in the repository` | More than one candidate file | Choose one: `service deploy your-app --compose-file compose.yaml`. |
| `which port does web listen on? add --port PORT` | The service has no single `expose:` port | Add `--port`, or one `expose:` entry to the Compose file. |
| `your-app has several services (...); choose one with --service` | `link` cannot guess the service | Add `--service NAME`. |
| `route created, but not reachable from the internet yet` | No public provider carries the hostname | Set one up in [remote access](../networking/remote-access.md), then run the same `link` again. |
| `the gateway routes ... but the service does not answer (502)` | Wrong port, or the app listens on `127.0.0.1` | Check `--port` against what the app listens on, and that it listens on `0.0.0.0`. |
| `the page references absolute paths (...)` | The app links to `/style.css`-like paths while published under `--path` | The page loads without those files. Link it at a root: no `--path`, another `--funnel-port`, or its own hostname; or make the app use relative links. See [Link a hostname](#link-a-hostname). |
| `no credential can read ...` / state `auth_required` | A private repository and no working credential | On a terminal: `service sync your-app --reauth`. See [sources and credentials](sources-and-credentials.md). |
| `busy: another operation holds 'project-your-app'` (exit 5) | A deploy, update or rollback is running | Wait for it to finish; `service status your-app` shows the operation. |
| `your-app belongs to your-user; re-run with --force ...` (exit 5) | Another deployer registered the project | Ask its owner, or add `--force` if you agreed with them; it is recorded in the history. |
| `host/path (public) belongs to project ...` (exit 5) | Another project already routes that hostname and path | Pick another hostname or path, or unlink it from the other project. |

`service history your-app` lists every operation with its result, and `service status your-app`
shows the running containers.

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
