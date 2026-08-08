# Repository invariants

Treat these as architecture constraints for every change in this repository.

## Purpose and scope

- `ssh-yubikit` is the local identity layer between YubiKey hardware and
  OpenSSH.
- Its core concerns are hardware discovery, OpenSSH security-key credential
  stubs, registry metadata, and `ssh-agent` integration.
- Keep the core shell-first: prefer small, composable, inspectable commands
  with narrow responsibilities.
- Host provisioning, WSL bridges, tunnels, and private host policy are
  consumers of this layer, not part of its core.
- Do not broaden the core's scope or absorb consumer policy without an
  explicit architecture decision from the user.

## Ownership boundaries

- `bin/yk-detect` owns YubiKey hardware discovery. Route hardware detection
  through it rather than duplicating discovery elsewhere.
- `lib/registry.sh` owns registry and table operations. It must not call
  `ykman`, `ssh-add`, `ssh-keygen`, or `ssh`.
- `lib/common.sh` must remain boring and generic. Limit it to shared concerns
  such as paths, errors, dependency checks, and safe string/path helpers; do
  not put YubiKey, registry, agent, or host policy in it.
- Higher layers must consume identity-level interfaces. They must not know or
  encode YubiKey serial numbers or credential-stub paths.

## Persistent identity safety

- Non-resident OpenSSH security-key private-key files are credential stubs and
  persistent identity state. They are not disposable caches or reproducible
  build artifacts.
- Never casually overwrite, replace, move, or delete credential stubs. Any
  destructive operation on a stub must be explicit, narrowly targeted, and
  clearly warn that re-enrollment creates a different credential.
- Preserve local registry metadata and credential-stub paths across routine
  setup, repair, migration, and cleanup work unless the user explicitly
  decides otherwise.

When a requested change conflicts with an invariant, stop and surface the
conflict instead of silently weakening the boundary.
