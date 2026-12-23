# Remote access and service publishing

`pocket-server reach` offers private SSH through a Tailscale tailnet and public HTTP(S) or TCP
publishing for application ports. Public providers do not publish SSH; use the existing
[SSH access flow](../ssh/access.md) for account keys and device sshd setup.

The command runs on the device. Names such as `your-service`, `your-domain.example`, and
`your-frp-server.example` are fictitious placeholders; replace them with values you control.
Start with a network snapshot and provider suggestions:

```sh
pocket-server reach doctor
```

The doctor reports local and public addresses, probes whether the current SSH port appears
reachable over IPv4 and IPv6, and checks Tailscale state. It contacts external address and port
probe services; results can be `unknown` when a probe is unavailable. It is a snapshot, not a
guarantee that a service or router will remain reachable. For IPv6 setup and firewall behavior,
see [IPv6 autoconfiguration and firewall](ipv6-and-firewall.md).

## Private SSH through Tailscale

Join the device to a tailnet, then check its state:

```sh
pocket-server reach private tailscale up
pocket-server reach private tailscale status
```

`up` requires systemd and a Tailscale auth key. Enter the key at the hidden prompt, or provide it
through `TS_AUTHKEY`. The command installs Tailscale when missing, enables `tailscaled`, joins the
tailnet, and starts the daemon at boot. It explicitly leaves Tailscale SSH disabled: connections
use the phone's OpenSSH server and normal SSH account/key authentication. Follow the
[SSH guide](../ssh/access.md) to enroll a client key before relying on this path.

To leave the tailnet and stop the daemon:

```sh
pocket-server reach private tailscale off
```

## Public web through Tailscale Funnel

Funnel publishes an app on a public HTTPS path under the device's tailnet DNS name. The device
must already be connected to Tailscale. Funnel accepts public HTTPS ports 443, 8443, and 10000;
all configured mounts are public. A service name maps to an app listening on a local port:

```sh
pocket-server reach public funnel add your-service <local-port>
pocket-server reach public funnel list
pocket-server reach public funnel remove your-service
```

Replace `your-service` and `<local-port>` with the service's name and listening port. A named
mount preserves that path when proxying to the app. Use `--strip` when the app expects requests at
`/`, or use `/` as the name to mount an app at the root. Select a non-default public HTTPS port
with `--port 8443` or `--port 10000`; the default is 443. Funnel state is managed by Tailscale,
not stored in pocket-server files. Tailscale reports that the device and tailnet names become
public in certificate transparency logs when using Funnel. When removing a mount created on a
non-default public port, pass the same port with `--port`.

