# Sources and credentials

`pocket-server service sync` brings a revision of an app onto the phone. Deploying it is a
separate step, described in [running apps](apps.md). This page covers the kinds of source and
how private Git repositories are read.

Placeholders: `your-app`, `your-user`, `your-phone` (an SSH target for the phone), and
`git.example` stand for your own values.

## Kinds of source

| Source | Example | Detected from |
| --- | --- | --- |
| Git | `service sync https://git.example/your-user/your-app.git --branch main` | `https://`, `ssh://`, `git@host:path` URLs |
| Directory on the phone | `service sync /home/your-user/your-app` | an existing directory |
| Push from a PC | `service sync ./your-app --target your-phone` (run on the PC) | `--target` |
| Directory on another machine | `service sync your-user@build-host.example:/srv/your-app` | `host:/path` that is not local |
| Container image | `service sync ghcr.io/your-user/your-app:latest` | `registry/name[:tag]` |

`--source git|local|ssh|registry` overrides the detection, and `--name` chooses the project name.
Run `service sync your-app` again to fetch the newest revision of a registered project.

- **Git**: `--branch`, `--tag` or `--commit` choose the ref (default: the remote's default
  branch). Only that commit is fetched (`--depth 1`), and its files are copied without `.git`.
  Repositories with submodules or Git LFS are refused for now. Symlinks that leave the tree, and
  special files, are refused.
- **Directories and pushes** are copied without `.git`. The revision id is a hash of the content.
  A push needs a working SSH login to the phone (see [SSH access](../ssh/access.md)) and
  `pocket-server` on the phone's `~/.local/bin`. It streams a tar archive over SSH; nothing is
  written to the phone until the archive is complete.
- **Images**: the tag is resolved to a digest once, and the revision pins that digest. A project
  from an image without a Compose file runs that image as its only service.

Revisions are immutable and kept under `/var/lib/pocket-server/projects/your-app/revisions/`.

## Private Git repositories

When a repository cannot be read anonymously, `sync` on a terminal offers a credential:

1. **deploy key** (recommended): a new SSH key for this repository only, read-only, with no
   expiry. The phone prints the public key and the repository's deploy-key page. Add it with
   *Allow write access* unchecked, then press Enter.
2. **access token**: paste a read-only token. For GitHub, the phone prints a link to a
   fine-grained token with *Contents: read-only* and a 90-day expiry. Tokens expire and must be
   replaced by hand.
3. **GitHub App** (only for github.com, after the administrator configured one): authorize in a
   browser; the device renews the token by itself. See [GitHub App](github-app.md).
4. **GitHub CLI** (`gh`, when installed): reuses a `gh` login. Its token usually reaches every
   repository of the account with read and write access, so prefer the other options.

Without a terminal (scheduler, scripts), `sync` never asks. It fails with exit code 4 and marks
the project `auth_required`. Run `pocket-server service sync your-app --reauth` on a terminal to
choose a new credential.

When a key is added, the phone shows the Git host's SSH fingerprints and asks you to confirm them
before saving. Compare them with the host's published fingerprints.

### Credentials per person

Several people can deploy on the same phone, each with their own Git account. Credentials are
named `OWNER/NAME`:

- `your-user/github-token`: a personal credential, usable only by its owner (and root);
- `project-your-app/deploy-key`: a deploy key belonging to a project.

```sh
pocket-server auth status                          # the credentials you may use
pocket-server auth login token [HOST] [--name NAME] [--user USER]
pocket-server auth login ssh [HOST] [--name NAME]  # a personal SSH key for your Git account
pocket-server auth login github [--name NAME]      # the server's GitHub App, in a browser
pocket-server auth login gh [--name NAME]
pocket-server auth logout your-user/github-token   # refused while a project uses it

pocket-server service auth your-app list
pocket-server service auth your-app add your-user/github-token
pocket-server service auth your-app remove your-user/github-token
```

`service auth` works on projects that already exist. The first sync of a private repository
always goes through the menu above, which creates a new credential; a credential created before
with `auth login` cannot be chosen there. Once the project exists, add your own credentials to it
with `service auth your-app add`, for example so that each deployer's account can read it.

A project tries its credentials in order and uses the first that can read the repository. A
refused credential is marked `FAILED` in `auth status`. The next one is tried, and `service
status` shows which one was last used. Network errors stop the attempt instead of trying the
next credential.

Git runs with the credential only for that command: SSH keys through `GIT_SSH_COMMAND` with a
per-credential `known_hosts`, tokens through a credential helper that answers only for the
credential's own host over HTTPS. Credentials are stored under
`/etc/pocket-server/credentials/git/` with mode `600` and never in the repository or in a
project's files.

Removing a credential from the phone does not revoke it. Delete the deploy key, token or
authorization at the Git host too.
