# ssh-yubikit

Portable shell tooling for enrolling, registering, and using YubiKey-backed OpenSSH identities across fresh installs, clients, and hosts.

`ssh-yubikit` is intended to make YubiKey-backed SSH usage repeatable, portable, and easy to rebuild from a fresh system. The core model is simple:

```text
bootstrap -> clone -> install -> enroll -> use
```

The base toolkit is shell-first and built around small primitives. Higher-level host provisioning, discovery, overlays, and connection helpers can be layered on top without making the foundation fragile.

## Goals

- Keep YubiKey SSH setup portable across fresh installs.
- Avoid hardcoded YubiKey serials in executable scripts.
- Separate reusable public tooling from private/local identity data.
- Support multiple YubiKeys cleanly.
- Keep private key stubs local to the client machine.
- Allow public keys to be committed, distributed, or consumed by host setup tooling.
- Provide small, inspectable shell primitives rather than one large opaque setup script.
- Support a future public repo plus private overlay workflow.

## Non-goals

At the bedrock layer, this project does not try to be a full SSH configuration manager.

The base layer should not own:

- Fleet host provisioning
- Complex inventory management
- Secrets management
- Certificate authority workflows

Those may be added later as higher-level components.

The base layer should answer only the most important questions:

```text
Can I detect the inserted YubiKey?
Can I enroll it as an OpenSSH security-key identity?
Can I register that identity locally?
Can I load the matching key into ssh-agent?
Can I use it with ssh?
```

## Design model

The project is built around three kinds of state.

### Public framework

The public repo contains reusable code, templates, documentation, and installation tooling.

It should not contain private key stubs or machine-local registration data.

Example:

```text
ssh-yubikit/
├── install.sh
├── install/
├── bin/
├── lib/
├── templates/
├── docs/
└── README.md
```

### Private overlay

A private overlay may contain personal host policy, public key groupings, host definitions, or other user-specific configuration.

Example:

```text
ssh-yubikit-private/
├── public-keys/
├── hosts/
├── authorized-groups/
└── local-examples/
```

This layer is optional, but useful if the base repo is public.

### Local machine state

The local machine owns the actual enrolled key registry and private key stubs.

Example:

```text
~/.config/ssh-yubikit/
├── key-registry.tsv
└── local.env

~/.ssh/
├── id_ed25519_sk_<label>
├── id_ed25519_sk_<label>.pub
└── config.d/
```

The local key registry records what this specific machine can use. It should generally be gitignored.

## Repository layout

Proposed initial layout:

```text
ssh-yubikit/
├── install.sh
├── install/
│   └── launcher.sh
├── bin/
│   ├── ssh-yk
│   ├── yk-detect
│   ├── yk-enroll
│   ├── yk-register
│   ├── yk-list
│   ├── yk-agent-ensure
│   └── ssh-yubikit-doctor
├── lib/
│   ├── yubikit-common.sh
│   ├── yubikit-registry.sh
│   └── yubikit-agent.sh
├── templates/
│   ├── key-registry.tsv.example
│   └── ssh-config-yubikeys.conf.example
├── docs/
└── README.md
```

## Core commands

### `yk-detect`

Detect inserted YubiKeys using `ykman`.

Expected use:

```bash
yk-detect
```

This should print detected YubiKey serials or fail cleanly if no YubiKey is found.

### `yk-enroll`

Enroll an inserted YubiKey as an OpenSSH security-key identity.

Expected use:

```bash
yk-enroll --label <username>-primary
```

Expected result:

```text
~/.ssh/id_ed25519_sk_<username>_primary
~/.ssh/id_ed25519_sk_<username>_primary.pub
~/.config/ssh-yubikit/key-registry.tsv
```

The private key stub remains local. The public key may optionally be copied into a public or private repo.

### `yk-register`

Adopt an existing OpenSSH security-key credential stub without generating or
modifying credential state.

Expected use:

```bash
yk-register \
    --label <username>-primary \
    ~/.ssh/id_ed25519_sk_existing
```

`yk-register` requires exactly one inserted YubiKey. It validates that the
stub and public key describe the same OpenSSH SK identity, then performs and
verifies a live signature before inserting the registry row. PIN and touch
prompts come directly from OpenSSH.

The live signature proves that an available FIDO authenticator can execute
the credential, but it does not contain the YubiKey serial. Remove other FIDO
authenticators during registration for the strongest serial association.

Existing serial or label associations are never replaced. `yk-enroll` creates
a new credential; `yk-register` only adopts one that already exists.

### `yk-list`

List locally registered YubiKey SSH identities and whether their matching hardware is currently inserted.

Expected use:

```bash
yk-list
```

### `yk-agent-ensure`

Detect the inserted YubiKey, look it up in the local registry, and ensure the matching SSH key is loaded into `ssh-agent`.

Expected use:

```bash
yk-agent-ensure
```

This command should not know about hosts. It only ensures that the local SSH agent can use one of the registered YubiKey-backed identities.

### `ssh-yk`

Small SSH wrapper.

Expected behavior:

```text
yk-agent-ensure
exec ssh "$@"
```

Expected use:

```bash
ssh-yk myhost
```

