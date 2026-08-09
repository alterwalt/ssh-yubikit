# ssh-yubikit

`ssh-yubikit` is a small, shell-first local identity layer between YubiKey
hardware and OpenSSH. It discovers inserted YubiKeys, creates or adopts local
OpenSSH security-key credentials, records their metadata, makes registered
identities available through an existing `ssh-agent`, and then hands normal SSH
arguments to stock OpenSSH.

The toolkit is portable and can be reinstalled from a Git checkout. The SSH
identity state it manages is separate persistent state and is not recreated by
reinstalling the toolkit.

## Scope

The v0.1 core owns:

- YubiKey discovery;
- non-resident OpenSSH security-key credential stubs and public identities;
- the machine-local identity registry;
- integration with an existing `ssh-agent`;
- a transparent SSH wrapper.

It does not manage remote `authorized_keys`, hosts, SSH configuration policy,
agent forwarding, WSL bridges, tunnels, or session-agent startup. Those are
consumers or surrounding system policy.

## Critical credential-state model

> **A YubiKey alone is not the complete reusable SSH identity.**

For the non-resident OpenSSH security-key credentials used by this project, the
reusable identity requires both:

```text
physical YubiKey
+
existing OpenSSH security-key credential stub
```

The YubiKey protects and non-exportably participates in private-key operations.
The local OpenSSH SK private-key file is a credential stub containing state
OpenSSH needs to invoke that specific credential on the YubiKey. It is not a
disposable cache.

If the same SSH identity must survive a machine rebuild, preserve and securely
back up the credential stub and its public key according to your threat model.
Do not publish or commit the stub. Losing or deleting it may make the existing
credential unusable even when the physical YubiKey is still available.

Running `yk-enroll` again with the same YubiKey does not reproduce the previous
credential. Re-enrollment creates a new credential and therefore a different
public identity, which must be authorized again on every remote system where it
will be used.

This distinction is fundamental:

```text
tooling portability       clone and reinstall ssh-yubikit
identity-state portability preserve the YubiKey-backed credential stub
```

Routine install, update, and uninstall operations intentionally leave registry
data, credential stubs, public keys, SSH configuration, and agent state alone.

## Commands

### `yk-detect`

Discovers inserted YubiKeys through `ykman`.

```bash
yk-detect
yk-detect --one
```

### `yk-enroll`

Creates a new non-resident ED25519-SK credential on exactly one inserted
YubiKey, writes its local stub and public key, and inserts a registry row.

```bash
yk-enroll --label personal-primary
```

By default, files are created as:

```text
~/.ssh/id_ed25519_sk_personal-primary
~/.ssh/id_ed25519_sk_personal-primary.pub
```

Use `yk-enroll --help` for path, public-key copy, comment, and agent options.
Credential overwrite requires an explicit `--force`; use it only when replacing
the existing stub is genuinely intended.

### `yk-register`

Adopts an existing OpenSSH SK credential without generating or modifying it.
It requires exactly one inserted YubiKey, validates the stub and public key,
then performs and verifies a live OpenSSH signature before registration.

```bash
yk-register \
    --label personal-primary \
    ~/.ssh/id_ed25519_sk_existing
```

PIN and touch interaction comes directly from OpenSSH. The signature proves
that an available FIDO authenticator can execute the credential, but the
signature does not contain the YubiKey serial. Make other FIDO authenticators
unavailable during registration for the strongest serial association.

Existing serial and label associations are never silently replaced.

### `yk-list`

Lists registered identities, whether their stub and public key exist, and
whether the registered YubiKey is currently detected.

```bash
yk-list
```

### `yk-agent-ensure`

Processes every inserted registered YubiKey and ensures that at least one
corresponding public identity is confirmed usable through the existing agent.

```bash
yk-agent-ensure
```

### `ssh-yk`

Runs `yk-agent-ensure` and, only when identity preparation succeeds, replaces
itself with normal OpenSSH:

```text
yk-agent-ensure
exec ssh "$@"
```

All user-supplied SSH arguments are preserved.

```bash
ssh-yk myhost
ssh-yk -p 2222 user@example.net
```

## Requirements

### Shell and system tools

- Bash;
- standard Unix/Linux text and filesystem utilities used by the scripts,
  including `awk`, `sed`, `grep`, `tr`, `mktemp`, and normal core utilities.

### OpenSSH

An OpenSSH build with support for:

