# Migration and integration roadmap

> **Repository Scribe-owned planning material**
>
> This document is maintained by Repository Scribe. Other Codex agents should
> treat it as read-only unless an explicit handoff authorizes modification or
> ownership transfer.

> **Overall status: PROPOSED / PLANNED**
>
> This is non-authoritative planning history. It does not redefine the released
> v0.1.0 core, authorize host-policy changes, or claim that any future item is
> implemented or deployed.

- Discussion date: 2026-08-15
- Origin: Walter / Jippity planning discussions

## Remaining host migration and compatibility cleanup

**Status: PLANNED**

Migrate and verify remaining hosts as they are brought onto the released
toolkit. Preserve existing credential stubs, public keys, and registry metadata;
host migration must not silently re-enroll a YubiKey or replace an identity.

Older ad hoc wrappers such as `~/bin/ssh-yk` may be retired only after the
managed replacement is installed and verified for the affected host and user
workflow. Temporary compatibility bridges should likewise be removed only after
their consumers have migrated and the replacement path is proven.

This note does not identify any particular host as migrated or pending.

## Explicit forwarding policy when needed

**Status: PROPOSED**

If a future workflow requires SSH agent or socket forwarding, define that
behavior explicitly at the consumer or host-policy layer. The released
wrapper's transparent argument pass-through is not an agent-forwarding policy,
and the core should not silently acquire private host rules.

## Diagnostic and migration helpers

**Status: PROPOSED**

A future diagnostic or `doctor` command could provide a read-only summary of
supported prerequisites and identity readiness, complementing the existing
focused commands without printing secrets or mutating identity state.

Future bootstrap or migration helpers may reduce repetitive host setup, but
must preserve credential stubs and registry metadata, make destructive choices
explicit, and never disguise re-enrollment as repair.

## WSL consumer integration

**Status: UNDER INVESTIGATION**

Evaluate WSL-specific integration only where a real consumer workflow requires
it. Any bridge should consume the identity layer without moving WSL, host
provisioning, tunnels, or private SSH policy into the core by convenience.