Apps deployed with `pocket-server service` publish through Funnel with a public
[`service link`](../services/apps.md#public-links-through-tailscale-funnel) on the device's
tailnet name. That link mounts the service gateway at `/` on its Funnel port (443 unless
`--funnel-port` says 8443 or 10000) and removes the mount with the last link on that port.
Mounts made here on other paths are separate mounts; a mount of `/` made here on a port the
gateway uses would replace the gateway's.

## Temporary public URL through Cloudflare Quick Tunnel

For a short-lived public URL without setting up an account or domain, run:

```sh
pocket-server reach public quick <local-port>
```

This runs `cloudflared` in the foreground and prints a temporary URL. It ends when the command is
stopped with Ctrl-C; the URL changes on each run. The command installs `cloudflared` if needed and
does not create a persistent pocket-server service.

## Cloudflare named tunnel and domain

Use this provider when the domain is a zone in the Cloudflare account. Setup opens a login flow so
the zone can be authorized, creates a named tunnel, and installs and starts a systemd service:

```sh
pocket-server reach public cloudflare setup your-domain.example
pocket-server reach public cloudflare add your-service <local-port>
pocket-server reach public cloudflare list
```

Each service maps to `https://your-service.your-domain.example/` and forwards to the app's local
HTTP port on the device. Adding the service also creates its DNS route through the tunnel.
The tunnel carries traffic out from the device; this flow does not require inbound router port
forwarding. Removing a service leaves its DNS record in Cloudflare, where it can be deleted
separately:

```sh
pocket-server reach public cloudflare remove your-service
```

`pocket-server reach public cloudflare off` stops and disables the tunnel service but keeps the
saved setup so another `setup` can start it again.

Apps deployed with `pocket-server service` use the same tunnel. A public
[`service link`](../services/apps.md#link-a-hostname) whose hostname is in the zone, such as
`your-app.your-domain.example`, is added to the tunnel with its DNS route, and points at the
service gateway. `list` shows such entries with the owning project. Only that project's `unlink`
or `remove` takes them out.

The login certificate and tunnel credentials are stored under `/etc/pocket-server/reach`; the
directory is restricted to root, and the login certificate is set to mode `600`. Treat these files
as credentials and do not copy them into the repository.

## Publish through your own FRP server

This provider connects the device's `frpc` client to an FRP server (`frps`) that you operate. The
server must already be configured with a matching token and open network ports. The repository
includes [`frps.toml.example`](../../../config/reach/frps.toml.example) as a starting point for
that server-side configuration.

Configure the server address and token on the device:

```sh
pocket-server reach public frp setup your-frp-server.example --domain your-domain.example
```

The token is read without echo or supplied through `FRP_AUTH_TOKEN`. With `--domain`, each service
is published as an HTTP subdomain through the FRP server's virtual-host HTTP port:

```sh
pocket-server reach public frp add your-service <local-port>
pocket-server reach public frp list
```

For a raw TCP mapping instead, use `--remote-port`:

```sh
pocket-server reach public frp add your-service <local-port> --remote-port <server-port>
```

The `--domain` option can be omitted when publishing only raw TCP mappings. Remove a mapping with
`pocket-server reach public frp remove your-service`.

With `--domain` configured, a public [`service link`](../services/apps.md#link-a-hostname) is
also published through FRP. Its full hostname becomes a custom domain that points at the service
gateway. Point that hostname's DNS at the FRP server.

The `frpc` service starts at boot. `remove` deletes a mapping; `off` stops and disables the client
while retaining its configuration. The included sample server config serves plain HTTP on its
virtual-host port; HTTPS requires a TLS reverse proxy on the server side.

## Direct publishing with dynamic DNS

The direct path makes the device itself answer on TCP 80 and 443. It requires the router and
upstream network to allow those ports over IPv6 or forward them to the device over IPv4. The
`doctor` command probes the current SSH port as a signal about inbound reachability; it does not
probe the web ports used by this direct path. Setup supports deSEC or dynv6 dynamic DNS and
requires a provider token, systemd, `curl`, and the service gateway: the Traefik gateway installed
by `pocket-server service setup --profile standard` (see [running apps](../services/apps.md))
answers on 80 and 443 and obtains the certificates.

```sh
pocket-server reach direct setup desec your-hostname.example
pocket-server reach direct add your-service <local-port>
pocket-server reach direct list
pocket-server reach direct status
```

Add `--ipv4` to setup to publish the current public IPv4 address as well as IPv6. Without it, the
dynamic DNS update does not publish an A record. Setup enables a timer that checks for address
changes every five minutes, then turns on the gateway's ports 80 and 443 with automatic (ACME)
certificates for the hostname. A service name maps to `https://your-hostname.example/your-service/`
(a request for `/your-service` is redirected there); the app receives the path prefix unless
`--strip` is used. Use `/` as the service name to mount an app at the root. Plain HTTP requests
are redirected to HTTPS.

The direct routes are a Traefik file managed by the provider; edits to it are overwritten.
Earlier versions served this path with Caddy. When setup finds a Caddyfile written by
pocket-server, it stops and disables Caddy and restores the Caddyfile that existed before, if
any.

Apps deployed with `pocket-server service` do not need `reach direct add`: a public
`service link` with a hostname that points at the device is served on the same ports with its
own certificate.

If pocket-server's nftables table is active and the expected nftables include directory exists,
setup also adds inbound web allowances for TCP 80/443 and UDP 443. See
[IPv6 autoconfiguration and firewall](ipv6-and-firewall.md) for the separate firewall lifecycle.
`pocket-server reach direct remove your-service` deletes one service mapping.
`pocket-server reach direct off` stops the DNS update timer, removes the direct routes, closes
the gateway's ports 80 and 443, removes the managed web allowance when present, and leaves the
DNS record and saved configuration in place.

## Shared behavior and limits

All public publishing commands map a service name to a local listening port. The command warns if
nothing is listening yet, but it can still create the mapping. It rejects the port used by sshd;
the proxies target the app on the device's loopback interface, so the selected port must accept
connections there. A listener warning does not prove the proxy can connect to the app. SSH remains
a private Tailscale path. Commands under `public funnel`, `public cloudflare`, `public frp`, and
`direct` run with root privileges through `sudo` or `doas`; the temporary Cloudflare Quick Tunnel
runs in the foreground as the current user. Tailscale `up` and `off` elevate their privileged
operations. Persistent provider services require systemd. Package installation uses the checked-in
Alpine OS profile; provider installation on other systems is not established by this checkout.

Provider credentials and rendered state are kept under `/etc/pocket-server/reach`, whose directory
mode is `700`. The `reach` tests cover validation, address selection, and rendered configurations;
they do not perform live provider login, DNS propagation, tunnel, router, or end-to-end service
checks. Treat provider output and `doctor` results as diagnostic evidence, then verify the final
URL or TCP path from a client network.