- security-key (`*-sk`) credentials;
- `ssh-keygen -t ed25519-sk`;
- `ssh-keygen -y`;
- `ssh-keygen -Y sign` and `ssh-keygen -Y verify`;
- `ssh-add` and `ssh-add -L`;
- normal `ssh` operation.

### YubiKey tooling

- `ykman`, used by `yk-detect` for hardware discovery.

Git is needed to clone the source but is not a runtime dependency of the
installed commands.

Package names differ by distribution. Examples:

```bash
# Fedora
sudo dnf install git openssh-clients yubikey-manager

# Debian/Ubuntu
sudo apt install git openssh-client yubikey-manager

# Arch Linux
sudo pacman -S git openssh yubikey-manager
```

## Existing ssh-agent prerequisite

`ssh-yubikit` does not start or manage the session `ssh-agent`.
`yk-agent-ensure`, and therefore `ssh-yk`, require an existing reachable agent.
`SSH_AUTH_SOCK` must reference that agent.

Desktop sessions often provide an agent already. A conventional temporary
OpenSSH agent can be started manually when needed:

```bash
eval "$(ssh-agent -s)"
```

Long-term agent startup and lifecycle belong to the user's desktop, login
session, or shell environment rather than to ssh-yubikit.

## Installation

Install for the current user without root privileges:

```bash
./install.sh
```

The default layout is:

```text
~/.local/bin/                         public managed launchers
~/.local/libexec/ssh-yubikit/bin/    private runtime commands
~/.local/libexec/ssh-yubikit/lib/    shared shell libraries
```

If `~/.local/bin` is not an exact `PATH` component, the installer warns and
shows how to add it. It never edits shell startup files.

Use a custom prefix when required:

```bash
./install.sh --prefix "/path/to/custom prefix"
```

Rerun the same install command to update managed program files. Uninstall only
recognized ssh-yubikit program files with:

```bash
./install.sh --uninstall
```

Uninstall does not remove the registry, credential files, public keys, SSH
configuration, or agent state.

## Local state and registry

The default registry path follows XDG configuration semantics:

```text
${XDG_CONFIG_HOME:-$HOME/.config}/ssh-yubikit/key-registry.tsv
```

It maps a detected YubiKey serial to its local identity metadata:

```text
serial       label             keyfile                                      pubfile                                          type         comment
<SERIAL_A>   personal-primary  ~/.ssh/id_ed25519_sk_personal-primary        ~/.ssh/id_ed25519_sk_personal-primary.pub        ed25519-sk   primary YubiKey
<SERIAL_B>   personal-backup   ~/.ssh/id_ed25519_sk_personal-backup         ~/.ssh/id_ed25519_sk_personal-backup.pub         ed25519-sk   backup YubiKey
```

The actual registry is tab-separated, mode 600, and machine-local. Do not
commit it or credential stubs to a public repository. Public keys may be
distributed through whatever remote-authorization workflow the user controls.

## Supported workflows

### Create a new credential

```text
install ssh-yubikit
-> insert exactly one intended YubiKey
-> yk-enroll --label LABEL
-> preserve the generated stub and public key
-> authorize the .pub key remotely using normal SSH/admin tooling
-> ensure a reachable ssh-agent exists
-> ssh-yk host
```

ssh-yubikit does not manage remote `authorized_keys` in v0.1.

### Adopt an existing credential

```text
install ssh-yubikit
-> insert exactly one intended YubiKey
-> yk-register --label LABEL KEYFILE
-> complete the live signing proof
-> ensure a reachable ssh-agent exists
-> ssh-yk host
```

If the existing public identity is not already authorized remotely, authorize
it with normal external SSH or administrative tooling.

### Normal later use

```text
insert a registered YubiKey
-> ssh-yk [normal ssh arguments...]
-> yk-agent-ensure confirms or loads the registered identity
-> stock OpenSSH takes over
```

Multiple inserted registered YubiKeys are peers at this layer; every applicable
identity is considered.

## Testing

Run the hardware-independent regression suite from the source checkout:

```bash
./tests/run
```

The suite uses temporary HOME, configuration, registry, agent, and installation
fixtures. It does not require network access or a physical YubiKey. Optional
real-hardware release checks are documented in
[`tests/HARDWARE.md`](tests/HARDWARE.md).

## Architecture boundary

The six commands intentionally remain a local identity layer. Host
provisioning, SSH host policy, remote authorization, forwarding, tunnels, WSL
integration, and richer lifecycle operations can be built as consumers without
being absorbed into this core.

## License

MIT License. See [`LICENSE`](LICENSE).
