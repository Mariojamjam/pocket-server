# Your first deploy

This guide takes one small app from a repository to a URL, step by step, and says what to check
at each step. The [running apps](apps.md) guide is the full reference for every command used
here.

Placeholders: `your-phone` is the SSH target of the phone, `your-user` your account,
`your-app` the project, `your-domain.example` a domain you control, and
`<phone-lan-address>` the phone's address on your local network. Replace them with your own
values.

## Before you start

- The phone runs Linux with pocket-server deployed and bootstrapped. See [setup](../../setup.md).
- You can log in to the phone over SSH, and your account can use `sudo` (or `doas`). Run the
  commands below in an interactive SSH session: the first sync of a private repository asks
  questions.
- The phone has a few GB of free storage. Images and builds take space, and `deploy` refuses to
  build with less than 1 GB free.
- For a public URL, set up a public provider first:
  [Tailscale](../networking/remote-access.md#private-ssh-through-tailscale) with Funnel allowed,
  if you have no domain (see [Funnel links](apps.md#public-links-through-tailscale-funnel)); a
  [Cloudflare named tunnel](../networking/remote-access.md#cloudflare-named-tunnel-and-domain) for
  a domain in Cloudflare, your own [FRP server](../networking/remote-access.md#publish-through-your-own-frp-server),
  or the [direct path](../networking/remote-access.md#direct-publishing-with-dynamic-dns) when
  your router lets ports 80 and 443 in. Without one, the app is still reachable from your LAN
  or tailnet.

## 1. Prepare the app

The repository needs a Compose file (or just a `Dockerfile`, see
[projects without a Compose file](apps.md#projects-without-a-compose-file)). Check these points
before the first sync. Each one is a common reason for a refused or failed first deploy:

- **No `ports:`.** Publishing ports is refused. Declare the port the app listens on with
  `expose:` instead; `service link` publishes it through the gateway.
- **Listen on `0.0.0.0`** inside the container, not on `127.0.0.1`, or the gateway cannot reach
  it.
- **Images for the phone's CPU.** Most phones are `arm64`. Images you pull must be published for
  that architecture (most official images are multi-arch); images built from a `Dockerfile` are
  built on the phone and always match.
- **A healthcheck** for each service, or a probe in `pocket.yaml`. Without one the deploy works,
  but it cannot tell a broken app from a working one.
- **Secrets as variables.** Write `${API_KEY:?}` in the Compose file and set the value on the
  phone; never commit it.
- **Everything inside the repository.** Bind mounts and build contexts outside it are refused;
  use named volumes for data.

A minimal app that follows all of them:

`Dockerfile`

```dockerfile
FROM busybox:1.37
RUN mkdir /www && echo "hello from your phone" > /www/index.html
CMD ["httpd", "-f", "-p", "3000", "-h", "/www"]
```

`compose.yaml`

```yaml
services:
  web:
    build: .
    expose: ["3000"]
    healthcheck:
      test: ["CMD", "wget", "-q", "-O", "/dev/null", "http://127.0.0.1:3000/"]
      interval: 10s
      timeout: 3s
      retries: 3
```

Push it to a Git repository, or keep it in a directory on your PC.

## 2. Check the phone and install the runtime

```sh
pocket-server service doctor
pocket-server service setup --profile standard
```

`doctor` must end without `fail` lines. A `fail` names what is missing and what to do. `setup`
asks for your password through `sudo`, installs Docker and its tools, and starts the gateway and
the local registry. It ends with:

```text
:: setup done: profile standard, ingress traefik, registry local, update check every 5m
:: next: pocket-server service sync <git-url|dir|image>
```

Check: `docker ps` lists the `pocket-infrastructure` containers (`traefik`, `registry`).

## 3. Sync the code

From a Git repository:

```sh
pocket-server service sync https://git.example/your-user/your-app.git --branch main
```

Or, from your PC, push a directory without any Git hosting:

```sh
pocket-server service sync ./your-app --target your-phone
```

The project is named after the repository or directory (`your-app`); choose another name with
`--name`. Expect:

```text
:: project registered: your-app
:: your-app: revision ... ready
:: next: pocket-server service deploy your-app
```

If the repository is private, `sync` offers a way to give the phone read access. The deploy key
(option 1) is the simplest: the phone prints a key and the page where you add it. See
[private Git repositories](sources-and-credentials.md#private-git-repositories).

## 4. Deploy

```sh
pocket-server service deploy your-app
```

The phone builds the image, starts the container, and waits for the healthcheck. Expect it to
end with:

```text
:: your-app is running release-001 (healthy)
:: next: pocket-server service link your-app <hostname> --port <port>
```

Check: `pocket-server service status your-app` shows `running healthy`, and
`pocket-server service logs your-app` shows the app's output. If the deploy stops instead, see
[when something goes wrong](apps.md#when-something-goes-wrong).

## 5. Reach it from your network

Before going public, check the app from another device on the same network:

```sh
pocket-server service link your-app --local
```

The port comes from `expose:`, so no `--port` is needed here. Then open
`http://<phone-lan-address>:8082/` on a computer on the same Wi-Fi: it shows
`hello from your phone`. The local entry point accepts only LAN addresses, so this test does not
work from the phone itself. Use `--private` instead to reach it through your tailnet on port
8081.

## 6. Publish it

With a public provider set up (see [before you start](#before-you-start)):

```sh
pocket-server service link your-app your-app.your-domain.example --public
```

Expect:

```text
:: linked: https://your-app.your-domain.example/ -> web:3000 (public)
:: endpoint verified through the gateway (HTTP 200)
```

The last line means the gateway on the phone answers for that hostname. Whether the internet
reaches the gateway depends on the provider:

- **Tailscale Funnel:** link the device's own name instead, with a path
  (`service link your-app your-phone.your-tailnet.ts.net --path /your-app --strip-prefix --public`);
  no DNS to set up, and the URL is `https://your-phone.your-tailnet.ts.net/your-app/`.
- **Cloudflare tunnel:** the DNS record is created for you; the URL works once it propagates.
- **FRP:** point the hostname's DNS at your FRP server.
- **Direct path:** point the hostname's DNS at the phone; the certificate is requested on the
  first visit, so the first load can take a few seconds.

If `link` says `route created, but not reachable from the internet yet`, no public provider is
set up: the route works on the phone, but nothing carries it outside.

Steps 3, 4 and 6 also run as one command, which stops at the first step that fails:

```sh
pocket-server service up https://github.com/your-user/your-app your-app.your-domain.example --public
```

Without a hostname and visibility, it offers a form for the link (see
[the link form](apps.md#link-a-hostname)).

## 7. Keep it updated

```sh
pocket-server service watch your-app
```

From now on, a new commit on `main` is deployed within about five minutes, with the same health
check and automatic restore of the previous release if it fails. Follow what happened with
`pocket-server service history your-app`. See
[updates and the image registry](updates-and-registry.md).

## Undo

```sh
pocket-server service unlink your-app      # take the routes down; the app keeps running
pocket-server service remove your-app      # stop and delete the project; data volumes are kept
```