`ssh-yk` should not contain hardcoded serials, hostnames, ports, or identity paths.

### `ssh-yubikit-doctor`

Check local system readiness.

Expected checks:

- `bash`
- `ssh`
- `ssh-keygen`
- `ssh-add`
- `ssh-agent`
- `ykman`
- `git`
- `stow`
- local registry existence
- registered key files
- registered public key files
- `SSH_AUTH_SOCK`
- visible agent identities
- file permissions

Expected use:

```bash
ssh-yubikit-doctor
```

## Key registry

The key registry maps YubiKey serials to local OpenSSH security-key identity stubs.

Default path:

```text
~/.config/ssh-yubikit/key-registry.tsv
```

Example:

```text
serial	label	keyfile	pubfile	type	comment
11462287	<username>-primary	~/.ssh/id_ed25519_sk_<username>_primary	~/.ssh/id_ed25519_sk_<username>_primary.pub	ed25519-sk	primary yubikey
11462470	<username>-backup	~/.ssh/id_ed25519_sk_<username>_backup	~/.ssh/id_ed25519_sk_<username>_backup.pub	ed25519-sk	backup yubikey
```

This file is machine-local and should not be committed to a public repo.

A template may be provided at:

```text
templates/key-registry.tsv.example
```

## Security notes

OpenSSH security-key private key files are credential stubs. The private key material is protected by the YubiKey, but the stub is still part of the usable credential.

Treat private key stubs as local/private data.

Recommended policy:

```text
Commit scripts.
Commit templates.
Commit public keys if desired.
Do not commit private key stubs.
Do not commit local key registries containing hardware serials.
```

Agent forwarding should be controlled by normal SSH config policy, not hardcoded into `ssh-yk`.

Example:

```sshconfig
Host trusted-host
    ForwardAgent yes

Host *
    ForwardAgent no
```

## Dependencies

Base dependencies:

- `bash`
- `openssh`
- `ykman`
- `git`

Optional dependencies may be added by higher-level components.

Fedora example:

```bash
sudo dnf install git openssh-clients yubikey-manager
```

Debian example:

```bash
sudo apt install git openssh-client yubikey-manager
```

Arch example:

```bash
sudo pacman -S git openssh yubikey-manager
```

## Installation

Install the toolkit for the current user:

```bash
./install.sh
```

This installs public commands under `~/.local/bin` and a package-owned runtime
under `~/.local/libexec/ssh-yubikit`. If `~/.local/bin` is not on `PATH`, the
installer prints a warning and an example of adding it manually; it never
modifies shell startup files.

Use a different prefix when needed:

```bash
./install.sh --prefix "/path/to/custom prefix"
```

Rerun the same command to update the installed program files. Existing
registry data, OpenSSH credential stubs, public keys, and SSH configuration
are not changed. Use the same `--prefix` value for updates and uninstall.

Remove only the managed program files with:

```bash
./install.sh --uninstall
```

Uninstall does not remove the registry under `~/.config/ssh-yubikit`, files
under `~/.ssh`, or ssh-agent state.

## Testing

Run the regression suite directly from the source checkout:

```bash
./tests/run
```

The normal suite uses isolated temporary state and does not require a YubiKey.
Optional physical YubiKey checks are documented in
[`tests/HARDWARE.md`](tests/HARDWARE.md).

## Fresh install workflow

Example client setup:

```bash
sudo dnf install git openssh-clients yubikey-manager

git clone https://github.com/<user>/ssh-yubikit.git ~/src/ssh-yubikit
cd ~/src/ssh-yubikit

./install.sh

yk-enroll --label <username>-primary
yk-list
yk-agent-ensure
ssh-yk github.com
```

With a private overlay:

```bash
git clone git@github.com:<user>/ssh-yubikit-private.git ~/src/ssh-yubikit-private
```

The private overlay may provide public keys, host groups, and local policy, but enrollment state should remain local to the machine.

## Public keys

Public keys created by `yk-enroll` may be copied into a repo for distribution.

Example:

```text
public-keys/
├── <username>-primary.pub
└── <username>-backup.pub
```

These can later be consumed by host authorization tooling.

Example future grouping:

```text
authorized-groups/
├── personal-admin.keys
├── shop-desktops.keys
└── servers.keys
```

## Configuration philosophy

Each primitive should have one job.

```text
yk-detect         detects inserted hardware
yk-enroll         creates and registers a local identity
yk-register       proves and registers an existing local identity
yk-agent-ensure   ensures a registered identity is usable by ssh-agent
ssh-yk            runs ssh after agent preparation
doctor            reports broken assumptions
```

Scripts should be idempotent where practical.

Scripts should fail loudly when state is ambiguous.

Scripts should avoid hidden mutation unless their purpose is explicitly setup, enrollment, or repair.

## Future layers

Possible future components:

- Host registry
- SSH config rendering
- Public key group deployment
- Linux host bootstrap
- Windows OpenSSH host bootstrap
- WSL agent bridge support
- SSH tunnel helpers
- Git signing helpers
- Allowed signers management
- Python front-end for richer inventory and validation

The foundation should remain usable even if none of those layers exist.

## License

MIT License.
