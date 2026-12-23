# SSH access

Pocket-server manages two separate parts of SSH access:

- **Key enrollment and revocation**: public keys for each device account are stored in a marked
  block in that account's `~/.ssh/authorized_keys`.
- **Server policy**: an OpenSSH `sshd` drop-in controls server-wide settings such as root login and
  authentication attempts.

Applying the server policy does not add the PC's public key. The first login must already work
before `enroll` can register a key. The [setup guide](../../setup.md) shows the full initial
deployment and bootstrap sequence.

Examples use `your-phone`, `your-user`, and `your-key` as fictitious placeholders. Replace them
with values configured for your own device and account.

## Enroll a PC key

After deploying the repository and running bootstrap on the device, run `enroll` on the PC using
the login that already works:

```sh
./pocket-server enroll your-phone
```

`your-phone` must be an SSH target the PC can already reach with a password or existing key. The
command forwards SSH options to `ssh`, so a non-default port or identity can be supplied, for
example:

```sh
./pocket-server enroll -p 2222 -i ~/.ssh/your-key your-phone
```

The interactive flow:

1. Connects with the working login and locates the deployed `pocket-server` command on the device.
2. Lets you select a matching private key from the PC's `~/.ssh` directory or generate a new
   Ed25519 key.
3. Asks for the key's device-side name and `authorized_keys` options. The default is
   `restrict,pty`.
4. Optionally writes a `Host` alias to the PC's `~/.ssh/config` for the new key.
5. Shows the changes and asks for confirmation before creating a new key or registering its public
   half.

The private key stays on the PC. The public key is added to the currently logged-in device account
and becomes active immediately. If an alias is requested, `enroll` derives the address and port
from the working SSH connection, asks for the login user, and verifies the alias after writing it.
It backs up an existing `~/.ssh/config` to `~/.ssh/config.pocket-server.bak` before editing it.

If the repository was deployed somewhere other than the default location under the device
account's home directory, set `PS_DEST` to that relative path when running `enroll`:

```sh
PS_DEST=your-tools-dir ./pocket-server enroll your-phone
```

## Manage keys on the device

The commands below act on the account running them:

```sh
pocket-server ssh list
pocket-server ssh add /path/to/your-key.pub your-key restrict,pty
pocket-server ssh remove your-key
```

`add` accepts one plain public key, either from a file on the device or from standard input when
`FILE` is `-` or omitted. It rejects private keys, files with multiple keys, duplicate key material,
and duplicate managed names. If name or options are omitted, it uses the key comment and
`restrict,pty`.

When you are logged in to the device, you can paste the key instead of copying a file:

```sh
pocket-server ssh add
```

On a terminal, `add` asks you to paste the contents of your `.pub` file as one line and press
Enter. If no name was given, it then asks for one, offering the key comment as the default.

Managed names may contain letters, digits, `.`, `_`, `@`, `+`, and `-`, but cannot start with `.`
or `-`. The options field cannot contain spaces or single quotes. Keep the options appropriate for
the access that key needs.

Pocket-server writes only between its markers in `authorized_keys`; lines outside that block are
left untouched. It uses a lock while updating the file and writes the replacement atomically. The
SSH directory is set to mode `700` and the managed `authorized_keys` file to mode `600`.
`remove` revokes a managed key immediately; already-open SSH sessions remain open.

To manage a different account, an administrator can use `--user`:

```sh
sudo "$(command -v pocket-server)" ssh --user your-user list
sudo "$(command -v pocket-server)" ssh --user your-user add /path/to/your-key.pub your-key
```

This requires root, `sudo`, or `doas` so pocket-server can update the other account's SSH files.
Normal key operations for the current account do not require root.

## Apply and inspect the `sshd` policy

Bootstrap offers to apply the policy, and it can also be managed later:

```sh
pocket-server ssh policy status
pocket-server ssh policy apply
pocket-server ssh policy rollback
```

The checked-in policy enables public-key and password authentication, disables root login, limits
authentication attempts to three, and sets a 30-second login grace period. Password authentication
therefore remains enabled by default. To use key-only login, first verify a working key, then set
`PasswordAuthentication no` in `ssh/sshd/10-pocket-server.conf` and apply the policy again.

The policy requires OpenSSH `sshd`; Dropbear is not supported by this policy manager. If the main
`sshd_config` does not include `sshd_config.d/*.conf`, `apply` asks to add that `Include` as the
first line and saves the previous config as `sshd_config.pocket-server.bak`. It then installs the
policy as `10-pocket-server.conf`, runs `sshd -t`, reloads the server, and compares the requested
values with `sshd -T`'s effective configuration. It reports settings overridden by another
configuration line. The drop-in is named `10-` so it is read before common later-numbered drop-ins;
OpenSSH's first-value behavior can make ordering relevant.

The command reloads SSH using systemd, OpenRC, or a discovered sshd PID file. Existing sessions
survive a reload. Apply the policy from a regular account with `sudo` or `doas`: the policy disables
root login, and direct invocation as root is refused unless the command was entered through one of
those privilege tools.

`rollback` restores a previous `10-pocket-server.conf` backup if one exists, or removes the
pocket-server drop-in if it did not exist before. It validates the resulting configuration and
reloads `sshd`. It does **not** remove the `Include` line that `apply` may have added to
`sshd_config`; that main-file backup is kept separately as `sshd_config.pocket-server.bak`.

## Host key fingerprints

On the device, run:

```sh
pocket-server ssh host
```

This prints fingerprints for readable OpenSSH host public keys. Compare them with a trusted value
when verifying the device's identity during first connection.
