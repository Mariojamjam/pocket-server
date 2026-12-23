# GitHub App for private repositories

A phone can read private GitHub repositories through a GitHub App that you register for your own
server. Each person then authorizes it in a browser with `pocket-server auth login github`, and the
phone renews the access token by itself. Nothing is copied by hand, and the access is read-only.

This is one of several options. A per-repository deploy key needs no App at all; see
[sources and credentials](sources-and-credentials.md) to compare them. The App is worth it when
several people deploy from their own accounts, or when you do not want to manage keys per
repository.

pocket-server ships no shared App or client ID. Each server administrator registers their own.

## Register the App (administrator, once)

On GitHub: **Settings → Developer settings → GitHub Apps → New GitHub App** (for an organization:
the organization's settings, same section).

| Field | Value |
| --- | --- |
| GitHub App name | any name your team will recognize, such as `your-server-deploy` |
| Homepage URL | any page you control; it is shown to people who authorize the App |
| Callback URL | not used by the phone (no browser redirect); leave it empty, or repeat the homepage URL if the form asks for one |
| Enable Device Flow | **checked** (the phone uses it) |
| Webhook → Active | **unchecked** |
| Repository permissions → Contents | **Read-only** (Metadata read-only is added automatically) |
| Other permissions | none |
| Where can this GitHub App be installed? | see below |

Create it, then copy the **Client ID** from the App's page. No client secret or private key is
needed on the phone.

Who can use the App depends on where it can be installed:

- **Only on this account**: the App can be installed only on the account that owns it. It works
  for repositories of that account, or of that organization, and its members.
- **Any account**: needed when teammates deploy repositories that live in their own personal
  accounts. Each of them installs the App on their account.

## Install it on the repositories

Open the App's public page (**Install App**) and install it on the account or organization that
owns the repositories, choosing *Only select repositories* where possible. Authorizing alone is
not enough: a person's token can read only repositories that both the person and the App can
access.

## Configure the phone

```sh
pocket-server auth github setup <client-id>
pocket-server auth github status
```

The client ID is not a secret. It is stored in `/etc/pocket-server/auth.conf`.

## Authorize (each person)

```sh
pocket-server auth login github
```

The phone prints a code and `https://github.com/login/device`. Open it on any computer, check that
the App name is the one your administrator registered, and enter the code. The resulting
credential is named `your-user/github-app`. Attach it to an existing project with
`pocket-server service auth your-app add your-user/github-app`.

For a repository that is not synced yet, run `service sync` on a terminal and choose
*GitHub App* in its menu. That authorizes a new credential for you in the same way. A credential
created earlier with `auth login github` cannot be chosen on that first sync; attach it after the
project exists.

## Renewal and revocation

GitHub's user access tokens for Apps expire after 8 hours, and each comes with a refresh token
valid for 6 months. The phone refreshes the access token when it is within 5 minutes of expiry,
under a lock, and stores the new pair. A refresh token is replaced every time it is used, so a
project that syncs at least once every 6 months stays authorized. If GitHub refuses a refresh,
the credential is marked `FAILED`, the running release is untouched, and the project shows
`auth_required` until someone authorizes again.

To revoke access, remove the authorization at **Settings → Applications → Authorized GitHub
Apps** on GitHub, or uninstall the App from the repositories. `pocket-server auth logout
your-user/github-app` deletes the tokens from the phone only.
